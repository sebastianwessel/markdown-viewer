import Foundation
import XCTest

@testable import ReaderApp

final class AssistantDocumentContextTests: XCTestCase {
    private func atlas(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testAtlasKeepsTheAlarmDefinitionAndDrillTogether() throws {
        let source = try atlas("operations/rollback.md")
        let context = try XCTUnwrap(
            AssistantDocumentContext.select(
                source: source, question: "When does the alarm fire above 2% in eu-west?"))
        XCTAssertTrue(context.partial)
        XCTAssertEqual(context.excerpts.count, 1)
        XCTAssertTrue(context.text.contains("## Decide whether to turn back"))
        XCTAssertTrue(context.text.contains("A minute at exactly 2% breaks the streak."))
        XCTAssertTrue(context.text.contains("| Minute (UTC) |"))
        XCTAssertTrue(context.text.contains("09:07 UTC"))
        XCTAssertFalse(context.text.contains("### Read the stream contract"))
        XCTAssertLessThan(context.text.utf8.count, source.utf8.count)
        print("Atlas alarm evidence \(source.utf8.count) → \(context.text.utf8.count) bytes")
    }

    func testGermanAtlasQuestionUsesSharedWordsAcrossOneAlarmSection() throws {
        let source = try atlas("operations/rollback.md")
        let question = "Wann löst die Übung den Alarm aus? Zählen genau zwei Prozent oder eine fehlende Minute?"
        let context = try XCTUnwrap(AssistantDocumentContext.select(source: source, question: question))
        XCTAssertTrue(context.text.contains("The alarm fires after"))
        XCTAssertTrue(context.text.contains("A missing or empty minute also breaks it"))
        XCTAssertTrue(context.text.contains("09:07 UTC"))
        XCTAssertFalse(context.text.contains("## Restore service"))
    }

    func testSettingsWithDifferentScoresRemainInSourceOrder() throws {
        let source =
            "## Gateways\nProduction setting: REQUEST_TIMEOUT = 30 seconds.\n\n## Extra\n"
            + String(repeating: "See the battery charge.\n", count: 40)
            + "\n## Exports\nEXPORT_TIMEOUT = 20 seconds.\n"
        let question = "Compare the production setting REQUEST_TIMEOUT and EXPORT_TIMEOUT."
        let context = try XCTUnwrap(
            AssistantDocumentContext.select(source: source, question: question, maximumBytes: 256))
        XCTAssertEqual(context.excerpts.count, 2)
        XCTAssertTrue(context.text.contains("REQUEST_TIMEOUT = 30 seconds"))
        XCTAssertTrue(context.text.contains("EXPORT_TIMEOUT = 20 seconds"))
        XCTAssertFalse(context.text.contains("battery"))
        XCTAssertNil(try AssistantDocumentContext.select(source: source, question: question, maximumBytes: 75))
    }

    func testAtlasKeepsTableUnitsAndExcludesOtherSettings() throws {
        let source = try atlas("product/settings.md")
        for (question, required) in [
            ("What is the session timeout for production?", ["Session timeout (seconds)", "Production | 300"]),
            ("What is the search timeout?", ["measured in milliseconds", "Set the search timeout to 800."]),
            ("What is the default for import_timeout?", ["unit: seconds", "default: 45", "import_timeout: 60"]),
        ] {
            let context = try XCTUnwrap(
                AssistantDocumentContext.select(source: source, question: question, maximumBytes: 650))
            XCTAssertTrue(required.allSatisfy { context.text.contains($0) })
            XCTAssertFalse(context.text.contains("export timeout"))
            XCTAssertFalse(context.text.contains("Connection timeout"))
            XCTAssertLessThanOrEqual(context.text.utf8.count, 650)
            print("Atlas settings evidence \(source.utf8.count) → \(context.text.utf8.count) bytes")
        }
    }

    func testMapsOriginalRangesAcrossSeparatedSectionsWithoutChangingMarkdown() throws {
        let source =
            "Préface 👩🏽‍💻\r\n\r\n## West 🌍\r\nSet CACHE_WINDOW to 40 minutes.\r\n\r\n## Other\r\n"
            + String(repeating: "Another unrelated value.\r\n", count: 40)
            + "\r\n## East 🗝️\r\nSet CACHE_WINDOW to 50 minutes.\r\n"
        let context = try XCTUnwrap(
            AssistantDocumentContext.select(source: source, question: "Compare CACHE_WINDOW", maximumBytes: 240))
        XCTAssertEqual(context.ranges.count, 2)
        XCTAssertFalse(context.text.contains("unrelated"))
        XCTAssertTrue(context.text.hasPrefix("## West"))
        for (range, excerpt) in zip(context.ranges, context.excerpts) {
            XCTAssertEqual(Array((source as NSString).substring(with: range).utf8), Array(excerpt.utf8))
        }
        let original = source as NSString
        XCTAssertEqual(
            context.ranges.map(\.location),
            [original.range(of: "## West").location, original.range(of: "## East").location])
        let split = NSRange(location: original.range(of: "🌍").location, length: 1)
        XCTAssertNil(AssistantDocumentContext(source: source, ranges: [split]))
        XCTAssertNil(AssistantDocumentContext(source: source, ranges: [NSRange(location: NSNotFound, length: 2)]))
        XCTAssertNil(AssistantDocumentContext(source: source, ranges: Array(context.ranges.reversed())))
    }

    func testLargeSectionRetainsHeadingAndCompleteFencedEvidence() throws {
        let source =
            "# Client\n\n" + String(repeating: "Unrelated content.\n", count: 120)
            + "\n```yaml\nimport_timeout:\n\n  unit: seconds\n  default: 45\n```\n"
        let context = try XCTUnwrap(
            AssistantDocumentContext.select(source: source, question: "import_timeout", maximumBytes: 160))
        XCTAssertTrue(context.text.hasPrefix("# Client"))
        XCTAssertTrue(context.text.contains("```yaml\nimport_timeout:\n\n  unit: seconds\n  default: 45\n```"))
        XCTAssertFalse(context.text.contains("Unrelated content"))
        XCTAssertNil(try AssistantDocumentContext.select(source: source, question: "import_timeout", maximumBytes: 30))
    }

    func testImmediateFirstParagraphAndBroadQuestions() throws {
        let source = "# Client\nCACHE_WINDOW = 20 seconds.\n\n" + String(repeating: "Background text.\n", count: 160)
        let context = try XCTUnwrap(
            AssistantDocumentContext.select(source: source, question: "CACHE_WINDOW", maximumBytes: 100))
        XCTAssertEqual(context.excerpts, ["# Client", "CACHE_WINDOW = 20 seconds.\n"])
        let broad = String(repeating: "# Another version\nThe session timeout is unspecified.\n", count: 8)
        XCTAssertNil(
            try AssistantDocumentContext.select(source: broad, question: "Compare session timeout", maximumBytes: 220))
    }

    func testFocusedQuestionKeepsEveryRelevantSectionWhenTheProjectionStillSavesSpace() throws {
        let explanation = String(repeating: "この条件は担当者にも適用されます。", count: 25)
        let policies = (1...6).map { "## Edition \($0)\nBATCH_DELAY = \($0) minutes. \(explanation)\n" }
        let source = policies.joined() + "## Filing\nStore in the south wing."
        let context = try XCTUnwrap(AssistantDocumentContext.select(source: source, question: "Compare BATCH_DELAY"))
        XCTAssertEqual(context.excerpts, policies)
        XCTAssertEqual(context.text, policies.joined())
        XCTAssertFalse(context.text.contains("south wing"))
        XCTAssertTrue(context.matches(source))
        XCTAssertNil(try AssistantDocumentContext.select(source: policies.joined(), question: "Compare BATCH_DELAY"))
    }

    func testLocalPreflightCanTightenToCompleteBlocksButNeverDropAnotherMatchedSection() async throws {
        let first = "## Réception\n\nDESK_FEE is waived.\n\nKeep the jacket in the glove box."
        let second = "## Counter\n\nDESK_FEE is mandatory.\n\nReturn the ticket to the guide."
        let source = first + "\n\n" + second + "\n\n## Team\nContact the clerk."
        let query = "Compare DESK_FEE"
        let context = try await AssistantDocumentContext.localSelection(source: source, question: query) { input in
            if input.passages.contains(where: { $0.contains("glove box") }) {
                throw LocalEvidenceReasoner.Failure.context
            }
        }
        let match = try XCTUnwrap(context)
        XCTAssertTrue(match.text.contains("is waived."))
        XCTAssertTrue(match.text.contains("is mandatory."))
        XCTAssertFalse(match.text.contains("glove box"))
        XCTAssertFalse(match.text.contains("Contact the clerk."))
        let refused = try await AssistantDocumentContext.localSelection(source: source, question: query) { _ in
            throw LocalEvidenceReasoner.Failure.context
        }
        XCTAssertNil(refused)
    }

    func testAvoidsWeakGuessesAndUnnecessarySelection() throws {
        let source = try atlas("operations/rollback.md")
        for question in [
            "", "2%", "Tell me about this.", "What is the launch code for the lunar capsule?",
            "Should battery charge stay above 2%?",
        ] {
            XCTAssertNil(try AssistantDocumentContext.select(source: source, question: question, maximumBytes: 600))
        }
        XCTAssertNil(try AssistantDocumentContext.select(source: source, question: "the alarm", maximumBytes: 8192))
        XCTAssertNil(
            try AssistantDocumentContext.select(
                source: "CACHE_WINDOW " + String(repeating: "a", count: 512 * 1024), question: "CACHE_WINDOW"))
    }
}
