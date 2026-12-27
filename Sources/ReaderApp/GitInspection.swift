import CryptoKit
import Foundation
import ReaderRendering

#if !APP_STORE
    import Darwin
#endif

struct GitChange: Equatable, Sendable {
    enum Status: String, Sendable { case added, modified, deleted, renamed, untracked, clean }
    let root: URL
    let path: String
    let oldPath: String?
    let status: Status
    var url: URL { root.appendingPathComponent(path, isDirectory: false) }
}

/// Only Markdown changes can become review inputs. Other paths supply sidebar badges only.
struct ProjectChanges: Sendable {
    let markdown: [GitChange]
    let other: [String: GitChange.Status]
}

struct GitSnapshot: Sendable {
    let change: GitChange
    let changes: [GitChange]
    // The pinned revisions used for the blobs and file list. A nil current
    // revision denotes the working copy. A new repository has no base yet.
    let baseCommit: String?
    let currentCommit: String?
    let old: Data?
    let new: Data?
    let diff: String
    // PR verification must match the fetched target tip, which can differ
    // from the common ancestor whose bytes appear on the left.
    var targetCommit: String?
    var otherChanges: [String: GitChange.Status] = [:]

    /// Both pages and their revisions match, even if other files changed.
    func showsSameContents(as other: Self) -> Bool {
        change == other.change && old == other.old && new == other.new && baseCommit == other.baseCommit
            && currentCommit == other.currentCommit && targetCommit == other.targetCommit
    }
}

enum GitComparisonBaseline: Equatable, Sendable {
    case workingTree
    case branch(String)
    case pair(source: GitComparisonBranch, target: GitComparisonBranch)
}

struct GitComparisonBranch: Equatable, Sendable {
    let ref: String
    let name: String
    let isRemote: Bool
    var pinnedCommit: String? = nil
}

struct GitComparisonOptions: Equatable, Sendable {
    let root: URL
    let source: String?
    let branches: [GitComparisonBranch]
    let sourceCommit: String?

    init(root: URL, source: String?, branches: [GitComparisonBranch], sourceCommit: String? = nil) {
        self.root = root
        self.source = source
        self.branches = branches
        self.sourceCommit = sourceCommit
    }
}

enum GitInspectionError: Error {
    case notRepository, unavailable, unsupported, failed, branchUnavailable, noCommonAncestor
}

/// Nonisolated async entry points keep synchronous file and subprocess IO off the UI actor.
struct GitInspection: Sendable {
    private let executable: URL?
    private let timeout: Duration
    private let outputLimit: Int
    private let user: GitUserSettings

    init(
        executable: URL? = nil, timeout: Duration = .seconds(30),
        outputLimit: Int = ReaderFileData.markdownLimit, user: GitUserSettings = .init()
    ) {
        self.executable = executable
        self.timeout = timeout
        self.outputLimit = outputLimit
        self.user = user
    }

    private struct Checkout {
        let root: URL
        let commit: String?
        let sourceRef: String?
    }

    /// Find the nearest checkout, including a linked worktree's regular .git file.
    /// A broken or unsafe marker is a boundary too. Never inherit a parent's origin.
    static func root(containing directory: URL) -> URL? {
        #if APP_STORE
            return nil
        #else
            guard directory.isFileURL else { return nil }
            var root = directory.standardizedFileURL.resolvingSymlinksInPath()
            var info = stat()
            while true {
                let marker = root.appendingPathComponent(".git", isDirectory: false)
                if lstat(marker.path, &info) == 0 {
                    let type = info.st_mode & S_IFMT
                    return type == S_IFDIR || type == S_IFREG ? root : nil
                }
                guard errno == ENOENT, root.path != "/" else { return nil }
                root.deleteLastPathComponent()
            }
        #endif
    }

    private func repositoryRoot(in directory: URL, expectedRoot: URL? = nil) throws -> URL {
        guard let root = Self.root(containing: expectedRoot ?? directory),
            expectedRoot == nil || root.path == expectedRoot?.standardizedFileURL.resolvingSymlinksInPath().path
        else { throw GitInspectionError.notRepository }
        let inside = try run(["rev-parse", "--is-inside-work-tree"], in: root)
        guard inside == Data("true\n".utf8) else { throw GitInspectionError.unsupported }
        return root
    }

