#if !APP_STORE
    import Foundation
    import ReaderRendering

    /// A temporary bare Git directory shares only the checkout's objects. Neither
    /// direction inherits the project's remotes, hooks, URL rewrites or credentials.
    enum GitHubGitTransport {
        static func withProcess(
            root: URL, repository: String, cli: URL, _ body: (Process, URL, String, String) throws -> Void
        ) throws {
            let endpoint = "https://github.com/" + repository + ".git"
            guard GitHubReviewClient.repository(endpoint) == repository else { throw PullUpdateError.updateChanged }
            let runner = GitInspection()
            let path = try runner.run(["rev-parse", "--path-format=absolute", "--git-path", "objects"], in: root)
            guard path.last == 10, let objects = String(data: path.dropLast(), encoding: .utf8), objects.hasPrefix("/"),
                !objects.contains(":"), !objects.contains("\n"),
                try ReaderFileData.physicalPath(URL(fileURLWithPath: objects).resolvingSymlinksInPath()) == objects
            else { throw PullUpdateError.unsafeCheckout }
            let manager = FileManager.default
            let scratch = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try manager.createDirectory(
                at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: scratch) }
            _ = try runner.run(["init", "--bare", "--quiet", "--template="], in: scratch)
            let process = Process()
            process.currentDirectoryURL = scratch
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.environment = [
                "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null",
                "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0", "GIT_ALLOW_PROTOCOL": "https",
                "GIT_NO_REPLACE_OBJECTS": "1", "GIT_NO_LAZY_FETCH": "1", "GH_PROMPT_DISABLED": "1",
                "GH_NO_UPDATE_NOTIFIER": "1",
            ]
            process.arguments = [
                "--no-pager", "-c", "core.hooksPath=" + scratch.path, "-c", "http.followRedirects=false",
                "-c", "credential.helper=", "-c", "credential.helper=" + cli.path + " auth git-credential",
            ]
            try body(process, scratch, objects, endpoint)
        }
    }
#endif
