#if !APP_STORE
    import XCTest
    @testable import ReaderApp

    final class PullUpdateTopicTests: XCTestCase {
        private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        private let path = "Guide [1].md"
        private var file: URL { root.appendingPathComponent(path) }
        private let original = "# Atlas 🦊\r\nTimeout 30. Act above 2%.\r\n"
        private let saved = "# Atlas 🦊\r\nTimeout 30 seconds. Act at least 2%.\r\nUnrelated.\r\n"
        private var base = ""
        private let unit = "Specify the request timeout unit"
        private let threshold = "Include the threshold in rollback"
        private var topics: [PullUpdateTopic] {
            func edit(_ old: String, _ new: String) -> PullUpdateEdit {
                PullUpdateEdit(
                    path: path, originalRange: (original as NSString).range(of: old),
                    currentRange: (saved as NSString).range(of: new), original: old, replacement: new)
            }
            return [
                PullUpdateTopic(message: unit, edits: [edit("30", "30 seconds")]),
                PullUpdateTopic(message: threshold, edits: [edit("above", "at least")]),
            ]
        }

        @discardableResult
        private func git(_ args: String...) throws -> String {
            let bytes = try GitInspection().run(
                ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid"] + args, in: root)
            return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .newlines)
        }

        override func setUpWithError() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try git("init", "-q", "-b", "main")
            try git("remote", "add", "origin", "git@github.com:editor/docs.git")
            try Data(original.utf8).write(to: file)
            let other = root.appendingPathComponent("Other.md")
            try Data("other".utf8).write(to: other)
            try git("add", ".")
            try git("commit", "-qm", "Start")
            base = try git("rev-parse", "HEAD")
            try Data(saved.utf8).write(to: file)
            try Data("staged".utf8).write(to: other)
            try git("add", "Other.md")
        }

        override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

        /// Only GitHub API responses are simulated. Git writes use a local bare receiver.
        private final class Remote: @unchecked Sendable {
            var head: String?
            var posts = 0

            func client(_ root: URL, base: String) -> GitHubReviewClient {
                GitHubReviewClient(root: root) { [self] command in
                    switch command {
                    case .git(let args): return try GitInspection().run(args, in: root)
                    case .api(let path, let input):
                        let pull = """
                            {"number":5,"title":"Atlas","state":"open","user":{"login":"alice"},
                            "head":{"ref":"docs/topic","sha":"\(head ?? "")","repo":{"full_name":"editor/docs"}},
                            "base":{"ref":"main","sha":"\(base)","repo":{"full_name":"editor/docs"}}}
                            """
                        switch path {
                        case "user": return Data(#"{"login":"alice","id":42}"#.utf8)
                        case "repos/editor/docs/git/ref/heads/main":
                            return Data(#"{"object":{"sha":"\#(base)"}}"#.utf8)
                        case "repos/editor/docs/git/ref/heads/docs/topic":
                            return Data(#"{"object":{"sha":"\#(try XCTUnwrap(head))"}}"#.utf8)
                        case "repos/editor/docs/git/matching-refs/heads/docs":
                            guard let head else { return Data("[]".utf8) }
                            return Data(#"[{"ref":"refs/heads/docs/topic","object":{"sha":"\#(head)"}}]"#.utf8)
                        case "repos/editor/docs/pulls?state=all&head=editor:docs/topic&per_page=100&page=1":
                            return Data((posts == 0 ? "[]" : "[\(pull)]").utf8)
                        case "repos/editor/docs/pulls":
                            let post = try JSONSerialization.jsonObject(with: XCTUnwrap(input)) as? [String: String]
                            XCTAssertEqual(post?["head"], "docs/topic")
                            XCTAssertEqual(post?["base"], "main")
                            posts += 1
                            return Data(pull.utf8)
                        case "repos/editor/docs/pulls/5": return Data(pull.utf8)
                        case "repos/editor/docs/pulls?state=open&per_page=100&page=1":
                            return Data("[\(pull)]".utf8)
                        default:
                            XCTFail("Unexpected GitHub endpoint \(path)")
                            throw GitHubReviewError.cannotRead
                        }
                    }
                }
            }
        }

        private func checkChain() throws {
            let first = Data("# Atlas 🦊\r\nTimeout 30 seconds. Act above 2%.\r\n".utf8)
            let last = Data("# Atlas 🦊\r\nTimeout 30 seconds. Act at least 2%.\r\n".utf8)
            XCTAssertEqual(try git("rev-parse", "HEAD^^"), base)
            XCTAssertEqual(try git("log", "-2", "--format=%s"), threshold + "\n" + unit)
            XCTAssertEqual(try GitInspection().run(["show", "HEAD^:" + path], in: root), first)
            XCTAssertEqual(try GitInspection().run(["show", "HEAD:" + path], in: root), last)
            XCTAssertEqual(try GitInspection().run(["show", ":" + path], in: root), last)
            XCTAssertEqual(try Data(contentsOf: file), Data(saved.utf8))
            XCTAssertEqual(try git("show", ":Other.md"), "staged")
            XCTAssertEqual(try git("diff", "--cached", "--name-only"), "Other.md")
            XCTAssertEqual(try git("diff", "--name-only"), path)
        }

        func testRejectedUpdateReopensExactTopicsAndPushesOneTip() async throws {
            try git("switch", "-qc", "docs/topic")
            let remote = Remote()
            remote.head = base
            let client = remote.client(root, base: base)
            var preview = try await client.prepareUpdate(file: file)
            preview.topics = topics
            let receiver = try PullPushFixture(root: root, branch: "docs/topic", seed: base)
            try receiver.denyPush()
            let denied = try await client.publishUpdate(preview, message: unit, retry: nil) { draft, sha in
                try receiver.send(draft, sha)
            }
            let sha = try git("rev-parse", "HEAD")
            XCTAssertEqual(denied, .committed(sha))
            try checkChain()
            try receiver.allowAfterDenial(from: base, to: sha)

            let reopened = remote.client(root, base: base)
            try Data((saved + "Changed again.").utf8).write(to: file)
            do {
                _ = try await reopened.prepareUpdate(file: file)
                XCTFail("Accepted a changed working file")
            } catch PullUpdateError.updateChanged {}
            try Data(saved.utf8).write(to: file)
            let locked = try await reopened.prepareUpdate(file: file)
            XCTAssertEqual(locked.pendingCommit, sha)
            XCTAssertEqual(locked.message, unit)
            XCTAssertEqual(locked.topics, topics)
            XCTAssertFalse(try XCTUnwrap(locked.topicFiles().first).current.contains("Unrelated"))
            // The same net diff with the edits swapped between subjects is a different history.
            var changed = locked
            changed.topics = [
                PullUpdateTopic(message: unit, edits: topics[1].edits),
                PullUpdateTopic(message: threshold, edits: topics[0].edits),
            ]
            XCTAssertThrowsError(try PullUpdateGit(root: root).verifyCommit(sha, for: changed))
            let result = try await reopened.publishUpdate(locked, message: unit, retry: sha) { draft, tip in
                try receiver.send(draft, tip)
                remote.head = tip
            }
            XCTAssertEqual(result, .pushed(sha))
            XCTAssertEqual(try receiver.refs, sha + " refs/heads/docs/topic")
            try checkChain()
        }

        func testCreateOneRequestWithTwoCommitsAndNewFileAfterRejectedPush() async throws {
            let new = "# Rollback\nAct at least 2%.\n"
            try Data(new.utf8).write(to: root.appendingPathComponent("Rollback.md"))
            let remote = Remote()
            let client = remote.client(root, base: base)
            var preview = try await client.prepareCreation(file: file)
            preview.selection = IndexSet(preview.files.indices)
            let addition = PullUpdateEdit(
                path: "Rollback.md", originalRange: NSRange(location: 0, length: 0),
                currentRange: NSRange(location: 0, length: new.utf16.count), original: "", replacement: new)
            preview.topics = [topics[0], PullUpdateTopic(message: threshold, edits: topics[1].edits + [addition])]
            let details = PullCreationDetails(branch: "docs/topic", title: "Atlas", body: "Clarifications")
            let receiver = try PullPushFixture(root: root, branch: details.branch)
            try receiver.denyPush()
            let push: @Sendable (PullUpdatePreview, String) throws -> Void = { draft, sha in
                try receiver.send(draft, sha)
                remote.head = sha
            }
            let denied = try await client.publishCreation(
                preview, message: unit, details: details, retry: nil, push: push)
            let sha = try git("rev-parse", "HEAD")
            XCTAssertEqual(denied, .committed(sha))
            XCTAssertEqual(remote.posts, 0)
            try receiver.allowAfterDenial(from: nil, to: sha)
            let result = try await client.publishCreation(
                preview, message: unit, details: details, retry: sha, push: push)
            XCTAssertEqual(result, .created(sha, try XCTUnwrap(URL(string: "https://github.com/editor/docs/pull/5"))))
            XCTAssertEqual(remote.posts, 1)
            XCTAssertEqual(try receiver.refs, sha + " refs/heads/docs/topic")
            XCTAssertEqual(try git("rev-parse", "main"), base)
            XCTAssertEqual(try git("diff", "--name-only", "HEAD^^", "HEAD^"), path)
            XCTAssertEqual(try git("diff", "--name-only", "HEAD^", "HEAD"), path + "\nRollback.md")
            try checkChain()
        }

        func testInvalidRangesStagedTargetAndHooksCannotAdvanceTheBranch() async throws {
            try git("switch", "-qc", "docs/topic")
            let remote = Remote()
            remote.head = base
            let client = remote.client(root, base: base)
            var preview = try await client.prepareUpdate(file: file)
            let first = topics[0].edits[0]
            for bad in [
                first,
                PullUpdateEdit(
                    path: path, originalRange: NSRange(location: NSNotFound, length: 5),
                    currentRange: first.currentRange, original: "above", replacement: "30 seconds"),
                PullUpdateEdit(
                    path: path, originalRange: topics[1].edits[0].originalRange,
                    currentRange: topics[1].edits[0].currentRange, original: "above", replacement: "unchecked"),
                PullUpdateEdit(
                    path: "Other.md", originalRange: first.originalRange, currentRange: first.currentRange,
                    original: "30", replacement: "30 seconds"),
            ] {
                preview.topics = [topics[0], PullUpdateTopic(message: threshold, edits: [bad])]
                XCTAssertThrowsError(try preview.topicFiles())
                XCTAssertThrowsError(try PullUpdateGit(root: root).commit(preview, message: unit))
            }
            preview.topics = topics
            let hook = root.appendingPathComponent(".git/hooks/pre-commit")
            try FileManager.default.createDirectory(
                at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 1\n".utf8).write(to: hook)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
            XCTAssertThrowsError(try PullUpdateGit(root: root).commit(preview, message: unit)) {
                XCTAssertEqual($0 as? PullUpdateError, .unsafeCheckout)
            }
            try FileManager.default.removeItem(at: hook)
            try Data((saved + "Stale").utf8).write(to: file)
            XCTAssertThrowsError(try PullUpdateGit(root: root).commit(preview, message: unit)) {
                XCTAssertEqual($0 as? PullUpdateError, .updateChanged)
            }
            try git("--literal-pathspecs", "add", "--", path)
            try Data(saved.utf8).write(to: file)
            XCTAssertThrowsError(try PullUpdateGit(root: root).commit(preview, message: unit)) {
                XCTAssertEqual($0 as? PullUpdateError, .stagedFile)
            }
            XCTAssertEqual(try git("rev-parse", "HEAD"), base)
            XCTAssertEqual(try GitInspection().run(["show", ":" + path], in: root), Data((saved + "Stale").utf8))
            XCTAssertEqual(try git("show", ":Other.md"), "staged")
        }

        func testInsertionAndDeletionUsePinnedOffsetsRegardlessOfTopicOrder() async throws {
            try git("switch", "-qc", "docs/topic")
            let remote = Remote()
            remote.head = base
            let current = "# Atlas 🦊\r\nTimeout 30 seconds. Act 2%.\r\n"
            try Data(current.utf8).write(to: file)
            var preview = try await remote.client(root, base: base).prepareUpdate(file: file)
            let insertion = PullUpdateEdit(
                path: path, originalRange: NSRange(location: (original as NSString).range(of: ".").location, length: 0),
                currentRange: (current as NSString).range(of: " seconds"), original: "", replacement: " seconds")
            let deletion = PullUpdateEdit(
                path: path, originalRange: (original as NSString).range(of: "above "),
                currentRange: NSRange(location: (current as NSString).range(of: "2%").location, length: 0),
                original: "above ", replacement: "")
            let add = PullUpdateTopic(message: unit, edits: [insertion])
            let remove = PullUpdateTopic(message: threshold, edits: [deletion])
            for order in [[add, remove], [remove, add]] {
                preview.topics = order
                let plan = try PullUpdatePlan(preview)
                let first = try XCTUnwrap(plan.files(at: 0).first)
                let second = try XCTUnwrap(plan.files(at: 1).first)
                XCTAssertEqual(first.original, original)
                XCTAssertEqual(first.current, second.original)
                XCTAssertEqual(second.current, current)
                XCTAssertEqual(try preview.topicFiles().first?.current, current)
            }
        }

        func testPendingTopicsRecoveredFromRangesOnlyAndClearedOnConfirmation() async throws {
            try git("switch", "-qc", "docs/topic")
            let remote = Remote()
            remote.head = base
            var preview = try await remote.client(root, base: base).prepareUpdate(file: file)
            preview.topics = topics
            let tip = try PullUpdateGit(root: root).commit(preview, message: unit)
            let suite = "PendingTopics." + UUID().uuidString
            let storage = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { storage.removePersistentDomain(forName: suite) }
            preview.rememberTopics(tip, defaults: storage)
            let raw = try XCTUnwrap(storage.persistentDomain(forName: suite)?.values.first as? Data)
            let text = String(decoding: raw, as: UTF8.self)
            for hidden in [saved, original, path, unit, threshold, preview.login, preview.email] {
                XCTAssertFalse(text.contains(hidden))
            }
            var restored = PullUpdatePreview(
                root: root, files: preview.files, selection: preview.selection, repository: preview.repository,
                number: preview.number, branch: preview.branch, head: preview.head, login: preview.login,
                email: preview.email, pendingCommit: tip, pendingMessage: threshold, base: preview.base)
            try restored.recoverTopics(PullUpdateGit(root: root), defaults: storage)
            XCTAssertEqual(restored.topics, topics)
            XCTAssertNoThrow(try PullUpdateGit(root: root).verifyCommit(tip, for: restored))
            restored.clearTopics(tip, defaults: storage)
            restored.topics = []
            try restored.recoverTopics(PullUpdateGit(root: root), defaults: storage)
            XCTAssertTrue(restored.topics.isEmpty)
        }

        func testPendingChainWithoutReceiptRequiresManualReview() async throws {
            try git("switch", "-qc", "docs/topic")
            let remote = Remote()
            remote.head = base
            var preview = try await remote.client(root, base: base).prepareUpdate(file: file)
            preview.topics = topics
            // A chain created outside the publication sheet has no approval record.
            let tip = try PullUpdateGit(root: root).commit(preview, message: unit)
            do {
                _ = try await remote.client(root, base: base).prepareUpdate(file: file)
                XCTFail("Accepted an unverified chain as a single commit")
            } catch PullUpdateError.reviewPendingCommits {}
            XCTAssertEqual(try git("rev-parse", "HEAD"), tip)
            XCTAssertEqual(remote.head, base)
            try checkChain()
        }
    }
#endif