    private func checkout(in directory: URL, expectedRoot: URL? = nil) throws -> Checkout {
        let root = try repositoryRoot(in: directory, expectedRoot: expectedRoot)
        // Capture the source ref and commit together so the menu and the snapshot
        // describe the same checkout, even when HEAD switches during inspection.
        for _ in 0..<3 {
            let source = try symbolicHead(in: root)
            let head = try run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: root, acceptOne: true)
            guard source == (try symbolicHead(in: root)) else { continue }
            guard !head.isEmpty || source != nil else { throw GitInspectionError.failed }
            return Checkout(
                root: root, commit: head.isEmpty ? nil : String(decoding: head.dropLast(), as: UTF8.self),
                sourceRef: source)
        }
        throw GitInspectionError.failed
    }

    private func symbolicHead(in root: URL) throws -> String? {
        let symbolic = try run(["symbolic-ref", "-q", "HEAD"], in: root, acceptOne: true)
        return symbolic.isEmpty ? nil : String(decoding: symbolic.dropLast(), as: UTF8.self)
    }

    func changes(in directory: URL, against ref: String? = nil) async throws -> [GitChange] {
        try await projectChanges(in: directory, against: ref).markdown
    }

    func projectChanges(in directory: URL, against ref: String? = nil) async throws -> ProjectChanges {
        let repo = try checkout(in: directory)
        let result: ProjectChanges
        if let ref {
            guard let head = repo.commit else { throw GitInspectionError.branchUnavailable }
            let target = try branchTip(ref, in: repo.root)
            let base = try mergeBase(target, head, in: repo.root)
            result = try changes(in: repo, base: base, head: head)
        } else {
            result = try changes(in: repo)
        }
        try verifyCheckout(repo)
        return result
    }

    /// A folder can open a PR before a document has been chosen. Use the same
    /// committed range as the reader, even if the target has advanced since branching.
    func pullRequestFiles(in directory: URL, base: String, head: String) async throws -> [GitChange] {
        guard Self.isCommitID(base), Self.isCommitID(head), base.utf8.count == head.utf8.count else {
            throw GitInspectionError.unsupported
        }
        let root = try repositoryRoot(in: directory, expectedRoot: directory)
        let repo = Checkout(root: root, commit: nil, sourceRef: nil)
        let target = try pinnedCommit(base, in: root)
        let source = try pinnedCommit(head, in: root)
        let ancestor = try mergeBase(target, source, in: root)
        return try changes(in: repo, base: ancestor, head: source).markdown
    }

    static func isCommitID(_ value: String) -> Bool {
        [40, 64].contains(value.utf8.count) && value.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    /// Full IDs must name the actual commit, never a tag, a prefix or a branch alias.
    private func pinnedCommit(_ id: String, in root: URL) throws -> String {
        guard Self.isCommitID(id) else { throw GitInspectionError.unsupported }
        let result = try run(
            ["rev-parse", "--verify", "--quiet", "--end-of-options", "\(id)^{commit}"],
            in: root, acceptOne: true)
        let commit = String(decoding: result.dropLast(), as: UTF8.self)
        guard commit == id.lowercased() else { throw GitInspectionError.branchUnavailable }
        return commit
    }

    private func branchTip(_ ref: String, in root: URL) throws -> String {
        guard !ref.contains("\0"), ref.hasPrefix("refs/heads/") || ref.hasPrefix("refs/remotes/") else {
            throw GitInspectionError.branchUnavailable
        }
        // Exact lookup prevents revision operators and Git's fallback to similarly named refs.
        do {
            let result = try run(["show-ref", "--hash", "--verify", "--", ref], in: root)
            let id = String(decoding: result.dropLast(), as: UTF8.self)
            guard Self.isCommitID(id) else { throw GitInspectionError.branchUnavailable }
            return id
        } catch GitInspectionError.failed {
            throw GitInspectionError.branchUnavailable
        }
    }

    private func resolve(_ branch: GitComparisonBranch, in root: URL) throws -> String {
        if let commit = branch.pinnedCommit { return try pinnedCommit(commit, in: root) }
        return try branchTip(branch.ref, in: root)
    }

    private func mergeBase(_ target: String, _ head: String, in root: URL) throws -> String {
        let ancestor = try run(["merge-base", target, head], in: root, acceptOne: true)
        guard !ancestor.isEmpty else { throw GitInspectionError.noCommonAncestor }
        return String(decoding: ancestor.dropLast(), as: UTF8.self)
    }

    func comparisonOptions(for file: URL, root: URL? = nil) async throws -> GitComparisonOptions {
        let directory = containingDirectory(for: file)
        let repo = try checkout(in: directory, expectedRoot: root)
        let sourceRef = repo.sourceRef ?? ""
        let local = "refs/heads/"
        let remote = "refs/remotes/"
        let source = sourceRef.hasPrefix(local) ? String(sourceRef.dropFirst(local.count)) : nil
        guard repo.commit != nil else { return GitComparisonOptions(root: repo.root, source: source, branches: []) }
        let refs = try run(
            ["for-each-ref", "--sort=refname", "--format=%(refname)%00%(symref)", local, remote], in: repo.root)
        let branches = refs.split(separator: 10).compactMap { line -> GitComparisonBranch? in
            let fields = line.split(separator: 0, omittingEmptySubsequences: false)
            guard fields.count == 2, fields[1].isEmpty,
                let ref = String(bytes: fields[0], encoding: .utf8), ref != sourceRef
            else { return nil }
            let isRemote = ref.hasPrefix(remote)
            let prefix = isRemote ? remote : local
            guard ref.hasPrefix(prefix) else { return nil }
            return GitComparisonBranch(ref: ref, name: String(ref.dropFirst(prefix.count)), isRemote: isRemote)
        }
        return GitComparisonOptions(root: repo.root, source: source, branches: branches, sourceCommit: repo.commit)
    }

    private struct WorkingFile {
        let path: String
        let contents: Data?
        let isExecutable: Bool?
    }

    private func changes(
        in repo: Checkout, base: String? = nil, head: String? = nil,
        selected: WorkingFile? = nil
    ) throws -> ProjectChanges {
        var other: [String: GitChange.Status] = [:]
        var files: [String: GitChange] = [:]
        func record(_ path: String, _ status: GitChange.Status, from oldPath: String? = nil) {
            let item = GitChange(root: repo.root, path: path, oldPath: oldPath, status: status)
            if ReaderView.isMarkdownFile(item.url) {
                files[path] = item
            } else {
                other[item.url.path] = status
            }
        }
        func fields(_ arguments: [String]) throws -> [String] {
            try run(arguments, in: repo.root).split(separator: 0).map {
                guard let field = String(data: $0, encoding: .utf8) else { throw GitInspectionError.unsupported }
                return field
            }
        }
        if let commit = base ?? repo.commit {
            // Compare the working tree directly to the base, including staged changes only once.
            // Even name-only worktree diffs can execute clean/process filters. Override
            // each configured driver for this invocation without changing repository config.
            let overrides = head == nil ? try disabledFilters(in: repo.root) : []
            var tokens = try fields(
                overrides + [
                    "diff", "--ignore-submodules=all", "--no-ext-diff", "--no-textconv",
                    "--no-color", "--no-relative", "--find-renames",
                    "--name-status", "-z", commit,
                ] + (head.map { [$0] } ?? []) + ["--"]
            ).makeIterator()
            while let code = tokens.next() {
                guard let path = tokens.next() else { throw GitInspectionError.failed }
                switch code.first {
                case "A": record(path, .added)
                case "D": record(path, .deleted)
                case "R":
                    guard let destination = tokens.next() else { throw GitInspectionError.failed }
                    let oldMarkdown = ReaderView.isMarkdownFile(repo.root.appendingPathComponent(path))
                    let newMarkdown = ReaderView.isMarkdownFile(repo.root.appendingPathComponent(destination))
                    switch (oldMarkdown, newMarkdown) {
                    case (true, true): record(destination, .renamed, from: path)
                    case (false, false): record(destination, .renamed)
                    default:
                        record(path, .deleted)
                        record(destination, .added)
                    }
                case "C":
                    guard let destination = tokens.next() else { throw GitInspectionError.failed }
                    record(destination, .added)
                default: record(path, .modified)
                }
            }
        } else {
            for path in try fields(["ls-files", "-z", "--cached"]) {
                if FileManager.default.fileExists(atPath: repo.root.appendingPathComponent(path).path) {
                    record(path, .added)
                }
            }
        }
        if head != nil { return ProjectChanges(markdown: files.values.sorted { $0.path < $1.path }, other: other) }
        // An unsupported personal policy must not hide every other change.
        let ignores = (try? PullUpdateGit.userIgnoreFile(in: repo.root, user: user)) ?? []
        for path in try fields(["ls-files", "-z", "--others", "--exclude-standard"] + ignores) {
            record(path, .untracked)
        }
        if let commit = base ?? repo.commit {
            // Git can normalize text, respect assume-unchanged flags, or report a
            // staged removal as an untracked recreation. Check the stored blob IDs
            // against the raw bytes that the Markdown comparison actually displays.
            var renames: [String: String] = [:]
            for change in files.values {
                if let source = change.oldPath { renames[source] = change.path }
            }
            let sparse = Set(
                try fields(["ls-files", "-v", "-z", "--cached"]).compactMap { field in
                    field.hasPrefix("S ") || field.hasPrefix("s ") ? String(field.dropFirst(2)) : nil
                })
            for entry in try markdownBlobs(at: commit, in: repo.root) {
                try Task.checkCancellation()
                let path = entry.path
                // On case-insensitive filesystems, the source of a case-only
                // rename can resolve to its destination. Only a separate untracked
                // entry represents the original path being recreated.
                if renames[path] != nil, files[path]?.status != .untracked { continue }
                let url = repo.root.appendingPathComponent(path)
                let contents: Data?
                do { contents = path == selected?.path ? selected?.contents : try readIfPresent(url) } catch {
                    continue
                }
                guard let contents else {
                    // Skip-worktree marks a deliberately absent sparse-checkout file.
                    if !sparse.contains(path), renames[path] == nil { record(path, .deleted) }
                    continue
                }
                if let destination = renames[path] {
                    // The original path still exists. Its destination is a net addition.
                    record(destination, .added)
                }
                if matchesBlob(contents, id: entry.id) {
                    if files[path]?.status == .deleted || files[path]?.status == .untracked { files[path] = nil }
                    if files[path]?.status == .modified {
                        let executable = path == selected?.path ? selected?.isExecutable : executableBit(of: url)
                        if executable == entry.isExecutable { files[path] = nil }
                    }
                } else {
                    record(path, .modified)
                }
            }
        }
        return ProjectChanges(markdown: files.values.sorted { $0.path < $1.path }, other: other)
    }

    func markdownBlobs(at commit: String, in root: URL, paths: [String] = []) throws -> [(
        path: String, id: String, isExecutable: Bool
    )] {
        let tree = try run(
            ["--literal-pathspecs", "ls-tree", "-r", "-z", "--full-tree", commit, "--"] + paths, in: root)
        return tree.split(separator: 0).compactMap { record in
            guard let separator = record.firstIndex(of: 9) else { return nil }
            let fields = record[..<separator].split(separator: 32)
            guard fields.count == 3, fields[0] == Data("100644".utf8) || fields[0] == Data("100755".utf8),
                fields[1] == Data("blob".utf8),
                let path = String(data: record[record.index(after: separator)...], encoding: .utf8),
                ReaderView.isMarkdownFile(root.appendingPathComponent(path))
            else { return nil }
            return (path, String(decoding: fields[2], as: UTF8.self), fields[0] == Data("100755".utf8))
        }
    }

    /// Size unique blobs before reading them. Two bounded batch calls avoid
    /// starting a process per revision, even on a frequently edited document.
    func readMarkdownBlobs(
        _ ids: [String], root: URL, byteLimit: Int, fileLimit: Int? = nil
    ) throws -> [String: String] {
        var seen = Set<String>()
        let unique = ids.filter { seen.insert($0).inserted }
        guard !unique.isEmpty else { return [:] }
        guard unique.allSatisfy(GitInspection.isCommitID) else { throw GitInspectionError.failed }
        func request(_ ids: [String]) -> Data { Data((ids.joined(separator: "\n") + "\n").utf8) }
        let sizes = try run(["cat-file", "--batch-check"], in: root, input: request(unique))
        var bytes = byteLimit
        var blobs = [(id: String, size: Int)]()
        for (id, line) in zip(unique, String(decoding: sizes, as: UTF8.self).split(separator: "\n")) {
            let parts = line.split(separator: " ")
            guard parts.count == 3, parts[0] == id, parts[1] == "blob",
                let size = Int(parts[2]), size >= 0
            else { break }
            if let fileLimit, size > fileLimit || size > bytes { continue }
            guard size <= bytes else { break }
            bytes -= size
            blobs.append((id, size))
        }
        guard !blobs.isEmpty else { return [:] }
        let git = GitInspection(
            executable: executable, timeout: .seconds(8), outputLimit: byteLimit + sizes.count + blobs.count)
        let raw = try git.run(["cat-file", "--batch"], in: root, input: request(blobs.map(\.id)))
        var result = [String: String]()
        var index = 0
        for (id, size) in blobs {
            try Task.checkCancellation()
            let header = "\(id) blob \(size)\n"
            guard raw[index...].starts(with: header.utf8) else { throw GitInspectionError.failed }
            index += header.utf8.count
            let end = index + size
            guard end < raw.count, raw[end] == 10 else { throw GitInspectionError.failed }
            let data = raw[index..<end]
            index = end + 1
            guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
                if fileLimit != nil { continue }
                break
            }
            result[id] = text
        }
        return result
    }

    func matchesBlob(_ contents: Data, id: String) -> Bool {
        let header = Data("blob \(contents.count)\0".utf8)
        if id.count == 64 {
            var hash = SHA256()
            hash.update(data: header)
            hash.update(data: contents)
            return hash.finalize().map { String(format: "%02x", $0) }.joined() == id
        }
        var hash = Insecure.SHA1()
        hash.update(data: header)
        hash.update(data: contents)
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == id
    }

    private func containingDirectory(for file: URL) -> URL {
        var directory = file.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        while !FileManager.default.fileExists(atPath: directory.path) {
            directory.deleteLastPathComponent()
        }
        return directory
    }

    func snapshot(
        for file: URL, baseline: GitComparisonBaseline = .workingTree,
        context: GitComparisonOptions? = nil
    ) async throws -> GitSnapshot {
        guard ReaderView.isMarkdownFile(file) else { throw GitInspectionError.unsupported }
        let repo: Checkout
        if let context {
            repo = Checkout(
                root: context.root, commit: context.sourceCommit,
                sourceRef: context.source.map { "refs/heads/" + $0 })
        } else if case .pair = baseline {
            let root = try repositoryRoot(in: containingDirectory(for: file))
            repo = Checkout(root: root, commit: nil, sourceRef: nil)
        } else {
            repo = try checkout(in: containingDirectory(for: file))
        }
        // A path selected from a committed change list belongs to that repository,
        // even if its parent directory has been replaced in the working tree.
        let lexicalPath = file.standardizedFileURL.path
        let path =
            lexicalPath.hasPrefix(repo.root.path + "/")
            ? lexicalPath
            : file.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
                .appendingPathComponent(file.lastPathComponent).path
        guard path.hasPrefix(repo.root.path + "/") else { throw GitInspectionError.unsupported }
        let relative = String(path.dropFirst(repo.root.path.count + 1))
        let base: String?
        let head: String?
        let targetCommit: String?
        switch baseline {
        case .workingTree:
            // The final check below rejects a checkout that moved since the context.
            base = repo.commit
            head = nil
            targetCommit = nil
        case .branch(let ref):
            guard let commit = repo.commit else { throw GitInspectionError.branchUnavailable }
            let tip = try branchTip(ref, in: repo.root)
            base = try mergeBase(tip, commit, in: repo.root)
            head = commit
            targetCommit = tip
        case .pair(let source, let target):
            let commit = try resolve(source, in: repo.root)
            let tip = try resolve(target, in: repo.root)
            base = try mergeBase(tip, commit, in: repo.root)
            head = commit
            targetCommit = tip
        }
        var new: Data?
        if let head {
            new = try committedFile(relative, at: head, in: repo.root)
        } else {
            new = try readIfPresent(repo.root.appendingPathComponent(relative))
        }
        let working =
            head == nil
            ? WorkingFile(
                path: relative, contents: new,
                isExecutable: executableBit(of: repo.root.appendingPathComponent(relative))) : nil
        let project = try changes(in: repo, base: base, head: head, selected: working)
        var files = project.markdown
        var listed = files.first { $0.path == relative }
        if head == nil, files.contains(where: { $0.oldPath == relative }) { new = nil }
        if head == nil, new == nil, let source = listed?.oldPath {
            // A concurrent save may remove the captured destination of a rename.
            // The change list should then contain the original path as deleted.
            files.removeAll { $0.path == relative }
            files.append(GitChange(root: repo.root, path: source, oldPath: nil, status: .deleted))
            listed = nil
        }
        let old = try base.flatMap { try committedFile(listed?.oldPath ?? relative, at: $0, in: repo.root) }
        let status: GitChange.Status
        if old == nil && new == nil {
            status = .clean
        } else if old == nil {
            // Ignored files have no status in Git's working-tree change set.
            if head == nil, listed == nil { throw GitInspectionError.unsupported }
            status = listed?.status == .untracked ? .untracked : .added
        } else if new == nil {
            if head == nil, listed == nil, !files.contains(where: { $0.oldPath == relative }) {
                // A missing skip-worktree path is intentionally outside this checkout.
                throw GitInspectionError.unsupported
            }
            status = .deleted
        } else if listed?.status == .renamed {
            status = .renamed
        } else if old != new || listed?.status == .modified {
            status = .modified
        } else {
            status = .clean
        }
        let change = GitChange(
            root: repo.root, path: relative, oldPath: status == .renamed ? listed?.oldPath : nil,
            status: status)
        files.removeAll { $0.path == relative }
        // If this is the original path of a rename, the destination is already
        // represented in the tree. Opening the old path can still show its deletion.
        if status != .clean, !files.contains(where: { $0.oldPath == relative }) { files.append(change) }
        files.sort { $0.path < $1.path }
        guard
            [old, new].compactMap({ $0 }).allSatisfy({
                !$0.contains(0) && String(data: $0, encoding: .utf8) != nil
            })
        else { throw GitInspectionError.unsupported }
        let diff = try patch(change, old: old, new: new)
        if head == nil { try verifyCheckout(repo) }
        if case .pair(let source, let target) = baseline {
            for (branch, id) in [(source, head), (target, targetCommit)] where branch.pinnedCommit == nil {
                guard try branchTip(branch.ref, in: repo.root) == id else {
                    throw GitInspectionError.branchUnavailable
                }
            }
        }
        return GitSnapshot(
            change: change, changes: files, baseCommit: base, currentCommit: head,
            old: old, new: new, diff: diff, targetCommit: targetCommit, otherChanges: project.other)
    }

    private func verifyCheckout(_ pinned: Checkout) throws {
        let current = try checkout(in: pinned.root, expectedRoot: pinned.root)
        guard current.commit == pinned.commit, current.sourceRef == pinned.sourceRef else {
            throw GitInspectionError.failed
        }
    }

    func disabledFilters(in root: URL) throws -> [String] {
        let keys = try run(
            ["config", "-z", "--name-only", "--get-regexp", #"^filter\..*\.(clean|process|required)$"#],
            in: root, acceptOne: true)
        return try keys.split(separator: 0).flatMap { raw -> [String] in
            guard let key = String(data: raw, encoding: .utf8), !key.contains("=") else {
                throw GitInspectionError.unsupported
            }
            return ["-c", key + (key.hasSuffix(".required") ? "=false" : "=")]
        }
    }

    func reviewText(at url: URL) throws -> String? {
        try readIfPresent(url).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Pin exactly one working document without walking the whole change list.
    func timelineSource(_ url: URL) throws -> (root: URL, head: String?, branch: String?, path: String, data: Data?) {
        guard url.isFileURL, ReaderView.isMarkdownFile(url) else { throw GitInspectionError.unsupported }
        let file = url.standardizedFileURL
        let repo = try checkout(in: containingDirectory(for: file))
        let prefix = repo.root.path + "/"
        guard file.path.hasPrefix(prefix), !file.path.contains("\0") else { throw GitInspectionError.unsupported }
        let path = String(file.path.dropFirst(prefix.count))
        return (repo.root, repo.commit, repo.sourceRef, path, try readIfPresent(file))
    }

    func reviewText(path: String, commit: String, root: URL) throws -> String? {
        guard Self.isCommitID(commit),
            !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"),
            !path.split(separator: "/").contains("..")
        else { return nil }
        return try committedFile(path, at: commit, in: root).flatMap { String(data: $0, encoding: .utf8) }
    }

    private func committedFile(_ path: String, at commit: String, in root: URL) throws -> Data? {
        let entry = try run(["ls-tree", "-z", "--full-tree", commit, "--", ":(literal)" + path], in: root)
        if entry.isEmpty { return nil }
        let fields = entry.prefix { $0 != 9 }.split(separator: 32)
        guard fields.count == 3, fields[0] == Data("100644".utf8) || fields[0] == Data("100755".utf8),
            fields[1] == Data("blob".utf8)
        else { throw GitInspectionError.unsupported }
        return try run(["cat-file", "blob", String(decoding: fields[2], as: UTF8.self)], in: root)
    }

    private func readIfPresent(_ file: URL) throws -> Data? {
        // A path below a symlink is absent from the repository's working tree.
        // Never follow that directory into a different on-disk document.
        let parent = file.deletingLastPathComponent()
        guard parent.resolvingSymlinksInPath().path == parent.path else { return nil }
        do {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw GitInspectionError.unsupported
            }
            // The old filename of a case-only rename resolves to the new filename
            // on a case-insensitive volume. There is no separate working version.
            guard file.resolvingSymlinksInPath().path == file.path else { return nil }
            return try ReaderFileData.read(file, maximumBytes: outputLimit)
        } catch CocoaError.fileReadTooLarge {
            throw GitInspectionError.unsupported
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    func executableBit(of file: URL) -> Bool? {
        guard let mode = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber
        else {
            return nil
        }
        return mode.intValue & 0o100 != 0
    }

    // Diff exactly the captured bytes, even if an editor saves again during the comparison.
    func patch(_ change: GitChange, old: Data?, new: Data?) throws -> String {
        guard change.status != .clean else { return "" }
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(
            at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        try old?.write(to: folder.appendingPathComponent("before"))
        try new?.write(to: folder.appendingPathComponent("after"))
        let data = try run(
            [
                "diff", "--no-index", "--no-color", "--no-ext-diff", "--no-textconv", "-U3",
                "--", old == nil ? "/dev/null" : "before", new == nil ? "/dev/null" : "after",
            ],
            in: folder, acceptOne: true)
        let output = String(decoding: data, as: UTF8.self)
        let before = old == nil ? "/dev/null" : "a/" + (change.oldPath ?? change.path)
        let after = new == nil ? "/dev/null" : "b/" + change.path
        let headers = "--- \(before)\n+++ \(after)\n"
        guard let hunk = output.range(of: "\n@@ ") else { return headers }
        return headers + output[output.index(after: hunk.lowerBound)...]
    }

    func run(
        _ arguments: [String], in directory: URL, acceptOne: Bool = false,
        input: Data? = nil, index: URL? = nil, userConfig: (file: URL, home: URL)? = nil
    ) throws -> Data {
        #if APP_STORE
            throw GitInspectionError.unavailable
        #else
            try Task.checkCancellation()
            let process = Process()
            process.executableURL = try executable ?? ToolLocation.gitExecutable()
            process.currentDirectoryURL = directory
            var options =
                [
                    "--no-pager", "--no-optional-locks", "-c", "core.fsmonitor=false",
                    "-c", "core.hooksPath=/dev/null",
                ]
            process.environment = [
                "PATH": "/usr/bin:/bin", "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1",
                // Every operation runs at the selected checkout root. If it disappears or
                // contains an invalid .git, Git must not silently switch to a parent.
                "GIT_CEILING_DIRECTORIES": directory.resolvingSymlinksInPath().deletingLastPathComponent().path,
                // Inspect only the actual objects behind the pinned revisions.
                // Deny transports even on a Git version without GIT_NO_LAZY_FETCH.
                "GIT_NO_REPLACE_OBJECTS": "1", "GIT_ALLOW_PROTOCOL": "",
                "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
            ]
            // Only a user-config lookup needs HOME to expand ~/ includes.
            if let userConfig {
                guard arguments.contains("--get") || arguments.contains("--get-regexp") else {
                    throw GitInspectionError.unsupported
                }
                options += ["config", "--file", userConfig.file.path, "--includes"]
                process.environment?["HOME"] = userConfig.home.path
            }
            process.arguments = options + arguments
            if let index { process.environment?["GIT_INDEX_FILE"] = index.path }
            let output = try runBounded(process, input: input)
            guard process.terminationStatus == 0 || (acceptOne && process.terminationStatus == 1) else {
                throw GitInspectionError.failed
            }
            return output
        #endif
    }

    #if !APP_STORE
        /// Both Git and GitHub CLI share cancellation and output budgets.
        /// The caller interprets normal exit codes, including rejected reviews.
        func runBounded(_ process: Process, input: Data? = nil, includeDiagnostics: Bool = false) throws -> Data {
            try Task.checkCancellation()
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = includeDiagnostics ? pipe as Any : FileHandle.nullDevice
            do {
                process.standardInput =
                    try input.map { try PrivateCommandFile.make(contents: $0) }
                    ?? FileHandle.nullDevice
            } catch { throw GitInspectionError.unavailable }
            let exited = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in exited.signal() }
            let deadline = ContinuousClock.now.advanced(by: timeout)
            defer { try? pipe.fileHandleForReading.close() }
            try Task.checkCancellation()
            do { try process.run() } catch { throw GitInspectionError.unavailable }
            do {
                let output = try readOutput(pipe.fileHandleForReading, until: deadline)
                // EOF can precede exit. Keep checking both deadlines even if a
                // helper closes its stdout and then stalls.
                while exited.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
                    try checkDeadline(deadline)
                }
                try checkDeadline(deadline)
                guard process.terminationReason == .exit else { throw GitInspectionError.failed }
                return output
            } catch {
                stop(process, exited: exited)
                throw error
            }
        }

        private func checkDeadline(_ deadline: ContinuousClock.Instant) throws {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw GitInspectionError.failed }
        }

        /// A blocking read-to-end can pin a cancelled comparison indefinitely.
        /// Poll a single reader and enforce the byte budget before each append.
        private func readOutput(_ handle: FileHandle, until deadline: ContinuousClock.Instant) throws -> Data {
            var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            var result = Data()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                try checkDeadline(deadline)
                let ready = Darwin.poll(&descriptor, 1, 50)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                guard ready > 0 else { throw GitInspectionError.failed }
                let count = buffer.withUnsafeMutableBytes { raw in
                    Darwin.read(descriptor.fd, raw.baseAddress, raw.count)
                }
                if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard count >= 0 else { throw GitInspectionError.failed }
                if count == 0 { return result }
                guard count <= outputLimit - result.count else { throw GitInspectionError.unsupported }
                result.append(buffer, count: count)
            }
        }

        private func stop(_ process: Process, exited: DispatchSemaphore) {
            guard process.isRunning else { return }
            process.terminate()
            guard exited.wait(timeout: .now() + .milliseconds(150)) == .timedOut, process.isRunning else { return }
            let pid = process.processIdentifier
            guard pid > 1 else { return }
            // Escalate for helpers only when this child leads a private
            // process group. Never signal the reader's own process group.
            if getpgid(pid) == pid {
                Darwin.killpg(pid, SIGKILL)
            } else {
                Darwin.kill(pid, SIGKILL)
            }
            process.waitUntilExit()
        }
    #endif
}

