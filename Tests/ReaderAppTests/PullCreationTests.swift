#if !APP_STORE
    import XCTest
    @testable import ReaderApp

    final class PullCreationTests: XCTestCase {
        private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        private let details = PullCreationDetails(branch: "docs/setup", title: "Setup", body: "Read **this**.")
        private let addition = "# Next 🦊\r\n"
        private let summary = "Document setup"
        private var base = ""
        private var file: URL { root.appendingPathComponent("New [1].md") }

        @discardableResult
        private func git(_ args: String...) throws -> String {
            let data = try GitInspection().run(
                ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid"] + args, in: root)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }

        private func write(_ value: String, _ path: String) throws {
            try Data(value.utf8).write(to: root.appendingPathComponent(path))
        }

        override func setUpWithError() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try git("init", "-q", "-b", "main")
            try git("remote", "add", "origin", "git@github.com:editor/docs.git")
            for path in ["Guide.md", "Other.md", "Later.md", ".private.md"] { try write("before", path) }
            try git("add", ".")
            try git("commit", "-qm", "Start")
            base = try git("rev-parse", "HEAD")
            try Data(addition.utf8).write(to: file)
        }

        override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

        private final class Remote: @unchecked Sendable {
            var base: String
            var head: String?
            var login = "alice"
            var posts = 0
            var pushCount = 0
            var accepted = false
            var reject = false
            var loseResponse = false
            var malformed = false
            var matchingRefs: Data?

            init(_ base: String) { self.base = base }

            func client(_ root: URL) -> GitHubReviewClient {
                GitHubReviewClient(root: root) { [self] command in
                    switch command {
                    case .git(let args): return try GitInspection().run(args, in: root)
                    case .api(let path, let input):
                        let pull = """
                            {"number":15,"title":"Setup","state":"open",
                            "head":{"ref":"docs/setup","sha":"\(head ?? "")","repo":{"full_name":"editor/docs"}},
                            "base":{"ref":"main","sha":"\(base)","repo":{"full_name":"editor/docs"}}}
                            """
                        switch path {
                        case "user": return Data("{\"login\":\"\(login)\",\"id\":42}".utf8)
                        case "repos/editor/docs/git/ref/heads/main":
                            return try gitHubBranchResponse("main", base)
                        case "repos/editor/docs/git/matching-refs/heads/docs":
                            if let matchingRefs { return matchingRefs }
                            if malformed { return Data("[".utf8) }
                            guard let head else { return Data("[]".utf8) }
                            return try gitHubBranchResponse("docs/setup", head, list: true)
                        case "repos/editor/docs/pulls?state=all&head=editor:docs/setup&per_page=100&page=1":
                            return Data((accepted ? "[\(pull)]" : "[]").utf8)
                        case "repos/editor/docs/pulls":
                            let fields = try JSONSerialization.jsonObject(with: XCTUnwrap(input)) as? [String: String]
                            XCTAssertEqual(
                                fields,
                                ["base": "main", "head": "docs/setup", "title": "Setup", "body": "Read **this**."])
                            posts += 1
                            if reject {
                                let denied = Data("HTTP/2.0 403 Forbidden\r\n\r\n{}".utf8)
                                return try GitHubReviewClient.postResponse(denied, exitStatus: 1)
                            }
                            accepted = true
                            if loseResponse { throw GitHubReviewError.uncertain }
                            return Data(pull.utf8)
                        default:
                            XCTFail(path)
                            throw GitHubReviewError.cannotRead
                        }
                    }
                }
            }
        }

        func testMixedSelectionCreatesOneBranchAndRecoversLostPRResponse() async throws {
            try write("changed", "Guide.md")
            try write("unchecked", "Later.md")
            try write("staged", "Other.md")
            try git("add", "Other.md")
            try write("unstaged", "Other.md")
            for name in [".private.md", ".local.md", "Ignored.md", "Other.txt", "Tool.md"] {
                try write("excluded", name)
            }
            try write("Ignored.md\n", ".gitignore")
            try write("", "Empty.md")
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("Tool.md").path)
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("Link.md"), withDestinationURL: file)
            let receiver = try PullPushFixture(root: root, branch: details.branch)
            let remote = Remote(base)
            remote.loseResponse = true
            let client = remote.client(root)
            var draft = try await client.prepareCreation(file: file, saved: Data(addition.utf8))
            XCTAssertEqual(draft.files.map(\.path), ["Guide.md", "Later.md", "New [1].md"])
            XCTAssertEqual(draft.selectedFiles.map(\.path), ["New [1].md"])
            XCTAssertNil(draft.selectedFiles.first?.original)
            draft.selection.insert(0)
            XCTAssertEqual(try git("branch", "--show-current"), "main")
            let result = try await client.publishCreation(draft, message: summary, details: details, retry: nil) {
                draft, sha in
                try receiver.send(draft, sha)
                remote.head = sha
            }
            let sha = try git("rev-parse", "HEAD")
            XCTAssertEqual(result, .created(sha, try XCTUnwrap(URL(string: "https://github.com/editor/docs/pull/15"))))
            XCTAssertEqual(remote.posts, 1)
            XCTAssertEqual(try git("branch", "--show-current"), details.branch)
            XCTAssertEqual(try git("rev-parse", "main"), base)
            XCTAssertEqual(try git("rev-parse", "HEAD^"), base)
            XCTAssertEqual(try receiver.refs, sha + " refs/heads/" + details.branch)
            XCTAssertEqual(try git("diff", "--name-only", "main", "HEAD"), "Guide.md\nNew [1].md")
            XCTAssertEqual(try GitInspection().run(["show", "HEAD:New [1].md"], in: root), Data(addition.utf8))
            XCTAssertEqual(try git("show", ":Other.md"), "staged")
            XCTAssertEqual(try git("diff", "--name-only"), ".private.md\nLater.md\nOther.md")
            XCTAssertEqual(try git("diff", "--cached", "--name-only"), "Other.md")
        }

        func testPushAndPRRetriesReuseTheCommitAndNeverRepush() async throws {
            let remote = Remote(base)
            let client = remote.client(root)
            var draft = try await client.prepareCreation(file: nil)
            XCTAssertTrue(draft.selection.isEmpty)
            draft.selection = [0]
            let receiver = try PullPushFixture(root: root, branch: details.branch)
            try receiver.denyPush()
            let push: @Sendable (PullUpdatePreview, String) throws -> Void = { draft, sha in
                remote.pushCount += 1
                try receiver.send(draft, sha)
                remote.head = sha
            }
            let local = try await client.publishCreation(
                draft, message: summary, details: details, retry: nil, push: push)
            let sha = try git("rev-parse", "HEAD")
            XCTAssertEqual(local, .committed(sha))
            XCTAssertEqual(remote.posts, 0)
            XCTAssertTrue(try git("for-each-ref", "refs/remotes/origin/").isEmpty)
            try receiver.allowAfterDenial(from: nil, to: sha)
            remote.reject = true
            let pushed = try await client.publishCreation(
                draft, message: summary, details: details, retry: sha, push: push)
            XCTAssertEqual(pushed, .branchPushed(sha))
            XCTAssertEqual(try receiver.refs, sha + " refs/heads/" + details.branch)
            XCTAssertEqual(try git("rev-parse", "refs/remotes/origin/" + details.branch), sha)
            XCTAssertEqual(remote.posts, 1)
            XCTAssertFalse(remote.accepted)
            remote.reject = false
            remote.head = nil
            do {
                _ = try await client.publishCreation(draft, message: summary, details: details, retry: sha, push: push)
                XCTFail("Never recreate a deleted branch")
            } catch PullUpdateError.creationChanged {}
            XCTAssertEqual(remote.posts, 1)
            remote.head = sha
            let created = try await client.publishCreation(
                draft, message: summary, details: details, retry: sha, push: push)
            XCTAssertEqual(created, .created(sha, try XCTUnwrap(URL(string: "https://github.com/editor/docs/pull/15"))))
            XCTAssertEqual(remote.pushCount, 2)
            XCTAssertEqual(remote.posts, 2)
            XCTAssertEqual(try receiver.refs, sha + " refs/heads/" + details.branch)
            XCTAssertEqual(try git("rev-parse", "HEAD"), sha)
            XCTAssertEqual(try git("rev-parse", "HEAD^"), base)
        }

        func testAcceptedPushWithUnreadableConfirmationNeverRecreatesDeletedBranch() async throws {
            let remote = Remote(base)
            let client = remote.client(root)
            let draft = try await client.prepareCreation(file: file)
            let sent = try await client.publishCreation(draft, message: summary, details: details, retry: nil) {
                _, sha in
                remote.head = sha
                remote.malformed = true
            }
            let commit = try git("rev-parse", "HEAD")
            XCTAssertEqual(sent, .uncertain(commit))
            remote.malformed = false
            remote.head = nil
            do {
                _ = try await client.publishCreation(draft, message: summary, details: details, retry: commit) { _, _ in
                    XCTFail("Recreated a deleted branch")
                }
                XCTFail("Accepted missing remote branch")
            } catch PullUpdateError.creationChanged {}
            XCTAssertEqual(remote.posts, 0)
            XCTAssertEqual(try git("rev-parse", "HEAD"), commit)
        }

        func testCollisionsAndStalePreviewsLeaveCheckoutUntouched() async throws {
            let remote = Remote(base)
            let client = remote.client(root)
            let draft = try await client.prepareCreation(file: file)
            func blocked() async throws {
                do {
                    _ = try await client.publishCreation(draft, message: summary, details: details, retry: nil) {
                        _, _ in XCTFail()
                    }
                    XCTFail("Should refuse stale or conflicting state")
                } catch is PullUpdateError {}
                XCTAssertEqual(try git("rev-parse", "HEAD"), base)
                XCTAssertEqual(try git("branch", "--show-current"), "main")
                XCTAssertEqual(remote.posts, 0)
            }
            // A malformed list must never count as proof that the new branch is available.
            remote.matchingRefs = try gitHubBranchResponse("another/branch", base, list: true)
            try await blocked()
            remote.matchingRefs = try gitHubBranchResponse("docs/other", base, type: "tree", list: true)
            try await blocked()
            remote.matchingRefs = nil
            remote.head = base
            try await blocked()
            remote.head = nil
            remote.login = "bob"
            try await blocked()
            remote.login = "alice"
            remote.base = String(repeating: "d", count: 40)
            try await blocked()
            remote.base = base
            try write("New*.md\n", ".gitignore")
            try await blocked()
            try write("", ".gitignore")
            try write("changed again", file.lastPathComponent)
            try await blocked()
            try write(addition, file.lastPathComponent)
            try git("branch", details.branch)
            try await blocked()
            XCTAssertEqual(try git("rev-parse", details.branch), base)
        }

        func testBranchAndTitleValidation() {
            for name in [
                "", "HEAD", "refs/heads/new", String(repeating: "a", count: 40), "docs..x", "bad name", "bad/",
                "docs/.lock", "a//b", "-f", "x.lock", "a\n",
            ] {
                XCTAssertFalse(PullCreationDetails.validBranch(name), name)
            }
            XCTAssertEqual(PullCreationDetails(branch: "topic", title: "  ", body: "").issue, .missingTitle)
            XCTAssertNil(PullCreationDetails(branch: "topic", title: "A useful change", body: "").issue)
            XCTAssertEqual(PullCreationDetails.contentIssue(title: "A\nB", body: ""), .invalidTitle)
            XCTAssertEqual(PullCreationDetails(branch: "topic", title: "OK", body: "\0").issue, .invalidDescription)
        }
    }
#endif
