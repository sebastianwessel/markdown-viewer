import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class PullReviewReportTests: XCTestCase {
    private let path = "Delivery/Friday.md"

    private func report() -> PullReviewReport {
        let pull = GitHubReviewClient.Pull(
            number: 73, title: "Friday deliveries", state: "open",
            head: .init(ref: "route", sha: "new", repo: .init(name: "reader/docs")),
            base: .init(ref: "main", sha: "old", repo: .init(name: "reader/docs")))
        let change = GitChange(root: URL(fileURLWithPath: "/tmp"), path: path, oldPath: nil, status: .modified)
        let snapshot = GitSnapshot(
            change: change, changes: [change], baseCommit: "old", currentCommit: "new",
            old: Data("Deliver on Thursday.".utf8), new: Data("Deliver on Friday.".utf8),
            diff: "@@ -1 +1 @@\n-Deliver on Thursday.\n+Deliver on Friday.")
        return PullReviewReport(pull: pull, input: SummaryInput(id: UUID(), snapshot: snapshot))
    }

    private func message(_ id: Int, _ author: String, _ body: String, parent: Int? = nil) -> PullRequestComment {
        PullRequestComment(
            id: id, path: path, body: body, user: .init(login: author), line: 1, originalLine: nil,
            side: "RIGHT", commit: "new", startLine: nil, startSide: nil, kind: nil, inReplyTo: parent)
    }

    private func comments(
        _ report: PullReviewReport, _ items: [PullRequestComment], resolved: [Int: Bool] = [:]
    ) throws -> PullRequestComments {
        var list = PullRequestComments(
            target: try PullRequestTarget(input: "#73", repository: "reader/docs"),
            pull: report.pull, canCompare: true, isCheckedOut: true, items: items, login: "dispatch")
        var threads = [Int: PullRequestThread]()
        for (root, done) in resolved {
            threads[root] = .init(
                comments: .init(nodes: [.init(databaseId: root)]), id: "thread-\(root)",
                isResolved: done, viewerCanResolve: !done, viewerCanUnresolve: done)
        }
        list.setThreads(threads)
        return list
    }

    func testKeepsInterveningRepliesAndSpeakersAndCanUseAnEarlierDecision() async throws {
        let report = report()
        let root = message(1, "shop", "Where should Friday deliveries go?")
        let decision = message(2, "buyer", "Use the west entrance.", parent: 1)
        let followUp = message(3, "driver", "Does that include deliveries after lunch?", parent: 1)
        let clarification = message(4, "buyer", "Only before lunch.", parent: 1)
        let other = message(5, "driver", "Who signs for parcels?")
        let all = [root, decision, other, followUp, clarification]
        report.update(try comments(report, all, resolved: [1: false]), failed: false)
        XCTAssertEqual(report.conversations.map(\.id), [1, 5])
        XCTAssertEqual(report.replies(to: root).map(\.id), [2, 3, 4])
        XCTAssertEqual(report.replies(to: root).compactMap(\.user?.login), ["buyer", "driver", "buyer"])
        XCTAssertTrue(report.canUse(decision))
        XCTAssertTrue(report.canUse(clarification))
        XCTAssertFalse(report.canUse(root))
        XCTAssertNil(report.feedback?.openCount)
        XCTAssertEqual(report.counts[path], 2)
        report.update(try comments(report, all, resolved: [1: true, 5: false]), failed: false)
        XCTAssertEqual(report.resolved.map(\.id), [1])
        XCTAssertEqual(report.conversations.map(\.id), [5])
        XCTAssertEqual(report.counts[path], 1)
        XCTAssertTrue(report.canUse(decision))
        XCTAssertEqual(report.replies(to: root).map(\.id), [2, 3, 4])
        XCTAssertEqual(report.feedback?.openCount, 1)
    }

    func testRefreshingAndSendingRejectStaleActionsButKeepFailedReplyText() async throws {
        let report = report()
        let root = message(1, "shop", "What time should we expect a delivery?")
        let reply = message(2, "driver", "After noon.", parent: 1)
        let changed = message(2, "driver", "Before noon.", parent: 1)
        let list = try comments(report, [root, reply])
        report.update(list, failed: false)
        report.drafts.text[root.id] = "Please ring the bell when you arrive."
        report.sending = true
        XCTAssertFalse(report.canUse(reply))
        report.sending = false
        report.update(try comments(report, [root, changed]), failed: false)
        XCTAssertFalse(report.canUse(reply))
        XCTAssertTrue(report.canUse(changed))
        report.update(nil, failed: true)
        XCTAssertNil(report.feedback)
        XCTAssertTrue(report.conversations.isEmpty)
        XCTAssertTrue(report.resolved.isEmpty)
        XCTAssertFalse(report.canUse(changed))
        XCTAssertEqual(report.drafts.text[root.id], "Please ring the bell when you arrive.")
        report.update(try comments(report, [reply]), failed: false)
        XCTAssertFalse(report.canUse(reply))
    }

    func testWrongDestinationCannotSupplyActionsEvenWhenCommentIDsMatch() async throws {
        let report = report()
        let root = message(1, "shop", "Which date applies?")
        let reply = message(2, "driver", "Friday.", parent: 1)
        let list = try comments(report, [root, reply])
        report.update(list, failed: false)
        XCTAssertTrue(report.canUse(reply))
        let wrong = PullRequestComments(
            target: try PullRequestTarget(input: "#73", repository: "another/docs"),
            pull: report.pull, canCompare: true, isCheckedOut: true, items: list.items, login: "dispatch")
        report.update(wrong, failed: false)
        XCTAssertNil(report.feedback)
        XCTAssertFalse(report.canUse(reply))
    }

    func testClosingWithoutChangingRevisionsKeepsTheDiscussionReadOnly() async throws {
        let report = report()
        let root = message(1, "shop", "Which date applies?")
        let reply = message(2, "driver", "Friday.", parent: 1)
        let list = try comments(report, [root, reply])
        report.update(list, failed: false)
        XCTAssertTrue(report.acceptsChanges)
        let closed = GitHubReviewClient.Pull(
            number: report.pull.number, title: report.pull.title, state: "closed",
            head: report.pull.head, base: report.pull.base)
        report.update(
            PullRequestComments(
                target: list.target, pull: closed, canCompare: true, isCheckedOut: true,
                items: list.items, login: list.login), failed: false)
        XCTAssertFalse(report.acceptsChanges)
        XCTAssertFalse(report.canUse(reply))
        XCTAssertEqual(report.replies(to: root).map(\.body), ["Friday."])
    }
}