extension GitInspection {
    /// Read exactly one already-listed Markdown pair. Never consult HEAD, index,
    /// working files, or a filename supplied by the language model.
    private func branchPair(_ change: GitChange, base: String, head: String) throws -> (Data?, Data?) {
        guard Self.isCommitID(base), Self.isCommitID(head),
            [change.path, change.oldPath].compactMap({ $0 }).allSatisfy({
                !$0.isEmpty && !$0.hasPrefix("/") && !$0.contains("\0") && !$0.contains(where: \.isNewline)
                    && !$0.split(separator: "/").contains("..")
                    && ReaderView.isMarkdownFile(change.root.appendingPathComponent($0))
            })
        else { throw GitInspectionError.unsupported }
        let old =
            change.status == .added ? nil : try committedFile(change.oldPath ?? change.path, at: base, in: change.root)
        let new = change.status == .deleted ? nil : try committedFile(change.path, at: head, in: change.root)
        guard old != nil || change.status == .added, new != nil || change.status == .deleted,
            [old, new].compactMap({ $0 }).allSatisfy({ !$0.contains(0) && String(data: $0, encoding: .utf8) != nil })
        else { throw GitInspectionError.unsupported }
        return (old, new)
    }

    func branchValueChanges(_ change: GitChange, base: String, head: String) async throws -> [String] {
        try Task.checkCancellation()
        let (old, new) = try branchPair(change, base: base, head: head)
        guard let old, let new else { return [] }
        try Task.checkCancellation()
        return Self.valueChanges(
            change, before: String(decoding: old, as: UTF8.self), after: String(decoding: new, as: UTF8.self))
    }

