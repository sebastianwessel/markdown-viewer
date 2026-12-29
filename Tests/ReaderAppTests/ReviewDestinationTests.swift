import Foundation
import XCTest

@testable import ReaderApp

final class ReviewDestinationTests: XCTestCase {
    private typealias Pull = GitHubReviewClient.Pull
    private let repository = "observatory/field-guide"

    private func pull(
        number: Int = 17, branch: String = "upload-limits", head: String = String(repeating: "b", count: 40),
        base: String = String(repeating: "a", count: 40), fork: String? = nil, state: String = "open",
        author: String? = "Ada"
    ) -> Pull {
        Pull(
            number: number, title: "Clarify the station upload limits", state: state,
            head: .init(ref: branch, sha: head, repo: .init(name: fork ?? repository)),
            base: .init(ref: "main", sha: base, repo: .init(name: repository)),
            user: author.map { .init(login: $0) })
    }

    private func comments(
        _ pull: Pull, login: String? = "ada", checkedOut: Bool = true, comparable: Bool = true,
        target: PullRequestTarget? = nil
    ) throws -> PullRequestComments {
        let target = try target ?? PullRequestTarget(input: String(pull.number), repository: repository)
        return PullRequestComments(
            target: target, pull: pull, canCompare: comparable, isCheckedOut: checkedOut, items: [], login: login)
    }

    func testOnlyVerifiedAuthorOnTheOpenCheckedOutPullGetsAnEditRoute() throws {
        let pinned = pull()
        let feedback = try comments(pinned)
        XCTAssertEqual(ReviewDestination.forPull(pinned, feedback: feedback), .author(pinned))
        XCTAssertEqual(ReviewDestination.forPull(pull(author: nil), feedback: feedback), .author(pinned))
        XCTAssertEqual(ReviewDestination.forPull(pinned, feedback: nil), .reviewer)
        for unavailable in try [
            comments(pinned, login: nil), comments(pinned, login: "bea"), comments(pull(author: nil)),
            comments(pinned, checkedOut: false), comments(pinned, comparable: false), comments(pull(state: "closed")),
            comments(pull(number: 18)), comments(pull(branch: "other-limits")),
            comments(pull(head: String(repeating: "c", count: 40))),
            comments(pull(base: String(repeating: "d", count: 40))),
            comments(pinned, target: PullRequestTarget(input: "18", repository: repository)),
            comments(pinned, target: PullRequestTarget(input: "17", repository: "museum/field-guide")),
        ] {
            XCTAssertEqual(ReviewDestination.forPull(pinned, feedback: unavailable), .reviewer)
        }
        XCTAssertEqual(ReviewDestination.forPull(pull(state: "closed"), feedback: feedback), .reviewer)
        XCTAssertEqual(ReviewDestination.forPull(pull(author: "bea"), feedback: feedback), .reviewer)
        let fork = pull(fork: "ada/field-guide")
        XCTAssertEqual(ReviewDestination.forPull(fork, feedback: try comments(fork)), .reviewer)
    }

