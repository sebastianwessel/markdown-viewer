import XCTest

@testable import ReaderApp

final class LocalEvidenceGapTests: XCTestCase {
    typealias Reasoner = LocalEvidenceReasoner

    func testOnlyCompetingSpellingGetsANameHintAndQuotesStayLiteral() {
        let passages = ["slotKey = 76", "`slotkey`: 27", "Another slotKey.", "delayMS: 300"]
        var input = Reasoner.Input(question: "Explain", passages: passages, language: "English")
        let plain = input.sources
        input.identifierSubject = "What does delayMS do?"
        XCTAssertEqual(input.sources, plain)
        input.identifierSubject = "Compare slotKey and slotkey."
        XCTAssertEqual(input.sources, plain)
        input.identifierSubject = "What is slotKey?"
        input.historicalIDs = [2]
        let labels = input.sources.components(separatedBy: "\n")
        XCTAssertEqual(labels[0], input.source(1) + " (Exact identifier)")
        XCTAssertEqual(labels[1], input.source(2) + " (Different identifier, not evidence for the requested key)")
        XCTAssertTrue(labels[1].contains("historical source"))
        XCTAssertEqual(labels[2], input.source(3))
        XCTAssertEqual(labels[3], input.source(4))
        XCTAssertEqual(input.passages, passages)
    }

    func testHistoricalScopeFollowsTheEligibleSources() {
        var input = Reasoner.Input(question: "What applies now?", passages: ["Pin", "Rule"], language: "English")
        XCTAssertFalse(input.onlyHistoricalEvidence)
        input.historicalIDs = [2]
        XCTAssertFalse(input.onlyHistoricalEvidence)
        input.purpose = .explanation
        XCTAssertTrue(input.onlyHistoricalEvidence)
        input.historicalIDs = [1]
        XCTAssertFalse(input.onlyHistoricalEvidence)
        input.purpose = .question
        input.historicalIDs = [1, 2]
        XCTAssertTrue(input.onlyHistoricalEvidence)
    }

    func testRecoveryAcceptsAnExplicitGapWithoutInventingASource() throws {
        let missing = """
            parts:
              - detail: "Où ?"
                evidence: []
                answer: ""
            """
        let response = try Reasoner.recover(missing, passages: ["Le groupe se réunit lundi."])
        XCTAssertEqual(response.points, [.init(detail: "Où ?", sources: [], answer: "")])
        XCTAssertFalse(response.rejected)
    }

    func testBlankGuidedAnswersDoNotAttachAnUnrelatedSourceOrHideSupportedParts() async throws {
        let subject = Reasoner.Point(detail: "Meeting place?", sources: [1], answer: "At the observatory.")
        let missing = Reasoner.Point(detail: "Who holds the key?", sources: [2], answer: " ")
        let blank = Reasoner.Point(detail: "", sources: [], answer: "")
        let passages = ["Meet at the observatory.", "The key opens the cabinet."]
        let result = try await Reasoner.review(
            [(subject, .supported), (missing, .supported), (blank, .unknown)], passages: passages
        ) { _ in
            XCTFail("No answer to repair")
            return ""
        }
        XCTAssertFalse(result.rejected)
        XCTAssertEqual(
            result.points, [subject, .init(detail: missing.detail, sources: [], answer: ""), blank])
        // Rendering independently checks the points before attaching citations.
        let checked = Reasoner.validate(result.points, passages: passages)
        XCTAssertFalse(checked.rejected)
        XCTAssertEqual(checked.points, result.points)
    }

    func testAnEmptyAnswerStillRequiresValidSourceIDsAndPlainFields() {
        let malformed: [Reasoner.Point] = [
            .init(detail: "Who?", sources: [2], answer: ""),
            .init(detail: "Who?", sources: [1, 1], answer: ""),
            .init(detail: "When?\nWho?", sources: [], answer: ""),
            .init(detail: " ", sources: [1], answer: "Use the lift."),
        ]
        let result = Reasoner.validate(malformed, passages: ["Use the lift."])
        XCTAssertTrue(result.rejected)
        XCTAssertTrue(result.points.isEmpty)
    }
}