    /// Read many pairs with a few processes. A pair the batch cannot supply
    /// takes the stricter single-file path, and is absent if that fails too.
    func branchValueChanges(_ changes: [GitChange], base: String, head: String) async throws -> [String: [String]] {
        guard let root = changes.first?.root else { return [:] }
        func ids(at commit: String, _ paths: [String]) -> [Data: String] {
            guard Self.isCommitID(commit), let blobs = try? markdownBlobs(at: commit, in: root, paths: paths) else {
                return [:]
            }
            return Dictionary(blobs.map { (Data($0.path.utf8), $0.id) }, uniquingKeysWith: { first, _ in first })
        }
        let before = ids(at: base, changes.map { $0.oldPath ?? $0.path })
        let after = ids(at: head, changes.map(\.path))
        let limit = ReaderFileData.markdownLimit
        let text =
            (try? readMarkdownBlobs(
                Array(before.values) + Array(after.values), root: root, byteLimit: limit, fileLimit: limit)) ?? [:]
        var result = [String: [String]]()
        for change in changes {
            try Task.checkCancellation()
            if let old = before[Data((change.oldPath ?? change.path).utf8)].flatMap({ text[$0] }),
                let new = after[Data(change.path.utf8)].flatMap({ text[$0] })
            {
                result[change.path] = Self.valueChanges(change, before: old, after: new)
            } else {
                result[change.path] = try? await branchValueChanges(change, base: base, head: head)
            }
        }
        return result
    }

    private static func valueChanges(_ change: GitChange, before: String, after: String) -> [String] {
        guard !before.utf8.elementsEqual(after.utf8) else { return [] }
        return ReviewBrief(before: before, current: after, path: change.path, oldPath: change.oldPath)
            .items.compactMap { $0.transition == nil ? nil : $0.changeTitle }
    }

    func branchPatch(_ change: GitChange, base: String, head: String) async throws -> String {
        let (old, new) = try branchPair(change, base: base, head: head)
        return old == new ? "" : try patch(change, old: old, new: new)
    }
}
