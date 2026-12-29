#if !APP_STORE
    import Foundation

    struct MergeDifference: Sendable, Equatable {
        let path: String
        let before: Data?
        let after: Data?
        let oldMode: String?
        let newMode: String?
    }

    /// The PR update (head → result) and the remaining review (target →
    /// result) are different sets, including automatic changes and removals.
    struct MergeCandidate: Sendable {
        let tree: String
        let head: String
        let target: String
        let combined: [String: Data]
        let update: [MergeDifference]
        let remaining: [MergeDifference]
        fileprivate let choices: [String: String]
        fileprivate let corrections: [String: Data]
    }

    struct MergePlan: Sendable {
        enum Disposition: Sendable { case clean, conflicted, unsupported, alreadyIncluded }

        let head: String
        let target: String
        let base: String
        let disposition: Disposition
        let conflicts: [MergeConflict]
        let original: [String: Data]
        let proposed: [String: Data]
        let team: [String: Data]
        let combined: [String: Data]
        let partial: Bool
        let records: MergeTree
        var paths: [String] { records.paths }

        fileprivate let templates: [String: MergeTemplate]

        func resolving(_ choices: [String: String], corrections: [String: Data] = [:]) throws -> [String: Data] {
            guard disposition != .unsupported, Set(choices.keys) == Set(conflicts.map(\.id)) else {
                throw ParallelComparison.Failure.stale
            }
            var result = combined
            for (path, correction) in corrections {
                guard
                    let admitted = templates.index(forKey: path).map({ templates[$0].key })
                        ?? combined.index(forKey: path).map({ combined[$0].key }),
                    admitted.utf8.elementsEqual(path.utf8), correction.count <= 512 * 1024, !correction.contains(0),
                    String(data: correction, encoding: .utf8) != nil, !MergeTemplate.hasMarker(correction)
                else { throw ParallelComparison.Failure.unsupported }
                result[path] = correction
            }
            for (path, template) in templates {
                result[path] = try template.resolve(choices, correction: corrections[path])
            }
            guard result.values.reduce(0, { $0 + $1.count }) <= 8 * 1024 * 1024 else {
                throw ParallelComparison.Failure.budget
            }
            return result
        }
    }

    struct MergeEngine: Sendable {
        typealias Failure = ParallelComparison.Failure
        let root: URL

        func inspect(head: String, target: String) throws -> MergePlan {
            let git = ParallelGit(root: root)
            return try git.withRepository(commits: [head, target]) { directory in
                try Simulation(git, directory, head: head, target: target).plan
            }
        }

        func preview(
            _ plan: MergePlan, choices: [String: String], corrections: [String: Data] = [:]
        ) throws -> MergeCandidate {
            guard plan.disposition == .conflicted else { throw Failure.unsupported }
            let git = ParallelGit(root: root)
            return try git.withRepository(commits: [plan.head, plan.target]) { directory in
                let current = try Simulation(git, directory, head: plan.head, target: plan.target)
                guard current.plan.records.tree == plan.records.tree, current.plan.base == plan.base else {
                    throw Failure.stale
                }
                return try current.preview(choices, corrections: corrections)
            }
        }

        /// Re-simulate from pinned commits even after the user has reviewed
        /// the preview. Commit creation and object export share this private
        /// repository. Nothing in the checkout points back to these objects.
        func withCommit<T>(
            _ candidate: MergeCandidate, login: String, email: String, summary: String,
            _ body: (URL, String) throws -> T
        ) throws -> T {
            let git = ParallelGit(root: root)
            return try git.withRepository(commits: [candidate.head, candidate.target]) { directory in
                let simulation = try Simulation(git, directory, head: candidate.head, target: candidate.target)
                let checked = try simulation.preview(candidate.choices, corrections: candidate.corrections)
                guard checked.tree == candidate.tree, checked.combined == candidate.combined,
                    checked.update == candidate.update, checked.remaining == candidate.remaining,
                    !checked.remaining.isEmpty
                else { throw Failure.stale }
                let commit = try git.resolutionCommit(
                    directory, candidate: checked, login: login, email: email, summary: summary)
                try Task.checkCancellation()
                return try body(directory, commit)
            }
        }

        private struct Simulation {
            let git: ParallelGit
            let directory: URL
            let plan: MergePlan
            let proposed: ParallelView
            let team: ParallelView
            let automatic: ParallelView
            let bytes: [String: Data]

            init(_ git: ParallelGit, _ directory: URL, head: String, target: String) throws {
                self.git = git
                self.directory = directory
                // id requires exactly one full ID. Neither a missing ancestor
                // nor two possible bases can become evidence for a resolution.
                let base = try git.id(directory, ["merge-base", "--all", head, target])
                let original = try git.manifest(directory, base)
                let proposed = try git.manifest(directory, head)
                let team = try git.manifest(directory, target)
                let records = try git.mergeTree(directory, head: head, target: target, includeBase: true)
                let automatic = try git.manifest(directory, records.tree)
                self.proposed = proposed
                self.team = team
                self.automatic = automatic
                let views = [original, proposed, team, automatic]

                // Swift equates canonically equivalent spellings. Never use a
                // key from one revision to identify another Git byte path.
                var names = [String: String]()
                for path in views.flatMap({ $0.blobs.keys }) + records.paths {
                    if let seen = names[path], !seen.utf8.elementsEqual(path.utf8) { throw Failure.unsupported }
                    names[path] = path
                }
                let all = Set(names.keys)
                let changed = all.filter { path in
                    views.dropFirst().contains {
                        $0.blobs[path] != original.blobs[path] || $0.modes[path] != original.modes[path]
                    }
                }
                func visible(_ path: String) -> Bool {
                    !path.contains("\\") && !path.split(separator: "/").contains(where: { $0.hasPrefix(".") })
                }
                let documents = all.filter {
                    visible($0)
                        && ["md", "markdown", "mdown", "mkd", "mmd", "mermaid"].contains(
                            ($0 as NSString).pathExtension.lowercased())
                }
                let disputed = Set(records.paths)
                let involved = changed.union(disputed)
                let prioritized =
                    records.paths + changed.subtracting(disputed).sorted()
                    + documents.subtracting(involved).sorted()
                let admitted = Set(prioritized.lazy.filter(visible).prefix(512))
                var seen = Set<String>()
                let ids = prioritized.filter(admitted.contains).flatMap { path in
                    views.compactMap { $0.blobs[path] }
                }.filter { seen.insert($0).inserted }
                let bytes = try git.load(directory, ids).mapValues { Data($0.utf8) }
                self.bytes = bytes

                // Admit a document consistently across all four revisions. A
                // failed read in one version cannot mean a page was deleted.
                let covered = admitted.filter { path in
                    views.compactMap { $0.blobs[path] }.allSatisfy { bytes[$0] != nil }
                }
                let readable = documents.intersection(covered)
                func pages(_ view: ParallelView, excluding: Set<String> = []) -> [String: Data] {
                    var result = [String: Data]()
                    for path in readable.subtracting(excluding) {
                        if let blob = view.blobs[path] { result[path] = bytes[blob] }
                    }
                    return result
                }

                let stages = Dictionary(grouping: records.stages, by: \.path)
                let groups = Dictionary(
                    grouping: records.groups.filter(\.conflict).flatMap { group in
                        group.paths.map { ($0, group) }
                    }, by: { $0.0 })
                var templates = [String: MergeTemplate]()
                var conflicts = [MergeConflict]()
                for path in records.paths where readable.contains(path) {
                    try Task.checkCancellation()
                    guard
                        records.supports(
                            path, stages: stages[path] ?? [], groups: groups[path]?.map({ $0.1 }) ?? [], sources: views),
                        let o = original.blobs[path].flatMap({ bytes[$0] }),
                        let p = proposed.blobs[path].flatMap({ bytes[$0] }),
                        let t = team.blobs[path].flatMap({ bytes[$0] }),
                        let marked = automatic.blobs[path].flatMap({ bytes[$0] }),
                        let template = try MergeTemplate(
                            path: path, original: o, proposed: p, team: t, marked: marked,
                            base: base, head: head, target: target)
                    else { continue }
                    templates[path] = template
                    conflicts += template.conflicts
                }
                let disposition: MergePlan.Disposition
                if !records.conflict {
                    disposition = base == head ? .alreadyIncluded : .clean
                } else if !conflicts.isEmpty, templates.count == records.paths.count,
                    involved.isSubset(of: covered),
                    records.groups.allSatisfy({ $0.type == "Auto-merging" || $0.content })
                {
                    disposition = .conflicted
                } else {
                    disposition = .unsupported
                }
                self.plan = MergePlan(
                    head: head, target: target, base: base, disposition: disposition, conflicts: conflicts,
                    original: pages(original), proposed: pages(proposed), team: pages(team),
                    combined: pages(automatic, excluding: disputed),
                    partial: readable != documents || !involved.isSubset(of: covered),
                    records: records, templates: templates)
            }

            func preview(_ choices: [String: String], corrections: [String: Data]) throws -> MergeCandidate {
                guard plan.disposition == .conflicted else { throw Failure.unsupported }
                let combined = try plan.resolving(choices, corrections: corrections)
                var expected = automatic.blobs
                var entries = Data()
                var content = bytes
                let modified = Set(plan.paths).union(corrections.keys)
                for path in modified.sorted() {
                    guard automatic.modes[path] == "100644", let replacement = combined[path] else {
                        throw Failure.unsupported
                    }
                    let blob = try git.id(
                        directory, ["hash-object", "-w", "--no-filters", "--stdin"], input: replacement)
                    guard GitInspection().matchesBlob(replacement, id: blob) else { throw Failure.history }
                    expected[path] = blob
                    content[blob] = replacement
                    entries.append(Data("100644 \(blob)\t\(path)\0".utf8))
                }
                _ = try git.scratch(directory, ["read-tree", automatic.tree])
                _ = try git.scratch(directory, ["update-index", "-z", "--index-info"], input: entries)
                let tree = try git.id(directory, ["write-tree"])
                let result = try git.manifest(directory, tree)
                guard result.blobs == expected, result.modes == automatic.modes,
                    Set(result.blobs.keys.map { Data($0.utf8) }) == Set(expected.keys.map { Data($0.utf8) })
                else { throw Failure.stale }

                func changes(from parent: ParallelView) throws -> [MergeDifference] {
                    let paths = Set(parent.blobs.keys).union(result.blobs.keys)
                    return try paths.sorted().compactMap { path in
                        let before = parent.blobs[path]
                        let after = result.blobs[path]
                        let oldMode = parent.modes[path]
                        let newMode = result.modes[path]
                        guard before != after || oldMode != newMode else { return nil }
                        let old = before.flatMap { content[$0] }
                        let new = after.flatMap { content[$0] }
                        guard before == nil || old != nil, after == nil || new != nil else { throw Failure.unsupported }
                        return MergeDifference(path: path, before: old, after: new, oldMode: oldMode, newMode: newMode)
                    }
                }

                return try MergeCandidate(
                    tree: tree, head: plan.head, target: plan.target, combined: combined,
                    update: changes(from: proposed), remaining: changes(from: team),
                    choices: choices, corrections: corrections)
            }
        }
    }
#endif
