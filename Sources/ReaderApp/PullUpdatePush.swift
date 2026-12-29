import Foundation

extension PullUpdatePreview {
    // Git advertises the null object ID for a ref that does not exist yet.
    var expectedRemoteTip: String { number == nil ? String(repeating: "0", count: head.utf8.count) : head }
}

extension PullUpdateGit {
    static func push(_ preview: PullUpdatePreview, commit: String) throws {
        #if APP_STORE
            throw GitInspectionError.unavailable
        #else
            try send(preview, commit: commit, cli: GitHubReviewClient.githubCLI()) { process in
                _ = try GitInspection(timeout: .seconds(90), outputLimit: 256 * 1024).runBounded(process)
            }
        #endif
    }

    #if !APP_STORE
        static func send(_ preview: PullUpdatePreview, commit: String, cli: URL, run: (Process) throws -> Void) throws {
            guard GitInspection.isCommitID(commit), commit != preview.head else { throw PullUpdateError.updateChanged }
            try send(
                root: preview.root, repository: preview.repository, branch: preview.branch,
                expected: preview.expectedRemoteTip, commit: commit, cli: cli, run: run)
        }

        /// Both ordinary edits and a verified, isolated resolution use the same
        /// advertised-tip check. Their commit and tree verifiers remain separate.
        static func send(
            root: URL, repository: String, branch: String, expected: String, commit: String, cli: URL,
            run: (Process) throws -> Void
        ) throws {
            guard GitInspection.isCommitID(commit), GitInspection.isCommitID(expected),
                commit != expected, expected.utf8.count == commit.utf8.count
            else { throw PullUpdateError.updateChanged }
            try GitHubGitTransport.withProcess(root: root, repository: repository, cli: cli) {
                process, scratch, objects, endpoint in
                let manager = FileManager.default
                // A normal fast-forward push can also recreate a deleted branch or advance a
                // rewound one. Require absence for creation and the approved parent for updates.
                let gate = """
                    #!/bin/sh
                    IFS=' ' read -r local_ref local_sha remote_ref remote_sha || exit 1
                    [ "$local_sha" = "$MDVIEWER_COMMIT" ] || exit 1
                    [ "$remote_ref" = "$MDVIEWER_REF" ] || exit 1
                    [ "$remote_sha" = "$MDVIEWER_PARENT" ] || exit 1
                    if read -r extra; then exit 1; fi
                    exit 0

                    """
                let hook = scratch.appendingPathComponent("pre-push")
                guard
                    manager.createFile(
                        atPath: hook.path, contents: Data(gate.utf8), attributes: [.posixPermissions: 0o700]),
                    manager.isExecutableFile(atPath: hook.path)
                else { throw PullUpdateError.unsafeCheckout }
                process.environment?["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = objects
                process.environment?["MDVIEWER_COMMIT"] = commit
                process.environment?["MDVIEWER_REF"] = "refs/heads/" + branch
                process.environment?["MDVIEWER_PARENT"] = expected
                process.arguments?.append(contentsOf: [
                    "push", "--porcelain", "--no-follow-tags", "--recurse-submodules=no", "--",
                    endpoint, commit + ":refs/heads/" + branch,
                ])
                try run(process)
                guard process.terminationStatus == 0 else { throw GitHubReviewError.uncertain }
            }
        }
    #endif
}
