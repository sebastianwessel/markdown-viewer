import Foundation
import ReaderRendering

struct PullCheckoutGit: Sendable {
    let root: URL
    private let git = GitInspection(timeout: .seconds(90))

    private func run(_ arguments: [String], acceptOne: Bool = false) throws -> Data {
        try git.run(arguments, in: root, acceptOne: acceptOne)
    }

    private func line(_ arguments: [String]) throws -> String {
        let bytes = try run(arguments)
        guard bytes.last == 10, let text = String(data: bytes.dropLast(), encoding: .utf8) else {
            throw PullCheckoutError.checkoutBusy
        }
        return text
    }

    func checkNames(_ pull: GitHubReviewClient.Pull) throws {
        for branch in [pull.head, pull.base] {
            let name = branch.ref
            guard !name.isEmpty, !name.hasPrefix("-"), name.utf8.count <= 1024,
                name.rangeOfCharacter(from: .controlCharacters) == nil,
                (try? line(["check-ref-format", "--branch", name]))?.utf8.elementsEqual(name.utf8) == true
            else { throw PullCheckoutError.checkoutUnsupported }
        }
    }

    private func targetHead(_ name: String) throws -> String? {
        let ref = "refs/heads/" + name
        guard try run(["symbolic-ref", "-q", "--no-recurse", ref], acceptOne: true).isEmpty else {
            throw PullCheckoutError.checkoutDiverged
        }
        let listing = try run(["for-each-ref", "--format=%(refname)%00%(objectname)%00%(worktreepath)", "refs/heads/"])
        let physicalRoot = try ReaderFileData.physicalPath(root)
        var result: String?
        let key = ref.lowercased()
        for record in listing.split(separator: 10) {
            let fields = record.split(separator: 0, omittingEmptySubsequences: false)
            guard fields.count == 3 else { throw PullCheckoutError.checkoutBusy }
            let candidate = String(decoding: fields[0], as: UTF8.self)
            if candidate.utf8.elementsEqual(ref.utf8) {
                guard fields[2].isEmpty || fields[2].elementsEqual(physicalRoot.utf8) else {
                    throw PullCheckoutError.checkoutDiverged
                }
                let sha = String(decoding: fields[1], as: UTF8.self)
                guard GitInspection.isCommitID(sha) else { throw PullCheckoutError.checkoutDiverged }
                result = sha
            } else {
                // Refuse ambiguous spellings on case-insensitive file systems.
                let other = candidate.lowercased()
                guard other != key, !other.hasPrefix(key + "/"), !key.hasPrefix(other + "/") else {
                    throw PullCheckoutError.checkoutDiverged
                }
            }
        }
        return result
    }

    private func hasCommit(_ sha: String) -> Bool {
        (try? line(["rev-parse", "--verify", sha + "^{commit}"])) == sha
    }

    func snapshot(
        _ pull: GitHubReviewClient.Pull, repository: String, login: String
    ) throws -> PullCheckout {
        do {
            let local = PullUpdateGit(root: root)
            guard try line(["rev-parse", "--show-toplevel"]).utf8.elementsEqual(ReaderFileData.physicalPath(root).utf8)
            else { throw PullCheckoutError.checkoutBusy }
            let current = try local.branch()
            let head = try line(["rev-parse", "--verify", "HEAD^{commit}"])
            let target = try targetHead(pull.head.ref)
            let needsHead = !hasCommit(pull.head.sha)
            let needsBase = !hasCommit(pull.base.sha)
            let snapshot = PullCheckout(
                root: root, repository: repository, pull: pull, login: login,
                currentBranch: current, currentHead: head, localHead: target, needsFetch: needsHead || needsBase)
            if snapshot.isCurrent && !snapshot.needsFetch { return snapshot }
            let directory = try local.metadata(additionalHooks: ["post-checkout", "pre-merge-commit", "post-merge"])
            guard !FileManager.default.fileExists(atPath: directory.appendingPathComponent("index.lock").path)
            else { throw PullCheckoutError.checkoutBusy }
            if !snapshot.isCurrent {
                try checkClean()
                if !needsHead {
                    if let target, target != pull.head.sha,
                        (try? run(["merge-base", "--is-ancestor", target, pull.head.sha])) == nil
                    {
                        throw PullCheckoutError.checkoutDiverged
                    }
                    try checkTrees(snapshot)
                }
            }
            return snapshot
        } catch let error as PullCheckoutError { throw error } catch {
            try Task.checkCancellation()
            throw PullCheckoutError.checkoutBusy
        }
    }

