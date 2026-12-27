#if !APP_STORE
    import XCTest
    @testable import ReaderApp

    final class MergeDeliveryTests: XCTestCase {
        /// Explicit metadata-only read of a PR in this checkout. No local
        /// snapshots, private storage, model requests or publication.
        func testLiveMergeReadiness() async throws {
            guard let url = ProcessInfo.processInfo.environment["MD_READ_REVIEW_URL"],
                url.hasPrefix("https://github.com/")
            else { throw XCTSkip("Set MD_READ_REVIEW_URL to opt in to a PR status check.") }
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().resolvingSymlinksInPath()
            let client = GitHubReviewClient(root: root)
            let repository = try await client.origin()
            let target = try PullRequestTarget(input: url, repository: repository)
            let pull = try await client.pullRequest(target)
            let delivery = MergeDelivery(root: root, client: client) { _, _ in
                XCTFail("Read-only verification must never invoke Git transport")
                throw GitHubReviewError.rejected
            }
            let ready = try await delivery.check(pull: pull)
            let pinned = ready.pin.matches(pull) && ready.restriction != .stale
            let identified = !ready.pin.repositoryID.isEmpty && !ready.pin.requestID.isEmpty && ready.pin.account > 0
            XCTAssertTrue(pinned)
            XCTAssertTrue(identified)
            XCTAssertTrue(ready.autoMerge != nil && ready.queued != nil && ready.queueEnabled != nil)
            XCTAssertTrue(!ready.allowed || (ready.mergeable == false && ready.queued == false))
            print(
                "PR pinned", pinned, "identified", identified, "mergeability known", ready.mergeable != nil,
                "conflict", ready.mergeable == false, "checks known", ready.checks != nil,
                "review known", ready.review != nil, "update permitted", ready.allowed)
        }

        private func fixture(atlas: Bool = false) throws -> Fixture {
            let result = try Fixture(atlas: atlas)
            addTeardownBlock { try FileManager.default.removeItem(at: result.folder) }
            return result
        }

        /// Real isolated Git repositories on both ends. Only the authenticated
        /// GitHub reads and the transport address are replaced.
        final class Fixture: @unchecked Sendable {
            let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            var root: URL { folder.appendingPathComponent("checkout", isDirectory: true) }
            var receiver: URL { folder.appendingPathComponent("receiver.git", isDirectory: true) }
            var storage: URL { folder.appendingPathComponent("private", isDirectory: true) }
            let repository = "editor/docs"
            let branch = "docs/topic"
            let summary = "Clarify the rollback rule"
            var original = ""
            var head = ""
            var target = ""
            var pull: GitHubReviewClient.Pull!
            var login = "maintainer"
            var account = 7
            var permission = "MAINTAIN"
            var author: String? = "author"
            var authorID = 29
            var sourceID = "R1"
            var autoMerge = false
            var omitAutoMerge = false
            var queued = false
            var protected = false
            var rules = "[]"
            var mergeable = "CONFLICTING"
            var state = "DIRTY"
            var checks = "PENDING"
            var offline = false
            var delayedHead: String?
            var staleHead: String?
            var sourceUnavailable = false
            var delayBothTipsAfterSend = false
            var sourceRef = "refs/heads/docs/topic"
            var policyRequests = 0
            var submitted: [String] = []
            var failBeforeSend = false
            var loseResponse = false
            var targetMoves = false
            var rewindBeforePush = false
            var startLocalMergeBeforePush = false

            @discardableResult
            func git(_ arguments: String..., remote: Bool = false) throws -> String {
                let data = try GitInspection().run(
                    ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid"] + arguments,
                    in: remote ? receiver : root)
                return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
            }

            init(atlas: Bool = false) throws {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try git("init", "--quiet", "-b", "main")
                try git("remote", "add", "origin", "git@github.com:editor/docs.git")
                let path = atlas ? "operations/rollback.md" : "Rollback.md"
                let file = root.appendingPathComponent(path)
                var base = "Wait for a signal.\n"
                var proposal = "Wait for at least 2%.\n"
                var team = "Wait for five complete minutes.\n"
                if atlas {
                    try FileManager.default.createDirectory(
                        at: file.deletingLastPathComponent(), withIntermediateDirectories: false)
                    let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                        .deletingLastPathComponent().deletingLastPathComponent()
                        .appendingPathComponent("Examples/Atlas/" + path)
                    base = try String(contentsOf: example, encoding: .utf8)
                    team = base.replacingOccurrences(
                        of: "in eu-west. Count",
                        with: "in eu-west. Each minute must include at least one eligible search. Count"
                    ).replacingOccurrences(of: "Switch traffic.", with: "Confirm the destination and switch traffic.")
                    proposal = base.replacingOccurrences(of: "minutes above 2%", with: "minutes at or above 2%")
                        .replacingOccurrences(of: "Verify two complete", with: "Record and verify two complete")
                }
                try Data(base.utf8).write(to: file)
                try git("add", ".")
                try git("commit", "-qm", "Start")
                original = try git("rev-parse", "HEAD")
                try git("branch", branch)
                try Data(team.utf8).write(to: file)
                if !atlas { try Data("Keep this note.\n".utf8).write(to: root.appendingPathComponent("Team.md")) }
                try git("add", ".")
                try git("commit", "-qm", "Explain the timing")
                target = try git("rev-parse", "HEAD")
                try git("switch", "-q", branch)
                try Data(proposal.utf8).write(to: file)
                if !atlas { try Data("Keep this drill.\n".utf8).write(to: root.appendingPathComponent("Drill.md")) }
                try git("add", ".")
                try git("commit", "-qm", "Explain the threshold")
                head = try git("rev-parse", "HEAD")
                let repo = GitHubReviewClient.Pull.Branch.Repository(name: repository)
                pull = .init(
                    number: 42, title: "Rollback", state: "open", head: .init(ref: branch, sha: head, repo: repo),
                    base: .init(ref: "main", sha: target, repo: repo), user: .init(login: "author"))
                let clone = Process()
                clone.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                clone.currentDirectoryURL = folder
                clone.environment = [
                    "PATH": "/usr/bin:/bin", "GIT_ALLOW_PROTOCOL": "file",
                    "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
                ]
                clone.arguments = ["clone", "--bare", "--no-local", "--template=", "--", root.path, receiver.path]
                _ = try GitInspection().runBounded(clone)
                XCTAssertEqual(clone.terminationStatus, 0)
                if atlas { return }
                try Data("My staged change.\n".utf8).write(to: file)
                try git("add", "Rollback.md")
                try Data("My unsaved work on disk.\n".utf8).write(to: file)
            }

            var candidate: MergeCandidate {
                get throws {
                    let engine = MergeEngine(root: root)
                    let plan = try engine.inspect(head: pull.head.sha, target: pull.base.sha)
                    let conflict = try XCTUnwrap(plan.conflicts.first)
                    return try engine.preview(
                        plan, choices: [conflict.id: "Wait for five complete minutes at or above 2%.\n"])
                }
            }

            var store: MergeDeliveryStore {
                .init(root: root, repository: repository, number: pull.number, storage: storage)
            }

            func delivery() -> MergeDelivery {
                let client = GitHubReviewClient(root: root) { [self] command in
                    switch command {
                    case .git(let args): return try GitInspection().run(args, in: root)
                    case .api(let path, let input): return try response(to: path, input: input)
                    }
                }
                return MergeDelivery(root: root, client: client, storage: storage) { [self] directory, receipt in
                    try send(directory, receipt)
                }
            }

            private func response(to path: String, input: Data?) throws -> Data {
                if offline { throw GitHubReviewError.offline }
                if path == "graphql" {
                    let body = try JSONSerialization.jsonObject(with: XCTUnwrap(input)) as? [String: Any]
                    XCTAssertTrue((body?["query"] as? String)?.hasPrefix("query(") == true)
                    XCTAssertTrue(
                        (body?["query"] as? String)?.contains("author { login ... on User { databaseId } }") == true)
                    let auto = autoMerge ? #"{"mergeMethod":"SQUASH"}"# : "null"
                    let setting = omitAutoMerge ? "" : "\"autoMergeRequest\":\(auto),"
                    let writer = author.map { "{\"login\":\"\($0)\",\"databaseId\":\(authorID)}" } ?? "null"
                    let reported = delayedHead ?? head
                    let response = """
                        {"data":{"viewer":{"login":"\(login)","databaseId":\(account)},
                        "repository":{"id":"R1","nameWithOwner":"editor/docs","isArchived":false,
                        "viewerPermission":"\(permission)","defaultBranchRef":{"name":"main"},
                        "pullRequest":{"id":"P1","number":42,"state":"OPEN","author":\(writer),"headRefName":"docs/topic",
                        "headRefOid":"\(reported)","baseRefName":"main","baseRefOid":"\(target)",
                        "headRepository":{"id":"\(sourceID)","nameWithOwner":"editor/docs"},
                        "headRef":{"target":{"oid":"\(head)","statusCheckRollup":{"state":"\(checks)"}}},
                        "reviewDecision":"REVIEW_REQUIRED","mergeable":"\(mergeable)","mergeStateStatus":"\(state)",
                        \(setting)"isInMergeQueue":\(queued),"isMergeQueueEnabled":false}}}}
                        """
                    return Data(response.utf8)
                }
                XCTAssertNil(input)
                switch path {
                case "user":
                    if startLocalMergeBeforePush {
                        try Data(target.utf8).write(to: root.appendingPathComponent(".git/MERGE_HEAD"))
                    }
                    return Data("{\"login\":\"\(login)\",\"id\":\(account)}".utf8)
                case "repos/editor/docs/branches/docs%2Ftopic":
                    policyRequests += 1
                    return Data(
                        "{\"name\":\"docs/topic\",\"commit\":{\"sha\":\"\(head)\"},\"protected\":\(protected)}".utf8)
                case "repos/editor/docs/rules/branches/docs%2Ftopic?per_page=1": return Data(rules.utf8)
                case "repos/editor/docs/git/ref/heads/docs/topic":
                    if sourceUnavailable { throw GitHubReviewError.notFound }
                    return Data(
                        "{\"ref\":\"\(sourceRef)\",\"object\":{\"type\":\"commit\",\"sha\":\"\(staleHead ?? head)\"}}"
                            .utf8)
                case "repos/editor/docs/git/ref/heads/main":
                    return Data(
                        "{\"ref\":\"refs/heads/main\",\"object\":{\"type\":\"commit\",\"sha\":\"\(target)\"}}".utf8)
                default:
                    XCTFail("Unexpected request \(path)")
                    throw GitHubReviewError.cannotRead
                }
            }

            private func send(_ directory: URL, _ receipt: MergeReceipt) throws {
                submitted.append(receipt.commit)
                XCTAssertEqual(try store.pending()?.commit, receipt.commit)
                XCTAssertTrue(try store.objects().starts(with: "PACK".utf8))
                XCTAssertThrowsError(try delivery().discard(receipt))
                if failBeforeSend { throw GitInspectionError.failed }
                if rewindBeforePush {
                    try git("update-ref", "refs/heads/" + branch, original, head, remote: true)
                    head = original
                }
                try PullUpdateGit.send(
                    root: directory, repository: receipt.pin.repository, branch: receipt.branch,
                    expected: receipt.pin.head, commit: receipt.commit, cli: URL(fileURLWithPath: "/usr/bin/false")
                ) { process in
                    var arguments = try XCTUnwrap(process.arguments)
                    XCTAssertFalse(arguments.contains { $0.contains("force") })
                    XCTAssertEqual(arguments.last, receipt.commit + ":refs/heads/docs/topic")
                    XCTAssertEqual(arguments[arguments.count - 2], "https://github.com/editor/docs.git")
                    XCTAssertEqual(process.environment?["GIT_ALLOW_PROTOCOL"], "https")
                    process.environment?["GIT_ALLOW_PROTOCOL"] = "file"
                    arguments[arguments.count - 2] = receiver.path
                    process.arguments = arguments
                    _ = try GitInspection().runBounded(process)
                }
                if !delayBothTipsAfterSend {
                    head = try git("rev-parse", "refs/heads/" + branch, remote: true)
                }
                if targetMoves { target = String(repeating: "b", count: 40) }
                if loseResponse {
                    offline = true
                    throw GitHubReviewError.uncertain
                }
            }

            func publish(_ delivery: MergeDelivery) async throws -> MergeReceipt {
                let ready = try await delivery.check(pull: pull)
                XCTAssertTrue(ready.allowed)
                return try await delivery.publish(pull: pull, readiness: ready, candidate: candidate, summary: summary)
            }
        }

        @MainActor private func settle(_ model: MergeReview) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while model.activity != nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertNil(model.activity)
        }

        @MainActor private func review(_ f: Fixture, defaults: UserDefaults) async throws -> MergeReview {
            let model = MergeReview(
                pull: f.pull, root: f.root, grant: f.root, defaults: defaults, delivery: f.delivery())
            model.start()
            try await settle(model)
            XCTAssertNil(model.failure)
            XCTAssertEqual(model.route, .overview)
            XCTAssertEqual(model.readiness?.login, "maintainer")
            XCTAssertFalse(model.canSend)
            return model
        }

        @MainActor func testLiveTerraMergeDelivery() async throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["MD_VIEWER_LIVE_MERGE_CODEX"] == "1",
                "Opt in to one allowlisted Atlas conflict request to Codex.")
            try await resolveAtlas(live: true)
        }

        @MainActor func testOfflineAtlasMergeDelivery() async throws {
            try await resolveAtlas(live: false)
        }

        @MainActor private func resolveAtlas(live: Bool) async throws {
            let f = try fixture(atlas: true)
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let review = try await review(f, defaults: defaults)
            let decision = try XCTUnwrap(review.outstanding.first)
            let path = "operations/rollback.md"
            XCTAssertEqual(decision.path, path)
            let impact = try XCTUnwrap(review.impact[decision.id])
            XCTAssertEqual(impact.proposed, "09:05 UTC")
            XCTAssertEqual(impact.team, "09:07 UTC")
            review.begin()
            XCTAssertEqual(review.route, .decide(decision.id))
            var wording = decision.team
            if live {
                let context = MergeReasoningContext(
                    id: decision.id, original: decision.original, proposed: decision.proposed, team: decision.team,
                    isCurrent: { review.route == .decide(decision.id) && review.canDecide })
                let answer = try await MergeReasoningTests.liveAnswer(context)
                let draft = try XCTUnwrap(answer.teamDraft)
                guard draft.contains("minutes above 2%"), !draft.contains("at or above 2%"),
                    draft.contains("one eligible search"), draft.contains("eu-west"), draft.contains("5xx"),
                    draft.contains("health checks"), draft.contains("rejected inputs")
                else {
                    XCTFail("The verified draft did not preserve the agreed rule and counting instructions")
                    return
                }
                wording = draft + "\n"
            }
            XCTAssertNil(review.candidate)
            XCTAssertTrue(review.choices.isEmpty)
            review.choose(wording, for: decision)
            try await settle(review)
            XCTAssertEqual(review.route, .result)
            let candidate = try XCTUnwrap(review.candidate)
            let preview = try XCTUnwrap(candidate.combined[path])
            let text = String(decoding: preview, as: UTF8.self)
            XCTAssertTrue(text.contains(wording))
            XCTAssertTrue(text.contains("Record and verify two complete"))
            XCTAssertTrue(text.contains("Confirm the destination and switch traffic."))
            XCTAssertTrue(f.submitted.isEmpty)
            guard review.canSend, !review.requiresExplanation else {
                XCTFail("Unresolved concerns in the Atlas preview")
                return
            }
            review.publish()
            try await settle(review)
            let receipt = try XCTUnwrap(review.receipt)
            XCTAssertEqual(receipt.status, .delivered)
            XCTAssertEqual(f.submitted, [receipt.commit])
            XCTAssertEqual(try f.git("rev-parse", "main", remote: true), f.pull.base.sha)
            XCTAssertEqual(try f.git("rev-parse", "HEAD"), f.pull.head.sha)
            XCTAssertEqual(
                try f.git("merge-tree", "--write-tree", receipt.commit, f.target, remote: true), candidate.tree)
            let remote = try GitInspection().run(["show", receipt.commit + ":" + path], in: f.receiver)
            XCTAssertEqual(remote, preview)
            let result = try XCTUnwrap(try ParallelDrill.drill(remote, path: path))
            XCTAssertFalse(result.inclusive)
            XCTAssertEqual(result.actionCheck.expected, "09:07 UTC")
            XCTAssertEqual(result.actionCheck.test, .agrees)
            XCTAssertEqual(result.formulaCheck.test, .agrees)
            XCTAssertNil(try f.store.pending())
        }

        @MainActor func testReportChoiceSurvivesReopeningBeforeExplicitUpdate() async throws {
            let f = try fixture()
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let model = try await review(f, defaults: defaults)
            let decision = try XCTUnwrap(model.outstanding.first)
            model.begin()
            XCTAssertEqual(model.route, .decide(decision.id))
            model.choose("Wait for five complete minutes at or above 2%.\n", for: decision)
            try await settle(model)
            XCTAssertEqual(model.route, .result)
            let expected = try XCTUnwrap(model.candidate)
            XCTAssertTrue(model.canSend)
            XCTAssertTrue(f.submitted.isEmpty)
            XCTAssertNil(try f.store.pending())

            let resumed = try await review(f, defaults: defaults)
            XCTAssertTrue(resumed.outstanding.isEmpty)
            resumed.begin()
            try await settle(resumed)
            XCTAssertEqual(resumed.candidate?.tree, expected.tree)
            XCTAssertTrue(resumed.canSend)
            resumed.publish()
            resumed.publish()
            try await settle(resumed)
            XCTAssertNil(resumed.failure)
            let receipt = try XCTUnwrap(resumed.receipt)
            XCTAssertEqual(receipt.status, .delivered)
            XCTAssertEqual(f.submitted, [receipt.commit])
            XCTAssertEqual(try f.git("rev-parse", receipt.commit + "^{tree}", remote: true), expected.tree)
            XCTAssertTrue(resumed.choices.isEmpty)
            XCTAssertFalse(resumed.canSend)
        }

        @MainActor func testReviewRegressionMergeRepairSurvivesReconnect() async throws {
            let f = try fixture()
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            f.offline = true
            let model = MergeReview(
                pull: f.pull, root: f.root, grant: f.root, defaults: defaults, delivery: f.delivery())
            model.start()
            try await settle(model)
            XCTAssertNotNil(model.failure)
            XCTAssertNil(model.readiness)
            let decision = try XCTUnwrap(model.outstanding.first)
            model.show(decision)
            XCTAssertNil(model.failure)
            XCTAssertTrue(model.needsStatus, "The decision still offers a refresh")
            let wording = "Wait for five complete minutes at or above 2%.\n"
            model.choose(wording, for: decision)
            try await settle(model)
            XCTAssertEqual(model.route, .result)
            XCTAssertFalse(model.canSend)
            model.summary = "Agree on the waiting time"

            let bytes = try XCTUnwrap(model.candidate?.combined["Team.md"])
            let quote = String(decoding: bytes, as: UTF8.self)
            let passage = RelatedPassage(
                url: f.root.appendingPathComponent("Team.md"), bytes: bytes,
                range: NSRange(0..<quote.utf16.count), quote: quote, heading: nil, metadata: "",
                reason: .selection, score: 0)
            let updated = "Keep this note for the whole team.\n"
            model.preview(applying: .init(origin: .custom, edits: [.init(source: passage, replacement: updated)]))
            try await settle(model)
            XCTAssertEqual(model.candidate?.combined["Team.md"], Data(updated.utf8))
            f.offline = false
            model.start()
            try await settle(model)
            XCTAssertNotNil(model.readiness)
            XCTAssertEqual(model.choices[decision.id], wording)
            model.begin()
            try await settle(model)
            XCTAssertEqual(model.candidate?.combined["Team.md"], Data(updated.utf8))
            XCTAssertTrue(f.submitted.isEmpty)
            f.account += 1
            model.start()
            try await settle(model)
            XCTAssertTrue(model.corrections.isEmpty)
            XCTAssertNil(model.candidate)
            XCTAssertFalse(model.canSend)
        }

        @MainActor func testDecisionsMadeOfflineSurviveRefreshOnlyForTheSameAccount() async throws {
            let f = try fixture()
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            f.offline = true
            let model = MergeReview(
                pull: f.pull, root: f.root, grant: f.root, defaults: defaults, delivery: f.delivery())
            model.start()
            try await settle(model)
            XCTAssertNotNil(model.failure)
            XCTAssertNil(model.readiness)
            let decision = try XCTUnwrap(model.outstanding.first)
            model.show(decision)
            XCTAssertNil(model.failure)
            XCTAssertTrue(model.needsStatus, "The decision still offers a refresh")
            let wording = "Wait for five complete minutes at or above 2%.\n"
            model.choose(wording, for: decision)
            try await settle(model)
            XCTAssertEqual(model.route, .result)
            XCTAssertFalse(model.canSend)
            model.summary = "Agree on the waiting time"

            // A second failed or stopped read must not lose them either.
            model.start()
            try await settle(model)
            XCTAssertNil(model.readiness)
            XCTAssertEqual(model.choices[decision.id], wording)
            model.start()
            model.cancel()
            XCTAssertNil(model.plan)

            f.offline = false
            model.start()
            try await settle(model)
            XCTAssertNotNil(model.readiness)
            XCTAssertFalse(model.needsStatus)
            XCTAssertEqual(model.choices[decision.id], wording)
            XCTAssertEqual(model.summary, "Agree on the waiting time")
            model.begin()
            try await settle(model)
            XCTAssertTrue(model.canSend)
            XCTAssertTrue(f.submitted.isEmpty)
            let resumed = try await review(f, defaults: defaults)
            XCTAssertEqual(resumed.choices[decision.id], wording)

            // Offline work that follows one account never moves to another.
            f.offline = true
            resumed.start()
            try await settle(resumed)
            resumed.show(try XCTUnwrap(resumed.outstanding.first))
            resumed.draft("Private draft", for: decision.id)
            f.offline = false
            f.account += 1
            resumed.start()
            try await settle(resumed)
            XCTAssertNotNil(resumed.readiness)
            XCTAssertTrue(resumed.choices.isEmpty)
            XCTAssertTrue(resumed.drafts.isEmpty)
        }

        @MainActor func testReportRequiresFreshReviewAfterTargetChanges() async throws {
            let f = try fixture()
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let model = try await review(f, defaults: defaults)
            let decision = try XCTUnwrap(model.outstanding.first)
            model.begin()
            model.choose(decision.proposed, for: decision)
            try await settle(model)
            XCTAssertTrue(model.canSend)
            f.target = f.original
            model.publish()
            try await settle(model)
            XCTAssertTrue(model.stale)
            XCTAssertFalse(model.canSend)
            XCTAssertNotNil(model.failure)
            XCTAssertNil(model.receipt)
            XCTAssertTrue(f.submitted.isEmpty)
        }

        func testCleanAndUnknownStatusesStaySeparateFromPublicationPolicy() async throws {
            let f = try fixture()
            let delivery = f.delivery()
            f.mergeable = "MERGEABLE"
            f.state = "BEHIND"
            f.checks = "FAILURE"
            let clean = try await delivery.check(pull: f.pull)
            XCTAssertEqual(clean.mergeable, true)
            XCTAssertEqual(clean.state, "BEHIND")
            XCTAssertEqual(clean.checks, "FAILURE")
            XCTAssertEqual(clean.review, "REVIEW_REQUIRED")
            XCTAssertEqual(clean.restriction, .noConflict)
            f.mergeable = "UNKNOWN"
            f.state = "UNKNOWN"
            let waiting = try await delivery.check(pull: f.pull)
            XCTAssertNil(waiting.mergeable)
            XCTAssertFalse(waiting.allowed)
            XCTAssertEqual(f.policyRequests, 0)
            f.omitAutoMerge = true
            do {
                _ = try await delivery.check(pull: f.pull)
                XCTFail("Missing auto-merge state was treated as off")
            } catch GitHubReviewError.cannotRead {}
        }

        func testWriteAccessRequiresTheLiveAuthorBeforePreviewSendAndRetry() async throws {
            let f = try fixture()
            let delivery = f.delivery()
            f.permission = "WRITE"
            let reviewer = try await delivery.check(pull: f.pull)
            XCTAssertEqual(reviewer.restriction, .readOnly)
            f.login = "author"
            let namesake = try await delivery.check(pull: f.pull)
            XCTAssertEqual(namesake.restriction, .readOnly)
            f.account = f.authorID
            f.author = nil
            let unknown = try await delivery.check(pull: f.pull)
            XCTAssertEqual(unknown.restriction, .readOnly)
            XCTAssertEqual(f.policyRequests, 0)
            f.author = "Author"
            let ready = try await delivery.check(pull: f.pull)
            XCTAssertTrue(ready.allowed)
            f.author = "another"
            do {
                _ = try await delivery.publish(
                    pull: f.pull, readiness: ready, candidate: f.candidate, summary: f.summary)
                XCTFail("Published after the live author changed")
            } catch GitHubReviewError.stale {}
            XCTAssertTrue(f.submitted.isEmpty)
            XCTAssertNil(try delivery.pending(pull: f.pull))
            f.author = "author"
            f.failBeforeSend = true
            let receipt = try await f.publish(delivery)
            let checked = try await delivery.recheck(receipt)
            XCTAssertEqual(checked.status, .retryAvailable)
            f.authorID += 1
            let retry = try await delivery.retry(checked)
            XCTAssertEqual(retry.status, .reviewChanges)
            XCTAssertEqual(f.submitted, [receipt.commit])
        }

        func testUnknownRulesSignaturesForksQueueAndLocalMergePreventPublication() async throws {
            let f = try fixture()
            let delivery = f.delivery()
            func expect(_ restriction: MergeRestriction) async throws {
                let status = try await delivery.check(pull: f.pull)
                XCTAssertEqual(status.restriction, restriction)
                XCTAssertFalse(status.allowed)
            }
            f.permission = "READ"
            try await expect(.readOnly)
            f.permission = "ADMIN"
            f.queued = true
            try await expect(.queue)
            f.queued = false
            f.sourceID = "fork"
            try await expect(.fork)
            f.sourceID = "R1"
            f.protected = true
            try await expect(.protectedBranch)
            f.protected = false
            f.rules = #"[{"type":"required_signatures"}]"#
            try await expect(.protectedBranch)
            f.rules = "{}"
            try await expect(.unverified)
            f.rules = "[]"
            f.state = "CLEAN"
            try await expect(.unverified)
            f.state = "DIRTY"
            try Data(f.target.utf8).write(to: f.root.appendingPathComponent(".git/MERGE_HEAD"))
            try await expect(.gitOperation)
            XCTAssertTrue(f.submitted.isEmpty)
        }

        func testLostAcknowledgementRestartsWithoutResendingOrAlteringCheckout() async throws {
            let f = try fixture()
            let index = f.root.appendingPathComponent(".git/index")
            let before = try Data(contentsOf: index)
            let candidate = try f.candidate
            f.loseResponse = true
            let receipt = try await f.publish(f.delivery())
            XCTAssertEqual(receipt.status, .checking)
            XCTAssertEqual(f.submitted, [receipt.commit])
            XCTAssertEqual(
                try f.git("show", "-s", "--format=%P", receipt.commit, remote: true), "\(f.pull.head.sha) \(f.target)")
            XCTAssertEqual(try f.git("rev-parse", receipt.commit + "^{tree}", remote: true), candidate.tree)
            XCTAssertEqual(try f.git("rev-parse", "main", remote: true), f.target)
            XCTAssertEqual(try f.git("show", receipt.commit + ":Team.md", remote: true), "Keep this note.")
            XCTAssertEqual(try f.git("show", receipt.commit + ":Drill.md", remote: true), "Keep this drill.")
            XCTAssertEqual(try f.git("rev-parse", "HEAD"), f.pull.head.sha)
            XCTAssertThrowsError(try f.git("cat-file", "-e", receipt.commit))
            XCTAssertEqual(try Data(contentsOf: index), before)
            XCTAssertEqual(try f.git("show", ":Rollback.md"), "My staged change.")
            XCTAssertEqual(
                try String(contentsOf: f.root.appendingPathComponent("Rollback.md"), encoding: .utf8),
                "My unsaved work on disk.\n")
            f.offline = false
            let restarted = f.delivery()
            let pending = try XCTUnwrap(restarted.pending(pull: f.pull.withHead(f.head)))
            f.delayedHead = f.pull.head.sha
            let delayed = try await restarted.recheck(pending)
            XCTAssertEqual(delayed.status, .checking)
            XCTAssertTrue(delayed.record.observed)
            do {
                _ = try await restarted.retry(delayed)
                XCTFail("Attempted a second delivery")
            } catch GitHubReviewError.stale {}
            f.delayedHead = nil
            let confirmed = try await restarted.recheck(delayed)
            XCTAssertEqual(confirmed.status, .delivered)
            XCTAssertNil(try restarted.pending(pull: f.pull))
            XCTAssertFalse(FileManager.default.fileExists(atPath: f.store.packURL.path))
            XCTAssertEqual(f.submitted, [receipt.commit])
        }

        func testAnObservedCommitRewoundToTheOldTipRequiresReviewEvenAfterRestart() async throws {
            let f = try fixture()
            f.loseResponse = true
            let receipt = try await f.publish(f.delivery())
            XCTAssertFalse(receipt.verifiedStatus)
            f.offline = false
            f.delayedHead = f.pull.head.sha
            let observed = try await f.delivery().recheck(receipt)
            XCTAssertEqual(observed.status, .checking)
            XCTAssertTrue(observed.awaitingPropagation)
            XCTAssertTrue(observed.verifiedStatus)
            XCTAssertEqual(observed.record.observedOnGitHub, true)
            try f.git("update-ref", "refs/heads/" + f.branch, f.pull.head.sha, receipt.commit, remote: true)
            f.head = f.pull.head.sha
            f.delayedHead = nil
            let delivery = f.delivery()
            let restored = try XCTUnwrap(delivery.pending(pull: f.pull))
            XCTAssertFalse(restored.verifiedStatus)
            let rewound = try await delivery.recheck(restored)
            XCTAssertEqual(rewound.status, .reviewChanges)
            XCTAssertFalse(rewound.awaitingPropagation)
            do {
                _ = try await delivery.retry(rewound)
                XCTFail("Republished an intentionally removed commit")
            } catch GitHubReviewError.stale {}
            XCTAssertEqual(f.submitted, [receipt.commit])
            XCTAssertEqual(try f.git("rev-parse", f.branch, remote: true), f.pull.head.sha)
            try delivery.discard(rewound)
            XCTAssertNil(try delivery.pending(pull: f.pull))
        }

        func testGraphQLBranchAloneCanEstablishDeliveryEvidenceAcrossRestart() async throws {
            let f = try fixture()
            f.loseResponse = true
            let receipt = try await f.publish(f.delivery())
            f.offline = false
            f.delayedHead = f.pull.head.sha
            f.staleHead = f.pull.head.sha
            let partial = try await f.delivery().recheck(receipt)
            XCTAssertEqual(partial.status, .checking)
            XCTAssertTrue(partial.awaitingPropagation)
            XCTAssertFalse(partial.canForget)
            let restored = try XCTUnwrap(f.delivery().pending(pull: f.pull))
            XCTAssertEqual(restored.record.observedOnGitHub, true)

            try f.git("update-ref", "refs/heads/" + f.branch, f.pull.head.sha, receipt.commit, remote: true)
            f.head = f.pull.head.sha
            let rewound = try await f.delivery().recheck(restored)
            XCTAssertEqual(rewound.status, .reviewChanges)
            XCTAssertEqual(f.submitted, [receipt.commit])
        }

        func testLaggingGraphQLBranchKeepsReceiptUntilAllTipsAgree() async throws {
            let f = try fixture()
            f.loseResponse = true
            let receipt = try await f.publish(f.delivery())
            f.offline = false
            f.delayedHead = receipt.commit
            f.staleHead = receipt.commit
            f.head = f.pull.head.sha
            let partial = try await f.delivery().recheck(receipt)
            XCTAssertEqual(partial.status, .checking)
            XCTAssertTrue(partial.awaitingPropagation)
            XCTAssertNotNil(try f.store.pending())
            f.head = receipt.commit
            let confirmed = try await f.delivery().recheck(partial)
            XCTAssertEqual(confirmed.status, .delivered)
            XCTAssertNil(try f.store.pending())
            XCTAssertEqual(f.submitted, [receipt.commit])
        }

        func testDelayedTipsAfterPushAcknowledgementCannotTriggerAResend() async throws {
            let f = try fixture()
            f.delayBothTipsAfterSend = true
            let receipt = try await f.publish(f.delivery())
            XCTAssertEqual(receipt.status, .checking)
            XCTAssertFalse(receipt.verifiedStatus)
            XCTAssertTrue(receipt.record.observed)
            XCTAssertNil(receipt.record.observedOnGitHub)
            let delayed = try await f.delivery().recheck(receipt)
            XCTAssertEqual(delayed.status, .checking)
            XCTAssertTrue(delayed.awaitingPropagation)
            XCTAssertThrowsError(try f.delivery().discard(delayed))
            f.head = try f.git("rev-parse", f.branch, remote: true)
            let confirmed = try await f.delivery().recheck(delayed)
            XCTAssertEqual(confirmed.status, .delivered)
            XCTAssertEqual(f.submitted, [receipt.commit])
        }

        func testUnreadableSourceOnlyVerifiesDiscardAfterAuthenticatedStatusCheck() async throws {
            let f = try fixture()
            f.failBeforeSend = true
            let delivery = f.delivery()
            let receipt = try await f.publish(delivery)
            XCTAssertFalse(receipt.verifiedStatus)
            f.sourceUnavailable = true
            let missing = try await delivery.recheck(receipt)
            XCTAssertEqual(missing.status, .checking)
            XCTAssertTrue(missing.verifiedStatus)
            let restored = try XCTUnwrap(delivery.pending(pull: f.pull))
            XCTAssertFalse(restored.verifiedStatus)
            XCTAssertThrowsError(try delivery.discard(restored))
            try delivery.discard(missing)
            XCTAssertNil(try delivery.pending(pull: f.pull))
            XCTAssertEqual(f.submitted, [receipt.commit])
        }

        func testOnlyExplicitRetryCanReuseExactCommitAfterBothOriginalTipsConfirmed() async throws {
            let f = try fixture()
            f.failBeforeSend = true
            let first = try await f.publish(f.delivery())
            XCTAssertEqual(first.status, .checking)
            let restarted = f.delivery()
            let restored = try XCTUnwrap(restarted.pending(pull: f.pull))
            f.account += 1
            do {
                _ = try await restarted.recheck(restored)
                XCTFail("Reused the private receipt with another signed-in account")
            } catch GitHubReviewError.signIn {}
            f.account -= 1
            f.offline = true
            do {
                _ = try await restarted.recheck(restored)
                XCTFail("Reused private state without checking the account")
            } catch GitHubReviewError.cannotRead {}
            f.offline = false
            let checked = try await restarted.recheck(restored)
            XCTAssertEqual(checked.status, .retryAvailable)
            XCTAssertEqual(f.submitted, [first.commit])
            f.failBeforeSend = false
            f.targetMoves = true
            let retry = try await restarted.retry(checked)
            XCTAssertEqual(retry.status, .targetAdvanced)
            XCTAssertEqual(retry.commit, first.commit)
            XCTAssertEqual(f.submitted, [first.commit, first.commit])
            XCTAssertEqual(try f.git("rev-parse", "main", remote: true), f.pull.base.sha)
            XCTAssertNil(try restarted.pending(pull: f.pull))
        }

        func testMissingObjectsRequireNewPreviewAndExplicitDiscard() async throws {
            let f = try fixture()
            f.failBeforeSend = true
            let sent = try await f.publish(f.delivery())
            let restarted = f.delivery()
            try FileManager.default.removeItem(at: f.store.packURL)
            let checked = try await restarted.recheck(sent)
            XCTAssertEqual(checked.status, .previewRequired)
            do {
                _ = try await restarted.retry(checked)
                XCTFail("Recreated missing commit")
            } catch GitHubReviewError.stale {}
            try restarted.discard(checked)
            XCTAssertNil(try restarted.pending(pull: f.pull))
            XCTAssertEqual(f.submitted, [sent.commit])
        }

        func testRewoundBranchCannotBeAdvancedEvenWhenFastForwardWouldSucceed() async throws {
            let f = try fixture()
            f.rewindBeforePush = true
            let receipt = try await f.publish(f.delivery())
            XCTAssertEqual(receipt.status, .reviewChanges)
            XCTAssertEqual(try f.git("rev-parse", f.branch, remote: true), f.original)
            XCTAssertEqual(try f.git("rev-parse", "main", remote: true), f.target)
        }

        func testChangedTargetAccountAutoMergeAndSourceBlockBeforeTransmission() async throws {
            let f = try fixture()
            let delivery = f.delivery()
            let ready = try await delivery.check(pull: f.pull)
            let candidate = try f.candidate
            func blocked() async throws {
                do {
                    _ = try await delivery.publish(
                        pull: f.pull, readiness: ready, candidate: candidate, summary: f.summary)
                    XCTFail("Published a stale preview")
                } catch GitHubReviewError.stale {}
                XCTAssertNil(try delivery.pending(pull: f.pull))
                XCTAssertTrue(f.submitted.isEmpty)
            }
            f.target = f.original
            try await blocked()
            f.target = f.pull.base.sha
            f.login = "another"
            try await blocked()
            f.login = ready.login
            f.autoMerge = true
            try await blocked()
            f.autoMerge = false
            f.staleHead = f.original
            try await blocked()
            f.staleHead = nil
            f.sourceRef = "refs/heads/renamed"
            try await blocked()
            f.sourceRef = "refs/heads/" + f.branch
            f.startLocalMergeBeforePush = true
            do {
                _ = try await delivery.publish(pull: f.pull, readiness: ready, candidate: candidate, summary: f.summary)
                XCTFail("Ignored a local merge that began during preflight")
            } catch PullUpdateError.unsafeCheckout {}
            XCTAssertTrue(f.submitted.isEmpty)
            XCTAssertNil(try delivery.pending(pull: f.pull))
            XCTAssertEqual(try Data(contentsOf: f.root.appendingPathComponent(".git/MERGE_HEAD")), Data(f.target.utf8))
        }
    }
#endif
