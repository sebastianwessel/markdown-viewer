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

    func testLocalModelSingleBracketFollowUpStillRequiresUniqueEvidence() {
        let context = "Ridge Ridge\nlet walkingMinutes = 90"
        let reply = "90 Minuten. [cite:let walkingMinutes = 90] [cite:Ridge] [cite:invented]"
        let parsed = AssistantEvidence.parse(reply, in: context)
        XCTAssertEqual(parsed.answer, "90 Minuten. [1]")
        XCTAssertEqual(parsed.evidence.map(\.quote), ["let walkingMinutes = 90"])
        let literal = "`[cite:let walkingMinutes = 90]` [cite:90](example.md) [cite:90][id]"
        XCTAssertEqual(AssistantEvidence.parse(literal, in: context).answer, literal)
    }

    func testOnDeviceExcerptMarkersStillRequireUniqueSources() {
        let reply = "Gateway [[excerpt:The request timeout is 30 seconds.]] [[excerpt:invented]] [[excerpt:seconds]]"
        let source = "Set the export timeout to 10 seconds. The request timeout is 30 seconds."
        let result = AssistantEvidence.parse(reply, in: source)
        XCTAssertEqual(result.evidence.map(\.quote), ["The request timeout is 30 seconds."])
        XCTAssertEqual(result.answer.trimmingCharacters(in: .whitespaces), "Gateway [1]")
        let code = "`[[excerpt:Gateway]]`"
        XCTAssertEqual(AssistantEvidence.parse(code, in: "Gateway").answer, code)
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

    func testCodexMultilineCitationDoesNotLeavePhantomFindings() throws {
        let quote = "1. Sign in.\n3. Verify the deployment."
        let source = "title: East Quay pilot\nstatus: draft\n" + quote
        let reply = """
            Pilot draft. [[cite:title: East Quay pilot
            status: draft]]
            [question] Which step is missing? [[cite:\(quote)]]
            """
        let parsed = AssistantEvidence.parse(reply, in: source, analysis: true)
        XCTAssertEqual(parsed.answer, "Pilot draft. [1]\n[question] Which step is missing? [2]")
        XCTAssertEqual(parsed.evidence.last?.quote, quote)
        XCTAssertEqual(parsed.evidence.last?.sourceRange, (source as NSString).range(of: quote))
        let missing = AssistantEvidence.parse("Check. [[cite:wrong\nwrong]]", in: source)
        XCTAssertTrue(missing.evidence.isEmpty)
        XCTAssertEqual(missing.answer, "Check.")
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

    func testAnalysisCanCiteBothSidesOfTwelveFindings() {
        let quotes = (1...25).map { "value-\($0)." }
        let answer = quotes.map { "[fact] Reading [[cite:\($0)]]" }.joined(separator: "\n")
        let parsed = AssistantEvidence.parse(answer, in: quotes.joined(separator: "\n"), analysis: true)
        XCTAssertEqual(parsed.evidence.map(\.quote), Array(quotes.prefix(24)))
        XCTAssertFalse(parsed.answer.contains("[[cite:"))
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
        chat.append(question: "Why?", answer: answer, scope: .document, provider: .external(.claude))
        XCTAssertEqual(chat.turns(scope: .document, provider: .external(.claude)).first?.evidence.count, 1)
        XCTAssertFalse(chat.hasRecentContext(scope: .document, provider: .external(.claude)))
        XCTAssertEqual(
            chat.prompt("Next?", scope: .document, provider: .external(.claude)),
            chat.prompt("Next?", scope: .document, provider: nil))
    }

    func testFollowUpsIncludeOnlyVerifiedQuotesFromTheSelectedScopeAndProvider() throws {
        var chat = AssistantConversation(
            markdown: "Private", diff: "-old\n+new", selection: "here", current: "new", previous: "old")
        let answer = "A [9] claim. [[cite:Private]] [[cite:here]] Another. [[cite:here]]"
        chat.append(question: "Why?", answer: answer, scope: .selection, provider: .external(.codex))
        let turn = try XCTUnwrap(chat.turns(scope: .selection, provider: .external(.codex)).first)
        XCTAssertEqual(turn.answer, "A [9] claim. [1] Another. [2]")
        XCTAssertEqual(turn.evidence.map(\.quote), ["here", "here"])
        let prompt = chat.prompt("Explain [2]", scope: .selection, provider: .external(.codex))
        XCTAssertTrue(prompt.contains("A [9] claim. [1] Another. [2]\n[1] “here”\n[2] “here”"))
        XCTAssertFalse(chat.prompt("Next?", scope: .selection, provider: .external(.claude)).contains("[2] “here”"))
        XCTAssertFalse(chat.prompt("Next?", scope: .current, provider: .external(.codex)).contains("[2] “here”"))
        for hidden in ["Private", "[[cite:here]]", "-old"] {
            XCTAssertFalse(prompt.contains(hidden))
        }
        XCTAssertTrue(prompt.contains("[[cite:"))
        chat.replaceSelection("different")
        XCTAssertTrue(chat.turns(scope: .selection, provider: .external(.codex)).isEmpty)
        chat.append(question: "Why?", answer: answer, scope: .selection, provider: .external(.codex))
        XCTAssertEqual(chat.turns(scope: .selection, provider: .external(.codex)).first?.evidence, [])
    }
}
