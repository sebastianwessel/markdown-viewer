import Foundation
import ReaderRendering

/// Local plumbing for one already tracked Markdown path. No checkout, reset or git add.
struct PullUpdateGit {
    struct Incomplete: Error { let commit: String }
    let root: URL
    private let git = GitInspection()

    private func output(_ args: [String], input: Data? = nil, index: URL? = nil) throws -> String {
        let data = try git.run(args, in: root, input: input, index: index)
        guard let value = String(data: data, encoding: .utf8) else { throw PullUpdateError.unsafeCheckout }
        return value.hasSuffix("\n") ? String(value.dropLast()) : value
    }

    func path(of file: URL) throws -> String {
        guard let path = CheckpointFile.path(of: file, in: root),
            file.resolvingSymlinksInPath().path == file.path, ReaderView.isMarkdownFile(file),
            !path.contains("\\"), path.rangeOfCharacter(from: .controlCharacters) == nil,
            try output(["rev-parse", "--show-toplevel"]).utf8.elementsEqual(ReaderFileData.physicalPath(root).utf8)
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
        guard let ref = try? output(["symbolic-ref", "-q", "HEAD"]), ref.hasPrefix(prefix),
            (try? output(["check-ref-format", ref])) != nil
        else { throw PullUpdateError.checkoutRequired }
        return String(ref.dropFirst(prefix.count))
    }

    private func entry(_ path: String, at sha: String) throws -> (mode: String, blob: String) {
        let raw = try output(["--literal-pathspecs", "ls-tree", "-z", sha, "--", path])
        let fields = raw.prefix(while: { $0 != "\t" }).split(separator: " ")
        guard fields.count == 3, fields[0] == "100644" || fields[0] == "100755",
            fields[1] == "blob", GitInspection.isCommitID(String(fields[2])),
            raw.utf8.elementsEqual("\(fields[0]) blob \(fields[2])\t\(path)\0".utf8)
        else { throw PullUpdateError.checkoutRequired }
        return (String(fields[0]), String(fields[2]))
    }

    private func metadata() throws -> URL {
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
        let hooks = [
            "pre-commit", "prepare-commit-msg", "commit-msg", "post-commit", "pre-push", "reference-transaction",
        ]
        guard !states.contains(where: { manager.fileExists(atPath: directory.appendingPathComponent($0).path) }),
            !hooks.contains(where: {
                manager.isExecutableFile(atPath: common.appendingPathComponent("hooks/" + $0).path)
            }),
            try git.run(["ls-files", "-u", "-z"], in: root).isEmpty
        else { throw PullUpdateError.unsafeCheckout }
        // Never silently bypass a configured commit policy or invoke repository-provided executables.
        let home = manager.homeDirectoryForCurrentUser
        let configs = [
            common.appendingPathComponent("config"), directory.appendingPathComponent("config.worktree"),
            home.appendingPathComponent(".gitconfig"), home.appendingPathComponent(".config/git/config"),
        ]
        for config in configs where manager.fileExists(atPath: config.path) {
            let settings = try git.run(
                [
                    "config", "--file", config.path, "--includes", "--get-regexp",
                    #"^(core\.hookspath|commit\.gpgsign|push\.gpgsign|core\.splitindex|core\.sparsecheckout|core\.autocrlf)$"#,
                ],
                in: root, acceptOne: true)
            for setting in String(decoding: settings, as: UTF8.self).split(separator: "\n") {
                guard !setting.lowercased().hasPrefix("core.hookspath"),
                    let value = setting.split(separator: " ", maxSplits: 1).last,
                    ["false", "no", "off", "0"].contains(value.lowercased())
                else { throw PullUpdateError.unsafeCheckout }
            }
        }
        return directory
    }

    func summary(of sha: String) throws -> String {
        guard GitInspection.isCommitID(sha) else { throw PullUpdateError.checkoutRequired }
        let parts = try output(["cat-file", "commit", sha]).components(separatedBy: "\n\n")
        guard parts.count == 2, PullUpdatePreview.isValidSummary(parts[1]) else {
            throw PullUpdateError.checkoutRequired
        }
        return parts[1]
    }

