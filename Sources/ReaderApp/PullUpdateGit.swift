import Foundation
import ReaderRendering

/// Inspect only the requested user policy. Never apply this configuration
/// to the Git processes that read files, switch branches or publish.
struct GitUserSettings {
    static var xdgHome: URL? {
        ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap {
            $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil
        }
    }

    let home: URL
    let directory: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, xdg: URL? = Self.xdgHome) {
        self.home = home
        directory = (xdg ?? home.appendingPathComponent(".config")).appendingPathComponent("git")
    }

    // The home file takes precedence over XDG for a single-valued preference.
    var files: [URL] {
        [home.appendingPathComponent(".gitconfig"), directory.appendingPathComponent("config")]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func query(_ arguments: [String], file: URL, in root: URL) throws -> Data {
        try GitInspection(outputLimit: 256 * 1024).run(
            arguments, in: root, acceptOne: true, userConfig: (file, home))
    }
}

/// Local plumbing for reviewed Markdown files. No checkout, reset or git add.
struct PullUpdateGit {
    struct Incomplete: Error { let commit: String }
    let root: URL
    var git = GitInspection()

    private func output(_ args: [String], input: Data? = nil, index: URL? = nil) throws -> String {
        let data = try git.run(args, in: root, input: input, index: index)
        guard let value = String(data: data, encoding: .utf8) else { throw PullUpdateError.unsafeCheckout }
        return value.hasSuffix("\n") ? String(value.dropLast()) : value
    }

