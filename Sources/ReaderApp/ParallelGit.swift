#if !APP_STORE
    import Foundation

    /// A locally simulated tree is not a PR head. Keep the two identities separate.
    struct ParallelView: Sendable {
        let tree: String
        let blobs: [String: String]
        var texts: [String: String] = [:]
        var modes: [String: String] = [:]
    }

    struct ParallelComparison: Sendable {
        enum Failure: String, Error {
            case stale, unsupported, history, budget, target, stacked, duplicate
        }

        struct Merge {
            let tree: String
            let paths: [String]
            let conflict: Bool
        }

        let target: String
        let a: String
        let b: String
        let baseA: String
        let baseB: String
        let results: [Merge]
        let views: [ParallelView]
        let paths: [String]
        let partial: Bool
        let date = Date()

        enum Stage: String {
            case baseVersion, firstChange, secondChange, bothChanges, firstThenSecond, secondThenFirst
        }

        // Match the order of the simulated merges. Identical outcomes in
        // either order need a single explanation, including a shared conflict.
        var stages: [Stage] {
            var steps: [Stage] = [.firstChange, .secondChange]
            if results.count == 4 {
                let differentConflicts = results[2].conflict && results[2].paths != results[3].paths
                steps += orderDependent || differentConflicts ? [.firstThenSecond, .secondThenFirst] : [.bothChanges]
            }
            return steps
        }

        /// A failed side has no browsable version.
        var viewStages: [Stage] {
            [.baseVersion] + zip(stages, results).compactMap { $1.conflict ? nil : $0 }
        }

        var independentConflict: Bool { results.prefix(2).contains(where: \.conflict) }
        var orderDependent: Bool {
            guard results.count == 4 else { return false }
            let x = results[2]
            let y = results[3]
            return x.conflict != y.conflict || (!x.conflict && x.tree != y.tree)
        }
    }

    /// Merge only from committed objects. Scratch has no refs to the user repository,
    /// no remotes, shared index, checkout, templates, inherited drivers or config. In particular
    /// --write-tree can create blobs even on conflicts, so never run it in the checkout.
    struct ParallelGit {
        typealias Failure = ParallelComparison.Failure
        let root: URL
        private let git = GitInspection(timeout: .seconds(6), outputLimit: 12 * 1024 * 1024)
        private let manager = FileManager.default
        private let deadline = ContinuousClock.now.advanced(by: .seconds(30))

        init(root: URL) { self.root = root }

        func tip(_ ref: String) throws -> String {
            guard ref.hasPrefix("refs/heads/") || ref.hasPrefix("refs/remotes/"), !ref.contains("\0") else {
                throw Failure.stale
            }
            let value: String
            do {
                value = try repository(["show-ref", "--hash", "--verify", "--", ref])
            } catch GitInspectionError.failed {
                // A reference listed when the sheet opened is no longer verifiable.
                throw Failure.stale
            }
            guard GitInspection.isCommitID(value) else { throw Failure.stale }
            return value
        }

        private func repository(_ args: [String]) throws -> String {
            let data = try git.run(args, in: root)
            guard data.last == 10, let text = String(data: data.dropLast(), encoding: .utf8), !text.contains("\n")
            else {
                throw Failure.unsupported
            }
            return text
        }

        func scratch(
            _ directory: URL, _ args: [String], input: Data? = nil, merging: Bool = false,
            author: (login: String, email: String)? = nil
        ) throws -> (Data, Int32) {
            guard ContinuousClock.now < deadline else { throw Failure.budget }
            let task = Process()
            task.executableURL = try ToolLocation.gitExecutable()
            task.currentDirectoryURL = directory
            task.environment = [
                "PATH": "/usr/bin:/bin", "GIT_DIR": directory.path, "HOME": directory.path,
                "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1",
                "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "",
                "GIT_NO_REPLACE_OBJECTS": "1", "GIT_AUTHOR_NAME": author?.login ?? "Preview",
                "GIT_AUTHOR_EMAIL": author?.email ?? "preview@example.invalid",
                "GIT_COMMITTER_NAME": author?.login ?? "Preview",
                "GIT_COMMITTER_EMAIL": author?.email ?? "preview@example.invalid",
            ]
            task.arguments = ["--no-pager", "--no-optional-locks", "-c", "core.hooksPath=/dev/null"] + args
            let result = try git.runBounded(task, input: input)
            guard task.terminationStatus == 0 || (merging && task.terminationStatus == 1) else {
                throw Failure.history
            }
            return (result, task.terminationStatus)
        }

        func id(
            _ directory: URL, _ args: [String], input: Data? = nil,
            author: (login: String, email: String)? = nil
        ) throws -> String {
            let data = try scratch(directory, args, input: input, author: author).0
            let value = String(decoding: data.dropLast(), as: UTF8.self)
            guard data.last == 10, GitInspection.isCommitID(value) else { throw Failure.history }
            return value
        }

        private func merge(_ directory: URL, _ first: String, _ second: String) throws -> ParallelComparison.Merge {
            let result = try mergeTree(directory, head: first, target: second)
            return .init(tree: result.tree, paths: result.paths, conflict: result.conflict)
        }

        func manifest(_ directory: URL, _ tree: String) throws -> ParallelView {
            let entries = try scratch(directory, ["ls-tree", "-r", "-z", tree]).0.split(separator: 0)
            guard entries.count <= 30_000 else { throw Failure.budget }
            var blobs = [String: String]()
            var modes = [String: String]()
            for entry in entries {
                guard let tab = entry.firstIndex(of: 9),
                    let path = String(data: entry[entry.index(after: tab)...], encoding: .utf8),
                    CheckpointFile.valid(path), path.rangeOfCharacter(from: .controlCharacters) == nil,
                    path.split(separator: "/").last?.lowercased() != ".gitattributes"
                else { throw Failure.unsupported }
                let info = entry[..<tab].split(separator: 32)
                guard info.count == 3, info[1] == Data("blob".utf8),
                    info[0] == Data("100644".utf8) || info[0] == Data("100755".utf8)
                else { throw Failure.unsupported }
                let blob = String(decoding: info[2], as: UTF8.self)
                guard GitInspection.isCommitID(blob), blobs.updateValue(blob, forKey: path) == nil else {
                    throw Failure.unsupported
                }
                modes[path] = String(decoding: info[0], as: UTF8.self)
            }
            return ParallelView(tree: tree, blobs: blobs, modes: modes)
        }

        /// The batch protocol uses an exact byte length. Source bytes may contain
        /// newlines, tabs or text that looks like another batch response.
        func load(_ directory: URL, _ ids: [String]) throws -> [String: String] {
            guard !ids.isEmpty else { return [:] }
            let request = Data((ids.joined(separator: "\n") + "\n").utf8)
            let sizes = try scratch(directory, ["cat-file", "--batch-check=%(objectsize)"], input: request)
                .0.split(separator: 10)
            guard sizes.count == ids.count else { throw Failure.history }
            var remaining = 8 * 1024 * 1024
            var pending: [String] = []
            for (id, field) in zip(ids, sizes) {
                guard let size = Int(String(decoding: field, as: UTF8.self)), size >= 0 else { throw Failure.history }
                guard size <= min(remaining, 512 * 1024) else { continue }
                remaining -= size
                pending.append(id)
            }
            guard !pending.isEmpty else { return [:] }
            let batch = Data((pending.joined(separator: "\n") + "\n").utf8)
            var bytes = try scratch(directory, ["cat-file", "--batch"], input: batch).0
            var texts = [String: String]()
            for id in pending {
                try Task.checkCancellation()
                guard let line = bytes.firstIndex(of: 10) else { throw Failure.history }
                let header = String(decoding: bytes[..<line], as: UTF8.self).split(separator: " ")
                bytes = bytes.dropFirst(line - bytes.startIndex + 1)
                guard header.count == 3, header[0] == id, header[1] == "blob",
                    let size = Int(header[2]), size >= 0, size < bytes.count
                else { throw Failure.history }
                let blob = bytes.prefix(size)
                guard bytes[blob.endIndex] == 10, git.matchesBlob(blob, id: id) else { throw Failure.history }
                if !blob.contains(0), let text = String(data: blob, encoding: .utf8), text.utf8.elementsEqual(blob) {
                    texts[id] = text
                }
                bytes = bytes.dropFirst(size + 1)
            }
            return texts
        }

        /// Both review paths read the same bounded object store. The callback
        /// can write only disposable Git objects and its own private index.
        func withRepository<T>(commits: [String], _ body: (URL) throws -> T) throws -> T {
            try Task.checkCancellation()
            guard commits.allSatisfy(GitInspection.isCommitID) else { throw Failure.history }
            guard GitInspection.root(containing: root)?.path == root.path,
                try repository(["rev-parse", "--is-shallow-repository"]) == "false"
            else { throw Failure.history }
            let format = try repository(["rev-parse", "--show-object-format"])
            guard ["sha1", "sha256"].contains(format),
                commits.allSatisfy({ $0.count == (format == "sha1" ? 40 : 64) })
            else { throw Failure.history }
            let common = try repository(["rev-parse", "--path-format=absolute", "--git-common-dir"])
            let objects = URL(fileURLWithPath: common).appendingPathComponent("objects", isDirectory: true)
            // Foundation may shorten /private/var to /var for the same object store.
            // Inspect the final component without following links.
            var metadata = stat()
            guard common.hasPrefix("/"), !common.contains("\r"),
                lstat(objects.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR,
                URL(fileURLWithPath: common).lastPathComponent == ".git",
                !manager.fileExists(atPath: objects.appendingPathComponent("info/alternates").path),
                !manager.fileExists(atPath: URL(fileURLWithPath: common).appendingPathComponent("info/attributes").path)
            else { throw Failure.unsupported }

            let directory = manager.temporaryDirectory.appendingPathComponent("mdv-parallel-" + UUID().uuidString)
            try manager.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: directory) }
            _ = try scratch(directory, ["init", "--bare", "--template=", "--object-format=" + format])
            let alternates = directory.appendingPathComponent("objects/info/alternates")
            try Data((objects.path + "\n").utf8).write(to: alternates, options: .withoutOverwriting)
            let history = try scratch(directory, ["rev-list", "--max-count=50001"] + commits).0
            guard history.split(separator: 10).count <= 50_000 else { throw Failure.budget }

            for commit in Set(commits) {
                guard try id(directory, ["rev-parse", "--verify", commit + "^{commit}"]) == commit else {
                    throw Failure.history
                }
            }
            return try body(directory)
        }

        func compare(target: String, a: String, b: String) throws -> ParallelComparison {
            try Task.checkCancellation()
            guard [target, a, b].allSatisfy(GitInspection.isCommitID), Set([target, a, b]).count == 3
            else { throw Failure.duplicate }
            return try withRepository(commits: [target, a, b]) { directory in
                try compare(in: directory, target: target, a: a, b: b)
            }
        }

        private func compare(in directory: URL, target: String, a: String, b: String) throws -> ParallelComparison {
            func base(_ x: String, _ y: String) throws -> String {
                try id(directory, ["merge-base", "--all", x, y])
            }
            let baseA = try base(target, a)
            let baseB = try base(target, b)
            let joint = try base(a, b)
            guard joint != a, joint != b, baseA != a, baseB != b else { throw Failure.stacked }
            let original = try id(directory, ["rev-parse", target + "^{tree}"])
            let start = try manifest(directory, original)
            for ref in Set([a, b, joint, baseA, baseB]).subtracting([target]) { _ = try manifest(directory, ref) }
            let left = try merge(directory, target, a)
            let right = try merge(directory, target, b)
            var results = [left, right]
            var views = [start]
            for side in results where !side.conflict { views.append(try manifest(directory, side.tree)) }
            if !left.conflict && !right.conflict {
                func combined(_ tree: String, _ first: String, _ second: String) throws -> ParallelComparison.Merge {
                    let ephemeral = try id(
                        directory, ["commit-tree", tree, "-p", target, "-p", first, "-m", "Preview"])
                    _ = try base(ephemeral, second)
                    return try merge(directory, ephemeral, second)
                }
                let ab = try combined(left.tree, a, b)
                let ba = try combined(right.tree, b, a)
                results += [ab, ba]
                if !ab.conflict { views.append(try manifest(directory, ab.tree)) }
                if !ba.conflict && (ab.conflict || ab.tree != ba.tree) {
                    views.append(try manifest(directory, ba.tree))
                }
            }

            let documents = Set(views.flatMap { $0.blobs.keys }).filter { path in
                !path.split(separator: "/").contains(where: { $0.hasPrefix(".") })
                    && ["md", "markdown", "mdown", "mkd", "mmd", "mermaid"].contains(
                        (path as NSString).pathExtension.lowercased())
            }
            let changed = documents.filter { path in views.contains { $0.blobs[path] != start.blobs[path] } }
            let candidates = Array((changed.sorted() + documents.subtracting(changed).sorted()).prefix(512))
            var seen = Set<String>()
            let ids = candidates.flatMap { path in views.compactMap { $0.blobs[path] } }.filter {
                seen.insert($0).inserted
            }
            let texts = try load(directory, ids)
            for index in views.indices {
                for path in candidates {
                    guard let id = views[index].blobs[path] else { continue }
                    views[index].texts[path] = texts[id]
                }
            }
            return ParallelComparison(
                target: target, a: a, b: b, baseA: baseA, baseB: baseB, results: results, views: views,
                paths: Array(changed.sorted().prefix(512)),
                partial: candidates.count < documents.count || texts.count != ids.count)
        }
    }
#endif
