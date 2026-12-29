#if !APP_STORE
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class MergeDiscussionTests: XCTestCase {
        private func atlas() async throws -> (PullReviewReport, MergeReview, MergeConflict) {
            let fixture = try MergeDeliveryTests.Fixture(atlas: true)
            fixture.permission = "READ"
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            addTeardownBlock {
                XCTAssertTrue(fixture.submitted.isEmpty)
                try FileManager.default.removeItem(at: fixture.folder)
                UserDefaults.standard.removePersistentDomain(forName: suite)
            }
            let pull = try XCTUnwrap(fixture.pull)
            let source = GitComparisonBranch(
                ref: "refs/pull/42/head", name: pull.head.ref, isRemote: true, pinnedCommit: pull.head.sha)
            let target = GitComparisonBranch(
                ref: "refs/remotes/origin/main", name: pull.base.ref, isRemote: true, pinnedCommit: pull.base.sha)
            let snapshot = try await GitInspection().snapshot(
                for: fixture.root.appendingPathComponent("operations/rollback.md"),
                baseline: .pair(source: source, target: target),
                context: GitComparisonOptions(root: fixture.root, source: nil, branches: []))
            let report = PullReviewReport(pull: pull, input: .init(id: UUID(), snapshot: snapshot))
            let review = MergeReview(
                pull: pull, root: fixture.root, grant: fixture.root, defaults: defaults, delivery: fixture.delivery())
            report.merge = review
            review.start(explicit: true)
            let deadline = ContinuousClock.now.advanced(by: .seconds(25))
            while review.activity != nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(review.readiness?.restriction, .readOnly)
            let conflict = try XCTUnwrap(review.outstanding.first)
            review.show(conflict)
            return (report, review, conflict)
        }

        private func comment(
            _ id: Int, in report: PullReviewReport, line: Int? = 13, from: Int? = nil, side: String = "RIGHT",
            path: String = "operations/rollback.md", parent: Int? = nil, prior: Bool = false
        ) -> PullRequestComment {
            .init(
                id: id, path: path, body: parent == nil ? "Does 2% count?" : "No, use the strict rule.",
                user: .init(login: parent == nil ? "author" : "team"), line: line, originalLine: 13,
                side: side, commit: prior ? report.pull.base.sha : report.pull.head.sha, startLine: from,
                startSide: from == nil ? nil : side, kind: "line", inReplyTo: parent)
        }

        private func load(
            _ report: PullReviewReport, _ items: [PullRequestComment], statuses: [Int: Bool],
            login: String = "maintainer", partial: Bool = false
        ) throws {
            var list = PullRequestComments(
                target: try PullRequestTarget(input: "#42", repository: "editor/docs"), pull: report.pull,
                canCompare: true, isCheckedOut: false, items: items, login: login)
            list.conversation = PullConversation(comments: [], reviews: partial ? nil : [])
            var threads = [Int: PullRequestThread]()
            for (id, done) in statuses {
                threads[id] = .init(
                    comments: .init(nodes: [.init(databaseId: id)]), id: "thread-\(id)",
                    isResolved: done, viewerCanResolve: false, viewerCanUnresolve: false)
            }
            list.setThreads(threads)
            report.update(list, failed: false)
        }

        func testReviewerUsesOneOpenDiscussionAndKeepsEveryOtherDraftPrivate() async throws {
            let (report, review, conflict) = try await atlas()
            let root = comment(1, in: report)
            let reply = comment(2, in: report, parent: 1)
            let closed = comment(3, in: report)
            let other = comment(4, in: report, line: 15)
            try load(report, [root, reply, closed, other], statuses: [1: false, 3: true, 4: false])
            let matched = try XCTUnwrap(report.mergeDiscussion(for: conflict, review: review))
            XCTAssertEqual(matched.id, root.id)
            XCTAssertEqual(report.replies(to: matched).last?.id, reply.id)
            report.drafts.text[4] = "An unrelated reply"
            report.drafts.general = "Private summary"
            report.notice = "Previous notice"
            let question = "Which rule applies in release 2.4?"
            XCTAssertTrue(report.prepareMergeDiscussion(question, conflict: conflict, review: review))
            XCTAssertEqual(report.drafts.text, [1: question, 4: "An unrelated reply"])
            XCTAssertEqual(report.drafts.general, "Private summary")
            XCTAssertNil(report.notice)
            XCTAssertTrue(report.browsing.expanded.contains(1))
            XCTAssertEqual(report.preparedDraft, .thread(root.id))
            XCTAssertFalse(report.takePreparedReply(other))
            XCTAssertTrue(report.takePreparedReply(root))
            XCTAssertFalse(report.takePreparedReply(root))
            report.drafts.general = ""
            XCTAssertFalse(report.prepareMergeDiscussion("Another", conflict: conflict, review: review))
            XCTAssertEqual(report.drafts.text[1], question)
            XCTAssertTrue(report.drafts.general.isEmpty)
            report.drafts.text[1] = nil
            report.drafts.suggestedUpdates[1] = "Existing update"
            XCTAssertFalse(report.prepareMergeDiscussion("Another", conflict: conflict, review: review))
            XCTAssertEqual(report.drafts.suggestedUpdates[1], "Existing update")
            XCTAssertTrue(review.choices.isEmpty)
        }

        func testAmbiguityAndHistoricalOffsetsUseAnEmptyGeneralComposerOnly() async throws {
            let (report, review, conflict) = try await atlas()
            let current = comment(1, in: report)
            let original = comment(2, in: report, side: "LEFT")
            try load(report, [original], statuses: [2: false])
            XCTAssertEqual(report.mergeDiscussion(for: conflict, review: review)?.id, 2)
            let other = [
                comment(3, in: report, line: nil),
                comment(4, in: report, from: 12),
                comment(5, in: report, prior: true),
                comment(6, in: report, path: "other/rollback.md"),
                comment(7, in: report, parent: 8),
            ]
            try load(report, other, statuses: [3: false, 4: false, 5: false, 6: false, 8: false])
            XCTAssertNil(report.mergeDiscussion(for: conflict, review: review))
            try load(report, [current, original], statuses: [1: false])
            XCTAssertNil(report.mergeDiscussion(for: conflict, review: review))
            try load(report, [current, original], statuses: [1: false, 2: false])
            XCTAssertNil(report.mergeDiscussion(for: conflict, review: review))
            XCTAssertTrue(report.prepareMergeDiscussion("Please clarify.", conflict: conflict, review: review))
            XCTAssertTrue(report.drafts.text.isEmpty)
            XCTAssertTrue(report.browsing.conversation && report.browsing.composing)
            XCTAssertEqual(report.preparedDraft, .conversation)
            XCTAssertFalse(report.prepareMergeDiscussion("Replace", conflict: nil, review: review))
            XCTAssertEqual(report.drafts.general, "Please clarify.")
            report.drafts.general = ""
            XCTAssertTrue(report.prepareMergeDiscussion("Review all decisions.", conflict: nil, review: review))
        }

        func testAStaleSessionOrUnavailableChannelCannotReceiveTheWording() async throws {
            let (report, review, conflict) = try await atlas()
            func prepare() -> Bool { report.prepareMergeDiscussion("Which rule?", conflict: conflict, review: review) }
            try load(report, [], statuses: [:], partial: true)
            XCTAssertFalse(prepare())
            let root = comment(1, in: report)
            try load(report, [root], statuses: [1: false])
            let current = report.input.snapshot
            let missingPatch = GitSnapshot(
                change: current.change, changes: current.changes,
                baseCommit: current.baseCommit, currentCommit: current.currentCommit,
                old: current.old, new: current.new, diff: "", targetCommit: current.targetCommit)
            let other = PullReviewReport(pull: report.pull, input: .init(id: UUID(), snapshot: missingPatch))
            other.merge = review
            try load(other, [root], statuses: [1: false])
            XCTAssertNil(other.mergeDiscussion(for: conflict, review: review))
            report.refreshing = true
            XCTAssertFalse(prepare())
            report.refreshing = false
            report.merge = nil
            XCTAssertFalse(prepare())
            report.merge = review
            XCTAssertFalse(report.prepareMergeDiscussion("  ", conflict: conflict, review: review))
            XCTAssertFalse(
                report.prepareMergeDiscussion(String(repeating: "A", count: 65_537), conflict: conflict, review: review)
            )
            try load(report, [root], statuses: [1: false], login: "other")
            XCTAssertFalse(prepare())
            XCTAssertNil(review.readiness)
            review.valid = { false }
            XCTAssertFalse(prepare())
            XCTAssertFalse(report.drafts.hasDraft)
        }
    }
#endif