    func path(of file: URL) throws -> String {
        guard let path = CheckpointFile.path(of: file, in: root),
            file.resolvingSymlinksInPath().path == file.path, ReaderView.isMarkdownFile(file),
            !path.contains("\\"), path.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw PullUpdateError.checkoutRequired }
        return path
    }

    func savedFile(_ path: String) throws -> String {
        let file = root.appendingPathComponent(path)
        guard try self.path(of: file).utf8.elementsEqual(path.utf8),
            let data = try? ReaderFileData.read(
                file, maximumBytes: ReaderFileData.markdownLimit, requireSingleLink: true),
            !data.contains(0), let text = String(data: data, encoding: .utf8)
        else { throw PullUpdateError.updateChanged }
        return text
    }

    func branch() throws -> String {
        let prefix = "refs/heads/"
        guard let ref = try? output(["symbolic-ref", "-q", "--no-recurse", "HEAD"]), ref.hasPrefix(prefix),
            try output(["symbolic-ref", "-q", "HEAD"]).utf8.elementsEqual(ref.utf8),
            (try? output(["check-ref-format", ref])) != nil
        else { throw PullUpdateError.checkoutRequired }
        return String(ref.dropFirst(prefix.count))
    }

    /// Older Apple Git releases lack symbolic-ref transactions. Probe the parser
    /// with an aborted transaction before the user spends time reviewing files.
    func checkBranchSupport() throws {
        let input = Data("start\nsymref-verify HEAD\nabort\n".utf8)
        guard (try? output(["update-ref", "--no-deref", "--stdin"], input: input)) != nil else {
            throw PullUpdateError.branchSupport
        }
    }

    func ensureBranchAvailable(_ name: String) throws {
        guard PullCreationDetails.validBranch(name),
            (try? output(["check-ref-format", "--branch", name])) == name
        else { throw PullUpdateError.invalidBranch }
        let prefixes = ["refs/heads/", "refs/remotes/origin/"]
        let refs = try output(["for-each-ref", "--format=%(refname)"] + prefixes).lowercased().split(separator: "\n")
        for prefix in prefixes {
            let ref = prefix + name
            let key = ref.lowercased()
            // Git can omit dangling symbolic refs from for-each-ref. Never repurpose one.
            guard
                !refs.contains(where: {
                    $0 == key || $0.hasPrefix(key + "/") || key.hasPrefix(String($0) + "/")
                }), try git.run(["symbolic-ref", "--no-recurse", "-q", ref], in: root, acceptOne: true).isEmpty
            else { throw PullUpdateError.branchExists }
        }
    }

    private struct Entry {
        let mode: String
        let blob: String
    }

    /// Keep argv bounded, and preserve byte-distinct Git paths even when Swift strings compare equal.
    private func batches(_ paths: [String]) -> [ArraySlice<String>] {
        stride(from: 0, to: paths.count, by: 64).map { paths[$0..<min($0 + 64, paths.count)] }
    }

    private func entries(_ paths: [String], at sha: String) throws -> [Data: Entry] {
        var result: [Data: Entry] = [:]
        for batch in batches(paths) {
            for blob in try git.markdownBlobs(at: sha, in: root, paths: Array(batch)) {
                let key = Data(blob.path.utf8)
                guard GitInspection.isCommitID(blob.id), result[key] == nil else {
                    throw PullUpdateError.unsafeCheckout
                }
                result[key] = Entry(mode: blob.isExecutable ? "100755" : "100644", blob: blob.id)
            }
        }
        return result
    }

    func metadata(additionalHooks: [String] = [], user: GitUserSettings = .init()) throws -> URL {
        let directory = URL(fileURLWithPath: try output(["rev-parse", "--absolute-git-dir"]), isDirectory: true)
        let common = URL(
            fileURLWithPath: try output(["rev-parse", "--path-format=absolute", "--git-common-dir"]), isDirectory: true)
        let manager = FileManager.default
        let marker = root.appendingPathComponent(".git")
        let markerPath = try ReaderFileData.physicalPath(marker)
        // A .git pointer must belong to this checkout. Linked worktrees record the
        // reverse mapping in their own metadata. Never write through an arbitrary pointer.
        guard try ReaderFileData.physicalPath(marker.resolvingSymlinksInPath()) == markerPath else {
            throw PullUpdateError.unsafeCheckout
        }
        if directory.path != markerPath {
            let backLink = directory.appendingPathComponent("gitdir")
            guard let data = try? ReaderFileData.read(backLink, maximumBytes: 8192),
                data == Data((markerPath + "\n").utf8)
            else { throw PullUpdateError.unsafeCheckout }
        }
        let states = [
            "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-apply", "rebase-merge", "sequencer", "BISECT_LOG",
        ]
        let hooks =
            [
                "pre-commit", "prepare-commit-msg", "commit-msg", "post-commit", "pre-push", "reference-transaction",
            ] + additionalHooks
        guard !states.contains(where: { manager.fileExists(atPath: directory.appendingPathComponent($0).path) }),
            !hooks.contains(where: {
                manager.isExecutableFile(atPath: common.appendingPathComponent("hooks/" + $0).path)
            }),
            try git.run(["ls-files", "-u", "-z"], in: root).isEmpty
        else { throw PullUpdateError.unsafeCheckout }
        // Never silently bypass a configured commit policy or invoke repository-provided executables.
        let policy =
            #"core\.hookspath|commit\.gpgsign|push\.gpgsign|core\.splitindex|core\.sparsecheckout|core\.autocrlf"#
        func check(_ settings: Data) throws {
            for setting in String(decoding: settings, as: UTF8.self).split(separator: "\n") {
                guard !setting.hasPrefix("include"), !setting.hasPrefix("core.hookspath"),
                    let value = setting.split(separator: " ", maxSplits: 1).last,
                    ["false", "no", "off", "0"].contains(value.lowercased())
                else { throw PullUpdateError.unsafeCheckout }
            }
        }
        let configs = [common.appendingPathComponent("config"), directory.appendingPathComponent("config.worktree")]
        for config in configs where manager.fileExists(atPath: config.path) {
            // A repository cannot nominate additional files as trusted policy.
            try check(
                git.run(
                    [
                        "config", "--file", config.path, "--no-includes", "--get-regexp",
                        #"^(\#(policy)|include(if\..*)?\.path)$"#,
                    ], in: root, acceptOne: true))
        }
        for config in user.files {
            try check(user.query(["--get-regexp", "^(\(policy))$"], file: config, in: root))
        }
        return directory
    }

    func summaries(from head: String, to commit: String) throws -> [String] {
        guard GitInspection.isCommitID(head), GitInspection.isCommitID(commit) else {
            throw PullUpdateError.checkoutRequired
        }
        return try output(["log", "--reverse", "--format=%s", head + ".." + commit, "--"]).components(separatedBy: "\n")
    }

    func summary(of sha: String) throws -> String {
        guard GitInspection.isCommitID(sha) else { throw PullUpdateError.checkoutRequired }
        let parts = try output(["cat-file", "commit", sha]).components(separatedBy: "\n\n")
        guard parts.count == 2, PullUpdatePreview.isValidSummary(parts[1]) else {
            throw PullUpdateError.checkoutRequired
        }
        return parts[1]
    }

    private func changedPaths(from head: String, to commit: String?) throws -> [String] {
        let arguments: [String]
        if let commit {
            arguments = [
                "diff-tree", "--no-commit-id", "--no-renames", "--ignore-submodules=none", "--name-only", "-r", "-z",
                head, commit, "--",
            ]
        } else {
            arguments =
                try git.disabledFilters(in: root) + [
                    "diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--ignore-submodules=all",
                    "--no-relative", "--name-only", "--diff-filter=M", "-z", head, "--",
                ]
        }
        return try output(arguments).split(separator: "\0").map(String.init)
    }

    /// Build a review from saved files. A pending commit must be reviewed in its entirety.
    /// Creation supplies the visible untracked paths, even when that list is empty.
    func reviewFiles(
        at head: String, pending: String?, active: String, saved: Data?, newPaths: [String]? = nil
    ) throws -> [PullUpdateFile] {
        guard try output(["rev-parse", "--show-toplevel"]).utf8.elementsEqual(ReaderFileData.physicalPath(root).utf8)
        else { throw PullUpdateError.checkoutRequired }
        if let saved, try Data(savedFile(active).utf8) != saved { throw PullUpdateError.updateChanged }
        var paths = try changedPaths(from: head, to: pending)
        // Git may normalize line endings or skip checks for the active file.
        let additions = try availableAdditions(
            pending == nil ? newPaths ?? [] : paths, at: head, checkIndex: pending == nil)
        if pending == nil {
            var seen = Set(paths.map { Data($0.utf8) })
            if !active.isEmpty, seen.insert(Data(active.utf8)).inserted { paths.append(active) }
            for path in newPaths ?? []
            where additions.contains(Data(path.utf8)) && seen.insert(Data(path.utf8)).inserted {
                paths.append(path)
            }
        }
        let candidates = paths.filter {
            CheckpointFile.valid($0) && ReaderView.isMarkdownFile(root.appendingPathComponent($0))
                && (newPaths == nil || Self.visiblePath($0, in: root))
        }
        guard pending == nil || candidates.count == paths.count else { throw PullUpdateError.checkoutRequired }
        let originals = try entries(candidates, at: head)
        let expected = try pending.map { try entries(candidates, at: $0) } ?? originals
        let index = try inspectIndex(candidates)
        var files: [PullUpdateFile] = []
        var remaining = ReaderFileData.markdownLimit * 2
        // Anything missing from the batch is read, and rejected, on its own below.
        let sources =
            (try? git.readMarkdownBlobs(
                candidates.compactMap { originals[Data($0.utf8)]?.blob }, root: root, byteLimit: remaining,
                fileLimit: ReaderFileData.markdownLimit)) ?? [:]
        var issue = PullUpdateError.changeRequired
        for path in candidates {
            try Task.checkCancellation()
            let isActive = path.utf8.elementsEqual(active.utf8)
            do {
                let key = Data(path.utf8)
                guard originals[key] != nil || additions.contains(key) else {
                    if pending != nil { throw PullUpdateError.checkoutRequired }
                    continue
                }
                let current = try savedFile(path)
                if isActive, let saved, Data(current.utf8) != saved { throw PullUpdateError.updateChanged }
                try index.validate(
                    path: path, current: current, expected: expected[key],
                    adding: pending == nil && additions.contains(key))
                var original: String?
                if let entry = originals[key] {
                    let text = try sources[entry.blob] ?? source(entry.blob)
                    guard !current.utf8.elementsEqual(text.utf8) else { throw PullUpdateError.changeRequired }
                    original = text
                } else if current.isEmpty {
                    continue
                }
                let file = PullUpdateFile(path: path, original: original, current: current)
                remaining -= current.utf8.count + (original?.utf8.count ?? 0)
                guard remaining >= 0 else { throw PullUpdateError.updateTooLarge }
                files.append(file)
            } catch let error as PullUpdateError {
                if pending != nil || error == .updateTooLarge || (isActive && error == .updateChanged) { throw error }
                if isActive { issue = error }
            } catch GitInspectionError.unsupported {
                if pending != nil || isActive { throw PullUpdateError.updateTooLarge }
            }
        }
        guard !files.isEmpty else { throw issue }
        return files
    }

    private func source(_ blob: String) throws -> String {
        let data = try git.run(["cat-file", "blob", blob], in: root)
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw PullUpdateError.checkoutRequired
        }
        return text
    }

    func validateCheckout(_ preview: PullUpdatePreview, commit: String?) throws {
        let sha = commit ?? preview.head
        let startingBranch = preview.number == nil && commit == nil ? preview.base.ref : preview.branch
        guard GitInspection.isCommitID(sha), GitInspection.isCommitID(preview.head),
            preview.number != nil || preview.head == preview.base.sha,
            try branch().utf8.elementsEqual(startingBranch.utf8),
            try output(["rev-parse", "--verify", "HEAD^{commit}"]) == sha,
            try output(["rev-parse", "--show-toplevel"]).utf8.elementsEqual(ReaderFileData.physicalPath(root).utf8)
        else { throw PullUpdateError.updateChanged }
        _ = try metadata()
    }

    private struct IndexSnapshot {
        var records = Set<Data>()
        var conversions = Set<Data>()
        var normalizesLines = Set<Data>()

        func validate(path: String, current: String, expected: Entry?, adding: Bool) throws {
            let key = Data(path.utf8)
            guard !conversions.contains(key), !normalizesLines.contains(key) || !current.utf8.contains(13)
            else { throw PullUpdateError.unsafeCheckout }
            if adding, expected == nil { return }
            guard let expected, records.contains(Data("H \(expected.mode) \(expected.blob) 0\t\(path)".utf8))
            else { throw PullUpdateError.stagedFile }
        }
    }

    /// Batch Git reads so an update never holds the index lock across several processes per file.
    private func inspectIndex(_ paths: [String]) throws -> IndexSnapshot {
        var snapshot = IndexSnapshot()
        let names = ["filter", "working-tree-encoding", "ident", "text", "eol"]
        for batch in batches(paths) {
            let listed = try git.run(
                ["--literal-pathspecs", "ls-files", "-v", "--stage", "-z", "--"] + batch, in: root)
            snapshot.records.formUnion(listed.split(separator: 0))
            let attributes = try output(
                ["check-attr", "--stdin", "-z"] + names,
                input: Data((batch.joined(separator: "\0") + "\0").utf8)
            ).components(separatedBy: "\0")
            var fields = attributes.makeIterator()
            for path in batch {
                for name in names {
                    guard fields.next()?.utf8.elementsEqual(path.utf8) == true, fields.next() == name,
                        let value = fields.next()
                    else { throw PullUpdateError.unsafeCheckout }
                    if value == "unspecified" || value == "unset" { continue }
                    if name == "text" || name == "eol" {
                        snapshot.normalizesLines.insert(Data(path.utf8))
                    } else {
                        snapshot.conversions.insert(Data(path.utf8))
                    }
                }
            }
        }
        return snapshot
    }

    /// Return only files whose saved bytes, mode and index agree with the reviewed commit.
    /// Unrelated staged work may stay in place while preparing a suggestion.
    func unchangedMarkdown(_ files: [URL], at commit: String, contents: (URL) -> Data?) throws -> [URL: Int] {
        let paths = try files.map { try path(of: $0) }
        let pinned = try entries(paths, at: commit)
        let index = try inspectIndex(paths)
        var sizes = [URL: Int]()
        for (file, path) in zip(files, paths) {
            try Task.checkCancellation()
            guard let entry = pinned[Data(path.utf8)],
                git.executableBit(of: file) == (entry.mode == "100755"),
                let bytes = contents(file),
                git.matchesBlob(bytes, id: entry.blob),
                let text = String(data: bytes, encoding: .utf8),
                (try? index.validate(path: path, current: text, expected: entry, adding: false)) != nil
            else { continue }
            sizes[file] = bytes.count
        }
        return sizes
    }

    func validate(_ preview: PullUpdatePreview, commit: String?) throws {
        let selected = preview.selectedFiles
        guard !selected.isEmpty, Set(selected.map { Data($0.path.utf8) }).count == selected.count else {
            throw PullUpdateError.selectFiles
        }
        try validateCheckout(preview, commit: commit)
        if preview.number == nil, commit == nil { try ensureBranchAvailable(preview.branch) }
        let additions = selected.filter { $0.original == nil }.map(\.path)
        if commit == nil, !additions.isEmpty {
            let visible = Set(try Self.untrackedMarkdown(in: root).map { Data($0.utf8) })
            let available = try availableAdditions(additions, at: preview.head, checkIndex: true)
            guard available.count == additions.count, available.isSubset(of: visible) else {
                throw PullUpdateError.updateChanged
            }
        }
        let paths = selected.map(\.path)
        let expected = try entries(paths, at: commit ?? preview.head)
        let index = try inspectIndex(paths)
        for file in selected {
            try index.validate(
                path: file.path, current: file.current, expected: expected[Data(file.path.utf8)],
                adding: file.original == nil && commit == nil)
        }
        // Check the bytes together after the slower Git calls, including under the real index lock.
        for file in selected {
            guard (preview.number != nil && file.original != nil) || Self.visiblePath(file.path, in: root),
                try savedFile(file.path).utf8.elementsEqual(file.current.utf8)
            else {
                throw PullUpdateError.updateChanged
            }
        }
        if let commit { try verifyCommit(commit, for: preview) }
    }

    func verifyCommit(_ commit: String, for preview: PullUpdatePreview, message: String? = nil) throws {
        let plan = try PullUpdatePlan(preview, message: message)
        let identity = "\(preview.login) <\(preview.email)>"
        var tip = commit
        // Every intermediate tree will be public. Checking only the net diff
        // would permit a hidden change followed by a revert in a later topic.
        for step in plan.messages.indices.reversed() {
            try Task.checkCancellation()
            guard GitInspection.isCommitID(tip) else { throw PullUpdateError.checkoutRequired }
            let lines = try output(["cat-file", "commit", tip]).components(separatedBy: "\n")
            guard lines.count == 6, lines[0].hasPrefix("tree "), lines[1].hasPrefix("parent "),
                lines[2].hasPrefix("author " + identity + " "), lines[3].hasPrefix("committer " + identity + " "),
                lines[4].isEmpty, PullUpdatePreview.isValidSummary(lines[5]),
                plan.messages[step].map({ $0.utf8.elementsEqual(lines[5].utf8) }) != false
            else { throw PullUpdateError.checkoutRequired }
            let parent = String(lines[1].dropFirst("parent ".count))
            guard GitInspection.isCommitID(parent), step != 0 || parent == preview.head else {
                throw PullUpdateError.checkoutRequired
            }
            try verifyFiles(plan.files(at: step), from: parent, to: tip)
            tip = parent
        }
    }

    private func verifyFiles(_ selected: [PullUpdateFile], from head: String, to commit: String) throws {
        let changed = try changedPaths(from: head, to: commit)
        guard changed.count == selected.count,
            Set(changed.map { Data($0.utf8) }) == Set(selected.map { Data($0.path.utf8) })
        else { throw PullUpdateError.checkoutRequired }
        let before = try entries(changed, at: head)
        let after = try entries(changed, at: commit)
        let additions = try availableAdditions(
            selected.filter { $0.original == nil }.map(\.path), at: head, checkIndex: false)
        for file in selected {
            let key = Data(file.path.utf8)
            guard let new = after[key],
                git.matchesBlob(Data(file.current.utf8), id: new.blob)
            else { throw PullUpdateError.checkoutRequired }
            if let original = file.original {
                guard let old = before[key], old.mode == new.mode, git.matchesBlob(Data(original.utf8), id: old.blob)
                else { throw PullUpdateError.checkoutRequired }
            } else {
                guard additions.contains(key), before[key] == nil, !file.current.isEmpty, new.mode == "100644"
                else { throw PullUpdateError.checkoutRequired }
            }
        }
    }

    /// The tree starts at the displayed PR head. The real index is never used to construct the commit.
    func commit(_ preview: PullUpdatePreview, message: String) throws -> String {
        let fileManager = FileManager.default
        let directory = try metadata()
        let index = directory.appendingPathComponent("index")
        let lock = directory.appendingPathComponent("index.lock")
        let temporary = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(
            at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fileManager.removeItem(at: temporary) }
        let scratch = temporary.appendingPathComponent("index")
        let plan = try PullUpdatePlan(preview, message: message)
        let selected = try plan.files()
        let original = try entries(selected.map(\.path), at: preview.head)
        let stage = ["-c", "core.splitIndex=false", "update-index", "-z", "--index-info"]
        let identity = ["user", "author", "committer"].flatMap { key in
            ["-c", key + ".name=" + preview.login, "-c", key + ".email=" + preview.email]
        }
        // Build the complete chain in isolation. Keep only the final entry
        // for each path to advance the user's index in a single transaction.
        _ = try output(["read-tree", preview.head], index: scratch)
        var finalEntries = [Data: Data]()
        var commit = preview.head
        for step in plan.messages.indices {
            try Task.checkCancellation()
            var updates = Data()
            for file in try plan.files(at: step) {
                let key = Data(file.path.utf8)
                let old = original[key]
                guard (old == nil) == (file.original == nil) else { throw PullUpdateError.checkoutRequired }
                let mode = old?.mode ?? "100644"
                let blob = try output(["hash-object", "-w", "--no-filters", "--stdin"], input: Data(file.current.utf8))
                guard GitInspection.isCommitID(blob) else { throw PullUpdateError.commitFailed }
                let entry = Data("\(mode) \(blob)\t\(file.path)\0".utf8)
                updates.append(entry)
                finalEntries[key] = entry
            }
            _ = try output(stage, input: updates, index: scratch)
            let tree = try output(["write-tree"], index: scratch)
            guard GitInspection.isCommitID(tree), let summary = plan.messages[step] else {
                throw PullUpdateError.commitFailed
            }
            commit = try output(
                identity + ["-c", "i18n.commitEncoding=UTF-8", "commit-tree", tree, "-p", commit],
                input: Data((summary + "\n").utf8))
            guard GitInspection.isCommitID(commit) else { throw PullUpdateError.commitFailed }
        }
        try verifyCommit(commit, for: preview, message: message)
        var entries = Data()
        for file in selected {
            guard let entry = finalEntries[Data(file.path.utf8)] else { throw PullUpdateError.commitFailed }
            entries.append(entry)
        }

        // Hold Git's normal index lock so a concurrent add/checkout cannot lose staged work.
        guard (try index.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).isRegularFile == true,
            try ReaderFileData.physicalPath(index.resolvingSymlinksInPath()) == ReaderFileData.physicalPath(index)
        else { throw PullUpdateError.unsafeCheckout }
        do { try Data().write(to: lock, options: .withoutOverwriting) } catch { throw PullUpdateError.unsafeCheckout }
        var ownsLock = true
        defer { if ownsLock { try? fileManager.removeItem(at: lock) } }
        try validate(preview, commit: nil)
        try Data(contentsOf: index).write(to: lock)
        _ = try output(stage, input: entries, index: lock)
        let ref = "refs/heads/" + preview.branch
        let creating = preview.number == nil
        let source = creating ? preview.base.ref : preview.branch
        guard try branch().utf8.elementsEqual(source.utf8),
            try output(["show-ref", "--hash", "--verify", "--", "refs/heads/" + source]) == preview.head
        else { throw PullUpdateError.updateChanged }
        do {
            let update = ["update-ref", "--no-deref", "-m", "commit: " + message]
            if creating {
                // Git rejects a separate verify of HEAD's referent in this transaction as
                // a duplicate HEAD update. Check that tip above under the index lock, then
                // compare HEAD's symbolic target while creating the branch and switching.
                let transaction = """
                    create \(ref) \(commit)
                    symref-update HEAD \(ref) ref refs/heads/\(source)

                    """
                _ = try output(update + ["--stdin"], input: Data(transaction.utf8))
            } else {
                _ = try output(update + [ref, commit, preview.head])
            }
        } catch {
            if (try? output(["rev-parse", "--verify", ref])) == commit { throw Incomplete(commit: commit) }
            throw PullUpdateError.commitFailed
        }
        guard rename(lock.path, index.path) == 0 else { throw Incomplete(commit: commit) }
        ownsLock = false
        return commit
    }

    // A previous push with a lost acknowledgement can leave origin behind.
    // Capture only a direct tracking ref on the reviewed history before sending.
    func trackingTip(_ preview: PullUpdatePreview) -> String? {
        let ref = "refs/remotes/origin/" + preview.branch
        guard let tip = try? output(["for-each-ref", "--format=%(symref)%(objectname)", ref]),
            GitInspection.isCommitID(tip)
        else { return nil }
        if tip == preview.head { return tip }
        guard (try? output(["merge-base", "--is-ancestor", tip, preview.head])) != nil else { return nil }
        return tip
    }

    func recordPush(_ preview: PullUpdatePreview, commit: String, replacing tip: String? = nil) {
        // A new branch may only create a tracking ref. Never replace a concurrent fetch.
        _ = try? output([
            "update-ref", "--no-deref", "refs/remotes/origin/" + preview.branch, commit,
            tip ?? preview.expectedRemoteTip,
        ])
    }
}
