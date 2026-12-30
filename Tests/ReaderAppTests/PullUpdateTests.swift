#if !APP_STORE
    import AppKit
    import XCTest
    @testable import ReaderApp

    final class PullUpdateTests: XCTestCase {
        private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        private var file: URL { root.appendingPathComponent("Guide [1].md") }
        private var second: URL { root.appendingPathComponent("docs/Guide [1].md") }
        private var later: URL { root.appendingPathComponent("Later.md") }
        private var head = ""
        private let before = "# Rollback\r\n\r\nWait.\r\n"
        private let after = "# Rollback 🦊\r\n\r\nAct **now**.\r\n"
        private let summary = "Clarify the rollback rule"

        @discardableResult
        private func git(_ args: String...) throws -> String {
            let data = try GitInspection().run(
                ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid"] + args, in: root)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }

        override func setUpWithError() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try git("init", "-q", "-b", "docs/topic")
            try git("remote", "add", "origin", "git@github.com:editor/docs.git")
            try Data(before.utf8).write(to: file)
            try Data("other".utf8).write(to: root.appendingPathComponent("Other.md"))
            try FileManager.default.createDirectory(
                at: second.deletingLastPathComponent(), withIntermediateDirectories: false)
            try Data("nested".utf8).write(to: second)
            try Data("later".utf8).write(to: later)
            try Data("code".utf8).write(to: root.appendingPathComponent("code.swift"))
            try git("add", ".")
            try git("commit", "-qm", "Start")
            head = try git("rev-parse", "HEAD")
            try git("update-ref", "refs/remotes/origin/docs/topic", head)
            try Data(after.utf8).write(to: file)
        }
        override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

        func testSigningAndHookPoliciesInCustomXDGAndRepositoryIncludesBlockPublishing() throws {
            let home = root.appendingPathComponent(".home")
            let user = GitUserSettings(home: home, xdg: home.appendingPathComponent("custom"))
            try FileManager.default.createDirectory(at: user.directory, withIntermediateDirectories: true)
            let local = PullUpdateGit(root: root)
            let policy = user.directory.appendingPathComponent("policy")
            let config = user.directory.appendingPathComponent("config")
            try Data("[include]\npath = policy\n".utf8).write(to: config)
            for setting in ["[commit]\ngpgSign = true", "[push]\ngpgSign = if-asked", "[core]\nhooksPath = hooks"] {
                try Data(setting.utf8).write(to: policy)
                XCTAssertThrowsError(try local.metadata(user: user)) {
                    XCTAssertEqual($0 as? PullUpdateError, .unsafeCheckout)
                }
            }
            try Data("[commit]\ngpgSign = false\n".utf8).write(to: policy)
            _ = try local.metadata(user: user)
            try git("config", "include.path", policy.path)
            XCTAssertThrowsError(try local.metadata(user: user)) {
                XCTAssertEqual($0 as? PullUpdateError, .unsafeCheckout)
            }
        }

        private final class Remote: @unchecked Sendable {
            var head: String
            var login = "alice"
            var source = "editor/docs"
            var state = "open"
            var offline = false
            var malformed = false
            var attempts = 0
            var delayedPullHeads: [String] = []

            init(_ head: String) { self.head = head }

            func client(_ root: URL) -> GitHubReviewClient {
                GitHubReviewClient(root: root) { [self] command in
                    switch command {
                    case .git(let args): return try GitInspection().run(args, in: root)
                    case .api(let path, let input):
                        XCTAssertNil(input)
                        if offline { throw GitHubReviewError.offline }
                        if malformed { return Data("{".utf8) }
                        if path == "user" { return Data("{\"login\":\"\(login)\",\"id\":42}".utf8) }
                        if path == "repos/editor/docs/git/ref/heads/docs/topic" {
                            return try gitHubBranchResponse("docs/topic", head)
                        }
                        let reported = delayedPullHeads.isEmpty ? head : delayedPullHeads.removeFirst()
                        let data = """
                            {"number":5,"title":"Rollback","state":"\(state)","user":{"login":"alice"},
                            "head":{"ref":"docs/topic","sha":"\(reported)","repo":{"full_name":"\(source)"}},
                            "base":{"ref":"main","sha":"\(String(repeating:"c",count:40))","repo":{"full_name":"editor/docs"}}}
                            """
                        return Data((path.contains("state=open") ? "[\(data)]" : data).utf8)
                    }
                }
            }
        }

        func testReviewerCannotPrepareUpdatesEvenOnTheSameBranch() async throws {
            let remote = Remote(head)
            remote.login = "bob"
            do {
                _ = try await remote.client(root).prepareUpdate(file: file)
                XCTFail("Prepared an update for someone else’s pull request")
            } catch PullUpdateError.authorRequired {}
            XCTAssertEqual(try git("rev-parse", "HEAD"), head)
        }

        func testLinkedNewFileIsOptionalAndRecoversAfterRejectedPush() async throws {
            let added = root.appendingPathComponent("Return terms.md")
            let unrelated = root.appendingPathComponent("Personal.md")
            try Data("Return terms".utf8).write(to: added)
            try Data("Not for review".utf8).write(to: unrelated)
            let source = """
                `[Literal](../Personal.md)`
                [Remote](https://example.invalid/Personal.md)
                [Return policy](../Return%20terms.md#timing)
                """
            try Data(source.utf8).write(to: second)
            let remote = Remote(head)
            let client = remote.client(root)
            let newOnly = try await client.prepareUpdate(file: added)
            XCTAssertTrue(newOnly.selection.isEmpty)
            var draft = try await client.prepareUpdate(file: second)
            XCTAssertEqual(draft.selectedFiles.map(\.path), ["docs/Guide [1].md"])
            let links = PullLinkedFiles(draft)
            let index = try XCTUnwrap(links.missing(in: draft))
            XCTAssertEqual(draft.files[index].path, "Return terms.md")
            XCTAssertThrowsError(try draft.selectOnly([root.appendingPathComponent("absent.md")]))
            try draft.selectOnly([second, added])
            XCTAssertNil(links.missing(in: draft))
            let outcome = try await client.publishUpdate(draft, message: summary, retry: nil) { _, _ in
                throw GitInspectionError.failed
            }
            let sha = try git("rev-parse", "HEAD")
            XCTAssertEqual(outcome, .committed(sha))
            let reopened = try await remote.client(root).prepareUpdate(file: second)
            XCTAssertEqual(reopened.pendingCommit, sha)
            XCTAssertEqual(Set(reopened.selectedFiles.map(\.path)), ["Return terms.md", "docs/Guide [1].md"])
            XCTAssertEqual(try git("show", "HEAD:Return terms.md"), "Return terms")
            XCTAssertEqual(try git("show", "HEAD:docs/Guide [1].md"), source)
            XCTAssertThrowsError(try git("show", "HEAD:Personal.md"))
            let result = try await client.publishUpdate(reopened, message: summary, retry: sha) { _, tip in
                remote.head = tip
            }
            XCTAssertEqual(result, .pushed(sha))
            XCTAssertEqual(try git("rev-parse", "HEAD^"), head)
        }

        func testRealPushOfTwoSelectedFilesKeepsUncheckedAndStagedWork() async throws {
            try Data("include this too".utf8).write(to: second)
            try Data("keep for later".utf8).write(to: later)
            try Data("untracked".utf8).write(to: root.appendingPathComponent("New.md"))
            try Data("local code".utf8).write(to: root.appendingPathComponent("code.swift"))
            let other = root.appendingPathComponent("Other.md")
            try Data("staged".utf8).write(to: other)
            try git("add", "Other.md")
            try Data("unstaged".utf8).write(to: other)
            try git("config", "author.email", "override@example.invalid")
            try git("config", "committer.name", "Override")
            try git("config", "remote.origin.pushurl", "https://untrusted.invalid/elsewhere")
            try git("config", "url.https://untrusted.invalid/.insteadOf", "https://github.com/")
            let receiver = try PullPushFixture(root: root, branch: "docs/topic")
            let remote = Remote(head)
            let client = remote.client(root)
            var preview = try await client.prepareUpdate(file: file)
            XCTAssertEqual(preview.files.map(\.path), ["Guide [1].md", "Later.md", "docs/Guide [1].md", "New.md"])
            XCTAssertEqual(preview.selection, [0])
            XCTAssertEqual(preview.selectedFiles.first?.original, before)
            XCTAssertEqual(preview.selectedFiles.first?.current, after)
            XCTAssertEqual(preview.email, "42+alice@users.noreply.github.com")
            XCTAssertEqual(try git("rev-parse", "HEAD"), head)
            preview.selection.insert(2)
            XCTAssertEqual(preview.message, pullRequestString("updateMultiple"))
            // An unselected file can change again while the sheet is open.
            try Data("further local edits".utf8).write(to: later)
            let push: @Sendable (PullUpdatePreview, String) throws -> Void = { draft, sha in
                try receiver.send(draft, sha)
                remote.head = sha
            }
            // The branch disappears after the API check. Never recreate it, even on an empty remote.
            let blocked = try await client.publishUpdate(preview, message: summary, retry: nil, push: push)
            let sha = try git("rev-parse", "HEAD")
            XCTAssertNotEqual(sha, head)
            XCTAssertEqual(blocked, .committed(sha))
            XCTAssertTrue(try receiver.refs.isEmpty)
            try receiver.seed(head)
            let reopened = try await client.prepareUpdate(file: later)
            XCTAssertEqual(reopened.pendingCommit, sha)
            XCTAssertEqual(reopened.selectedFiles.map(\.path), ["Guide [1].md", "docs/Guide [1].md"])
            XCTAssertEqual(reopened.message, summary)
            var incomplete = reopened
            incomplete.selection.remove(0)
            do {
                _ = try await client.publishUpdate(incomplete, message: summary, retry: sha) { _, _ in
                    XCTFail("Partial retry")
                }
                XCTFail("Accepted an incomplete retry")
            } catch PullUpdateError.checkoutRequired {}
            let result = try await client.publishUpdate(reopened, message: summary, retry: sha, push: push)
            XCTAssertEqual(result, .pushed(sha))
            XCTAssertEqual(try git("rev-parse", "HEAD^"), head)
            XCTAssertEqual(try receiver.refs, sha + " refs/heads/docs/topic")
            XCTAssertEqual(try git("rev-parse", "refs/remotes/origin/docs/topic"), sha)
            XCTAssertEqual(try git("show", "-s", "--format=%s", sha), summary)
            XCTAssertEqual(try git("show", "HEAD:Other.md"), "other")
            XCTAssertEqual(try git("show", "HEAD:docs/Guide [1].md"), "include this too")
            XCTAssertEqual(try git("show", "HEAD:Later.md"), "later")
            XCTAssertEqual(try git("show", "HEAD:code.swift"), "code")
            XCTAssertEqual(
                try git("diff-tree", "--no-commit-id", "--name-only", "-r", head, sha),
                "Guide [1].md\ndocs/Guide [1].md")
            XCTAssertEqual(try Data(contentsOf: later), Data("further local edits".utf8))
            XCTAssertEqual(try git("show", ":Other.md"), "staged")
            XCTAssertEqual(try Data(contentsOf: other), Data("unstaged".utf8))
            XCTAssertEqual(
                try GitInspection().run(["show", "HEAD:" + file.lastPathComponent], in: root), Data(after.utf8))
            XCTAssertEqual(try git("diff", "--cached", "--name-only"), "Other.md")
            XCTAssertEqual(try git("diff", "--name-only"), "Later.md\nOther.md\ncode.swift")
            let remaining = try await client.prepareUpdate(file: file)
            XCTAssertEqual(remaining.files.map(\.path), ["Later.md", "New.md"])
            XCTAssertTrue(remaining.selection.isEmpty)
        }

        func testAnyStaleSelectionStopsTheWholeCommit() async throws {
            try Data("second".utf8).write(to: second)
            let client = Remote(head).client(root)
            var preview = try await client.prepareUpdate(file: later)
            XCTAssertEqual(preview.files.count, 2)
            XCTAssertTrue(preview.selection.isEmpty)
            func reject(_ expected: PullUpdateError) async throws {
                let index = try Data(contentsOf: root.appendingPathComponent(".git/index"))
                do {
                    _ = try await client.publishUpdate(preview, message: summary, retry: nil) { _, _ in
                        XCTFail("Pushed")
                    }
                    XCTFail("Committed a stale selection")
                } catch let error as PullUpdateError { XCTAssertEqual(error, expected) }
                XCTAssertEqual(try git("rev-parse", "HEAD"), head)
                XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(".git/index")), index)
            }
            try await reject(.selectFiles)
            preview.selection = IndexSet(preview.files.indices)
            try Data("second revised".utf8).write(to: second)
            try await reject(.updateChanged)
            try git("--literal-pathspecs", "add", "--", "docs/Guide [1].md")
            try Data("second".utf8).write(to: second)
            try await reject(.stagedFile)
            XCTAssertEqual(try git("show", ":docs/Guide [1].md"), "second revised")
        }

        func testOmittingActiveFileCommitsOnlyCheckedSibling() async throws {
            try Data("second".utf8).write(to: second)
            let remote = Remote(head)
            let client = remote.client(root)
            var preview = try await client.prepareUpdate(file: file)
            preview.selection = [1]
            let result = try await client.publishUpdate(preview, message: summary, retry: nil) { _, sha in
                remote.head = sha
            }
            XCTAssertEqual(result, .pushed(remote.head))
            XCTAssertEqual(
                try git("diff-tree", "--no-commit-id", "--name-only", "-r", head, remote.head), "docs/Guide [1].md")
            XCTAssertEqual(try git("diff", "--name-only"), file.lastPathComponent)
            XCTAssertEqual(try Data(contentsOf: file), Data(after.utf8))
        }

        func testIndexBatchesPreserveExactSelectionAndNeverRunCleanFilters() async throws {
            let paths = (0..<65).map { "docs/Section-\($0).md" }
            for path in paths { try Data("old".utf8).write(to: root.appendingPathComponent(path)) }
            try git("add", "docs")
            try git("commit", "-qm", "Add chapters")
            head = try git("rev-parse", "HEAD")
            try Data("Later.md filter=external".utf8).write(to: root.appendingPathComponent(".gitattributes"))
            try git("config", "filter.external.clean", "touch filter-ran && cat")
            try Data("private draft".utf8).write(to: later)
            for path in paths { try Data(path.utf8).write(to: root.appendingPathComponent(path)) }
            let remote = Remote(head)
            let client = remote.client(root)
            var preview = try await client.prepareUpdate(file: file)
            XCTAssertEqual(Set(preview.files.map(\.path)), Set(paths + [file.lastPathComponent]))
            preview.selection = IndexSet(preview.files.indices)
            preview.selection.remove(0)
            let result = try await client.publishUpdate(preview, message: summary, retry: nil) { _, sha in
                remote.head = sha
            }
            XCTAssertEqual(result, .pushed(remote.head))
            let changed = try git("diff-tree", "--no-commit-id", "--name-only", "-r", head, remote.head)
            XCTAssertEqual(Set(changed.components(separatedBy: "\n")), Set(paths))
            XCTAssertEqual(try git("show", "HEAD:Later.md"), "later")
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("filter-ran").path))
        }

        func testReviewingManyFilesReadsOriginalsTogetherAndReportsAnUnreadableOne() async throws {
            let paths = (0..<20).map { "docs/Section-\($0).md" }
            for path in paths { try Data("old \(path)".utf8).write(to: root.appendingPathComponent(path)) }
            try Data([0xff, 0xfe]).write(to: later)
            try git("add", ".")
            try git("commit", "-qm", "Add chapters")
            head = try git("rev-parse", "HEAD")
            for path in paths { try Data("new \(path)".utf8).write(to: root.appendingPathComponent(path)) }
            try Data("readable now".utf8).write(to: later)
            let counted = try CountingGit(in: root)
            let local = PullUpdateGit(root: root, git: counted.git)
            let files = try local.reviewFiles(at: head, pending: nil, active: paths[0], saved: nil)
            XCTAssertEqual(Set(files.map(\.path)), Set(paths))
            for file in files {
                XCTAssertEqual(file.original, "old " + file.path)
                XCTAssertEqual(file.current, "new " + file.path)
            }
            // Two batch calls, plus one attempt at the file that is not text.
            XCTAssertEqual(try counted.launches("cat-file"), 3)
        }

        func testMalformedReadsAndResetAfterAcceptedPushNeverReplayTheWrite() async throws {
            let remote = Remote(head)
            let client = remote.client(root)
            remote.malformed = true
            do {
                _ = try await client.prepareUpdate(file: file)
                XCTFail("Accepted unreadable pull list")
            } catch GitHubReviewError.cannotRead {}
            remote.malformed = false
            let preview = try await client.prepareUpdate(file: file)
            remote.malformed = true
            do {
                _ = try await client.publishUpdate(preview, message: summary, retry: nil) { _, _ in
                    XCTFail("Pushed without checking GitHub")
                }
                XCTFail("Accepted unreadable preflight")
            } catch GitHubReviewError.cannotRead {}
            XCTAssertEqual(try git("rev-parse", "HEAD"), head)
            remote.malformed = false
            let sent = try await client.publishUpdate(preview, message: summary, retry: nil) { _, sha in
                remote.head = sha
                remote.malformed = true
            }
            let commit = try git("rev-parse", "HEAD")
            XCTAssertEqual(sent, .uncertain(commit))
            let unreadable = try await client.publishUpdate(preview, message: summary, retry: commit) { _, _ in
                XCTFail("Retried during read failure")
            }
            XCTAssertEqual(unreadable, .uncertain(commit))
            remote.malformed = false
            remote.head = head
            let reopened = remote.client(root)
            let pending = try await reopened.prepareUpdate(file: file)
            XCTAssertEqual(pending.pendingCommit, commit)
            let reset = try await reopened.publishUpdate(pending, message: summary, retry: commit) { _, _ in
                XCTFail("Advanced a reset branch")
            }
            XCTAssertEqual(reset, .uncertain(commit))
            XCTAssertEqual(try git("rev-parse", "refs/remotes/origin/docs/topic"), head)
            XCTAssertEqual(try git("rev-parse", "HEAD"), commit)
        }

        func testPostPushWaitsForPullToCatchUpWithoutWritingAgain() async throws {
            let remote = Remote(head)
            let client = remote.client(root)
            let preview = try await client.prepareUpdate(file: file)
            let result = try await client.publishUpdate(preview, message: summary, retry: nil) { draft, sha in
                remote.attempts += 1
                remote.delayedPullHeads = [draft.head]
                remote.head = sha
            }
            XCTAssertEqual(result, .pushed(remote.head))
            XCTAssertEqual(remote.attempts, 1)
            XCTAssertEqual(try git("rev-parse", "refs/remotes/origin/docs/topic"), remote.head)
            XCTAssertEqual(try git("rev-parse", "HEAD^"), head)
        }

        func testNextConfirmedPushRepairsTrackingAfterLostAcknowledgement() async throws {
            let remote = Remote(head)
            let client = remote.client(root)
            let first = try await client.prepareUpdate(file: file)
            let result = try await client.publishUpdate(first, message: summary, retry: nil) { _, sha in
                remote.head = sha
                remote.offline = true
            }
            let ref = "refs/remotes/origin/docs/topic"
            XCTAssertEqual(result, .uncertain(remote.head))
            XCTAssertEqual(try git("rev-parse", ref), head)
            remote.offline = false
            try Data("Next edit".utf8).write(to: file)
            let next = try await client.prepareUpdate(file: file)
            let sent = try await client.publishUpdate(next, message: summary, retry: nil) { _, sha in
                remote.head = sha
            }
            XCTAssertEqual(sent, .pushed(remote.head))
            XCTAssertEqual(try git("rev-parse", ref), remote.head)

            // Simulate a fetch racing the final tracking update.
            let local = PullUpdateGit(root: root)
            try git("update-ref", ref, head)
            let expected = try XCTUnwrap(local.trackingTip(next))
            try git("update-ref", ref, next.head)
            local.recordPush(next, commit: remote.head, replacing: expected)
            XCTAssertEqual(try git("rev-parse", ref), next.head)
        }

        func testPostPushDoesNotWaitPastAnUnrelatedPullRevision() async throws {
            let remote = Remote(head)
            let client = remote.client(root)
            let preview = try await client.prepareUpdate(file: file)
            let result = try await client.publishUpdate(preview, message: summary, retry: nil) { _, sha in
                remote.delayedPullHeads = [String(repeating: "d", count: 40)]
                remote.head = sha
            }
            XCTAssertEqual(result, .uncertain(remote.head))
            XCTAssertEqual(try git("rev-parse", "refs/remotes/origin/docs/topic"), head)
        }

        func testPushRetrySurvivesReopeningAndLostAcknowledgement() async throws {
            let remote = Remote(head)
            let client = remote.client(root)
            let preview = try await client.prepareUpdate(file: file)
            let receiver = try PullPushFixture(root: root, branch: "docs/topic", seed: head)
            try receiver.denyPush()
            let rejected = try await client.publishUpdate(preview, message: summary, retry: nil) { draft, sha in
                remote.attempts += 1
                try receiver.send(draft, sha)
            }
            let committed = try git("rev-parse", "HEAD")
            XCTAssertEqual(rejected, .committed(committed))
            XCTAssertNotEqual(committed, head)
            XCTAssertEqual(try git("rev-parse", "refs/remotes/origin/docs/topic"), head)
            try receiver.allowAfterDenial(from: head, to: committed)
            let reopened = try await client.prepareUpdate(file: file)
            XCTAssertEqual(reopened.pendingCommit, committed)
            XCTAssertEqual(reopened.message, summary)
            let uncertain = try await client.publishUpdate(reopened, message: summary, retry: committed) { draft, id in
                remote.attempts += 1
                try receiver.send(draft, id)
                remote.head = id
                remote.offline = true
                throw GitHubReviewError.uncertain
            }
            XCTAssertEqual(uncertain, .uncertain(committed))
            XCTAssertEqual(try receiver.refs, committed + " refs/heads/docs/topic")
            XCTAssertEqual(try git("rev-parse", "refs/remotes/origin/docs/topic"), head)
            let offline = try await client.publishUpdate(reopened, message: summary, retry: committed) { _, _ in
                XCTFail("Pushed without checking GitHub")
            }
            XCTAssertEqual(offline, .uncertain(committed))
            remote.offline = false
            remote.delayedPullHeads = [String(repeating: "f", count: 40)]
            do {
                _ = try await client.publishUpdate(reopened, message: summary, retry: committed) { _, _ in
                    XCTFail("Pushed to a changed pull request")
                }
                XCTFail("Followed a different revision")
            } catch PullUpdateError.updateChanged {}
            remote.delayedPullHeads = Array(repeating: head, count: 4)
            let waiting = try await client.publishUpdate(reopened, message: summary, retry: committed) { _, _ in
                XCTFail("Retried a push while the PR was catching up")
            }
            XCTAssertEqual(waiting, .uncertain(committed))
            XCTAssertEqual(try git("rev-parse", "refs/remotes/origin/docs/topic"), head)
            remote.head = head
            let reset = try await client.publishUpdate(reopened, message: summary, retry: committed) { _, _ in
                XCTFail("Ignored earlier evidence that GitHub received the commit")
            }
            XCTAssertEqual(reset, .uncertain(committed))
            remote.head = committed
            remote.delayedPullHeads = [head]
            let result = try await client.publishUpdate(reopened, message: summary, retry: committed) { _, _ in
                XCTFail("Repeated an accepted push")
            }
            XCTAssertEqual(result, .pushed(committed))
            XCTAssertEqual(try git("rev-parse", "refs/remotes/origin/docs/topic"), committed)
            XCTAssertEqual(remote.attempts, 2)
            XCTAssertEqual(try git("rev-parse", "HEAD"), committed)
            XCTAssertEqual(try git("rev-parse", "HEAD^"), head)
        }

        func testRefusesStaleBranchAccountFileAndStagedTarget() async throws {
            let remote = Remote(head)
            let client = remote.client(root)
            let preview = try await client.prepareUpdate(file: file)
            func rejected() async throws {
                do {
                    _ = try await client.publishUpdate(preview, message: summary, retry: nil) { _, _ in
                        XCTFail("Unexpected push")
                    }
                    XCTFail("Unexpected commit")
                } catch {}
                XCTAssertEqual(try git("rev-parse", "HEAD"), head)
            }
            remote.login = "bob"
            try await rejected()
            remote.login = "alice"
            remote.source = "fork/docs"
            try await rejected()
            remote.source = "editor/docs"
            remote.head = String(repeating: "d", count: 40)
            try await rejected()
            remote.head = head
            try git("switch", "-qc", "other")
            try await rejected()
            try git("switch", "-q", "docs/topic")
            try Data("Different".utf8).write(to: file)
            try await rejected()
            try git("--literal-pathspecs", "add", "--", file.lastPathComponent)
            try Data(after.utf8).write(to: file)
            try await rejected()
            XCTAssertEqual(try git("show", ":" + file.lastPathComponent), "Different")
        }

        func testRefusesInProgressGitPolicyAndExistingIndexLock() async throws {
            let remote = Remote(head)
            let client = remote.client(root)
            let preview = try await client.prepareUpdate(file: file)
            for marker in ["MERGE_HEAD", "index.lock"] {
                let path = root.appendingPathComponent(".git/" + marker)
                try Data(head.utf8).write(to: path)
                do {
                    _ = try await client.publishUpdate(preview, message: summary, retry: nil) { _, _ in
                        XCTFail("Unsafe checkout")
                    }
                    XCTFail("Unexpected commit")
                } catch {}
                XCTAssertEqual(try Data(contentsOf: path), Data(head.utf8))
                try FileManager.default.removeItem(at: path)
                XCTAssertEqual(try git("rev-parse", "HEAD"), head)
            }
            try git("config", "commit.gpgSign", "true")
            do {
                _ = try await client.prepareUpdate(file: file)
                XCTFail("Signing policy")
            } catch PullUpdateError.unsafeCheckout {}
        }

        @MainActor func testReloadForReviewRequiresExplicitChoiceAndRechecksTheSavedEditor() async throws {
            _ = NSApplication.shared
            try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a logged-in macOS desktop.")
            let owner = try ReaderWindow(root: root, document: file)
            let sessions = WritingSessions()
            owner.writingSessions = sessions
            defer { owner.close() }
            let window = try XCTUnwrap(owner.window)
            owner.showWindow(nil)
            for _ in 0..<300 where !owner.canReviewGitHub { try await Task.sleep(for: .milliseconds(20)) }
            let writer = try sessions.show(MarkdownDraft(contentsOf: file), owner: owner)
            let review = try XCTUnwrap(
                PullPublicationReview(
                    owner: owner, action: .update, topic: nil, comments: nil, client: Remote(head).client(root)))
            let external = Data("# Rollback\r\n\r\nAsk the supervisor.\r\n".utf8)
            try Data("# Earlier text".utf8).write(to: file)
            review.begin()
            let sheet = try XCTUnwrap(window.attachedSheet)
            defer { window.endSheet(sheet) }
            let content = try XCTUnwrap(sheet.contentView)
            func buttons(_ view: NSView) -> [NSButton] {
                if let button = view as? NSButton { return [button] }
                return view.subviews.flatMap { buttons($0) }
            }
            func waitForButton(_ title: String) async throws -> NSButton {
                for _ in 0..<300 {
                    if let button = buttons(content).first(where: {
                        !$0.isHiddenOrHasHiddenAncestor && $0.title == title && $0.isEnabled
                    }) {
                        return button
                    }
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTFail("Missing enabled button \(title) in \(buttons(content).map(\.title))")
                throw PullUpdateError.updateChanged
            }
            let reload = try await waitForButton(pullUpdateString("reloadReview"))
            XCTAssertEqual(writer.draft.savedBytes, Data(after.utf8))
            try external.write(to: file)
            reload.performClick(nil)
            let current = try await waitForButton(pullUpdateString("reloadReview"))
            XCTAssertEqual(writer.draft.savedBytes, Data(after.utf8))
            current.performClick(nil)
            _ = try await waitForButton(pullUpdateString("publish"))
            XCTAssertEqual(writer.draft.savedBytes, external)
            XCTAssertEqual(writer.editor.string, "# Rollback\n\nAsk the supervisor.\n")
            XCTAssertFalse(writer.hasChanges)
            XCTAssertEqual(try git("rev-parse", "HEAD"), head)
            XCTAssertEqual(try Data(contentsOf: file), external)
        }

        func testPinnedCommentRequiresExactSavedFileAndSource() async throws {
            let remote = Remote(head)
            let client = remote.client(root)
            let pulls = try await client.openPulls(in: "editor/docs")
            let pull = try XCTUnwrap(pulls.first)
            let draft = try await client.prepareUpdate(file: file, preferred: pull, saved: Data(after.utf8))
            XCTAssertEqual(draft.number, pull.number)
            do {
                _ = try await client.prepareUpdate(file: file, preferred: pull, saved: Data(before.utf8))
                XCTFail("Reviewed a different saved version")
            } catch PullUpdateError.updateChanged {}
            remote.state = "closed"
            do {
                _ = try await client.prepareUpdate(file: file, preferred: pull)
                XCTFail("Prepared a closed pull request")
            } catch PullUpdateError.checkoutRequired {}
            remote.state = "open"
            try git("switch", "--detach", "-q")
            do {
                _ = try await client.prepareUpdate(file: file, preferred: pull)
                XCTFail("Prepared a detached checkout")
            } catch PullUpdateError.checkoutRequired {}
            XCTAssertEqual(try git("rev-parse", "HEAD"), head)
        }

        func testRefusesHooksAndRedirectedGitDirectory() async throws {
            let client = Remote(head).client(root)
            let marker = root.appendingPathComponent(".git")
            let hook = marker.appendingPathComponent("hooks/pre-commit")
            try FileManager.default.createDirectory(
                at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
            XCTAssertTrue(
                FileManager.default.createFile(
                    atPath: hook.path, contents: Data("#!/bin/sh\nexit 1\n".utf8),
                    attributes: [.posixPermissions: 0o700]))
            do {
                _ = try await client.prepareUpdate(file: file)
                XCTFail("Bypassed a commit hook")
            } catch PullUpdateError.unsafeCheckout {}
            try FileManager.default.removeItem(at: hook)
            let redirected = root.appendingPathComponent("redirected")
            try FileManager.default.moveItem(at: marker, to: redirected)
            try Data(("gitdir: " + redirected.path + "\n").utf8).write(to: marker)
            do {
                _ = try await client.prepareUpdate(file: file)
                XCTFail("Followed a redirected .git file")
            } catch PullUpdateError.unsafeCheckout {}
        }
    }
#endif
