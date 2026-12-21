#if !APP_STORE
    import XCTest
    @testable import ReaderApp

    /// A real bare receiver for the publication tests. Only the transport and address change.
    struct PullPushFixture: Sendable {
        private let destination: URL
        private let ref: String

        init(root: URL, branch: String, seed: String? = nil) throws {
            destination = root.appendingPathComponent("test.git", isDirectory: true)
            ref = "refs/heads/" + branch
            _ = try GitInspection().run(["init", "--bare", "--quiet", destination.path], in: root)
            if let seed { try self.seed(seed) }
        }

        func seed(_ commit: String) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.currentDirectoryURL = destination.deletingLastPathComponent()
            process.environment = [
                "PATH": "/usr/bin:/bin", "GIT_ALLOW_PROTOCOL": "file", "GIT_CONFIG_GLOBAL": "/dev/null",
                "GIT_CONFIG_NOSYSTEM": "1",
            ]
            process.arguments = [
                "-c", "core.hooksPath=/dev/null", "push", "--", destination.path, commit + ":" + ref,
            ]
            _ = try GitInspection().runBounded(process)
            XCTAssertEqual(process.terminationStatus, 0)
        }

        var refs: String {
            get throws {
                let bytes = try GitInspection().run(
                    ["for-each-ref", "--format=%(objectname) %(refname)"], in: destination)
                return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .newlines)
            }
        }

        private var hook: URL { destination.appendingPathComponent("hooks/pre-receive") }

        func denyPush() throws {
            // Record the actual ref transaction so a client-side failure cannot pass as a denial.
            let script = "#!/bin/sh\ncat > denied-update\nexit 1\n"
            try FileManager.default.createDirectory(
                at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(script.utf8).write(to: hook)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
        }

        func allowAfterDenial(from parent: String?, to commit: String) throws {
            let receipt = try String(contentsOf: destination.appendingPathComponent("denied-update"), encoding: .utf8)
            let old = parent ?? String(repeating: "0", count: commit.utf8.count)
            XCTAssertEqual(receipt, "\(old) \(commit) \(ref)\n")
            XCTAssertEqual(try refs, parent.map { $0 + " " + ref } ?? "")
            try FileManager.default.removeItem(at: hook)
        }

        func send(_ draft: PullUpdatePreview, _ sha: String) throws {
            try PullUpdateGit.send(draft, commit: sha, cli: URL(fileURLWithPath: "/opt/homebrew/bin/gh")) { process in
                var args = try XCTUnwrap(process.arguments)
                XCTAssertEqual(args.last, sha + ":" + ref)
                XCTAssertFalse(args.contains { $0.contains("force") })
                XCTAssertEqual(args[args.count - 2], "https://github.com/editor/docs.git")
                XCTAssertEqual(process.environment?["GIT_ALLOW_PROTOCOL"], "https")
                XCTAssertNotEqual(process.currentDirectoryURL, draft.root)
                process.environment?["GIT_ALLOW_PROTOCOL"] = "file"
                args[args.count - 2] = destination.path
                process.arguments = args
                _ = try GitInspection().runBounded(process)
            }
        }
    }
#endif