    private func checkClean() throws {
        // GitInspection disables hooks, global config, transports and fsmonitor.
        // Refuse checkout machinery that could run a helper or hide local changes.
        let settings = try run(
            [
                "config", "-z", "--name-only", "--get-regexp",
                #"^(filter\..*\.(clean|process|smudge|required)|branch\..*\.mergeoptions|core\.worktree|extensions\.partialclone)$"#,
            ], acceptOne: true)
        guard settings.isEmpty else { throw PullCheckoutError.checkoutBusy }
        let index = try run(["ls-files", "-v", "--stage", "-z"])
        guard index.split(separator: 0).allSatisfy({ $0.starts(with: "H ".utf8) && !$0.starts(with: "H 160000".utf8) })
        else { throw PullCheckoutError.checkoutBusy }
        let status = try run([
            "-c", "core.filemode=true", "-c", "core.ignorestat=false",
            "status", "--porcelain=v1", "--untracked-files=no", "--ignore-submodules=none", "-z",
        ])
        guard status.isEmpty, try PullUpdateGit.untrackedFiles(in: root, summarizeDirectories: true).isEmpty
        else { throw PullCheckoutError.checkoutDirty }
    }

    private func checkTrees(_ preview: PullCheckout) throws {
        // A fast-forward may first switch to the prior local tip. Check both
        // trees for incompatible entries and collisions with ignored files.
        let revisions = Set([preview.localHead, preview.pull.head.sha].compactMap { $0 })
        for sha in revisions where sha != preview.currentHead {
            let tree = try run(["ls-tree", "-r", "-z", sha])
            guard !tree.split(separator: 0).contains(where: { $0.starts(with: "160000 ".utf8) }) else {
                throw PullCheckoutError.checkoutBusy
            }
            let additions = try run([
                "diff-tree", "-r", "--no-renames", "--no-ext-diff", "--no-textconv", "--name-only", "-z",
                "--diff-filter=A", preview.currentHead, sha, "--",
            ])
            for raw in additions.split(separator: 0) {
                try Task.checkCancellation()
                guard let path = String(data: raw, encoding: .utf8) else { throw PullCheckoutError.checkoutBusy }
                let file = root.appendingPathComponent(path)
                guard !FileManager.default.fileExists(atPath: file.path),
                    (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil
                else { throw PullCheckoutError.checkoutDirty }
            }
        }
    }

    func apply(_ preview: PullCheckout) throws {
        let branch = preview.pull.head.ref
        let sha = preview.pull.head.sha
        let local = PullUpdateGit(root: root)
        guard try local.branch().utf8.elementsEqual(preview.currentBranch.utf8),
            try line(["rev-parse", "--verify", "HEAD^{commit}"]) == preview.currentHead,
            try targetHead(branch) == preview.localHead
        else { throw PullCheckoutError.checkoutChanged }
        do {
            let options = ["-c", "submodule.recurse=false", "-c", "core.filemode=true"]
            if !preview.currentBranch.utf8.elementsEqual(branch.utf8) {
                let target = preview.localHead == nil ? ["--no-track", "-c", branch, sha] : ["--", branch]
                _ = try run(
                    options + ["switch", "--no-overwrite-ignore", "--no-guess", "--no-recurse-submodules"] + target)
            }
            guard try local.branch().utf8.elementsEqual(branch.utf8),
                try line(["rev-parse", "--verify", "HEAD^{commit}"]) == (preview.localHead ?? sha)
            else { throw PullCheckoutError.checkoutFailed }
            if let old = preview.localHead, old != sha {
                try checkClean()
                _ = try run(
                    options + [
                        "merge", "--ff-only", "--no-stat", "--no-edit", "--no-autostash", "--no-overwrite-ignore", sha,
                    ])
            }
            guard try local.branch().utf8.elementsEqual(branch.utf8),
                try line(["rev-parse", "--verify", "HEAD^{commit}"]) == sha
            else {
                throw PullCheckoutError.checkoutFailed
            }
        } catch { throw PullCheckoutError.checkoutFailed }
    }
}

extension PullCheckoutGit {
    static func fetch(_ preview: PullCheckout) throws {
        #if APP_STORE
            throw GitInspectionError.unavailable
        #else
            try fetchObjects(preview, cli: GitHubReviewClient.githubCLI()) { process in
                _ = try GitInspection(timeout: .seconds(120), outputLimit: 256 * 1024).runBounded(process)
            }
        #endif
    }
}

#if !APP_STORE
    extension PullCheckoutGit {
        static func fetchObjects(_ preview: PullCheckout, cli: URL, run: (Process) throws -> Void) throws {
            let local = Self(root: preview.root)
            let refs = [preview.pull.head, preview.pull.base].filter { !local.hasCommit($0.sha) }.map {
                "refs/heads/" + $0.ref
            }
            guard !refs.isEmpty else { return }
            try GitHubGitTransport.withProcess(root: preview.root, repository: preview.repository, cli: cli) {
                process, _, objects, endpoint in
                process.environment?["GIT_OBJECT_DIRECTORY"] = objects
                process.arguments?.append(
                    contentsOf: [
                        "-c", "fetch.fsckObjects=true", "fetch", "--no-write-fetch-head", "--no-recurse-submodules",
                        "--no-auto-maintenance", "--no-tags", "--negotiation-tip=" + preview.currentHead, "--",
                        endpoint,
                    ] + refs)
                try run(process)
                guard process.terminationStatus == 0 else { throw PullCheckoutError.checkoutFetchFailed }
            }
        }
    }
#endif