    func validate(_ preview: PullUpdatePreview, commit: String?) throws {
        let sha = commit ?? preview.head
        let path = preview.path
        guard GitInspection.isCommitID(sha), GitInspection.isCommitID(preview.head),
            try branch().utf8.elementsEqual(preview.branch.utf8),
            try output(["rev-parse", "--verify", "HEAD^{commit}"]) == sha,
            try savedFile(path).utf8.elementsEqual(preview.current.utf8)
        else { throw PullUpdateError.updateChanged }
        _ = try metadata()
        let attributes = try output([
            "check-attr", "-z", "filter", "working-tree-encoding", "ident", "text", "eol", "--", path,
        ])
        .components(separatedBy: "\0")
        guard attributes.count == 16 else { throw PullUpdateError.unsafeCheckout }
        for i in stride(from: 2, to: 15, by: 3) where i < 9 || preview.current.utf8.contains(13) {
            guard ["unspecified", "unset"].contains(attributes[i]) else { throw PullUpdateError.unsafeCheckout }
        }
        let selected = try entry(path, at: sha)
        let listed = try output(["--literal-pathspecs", "ls-files", "-v", "--stage", "-z", "--", path])
        guard listed.utf8.elementsEqual("H \(selected.mode) \(selected.blob) 0\t\(path)\0".utf8) else {
            throw PullUpdateError.stagedFile
        }
        if let commit { try verifyCommit(commit, for: preview) }
    }

    private func verifyCommit(_ commit: String, for preview: PullUpdatePreview, message: String? = nil) throws {
        let path = preview.path
        let identity = "\(preview.login) <\(preview.email)>"
        let lines = try output(["cat-file", "commit", commit]).components(separatedBy: "\n")
        let changed = try output([
            "diff-tree", "--no-commit-id", "--no-renames", "--ignore-submodules=none", "--name-only", "-r", "-z",
            preview.head, commit,
        ])
        guard lines.count == 6, lines[0].hasPrefix("tree "), lines[1] == "parent " + preview.head,
            lines[2].hasPrefix("author " + identity + " "), lines[3].hasPrefix("committer " + identity + " "),
            lines[4].isEmpty, PullUpdatePreview.isValidSummary(lines[5]),
            message.map({ $0.utf8.elementsEqual(lines[5].utf8) }) != false,
            changed.utf8.elementsEqual((path + "\0").utf8),
            try entry(path, at: preview.head).mode == entry(path, at: commit).mode,
            try git.run(["cat-file", "blob", commit + ":" + path], in: root) == Data(preview.current.utf8)
        else { throw PullUpdateError.checkoutRequired }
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
        let mode = try entry(preview.path, at: preview.head).mode
        let blob = try output(["hash-object", "-w", "--no-filters", "--stdin"], input: Data(preview.current.utf8))
        guard GitInspection.isCommitID(blob) else { throw PullUpdateError.commitFailed }
        let stage = ["-c", "core.splitIndex=false", "update-index", "--cacheinfo", mode, blob, preview.path]
        _ = try output(["read-tree", preview.head], index: scratch)
        _ = try output(stage, index: scratch)
        let tree = try output(["write-tree"], index: scratch)
        guard GitInspection.isCommitID(tree) else { throw PullUpdateError.commitFailed }
        let identity = ["user", "author", "committer"].flatMap { key in
            ["-c", key + ".name=" + preview.login, "-c", key + ".email=" + preview.email]
        }
        let commit = try output(
            identity + [
                "-c", "i18n.commitEncoding=UTF-8",
                "commit-tree", tree, "-p", preview.head,
            ], input: Data((message + "\n").utf8))
        guard GitInspection.isCommitID(commit) else { throw PullUpdateError.commitFailed }

        try verifyCommit(commit, for: preview, message: message)

        // Hold Git's normal index lock so a concurrent add/checkout cannot lose staged work.
        guard (try index.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).isRegularFile == true,
            try ReaderFileData.physicalPath(index.resolvingSymlinksInPath()) == ReaderFileData.physicalPath(index)
        else { throw PullUpdateError.unsafeCheckout }
        do { try Data().write(to: lock, options: .withoutOverwriting) } catch { throw PullUpdateError.unsafeCheckout }
        var ownsLock = true
        defer { if ownsLock { try? fileManager.removeItem(at: lock) } }
        try validate(preview, commit: nil)
        try Data(contentsOf: index).write(to: lock)
        _ = try output(stage, index: lock)
        let ref = "refs/heads/" + preview.branch
        guard try branch().utf8.elementsEqual(preview.branch.utf8) else { throw PullUpdateError.updateChanged }
        do {
            _ = try output(["update-ref", "--no-deref", "-m", "commit: " + message, ref, commit, preview.head])
        } catch {
            if (try? output(["rev-parse", "--verify", ref])) == commit { throw Incomplete(commit: commit) }
            throw PullUpdateError.commitFailed
        }
        guard rename(lock.path, index.path) == 0 else { throw Incomplete(commit: commit) }
        ownsLock = false
        return commit
    }

    func recordPush(_ preview: PullUpdatePreview, commit: String) {
        // Only advance a tracking ref that still points to the reviewed revision.
        _ = try? output(["update-ref", "--no-deref", "refs/remotes/origin/" + preview.branch, commit, preview.head])
    }
}
