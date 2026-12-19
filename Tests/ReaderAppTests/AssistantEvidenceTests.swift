import XCTest

@testable import ReaderApp

final class AssistantEvidenceTests: XCTestCase {
    func testOnlyExactVerbatimCitationsReceiveNumbersAndUTF16Offsets() {
        let context = "# 🦊\r\nUse **compact mode** or `reset`.\r\nTry 你好世界."
        let reply = "🦊 Enable it. [[ Cite : Use **compact mode** ]] Or reset. [[cite:`reset`]]\n[[cite:你好世界]]"
        let parsed = AssistantEvidence.parse(reply, in: context)
        XCTAssertEqual(parsed.answer, "🦊 Enable it. [1] Or reset. [2]\n[3]")
        XCTAssertEqual(parsed.evidence.map(\.number), [1, 2, 3])
        XCTAssertEqual(parsed.evidence.map(\.quote), ["Use **compact mode**", "`reset`", "你好世界"])
        for item in parsed.evidence {
            XCTAssertEqual((context as NSString).substring(with: item.sourceRange), item.quote)
            XCTAssertEqual((parsed.answer as NSString).substring(with: item.markerRange), "[\(item.number)]")
        }
    }

    func testMissingOverlappingAmbiguousOrAlteredQuotesAreOmitted() {
        let context = "twice twice ABABA ignore 😊 title é and unique."
        for quote in ["twice", "ABA", "invented", "UNIQUE", "e\u{301}", "😊", " ", "", "https://example.com"] {
            let parsed = AssistantEvidence.parse("Keep. [[cite:\(quote)]] Next. [[cite:unique]]", in: context)
            XCTAssertEqual(parsed.answer, "Keep. Next. [1]", quote)
            XCTAssertEqual(parsed.evidence.map(\.quote), ["unique"], quote)
        }
    }

    func testMarkdownBracketsAndSpacingBeforePunctuationArePreserved() {
        let parsed = AssistantEvidence.parse("Open [[cite:[Docs]]], then exit [[cite:wrong]].", in: "[Docs](intro.md)")
        XCTAssertEqual(parsed.answer, "Open [1], then exit.")
        XCTAssertEqual(parsed.evidence.map(\.quote), ["[Docs]"])
    }

    func testUnfinishedCitationRecoversAtNextLineAndNoEmptyReplyIsStored() {
        let parsed = AssistantEvidence.parse("Claim. [[cite:here\nNext. [[cite:there]]", in: "here and there")
        XCTAssertEqual(parsed.answer, "Claim.\nNext. [1]")
        XCTAssertEqual(parsed.evidence.map(\.quote), ["there"])
        let empty = AssistantEvidence.parse("[[cite:  ]]", in: "text")
        XCTAssertTrue(empty.evidence.isEmpty)
        XCTAssertFalse(empty.answer.isEmpty)
        XCTAssertFalse(empty.answer.contains("[["))
    }

    func testExamplesInCodeAndModelSuppliedLinksNeverProduceNavigationTargets() {
        let example = """
            [1](file:///etc/hosts) and `[[cite:here]]`
            ```md
            [[cite:here]]
            ```
            ~~~
            [[cite:here]]
            ~~~
            """
        let untouched = AssistantEvidence.parse(example, in: "here")
        XCTAssertEqual(untouched.answer, example)
        XCTAssertTrue(untouched.evidence.isEmpty)
        let parsed = AssistantEvidence.parse(example + "\nClaim. [[cite:here]]", in: "here")
        XCTAssertEqual(parsed.answer, example + "\nClaim. [1]")
        XCTAssertEqual(parsed.evidence.count, 1)
        XCTAssertEqual(parsed.evidence.first?.markerRange.location, example.utf16.count + "\nClaim. ".utf16.count)
    }

    func testCitationCountAndQuoteBytesAreBounded() {
        let long = String(repeating: "é", count: 513)
        let lines = (1...7).map { "Claim. [[cite:part\($0)]]" }
        let context = long + (1...7).map { " part\($0)" }.joined()
        let parsed = AssistantEvidence.parse("Start. [[cite:\(long)]] " + lines.joined(separator: " "), in: context)
        XCTAssertEqual(parsed.evidence.map(\.quote), (1...6).map { "part\($0)" })
        XCTAssertFalse(parsed.answer.contains("[["))
        XCTAssertTrue(parsed.answer.hasSuffix("Claim. [6] Claim."))
    }

    func testAReferenceThatExceedsTheHistoryLimitOmitsTheWholeExchange() {
        let quote = String(repeating: "界", count: 300)
        var chat = AssistantConversation(markdown: quote, diff: nil, selection: nil)
        let answer = String(repeating: "x", count: 32_000) + " [[cite:\(quote)]]"
        chat.append(question: "Why?", answer: answer, scope: .document, provider: .claude)
        XCTAssertEqual(chat.turns(scope: .document, provider: .claude).first?.evidence.count, 1)
        XCTAssertFalse(chat.hasRecentContext(scope: .document, provider: .claude))
        XCTAssertEqual(
            chat.prompt("Next?", scope: .document, provider: .claude),
            chat.prompt("Next?", scope: .document, provider: nil))
    }

    func testFollowUpsIncludeOnlyVerifiedQuotesFromTheSelectedScopeAndProvider() throws {
        var chat = AssistantConversation(
            markdown: "Private", diff: "-old\n+new", selection: "here", current: "new", previous: "old")
        let answer = "A [9] claim. [[cite:Private]] [[cite:here]] Another. [[cite:here]]"
        chat.append(question: "Why?", answer: answer, scope: .selection, provider: .codex)
        let turn = try XCTUnwrap(chat.turns(scope: .selection, provider: .codex).first)
        XCTAssertEqual(turn.answer, "A [9] claim. [1] Another. [2]")
        XCTAssertEqual(turn.evidence.map(\.quote), ["here", "here"])
        let prompt = chat.prompt("Explain [2]", scope: .selection, provider: .codex)
        XCTAssertTrue(prompt.contains("A [9] claim. [1] Another. [2]\n[1] “here”\n[2] “here”"))
        XCTAssertFalse(chat.prompt("Next?", scope: .selection, provider: .claude).contains("[2] “here”"))
        XCTAssertFalse(chat.prompt("Next?", scope: .current, provider: .codex).contains("[2] “here”"))
        for hidden in ["Private", "[[cite:here]]", "-old"] {
            XCTAssertFalse(prompt.contains(hidden))
        }
        #if APP_STORE
            XCTAssertFalse(prompt.contains("[[cite:"))
        #else
            XCTAssertTrue(prompt.contains("[[cite:"))
        #endif
        chat.replaceSelection("different")
        XCTAssertTrue(chat.turns(scope: .selection, provider: .codex).isEmpty)
        chat.append(question: "Why?", answer: answer, scope: .selection, provider: .codex)
        XCTAssertEqual(chat.turns(scope: .selection, provider: .codex).first?.evidence, [])
    }
}