    #if !APP_STORE
        func testCommittedFixRequiresTheReviewedDefinitionAndAnExactCheckoutOnlyForEditing() async throws {
            let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            let inspection = GitInspection()
            func git(_ arguments: String...) throws {
                _ = try inspection.run(
                    ["-c", "user.name=Station", "-c", "user.email=station@example.invalid"] + arguments, in: root)
            }
            let guide = root.appendingPathComponent("Checklist.md")
            let limits = root.appendingPathComponent("Limits.md")
            let instructions = "# Field station\n\n[Transfer limits](Limits.md)\n\nSet the upload timeout to 18.\n"
            let definition = "The upload timeout is measured in minutes.\n"
            try git("init", "-q", "-b", "main")
            try Data(definition.utf8).write(to: limits)
            try git("add", "Limits.md")
            try git("commit", "-qm", "Define station units")
            try git("checkout", "-qb", "upload-limits")
            try Data(instructions.utf8).write(to: guide)
            try git("add", "Checklist.md")
            try git("commit", "-qm", "Document the field station transfer")
            let pinned = try await inspection.snapshot(for: guide, baseline: .branch("refs/heads/main"))
            let head = try XCTUnwrap(pinned.currentCommit)
            let base = try XCTUnwrap(pinned.baseCommit)
            let author = ReviewDestination.author(pull(head: head, base: base))
            let fix = try XCTUnwrap(KnowledgeIndex.scan(root: root).fixes.first)
            XCTAssertEqual(fix.evidence.url, limits)
            XCTAssertEqual(fix.replacement, "Set the upload timeout to 18 minutes.")
            XCTAssertEqual(
                fix.proposedComment,
                knowledgeFixString("suggest") + "\n\n```suggestion\nSet the upload timeout to 18 minutes.\n```")
            XCTAssertFalse(fix.supports(nil, destination: .reviewer))
            XCTAssertTrue(fix.supports(nil, destination: .local))
            let guess = AssistantFindings.Item(
                kind: .fact, text: "Clarify the setting",
                evidence: [
                    AssistantEvidence(
                        number: 1, quote: "18", sourceRange: (instructions as NSString).range(of: "18"),
                        markerRange: NSRange())
                ], replacement: "18 seconds")
            XCTAssertNil(
                PassageChange.mapped(guess, in: pinned, diff: false),
                "A generated suggestion cannot choose a unit independently of the linked evidence")
            XCTAssertFalse(fix.supports(nil, destination: .history))
            XCTAssertTrue(fix.supports(pinned, destination: author))
            XCTAssertTrue(fix.supports(pinned, destination: .local))
            XCTAssertTrue(fix.supports(pinned, destination: .reviewer))
            XCTAssertFalse(fix.supports(pinned, destination: .history))
            XCTAssertFalse(fix.supports(pinned, destination: .author(pull(head: base, base: base))))
            XCTAssertFalse(
                fix.supports(pinned, destination: .author(pull(branch: "calibration", head: head, base: base))))

            // Same words in the checkout, but the definition now contradicts the reviewed revision.
            try Data(definition.replacing("minutes", with: "seconds").utf8).write(to: limits)
            let changedDefinition = try XCTUnwrap(KnowledgeIndex.scan(root: root).fixes.first)
            XCTAssertEqual(changedDefinition.replacement, "Set the upload timeout to 18 seconds.")
            XCTAssertFalse(changedDefinition.supports(pinned, destination: .reviewer))
            XCTAssertFalse(changedDefinition.supports(pinned, destination: author))
            try Data(definition.utf8).write(to: limits)

            try Data(instructions.replacing("18", with: "25").utf8).write(to: guide)
            let working = try await inspection.snapshot(for: guide)
            let changedGuide = try XCTUnwrap(KnowledgeIndex.scan(root: root).fixes.first)
            XCTAssertFalse(changedGuide.supports(pinned, destination: .reviewer))
            XCTAssertFalse(fix.supports(pinned, destination: author))
            XCTAssertTrue(changedGuide.supports(working, destination: .local))
            XCTAssertFalse(changedGuide.supports(working, destination: .reviewer))
            XCTAssertFalse(changedGuide.supports(working, destination: author))
            try Data(instructions.utf8).write(to: guide)

            // An unrelated branch may share the same tip. A reviewer can still
            // prepare feedback against those pinned bytes without checking it out.
            try git("checkout", "-qb", "calibration")
            XCTAssertFalse(fix.supports(pinned, destination: author))
            XCTAssertTrue(fix.supports(pinned, destination: .reviewer))
            try git("checkout", "-q", "upload-limits")
            try git("commit", "--allow-empty", "-qm", "Start the next review round")
            XCTAssertFalse(fix.supports(pinned, destination: author))
            XCTAssertFalse(fix.supports(pinned, destination: .local))
            XCTAssertTrue(fix.supports(pinned, destination: .reviewer))
        }
    #endif

    func testProposedCommentPreservesTheEntireMarkdownLineAndRejectsAnUnsafeReplacement() throws {
        let line = "  - 📷 Set the exposure to 45. Keep the ``` marker."
        let source = "# Night shift\r\n" + line + "\r\nContinue with calibration.\r\n"
        let url = URL(fileURLWithPath: "/field-guide/Checklist.md")
        func passage(_ quote: String, range: NSRange? = nil) -> RelatedPassage {
            RelatedPassage(
                url: url, bytes: Data(source.utf8), range: range ?? (source as NSString).range(of: quote),
                quote: quote, heading: nil, metadata: "", reason: .selection, score: 0)
        }
        let number = passage("45")
        func proposal(_ source: RelatedPassage, _ replacement: String) -> String? {
            KnowledgeFix(source: source, evidence: number, replacement: replacement).proposedComment
        }
        let comment = try XCTUnwrap(proposal(number, "45 seconds"))
        XCTAssertEqual(
            comment,
            knowledgeFixString("suggest") + "\n\n````suggestion\n"
                + "  - 📷 Set the exposure to 45 seconds. Keep the ``` marker.\n````")
        XCTAssertNil(proposal(passage("46", range: number.range), "46 seconds"))
        XCTAssertNil(proposal(passage("marker.\r\nContinue"), "marker."))
        for unsafe in ["", "45\0seconds", "45\nseconds", "45\rseconds", "45\u{2028}seconds"] {
            XCTAssertNil(proposal(number, unsafe))
        }
    }
}
