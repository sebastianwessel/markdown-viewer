#if !APP_STORE
    import XCTest

    @testable import ReaderApp

    final class PullCheckoutTests: XCTestCase {
        private let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        private var root: URL { directory.appendingPathComponent("checkout", isDirectory: true) }
        private var remote: URL { directory.appendingPathComponent("server", isDirectory: true) }
        private var page: URL { root.appendingPathComponent("Read me.md") }
        private var base = ""
        private var head = ""
        private let branch = "docs/review"

        @discardableResult
        private func git(_ args: String..., in folder: URL? = nil) throws -> String {
            let data = try GitInspection().run(
                ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid"] + args, in: folder ?? root)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }

        override func setUpWithError() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try git("init", "-q", "-b", "main")
            try git("remote", "add", "origin", "git@github.com:editor/docs.git")
            try Data("Original".utf8).write(to: page)
            try git("add", ".")
            try git("commit", "-qm", "Start")
            base = try git("rev-parse", "HEAD")
            try git("switch", "-c", "fixture")
            try Data("# Review 🦊\r\n".utf8).write(to: page)
            try Data("Additional".utf8).write(to: root.appendingPathComponent("New.md"))
            try git("add", ".")
            try git("commit", "-qm", "Document")
            head = try git("rev-parse", "HEAD")
            try git("switch", "main")
        }

        override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

        private final class GitHub: @unchecked Sendable {
            var head: String
            var base: String
            var login = "alice"
            var repo = "editor/docs"
            var state = "open"
            var name = "docs/review"
            var number = 42

            init(_ base: String, _ head: String) {
                self.head = head
                self.base = base
            }

            var pull: GitHubReviewClient.Pull {
                .init(
                    number: number, title: "Changes", state: state,
                    head: .init(ref: name, sha: head, repo: .init(name: repo)),
                    base: .init(ref: "main", sha: base, repo: .init(name: "editor/docs")))
            }

            func client(_ root: URL) -> GitHubReviewClient {
                GitHubReviewClient(root: root) { [self] command in
                    switch command {
                    case .git(let args): return try GitInspection().run(args, in: root)
                    case .api(let path, let input):
                        XCTAssertNil(input)
                        switch path {
                        case "user": return Data("{\"login\":\"\(login)\",\"id\":42}".utf8)
                        case "repos/editor/docs/git/ref/heads/\(name)":
                            return Data("{\"object\":{\"sha\":\"\(head)\"}}".utf8)
                        case "repos/editor/docs/pulls/42":
                            let pull = """
                                {"number":\(number),"title":"Changes","state":"\(state)","user":{"login":"alice"},
                                "head":{"ref":"\(name)","sha":"\(head)","repo":{"full_name":"\(repo)"}},
                                "base":{"ref":"main","sha":"\(base)","repo":{"full_name":"editor/docs"}}}
                                """
                            return Data(pull.utf8)
                        default:
                            XCTFail(path)
                            throw GitHubReviewError.cannotRead
                        }
                    }
                }
            }
        }

        private func blocked(_ expected: PullCheckoutError, _ operation: () async throws -> Void) async throws {
            let before = try git("rev-parse", "HEAD")
            let current = try git("branch", "--show-current")
            do {
                try await operation()
                XCTFail("Expected \(expected)")
            } catch let error as PullCheckoutError {
                XCTAssertEqual(error, expected)
            }
            XCTAssertEqual(try git("branch", "--show-current"), current)
            XCTAssertEqual(try git("rev-parse", "HEAD"), before)
        }

        func testCreateThenReuseBranchAndPreparePRUpdate() async throws {
            let api = GitHub(base, head)
            let client = api.client(root)
            let preview = try await client.prepareCheckout(api.pull)
            XCTAssertNil(preview.localHead)
            XCTAssertFalse(preview.needsFetch)
            XCTAssertEqual(preview.currentBranch, "main")
            XCTAssertEqual(try git("status", "--short", "--branch"), "## main")
            try await client.checkOut(preview) { _ in XCTFail("All objects are local") }
            XCTAssertEqual(try git("rev-parse", "HEAD"), head)
            XCTAssertEqual(try git("status", "--short", "--branch"), "## docs/review")
            XCTAssertEqual(try Data(contentsOf: page), Data("# Review 🦊\r\n".utf8))
            try git("switch", "main")
            let existing = try await client.prepareCheckout(api.pull)
            XCTAssertEqual(existing.localHead, head)
            try await client.checkOut(existing)
            try Data("Updated".utf8).write(to: page)
            let current = try await client.prepareCheckout(api.pull)
            XCTAssertTrue(current.isCurrent)
            try await client.checkOut(current)
            let update = try await client.prepareUpdate(file: page, preferred: api.pull)
            XCTAssertEqual(update.head, head)
            XCTAssertEqual(update.number, 42)
            XCTAssertEqual(update.selectedFiles.map(\.current), ["Updated"])
        }

        func testFastForwardExistingAndCurrentBranchesWithoutLosingHistory() async throws {
            try git("branch", branch, base)
            let api = GitHub(base, head)
            let client = api.client(root)
            let stale = try await client.prepareCheckout(api.pull)
            XCTAssertEqual(stale.localHead, base)
            try await client.checkOut(stale)
            XCTAssertEqual(try git("rev-parse", "HEAD"), head)
            XCTAssertEqual(try git("rev-parse", "HEAD^"), base)
            api.name = "main-copy"
            try git("switch", "-c", api.name, base)
            let current = try await client.prepareCheckout(api.pull)
            XCTAssertFalse(current.isCurrent)
            try await client.checkOut(current)
            XCTAssertEqual(try git("rev-parse", "HEAD"), head)
            XCTAssertEqual(try git("rev-parse", "main"), base)
            XCTAssertEqual(try git("status", "--short"), "")
        }

        func testLocalOnlyHistoryOrOtherWorktreeIsNeverReplaced() async throws {
            try git("switch", "-c", branch)
            try git("commit", "--allow-empty", "-qm", "Local history")
            let local = try git("rev-parse", "HEAD")
            try git("switch", "main")
            let api = GitHub(base, head)
            let client = api.client(root)
            try await blocked(.checkoutDiverged) { _ = try await client.prepareCheckout(api.pull) }
            XCTAssertEqual(try git("rev-parse", branch), local)
            api.name = "fixture"
            let sibling = directory.appendingPathComponent("sibling")
            try git("worktree", "add", sibling.path, "fixture")
            try await blocked(.checkoutDiverged) { _ = try await client.prepareCheckout(api.pull) }
            XCTAssertEqual(try git("rev-parse", "HEAD", in: sibling), head)
        }

        func testDirtyStagedUntrackedAndIgnoredFilesAreRetained() async throws {
            let api = GitHub(base, head)
            let client = api.client(root)
            let preview = try await client.prepareCheckout(api.pull)
            let new = root.appendingPathComponent("New.md")
            try Data("Private".utf8).write(to: new)
            try await blocked(.checkoutDirty) { try await client.checkOut(preview) }
            try Data("New.md\n".utf8).write(to: root.appendingPathComponent(".git/info/exclude"))
            XCTAssertEqual(try git("status", "--short"), "")
            try await blocked(.checkoutDirty) { try await client.checkOut(preview) }
            XCTAssertEqual(try Data(contentsOf: new), Data("Private".utf8))
            try FileManager.default.removeItem(at: new)
            try Data("Saved".utf8).write(to: page)
            try await blocked(.checkoutDirty) { try await client.checkOut(preview) }
            try git("add", ".")
            try await blocked(.checkoutDirty) { try await client.checkOut(preview) }
            XCTAssertEqual(try git("show", ":Read me.md"), "Saved")
        }

        func testRequiresUnchangedAccountLocalAndRemoteRefsAndOpenRequest() async throws {
            let api = GitHub(base, head)
            let client = api.client(root)
            let preview = try await client.prepareCheckout(api.pull)
            api.login = "bob"
            try await blocked(.checkoutChanged) { try await client.checkOut(preview) }
            api.login = "alice"
            api.head = base
            try await blocked(.checkoutChanged) { try await client.checkOut(preview) }
            api.head = head
            api.base = head
            try await blocked(.checkoutChanged) { try await client.checkOut(preview) }
            api.base = base
            api.state = "closed"
            try await blocked(.checkoutChanged) { try await client.checkOut(preview) }
            api.state = "open"
            api.repo = "fork/docs"
            try await blocked(.checkoutUnsupported) { _ = try await client.prepareCheckout(api.pull) }
            api.repo = "editor/docs"
            try git("branch", branch, head)
            try await blocked(.checkoutChanged) { try await client.checkOut(preview) }
            try git("remote", "set-url", "origin", "git@github.com:other/repo.git")
            try await blocked(.checkoutChanged) { try await client.checkOut(preview) }
        }

        func testUnsafeGitConfigurationAndLocksStopBeforeCheckout() async throws {
            let api = GitHub(base, head)
            let client = api.client(root)
            let lock = root.appendingPathComponent(".git/index.lock")
            try Data("Locked".utf8).write(to: lock)
            try await blocked(.checkoutBusy) { _ = try await client.prepareCheckout(api.pull) }
            try FileManager.default.removeItem(at: lock)
            let hook = root.appendingPathComponent(".git/hooks/post-checkout")
            try Data("#!/bin/sh\ntouch run-marker\n".utf8).write(to: hook)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
            try await blocked(.checkoutBusy) { _ = try await client.prepareCheckout(api.pull) }
            try FileManager.default.removeItem(at: hook)
            try git("config", "filter.example.smudge", "touch run-marker")
            try await blocked(.checkoutBusy) { _ = try await client.prepareCheckout(api.pull) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("run-marker").path))
            try git("config", "--unset", "filter.example.smudge")
            try git("update-index", "--assume-unchanged", "Read me.md")
            try await blocked(.checkoutBusy) { _ = try await client.prepareCheckout(api.pull) }
            try git("update-index", "--no-assume-unchanged", "Read me.md")
            try git("symbolic-ref", "refs/heads/" + branch, "refs/heads/main")
            try await blocked(.checkoutDiverged) { _ = try await client.prepareCheckout(api.pull) }
        }

        func testCancelPreflightAndRejectSubmoduleBeforeSwitching() async throws {
            let api = GitHub(base, head)
            let client = api.client(root)
            let preview = try await client.prepareCheckout(api.pull)
            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try await client.checkOut(preview)
            }
            do {
                try await cancelled.value
                XCTFail("Cancelled checkout should not switch branches")
            } catch is CancellationError {}
            XCTAssertEqual(try git("branch", "--show-current"), "main")
            try git("switch", "fixture")
            try git("update-index", "--add", "--cacheinfo", "160000," + base + ",library")
            try git("commit", "-qm", "Include a submodule")
            api.head = try git("rev-parse", "HEAD")
            try git("switch", "main")
            try await blocked(.checkoutBusy) { _ = try await client.prepareCheckout(api.pull) }
        }

        func testInspectMissingRevisionsWithStagedAndUnstagedWorkKeepsBranchAndIndex() async throws {
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: false)
            try git("init", "-b", "main", "-q", in: remote)
            let file = remote.appendingPathComponent("Page.md")
            try Data("Earlier".utf8).write(to: file)
            try git("add", ".", in: remote)
            try git("commit", "-qm", "Base", in: remote)
            let baseSHA = try git("rev-parse", "HEAD", in: remote)
            try git("switch", "-c", branch, in: remote)
            try Data("Recent".utf8).write(to: file)
            try git("commit", "-qam", "Tip", in: remote)
            let sha = try git("rev-parse", "HEAD", in: remote)
            let api = GitHub(baseSHA, sha)
            let client = api.client(root)
            try Data("Staged".utf8).write(to: page)
            try git("add", ".")
            try Data("Writing".utf8).write(to: page)
            let destination = remote
            try await client.downloadForComparison(api.pull) { download in
                try PullCheckoutGit.fetchObjects(download, cli: URL(fileURLWithPath: "/opt/homebrew/bin/gh")) {
                    process in
                    var args = try XCTUnwrap(process.arguments)
                    let index = try XCTUnwrap(args.firstIndex(of: "https://github.com/editor/docs.git"))
                    args[index] = destination.path
                    process.arguments = args
                    process.environment?["GIT_ALLOW_PROTOCOL"] = "file"
                    _ = try GitInspection().runBounded(process)
                }
            }
            try await client.requireRevisions(api.pull)
            XCTAssertEqual(try git("show", sha + ":Page.md"), "Recent")
            XCTAssertEqual(try git("branch", "--show-current"), "main")
            XCTAssertEqual(try git("rev-parse", "HEAD"), base)
            XCTAssertEqual(try git("show", ":Read me.md"), "Staged")
            XCTAssertEqual(try Data(contentsOf: page), Data("Writing".utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".git/FETCH_HEAD").path))
        }

        func testMissingObjectsFetchOnlyConfirmedRemoteAndVerifyAgain() async throws {
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: false)
            try git("init", "-b", "main", "-q", in: remote)
            let file = remote.appendingPathComponent("Page.md")
            try Data("Remote base".utf8).write(to: file)
            try git("add", ".", in: remote)
            try git("commit", "-qm", "Base", in: remote)
            let baseSHA = try git("rev-parse", "HEAD", in: remote)
            try git("switch", "-c", branch, in: remote)
            try Data("Remote tip".utf8).write(to: file)
            try git("commit", "-qam", "Tip", in: remote)
            let sha = try git("rev-parse", "HEAD", in: remote)
            let api = GitHub(baseSHA, sha)
            let client = api.client(root)
            try git("config", "url.https://untrusted.invalid/.insteadOf", "https://github.com/")
            let preview = try await client.prepareCheckout(api.pull)
            XCTAssertTrue(preview.needsFetch)
            try await blocked(.checkoutFetchFailed) {
                try await client.checkOut(preview) { _ in throw GitInspectionError.failed }
            }
            let destination = remote
            try await blocked(.checkoutChanged) {
                try await client.checkOut(preview) { draft in
                    try PullCheckoutGit.fetchObjects(draft.download, cli: URL(fileURLWithPath: "/opt/homebrew/bin/gh"))
                    {
                        process in
                        var args = try XCTUnwrap(process.arguments)
                        let index = try XCTUnwrap(args.firstIndex(of: "https://github.com/editor/docs.git"))
                        XCTAssertEqual(Array(args.suffix(2)), ["refs/heads/docs/review", "refs/heads/main"])
                        XCTAssertEqual(process.environment?["GIT_ALLOW_PROTOCOL"], "https")
                        XCTAssertNotEqual(process.currentDirectoryURL, draft.root)
                        process.environment?["GIT_ALLOW_PROTOCOL"] = "file"
                        args[index] = destination.path
                        process.arguments = args
                        _ = try GitInspection().runBounded(process)
                    }
                    api.head = baseSHA
                }
            }
            api.head = sha
            let ready = try await client.prepareCheckout(api.pull)
            XCTAssertFalse(ready.needsFetch)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".git/FETCH_HEAD").path))
            try await client.checkOut(ready)
            XCTAssertEqual(try git("show", "HEAD:Page.md"), "Remote tip")
            XCTAssertEqual(try git("show", baseSHA + ":Page.md"), "Remote base")
            XCTAssertEqual(try git("rev-parse", "main"), base)
        }
    }
#endif
