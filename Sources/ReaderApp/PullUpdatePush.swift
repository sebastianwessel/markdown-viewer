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
            let endpoint = "https://github.com/" + preview.repository + ".git"
            guard GitHubReviewClient.repository(endpoint) == preview.repository,
                GitInspection.isCommitID(commit), commit != preview.head
            else { throw PullUpdateError.updateChanged }

            let runner = GitInspection(timeout: .seconds(90), outputLimit: 256 * 1024)
            let path = try runner.run(
                ["rev-parse", "--path-format=absolute", "--git-path", "objects"], in: preview.root)
            guard let objects = String(data: path.dropLast(), encoding: .utf8), objects.hasPrefix("/"),
                !objects.contains(":"), !objects.contains("\n")
            else { throw PullUpdateError.unsafeCheckout }
            // An empty Git directory references only the local objects. The checkout cannot
            // redirect the URL, supply a credential helper, run hooks or add tags to the push.
            let manager = FileManager.default
            let scratch = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try manager.createDirectory(
                at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: scratch) }
            _ = try runner.run(["init", "--bare", "--quiet", "--template="], in: scratch)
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
            let process = Process()
            process.currentDirectoryURL = scratch
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.environment = [
                "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null",
                "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0", "GIT_ALLOW_PROTOCOL": "https",
                "GIT_ALTERNATE_OBJECT_DIRECTORIES": objects, "GIT_NO_REPLACE_OBJECTS": "1",
                "GIT_NO_LAZY_FETCH": "1", "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1",
                "MDVIEWER_COMMIT": commit, "MDVIEWER_REF": "refs/heads/" + preview.branch,
                "MDVIEWER_PARENT": preview.expectedRemoteTip,
            ]
            process.arguments = [
                "--no-pager", "-c", "core.hooksPath=" + scratch.path, "-c", "http.followRedirects=false",
                "-c", "credential.helper=", "-c", "credential.helper=" + cli.path + " auth git-credential",
                "push", "--porcelain", "--no-follow-tags", "--recurse-submodules=no", "--",
                endpoint, commit + ":refs/heads/" + preview.branch,
            ]
            try run(process)
            guard process.terminationStatus == 0 else { throw GitHubReviewError.uncertain }
        }
    #endif
}