extension PullReviewReportTests {
    func testDecisionPinsOnlyItsDiscussionIncludingEditsAndNewClarifications() throws {
        let report = report()
        let root = message(1, "shop", "Where do we deliver?")
        let answer = message(2, "buyer", "West entrance.", parent: 1)
        let list = try comments(report, [root, answer], resolved: [1: false])
        let agreed = try XCTUnwrap(PullDiscussion(list, root: 1))
        XCTAssertNil(PullDiscussion(list, root: 2))
        XCTAssertTrue(
            agreed.matches(
                try comments(report, [root, answer, message(3, "driver", "Who signs?")], resolved: [1: false])))
        XCTAssertFalse(agreed.matches(try comments(report, [root, answer], resolved: [1: true])))
        XCTAssertFalse(
            agreed.matches(
                try comments(report, [root, message(2, "buyer", "East entrance.", parent: 1)], resolved: [1: false])))
        XCTAssertFalse(
            agreed.matches(
                try comments(report, [root, message(2, "other", answer.body, parent: 1)], resolved: [1: false])))
        XCTAssertFalse(
            agreed.matches(
                try comments(
                    report, [root, answer, message(4, "buyer", "Only before lunch.", parent: 1)], resolved: [1: false]))
        )
        XCTAssertFalse(agreed.matches(try comments(report, [root], resolved: [1: false])))
    }
}
