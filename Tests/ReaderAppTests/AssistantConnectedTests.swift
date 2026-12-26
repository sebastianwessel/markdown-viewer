import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantConnectedTests: XCTestCase {
    private let atlas = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
    private func passage(_ file: String, _ quote: String) throws -> AssistantPassage {
        let url = atlas.appendingPathComponent(file)
        let bytes = try Data(contentsOf: url)
        let text = try XCTUnwrap(String(data: bytes, encoding: .utf8))
        return AssistantPassage(url: url, bytes: bytes, range: (text as NSString).range(of: quote))
    }

    func testAtlasPassageReviewSharesOnlyChosenExcerptsAndResolvesOriginalOffsets() throws {
        let first = try passage("operations/rollback.md", "five consecutive complete minutes above 2%")
        let second = try passage("operations/rollout.md", "exceeds **2% for five consecutive minutes**")
        let project = try XCTUnwrap(AssistantProject(passages: [first, second]))
        XCTAssertTrue(project.excerptsOnly)
        XCTAssertTrue(project.editable)
        XCTAssertFalse(project.source.contains("09:07 UTC"))
        XCTAssertFalse(project.source.contains("owner:"))
        let quoted = AssistantEvidence.parse("[[cite:above 2%]]", in: project.source)
        let found = try XCTUnwrap(project.resolve(XCTUnwrap(quoted.evidence.first)))
        XCTAssertEqual(found.0, first.url)
        XCTAssertEqual(found.1, (String(decoding: first.bytes, as: UTF8.self) as NSString).range(of: "above 2%"))
        let diagram = try passage("diagrams/recovery.mmd", "Above 2%?")
        let mixed = try XCTUnwrap(AssistantProject(passages: [first, diagram]))
        XCTAssertFalse(mixed.editable)
        XCTAssertNil(AssistantProject(passages: [first, first]))
        XCTAssertNil(
            AssistantProject(passages: [.init(url: first.url, bytes: Data("wrong".utf8), range: NSRange(0..<5))]))
    }

    func testAtlasCheckpointOmitsUnchangedRowsBetweenPolicyAndSQL() throws {
        let before = try String(contentsOf: atlas.appendingPathComponent("operations/rollback.md"), encoding: .utf8)
        let after = before.replacingOccurrences(of: "above 2%", with: "at least 2%")
            .replacingOccurrences(of: "2026-06-16 09:07:00", with: "2026-06-16 09:05:00")
        let patch = try XCTUnwrap(AssistantCheckpoint.changes(from: before, to: after))
        XCTAssertTrue(patch.contains("above 2%"))
        XCTAssertTrue(patch.contains("at least 2%"))
        XCTAssertTrue(patch.contains("2026-06-16 09:05:00"))
        XCTAssertFalse(patch.contains("09:01 | 12 | 600"))
        XCTAssertFalse(patch.contains("Remove one partition"))
        XCTAssertEqual(patch.components(separatedBy: "\n@@\n").count, 2)
    }

    func testJudgmentFollowsVerifiedEvidenceOnlyAndReopensChangedDependency() throws {
        func turn(_ text: String, _ body: String) -> AssistantConversation.Turn {
            let parsed = AssistantEvidence.parse(body, in: text, analysis: true)
            return .init(question: "Review", answer: parsed.answer, evidence: parsed.evidence)
        }
        let source = "# Policy\n\nAbove 2%.\n\n# Drill\n\nMove at 09:07.\n\n# Notes\n\nRetain counters.\n\nLast note."
        let decision = "[conflict] Check timing [[cite:Above 2%.]] [[cite:Move at 09:07.]]"
        let note = "[question] Archive? [[cite:Retain counters.]]"
        let review = AssistantOverview()
        review.load(source: source, turn: turn(source, decision + "\n" + note))
        review.mark(0, .reviewed, revision: review.revision)
        review.mark(1, .dismissed, revision: review.revision)
        let changed = source.replacingOccurrences(of: "Move at 09:07.", with: "Do not move. Move at 09:07.")
        let next = AssistantOverview()
        next.inheritJudgments(from: review)
        next.load(source: changed, turn: turn(changed, note + "\n" + decision))
        XCTAssertEqual(next.status.count, 1)
        XCTAssertEqual(next.status[1], .dismissed)
        let repeated = changed + "\nRetain counters."
        next.load(source: repeated, turn: turn(repeated, note))
        XCTAssertTrue(next.status.isEmpty)
    }

    func testFeedbackKeepsThreadOwnershipAndOmitsResolvedComments() throws {
        let branch = GitHubReviewClient.Pull.Branch(ref: "topic", sha: "abc", repo: .init(name: "org/docs"))
        let pull = GitHubReviewClient.Pull(number: 7, title: "Test", state: "open", head: branch, base: branch)
        let target = try PullRequestTarget(input: "#7", repository: "org/docs")
        func comment(_ id: Int, reply: Int? = nil) -> PullRequestComment {
            .init(
                id: id, path: "plan.md", body: "comment-\(id)", user: .init(login: "reader"), line: 42,
                originalLine: 42,
                side: "RIGHT", commit: id == 4 ? "old" : "abc", startLine: nil, startSide: nil,
                kind: "line", inReplyTo: reply)
        }
        var comments = PullRequestComments(
            target: target, pull: pull, canCompare: true, isCheckedOut: false,
            items: [comment(1), comment(2, reply: 1), comment(3), comment(4)], login: "private-name")
        comments.setThreads([
            1: .init(
                comments: .init(nodes: []), id: "open", isResolved: false, viewerCanResolve: false,
                viewerCanUnresolve: false),
            3: .init(
                comments: .init(nodes: []), id: "closed", isResolved: true, viewerCanResolve: false,
                viewerCanUnresolve: true),
        ])
        let result = try XCTUnwrap(AssistantFeedback(comments))
        XCTAssertEqual(result.discussions.map(\.root), [1, 4])
        XCTAssertEqual(result.discussions[0].comments.map(\.id), [1, 2])
        XCTAssertEqual(result.discussions[0].comments.first?.author, "reader")
        XCTAssertNil(result.discussions[1].resolved)
        XCTAssertEqual(result.discussions[1].comments[0].outdated, true)
        let source = try XCTUnwrap(result.source)
        let one = try XCTUnwrap(AssistantFeedback(comments, including: [comment(1), comment(2, reply: 1)]))
        XCTAssertEqual(one.discussions.map(\.root), [1])
        XCTAssertNil(AssistantFeedback(comments, including: [comment(1)]))
        XCTAssertFalse(try XCTUnwrap(one.source).contains("comment-4"))
        XCTAssertFalse(source.contains("comment-3"))
        XCTAssertFalse(source.contains("private-name"))
        XCTAssertFalse(source.contains("viewerCanResolve"))
        XCTAssertTrue(AssistantConversation.Scope.feedback.sensitive)
    }
}
