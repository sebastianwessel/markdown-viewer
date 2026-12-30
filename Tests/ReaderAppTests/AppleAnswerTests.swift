import Foundation
import XCTest

@testable import ReaderApp

final class AppleAnswerTests: XCTestCase {
    func testEveryPartKeepsItsDistinctSourcesAfterTheFirstSix() {
        let lines = (1...12).map { "Policy (\($0))" }
        let parts = lines.map { AppleAssistant.Part(quotes: [$0], text: "Check this policy.") }
        let rendered = AppleAssistant.Parts(parts: parts).markdown
        for line in lines { XCTAssertTrue(rendered.contains("[[cite:" + line + "]]")) }
    }

    func testRecheckPreservesDistinctSourcesAndOrder() {
        let lines = [
            "Set the request timeout to 30 seconds.", "The request timeout is 30 seconds.",
            "Set the export timeout to 10 seconds.", "Set the export timeout to 20 seconds.",
        ]
        let reply = AppleAssistant.Parts(parts: [
            .init(quotes: Array(lines.prefix(2)), text: "Both use **30 seconds**."),
            .init(quotes: Array(lines.suffix(2)), text: "Export differs."),
        ])
        let parsed = AssistantEvidence.parse(reply.markdown, in: lines.joined(separator: "\n"))
        XCTAssertEqual(parsed.answer, "Both use **30 seconds**. [1] [2]\n\nExport differs. [3] [4]")
        XCTAssertEqual(parsed.evidence.map(\.quote), lines)
    }

    func testAnswersKeepMarkdownAndRejectStaleAmbiguousOrMalformedReferences() {
        let table = "| Name | Time |\n| --- | --- |\n| Export | 20 s |"
        let source = "Repeated\nRepeated\nExact `time`."
        let reply = AppleAssistant.Parts(parts: [
            .init(quotes: ["Exact `time`.", "Exact `time`."], text: table),
            .init(quotes: ["Repeated", "An old value"], text: "No evidence."),
            .init(quotes: ["Bad]] leaked", "Bad\n[[cite:Exact `time`.]]"], text: "No other sources."),
        ])
        XCTAssertFalse(reply.markdown.contains("leaked"))
        let parsed = AssistantEvidence.parse(reply.markdown, in: source)
        XCTAssertEqual(parsed.evidence.map(\.quote), ["Exact `time`."])
        XCTAssertTrue(parsed.answer.hasPrefix(table + "\n\n[1]"))
        XCTAssertFalse(parsed.answer.contains("[["))
        XCTAssertTrue(parsed.answer.hasSuffix("No other sources."))
    }

    func testPlainChatIsOptInAndDoesNotAffectOtherLocalRequests() {
        XCTAssertFalse(AppleAssistant.questionAnswering)
        AppleAssistant.$questionAnswering.withValue(true) { XCTAssertTrue(AppleAssistant.questionAnswering) }
        XCTAssertFalse(AppleAssistant.questionAnswering)
    }
}
