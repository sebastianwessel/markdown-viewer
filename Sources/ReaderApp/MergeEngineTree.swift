#if !APP_STORE
    import Foundation

    /// --name-only loses the mode, blob and stage. Groups can also describe
    /// conflicts with no staged entries, or several paths in one conflict.
    struct MergeTree: Sendable {
        struct Stage: Sendable {
            let path: String
            let mode: String
            let blob: String
            let number: Int
        }

        struct Group: Sendable {
            let paths: [String]
            let type: String

            var conflict: Bool { type.hasPrefix("CONFLICT") }
            var content: Bool { type == "CONFLICT (contents)" && paths.count == 1 }
        }

        let tree: String
        let conflict: Bool
        let stages: [Stage]
        let groups: [Group]
        let paths: [String]

        init(_ data: Data, status: Int32) throws {
            let invalid = ParallelComparison.Failure.unsupported
            guard status == 0 || status == 1, data.last == 0 else { throw invalid }
            var fields = data.dropLast().split(separator: 0, omittingEmptySubsequences: false).makeIterator()
            guard let oid = fields.next(), let tree = String(data: oid, encoding: .utf8), GitInspection.isCommitID(tree)
            else { throw invalid }
            func path(_ bytes: Data) throws -> String {
                guard let value = String(data: bytes, encoding: .utf8), value.utf8.elementsEqual(bytes),
                    CheckpointFile.valid(value), value.rangeOfCharacter(from: .controlCharacters) == nil
                else { throw invalid }
                return value
            }
            var stages = [Stage]()
            while true {
                guard let entry = fields.next() else { throw invalid }
                if entry.isEmpty { break }
                guard let tab = entry.firstIndex(of: 9) else { throw invalid }
                let info = entry[..<tab].split(separator: 32)
                guard info.count == 3, let mode = String(data: info[0], encoding: .utf8),
                    let blob = String(data: info[1], encoding: .utf8), GitInspection.isCommitID(blob),
                    blob.count == tree.count, let number = Int(String(decoding: info[2], as: UTF8.self)),
                    (1...3).contains(number)
                else { throw invalid }
                stages.append(.init(path: try path(entry[(tab + 1)...]), mode: mode, blob: blob, number: number))
            }

            var groups = [Group]()
            while let field = fields.next() {
                guard let count = Int(String(decoding: field, as: UTF8.self)), (0...128).contains(count)
                else { throw invalid }
                let paths = try (0..<count).map { _ in
                    guard let next = fields.next() else { throw invalid }
                    return try path(next)
                }
                // The short type is stable. Never classify localized diagnostic text.
                guard let value = fields.next(), let type = String(data: value, encoding: .utf8),
                    !type.isEmpty, fields.next() != nil
                else { throw invalid }
                groups.append(.init(paths: paths, type: type))
            }
            self.tree = tree
            self.conflict = status == 1
            self.stages = stages
            self.groups = groups
            self.paths = Set(stages.map(\.path) + groups.filter(\.conflict).flatMap(\.paths)).sorted()
            guard conflict || paths.isEmpty else { throw invalid }
        }

        /// Exactly one regular Markdown file and three verified stages. An
        /// add/add, rename, mode change or unrecognized group stays read-only.
        func supports(_ path: String, stages: [Stage], groups: [Group], sources: [ParallelView]) -> Bool {
            guard groups.count == 1, groups[0].content, groups[0].paths[0].utf8.elementsEqual(path.utf8),
                sources.count == 4, sources.last?.modes[path] == "100644",
                ["md", "markdown", "mdown", "mkd"].contains((path as NSString).pathExtension.lowercased()),
                stages.count == 3, Set(stages.map(\.number)) == [1, 2, 3]
            else { return false }
            return stages.allSatisfy { stage in
                let source = sources[stage.number - 1]
                return stage.path.utf8.elementsEqual(path.utf8) && stage.mode == "100644"
                    && source.modes[path] == stage.mode && source.blobs[path] == stage.blob
            }
        }
    }

    extension ParallelGit {
        func mergeTree(_ directory: URL, head: String, target: String, includeBase: Bool = false) throws -> MergeTree {
            // Fixed full labels make region parsing and the simulated tree
            // independent of abbreviation collisions in the user's object store.
            let options = includeBase ? ["-c", "core.abbrev=no", "-c", "merge.conflictStyle=diff3"] : []
            let (data, status) = try scratch(
                directory, options + ["merge-tree", "--write-tree", "-z", "--messages", head, target],
                merging: true)
            return try MergeTree(data, status: status)
        }
    }
#endif
