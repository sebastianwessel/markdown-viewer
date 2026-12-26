#if !APP_STORE
    import Foundation

    /// A disagreement specific to the combination must be new relative to
    /// the original and *both* parents. Never use the working copy as evidence.
    struct MergeReviewCheck: Sendable {
        struct Finding: Identifiable, Sendable {
            let id: String
            let title: String
            let path: String
            let evidence: [String]
            var options: [IntegrityRepair.Option] = []
        }

        var findings: [Finding] = []
        var partial = false

        init(root: URL, plan: MergePlan, pages: [String: Data]) throws {
            partial = plan.partial
            func files(_ snapshot: [String: Data]) -> [URL: Data] {
                var files: [URL: Data] = [:]
                for (path, data) in snapshot {
                    files[root.appendingPathComponent(path, isDirectory: false)] = data
                }
                return files
            }
            guard !pages.isEmpty else { return }
            // Compile the combined pages once. All three comparisons then
            // share the very same passages, IDs, ranges and source bytes.
            let pairs = try KnowledgeIntegrity.integration(
                root: root, parents: [plan.proposed, plan.team, plan.original].map(files),
                result: files(pages), partial: partial)
            partial = partial || pairs.contains(where: \.partial)
            if let first = pairs.first {
                let common = pairs.dropFirst().map { Set($0.issues.map(\.id)) }
                for issue in first.issues where common.allSatisfy({ $0.contains(issue.id) }) {
                    try Task.checkCancellation()
                    guard let path = CheckpointFile.path(of: issue.source.url, in: root) else { continue }
                    var options: [IntegrityRepair.Option] = []
                    if !partial {
                        for report in pairs {
                            for choice in IntegrityRepair(issue: issue, report: report).options
                            where !choice.edits.isEmpty && !options.contains(choice) {
                                options.append(choice)
                            }
                        }
                    }
                    findings.append(
                        .init(
                            id: issue.id, title: issue.title, path: path,
                            evidence: ([issue.source] + issue.related).map {
                                $0.url.lastPathComponent + " · " + $0.quote
                            },
                            options: options))
                }
            }
            // A chosen rule can invalidate a calculation even when the stale
            // equation was already in one parent. Phrase this as a check of
            // the result, without attributing the mistake to either author.
            for path in plan.paths {
                try Task.checkCancellation()
                guard let drill = try ParallelDrill.drill(pages[path], path: path) else { continue }
                let problems = [drill.actionCheck, drill.formulaCheck].filter { $0.test == .disagrees }
                guard !problems.isEmpty else { continue }
                var seen = Set<Int>()
                let quotes = problems.flatMap(\.sources).filter { seen.insert($0.line).inserted }
                findings.append(
                    .init(
                        id: "calculation/" + path,
                        title: mergeText("calculation", drill.actionCheck.expected ?? drill.action.text),
                        path: path, evidence: quotes.map(\.text)))
            }
        }

        /// Apply one reviewed suggestion against the exact projected bytes.
        /// Further fixes are derived anew, never replayed at old offsets.
        static func correcting(_ option: IntegrityRepair.Option, in pages: [String: Data], root: URL) throws -> [String:
            Data]
        {
            var result: [String: Data] = [:]
            for (file, edits) in Dictionary(grouping: option.edits, by: { $0.source.url }) {
                guard let path = CheckpointFile.path(of: file, in: root), let data = pages[path],
                    var text = String(data: data, encoding: .utf8)
                else { throw GitHubReviewError.stale }
                var limit = text.utf16.count
                for edit in edits.sorted(by: { $0.source.range.location > $1.source.range.location }) {
                    let source = edit.source
                    guard source.bytes == data, NSMaxRange(source.range) <= limit,
                        let range = Range(source.range, in: text), text[range].utf8.elementsEqual(source.quote.utf8)
                    else { throw GitHubReviewError.stale }
                    text.replaceSubrange(range, with: edit.replacement)
                    limit = source.range.location
                }
                result[path] = Data(text.utf8)
            }
            return result
        }
    }

    struct MergeConsequence: Sendable {
        let proposed: String
        let team: String
        let table: [String]
        let question: String?
        let both: String?

        init?(_ conflict: MergeConflict, in plan: MergePlan) throws {
            let path = conflict.path
            guard let a = try ParallelDrill.drill(plan.proposed[path], path: path),
                let b = try ParallelDrill.drill(plan.team[path], path: path),
                a.release == b.release, a.project == b.project, a.environment == b.environment,
                a.rule.line == conflict.line, b.rule.line == conflict.teamLine,
                a.buckets.elementsEqual(
                    b.buckets,
                    by: {
                        $0.start == $1.start && $0.failed == $1.failed && $0.eligible == $1.eligible
                    }), let first = a.actionCheck.expected, let second = b.actionCheck.expected, first != second
            else { return nil }
            proposed = first
            team = second
            question =
                a.threshold == b.threshold && a.duration == b.duration && a.inclusive != b.inclusive
                ? mergeText("boundary", "\(a.threshold)%") : nil
            // A combined edit may use the team rule. Never attach the PR's
            // outcome to it merely because that side is displayed first.
            if let wording = conflict.suggested, let bytes = plan.proposed[path],
                let text = String(data: bytes, encoding: .utf8),
                let range = text.range(of: conflict.proposed, options: .literal),
                let combined = try ParallelDrill.drill(
                    Data(text.replacingCharacters(in: range, with: wording).utf8), path: path)
            {
                both = combined.actionCheck.expected
            } else {
                both = nil
            }
            table = [a.header.text] + a.buckets.map(\.source.text)
        }
    }
#endif
