import XCTest

@testable import ReaderApp

final class AssistantEvidenceTests: XCTestCase {
    func testExploreChecksEachPointAgainstItsOwnOriginalEvidence() {
        let source = "🧭 Garden: 9 minutes.\nHarbor: 6 minutes.\nA pass is required.\nA pass is required."
        func grounded(_ answer: String) -> Bool {
            let parsed = AssistantEvidence.parse(answer, in: source, requireAllCitations: true)
            return AssistantEvidence.groundedLines(parsed.answer, evidence: parsed.evidence)
        }
        let garden = "[[cite:Garden: 9 minutes.]]"
        let harbor = "[[cite:Harbor: 6 minutes.]]"
        XCTAssertTrue(grounded("🧭 **Garten** · 9 Minuten. \(garden)\n\nHafen · 6 Minuten. \(harbor)"))
        XCTAssertTrue(grounded("Le jardin est à 9 minutes. \(garden)\n\nQuelle entrée préférez-vous ?"))
        XCTAssertTrue(grounded("Un justificatif est requis. [[cite:Harbor: 6 minutes.\nA pass is required.]]"))
        XCTAssertFalse(grounded("Un justificatif est requis. [[cite:A pass is required.]] \(garden)"))
        XCTAssertFalse(grounded("Harbor: 9 minutes. \(harbor)\nGarden: 6 minutes. \(garden)"))
        XCTAssertFalse(grounded("Garden: 9 seconds. \(garden)"))
        XCTAssertFalse(grounded("Garden: 9 minutes. \(garden)\nIs it 8 minutes away?"))
        XCTAssertFalse(grounded("Garden [9]. \(garden)"))
        XCTAssertFalse(grounded("Garden. \(garden) All other locations are closed."))
        XCTAssertFalse(grounded("Garden. \(garden) [[cite:wrong"))
        XCTAssertFalse(grounded(garden))
    }

    func testExploreSeparateDefinitionKeepsBothSourceLocations() {
        let value = "Set the wait limit to 30."
        let unit = "The wait limit is expressed in minutes."
        let answer = "La limite est de 30 [[cite:\(value)]]. L’unité est la minute [[cite:\(unit)]]."
        let parsed = AssistantEvidence.parse(answer, in: value + "\n" + unit, requireAllCitations: true)
        XCTAssertEqual(parsed.evidence.map(\.quote), [value, unit])
        XCTAssertTrue(AssistantEvidence.groundedLines(parsed.answer, evidence: parsed.evidence))
        let invalid = "La limite est de 30 secondes. [[cite:\(value)]] [[cite:\(unit)]]"
        let wrong = AssistantEvidence.parse(invalid, in: value + "\n" + unit, requireAllCitations: true)
        XCTAssertFalse(AssistantEvidence.groundedLines(wrong.answer, evidence: wrong.evidence))
    }

    func testExploreCombinesOnlyCompleteMatchingDefinitions() {
        let value = "Set the settling interval to 17."
        let definition = "The settling interval is measured in minutes."
        func accepts(_ claim: String, _ unit: String, extra: String = "") -> Bool {
            let context = value + "\n" + unit + extra
            let parsed = AssistantEvidence.parse(
                claim + " [[cite:\(value)]] [[cite:\(unit)]]", in: context, requireAllCitations: true)
            let ranges = [value, unit + extra].map { (context as NSString).range(of: $0) }
            return AssistantEvidence.groundedLines(parsed.answer, evidence: parsed.evidence, passages: ranges)
        }
        XCTAssertTrue(accepts("Die Wartezeit beträgt **17 Minuten**.", definition))
        XCTAssertTrue(accepts("17 Minuten: Der Wert 17 ist vorgegeben.", definition))
        XCTAssertFalse(accepts("17 Minuten: Der Wert 18 ist vorgegeben.", definition))
        XCTAssertFalse(accepts("17 minutes or 17 seconds", definition))
        XCTAssertFalse(accepts("Bake for 17 minutes, then rest for 17 minutes.", definition))
        XCTAssertFalse(accepts("17 seconds", definition))
        XCTAssertFalse(accepts("18 minutes", definition))
        XCTAssertFalse(accepts("17 minutes", "The heating interval is measured in minutes."))
        XCTAssertFalse(accepts("17 minutes", "The staging settling interval is measured in minutes."))
        XCTAssertFalse(accepts("17 minutes", "The settling interval is not measured in minutes."))
        XCTAssertFalse(accepts("17 minutes", definition, extra: " This applies only to old hardware."))
        XCTAssertTrue(
            PassageFacts.supportsDefinedDuration("8 hours", value: "PAUSE=8", definition: "PAUSE uses hours."))
        XCTAssertFalse(
            PassageFacts.supportsDefinedDuration("8 hours", value: "PAUSE=8", definition: "pause uses hours."))
        XCTAssertFalse(accepts("17 minutes", "The settling interval is measured in minutes or seconds."))
    }

    func testMeasurementDefinitionsAreMatchedBySubjectInTheSourceLanguage() {
        for (value, definition, answer) in [
            ("Setze die Dauer auf 42.", "Die Dauer wird in Stunden gemessen.", "42 hours"),
            ("Dauer: 24", "Die Dauer wird in ms angegeben.", "24 milliseconds"),
            ("interval=12", "The interval is measured in s.", "12 Sekunden"),
            ("plazo: 8", "El plazo se mide en segundos.", "8 Sekunden"),
            ("durata=27", "La durata si misura in minuti.", "27 minutes"),
            ("待機時間：13。", "待機時間の単位は秒です。", "13 seconds"),
            ("持续时间：21", "持续时间的单位是分钟。", "21 Minuten"),
        ] {
            XCTAssertTrue(
                PassageFacts.supportsDefinedDuration(answer, value: value, definition: definition), definition)
            XCTAssertFalse(
                PassageFacts.supportsDefinedDuration(answer, value: "OTHER" + value, definition: definition), definition
            )
        }
        for invalid in [
            "Die Dauer wird nicht in Stunden angegeben.", "Die Dauer wird in Stunden oder Minuten angegeben.",
            "Die maximale Dauer wird in Stunden gemessen.", "Die Dauer wird in Stunden gemessen. Nur für Gäste.",
        ] {
            XCTAssertFalse(PassageFacts.supportsDefinedDuration("42 hours", value: "Dauer: 42", definition: invalid))
        }
        XCTAssertFalse(
            PassageFacts.supportsDefinedDuration("42 µs", value: "interval=42", definition: "The interval uses us."))
    }

    func testLocalizedQuotationMarksStillRequireOneExactOriginal() {
        let source = "Réserver le matin. Reserve in the morning. Repeat. Repeat."
        let reply = "Verweis [[cite:„Réserver le matin.“]] [[cite:«Repeat.»]] [[cite:„Morgens reservieren.“]]"
        let parsed = AssistantEvidence.parse(reply, in: source)
        XCTAssertEqual(parsed.evidence.map(\.quote), ["Réserver le matin."])
        let literal = AssistantEvidence.parse("Text [[cite:「原文」]]", in: "「原文」")
        XCTAssertEqual(literal.evidence.first?.quote, "「原文」")
    }

    func testHeadingLabelRequiresAdjacentOriginalLinesAndApprovedContext() {
        let reply = "Definition [[cite:## Définitions: Le prix inclut la TVA.]]"
        let source = "## Définitions\r\nLe prix inclut la TVA."
        XCTAssertEqual(AssistantEvidence.parse(reply, in: source).evidence.first?.quote, source)
        for text in [
            "## Definitions\nLe prix inclut la TVA.", "## Définitions\nException\nLe prix inclut la TVA.",
            source + "\nLe prix inclut la TVA.", source + " Autre condition.",
        ] {
            XCTAssertTrue(AssistantEvidence.parse(reply, in: text).evidence.isEmpty)
        }
        let allowed = (source as NSString).range(of: "Le prix inclut la TVA.")
        XCTAssertTrue(AssistantEvidence.parse(reply, in: source, allowedRanges: [allowed]).evidence.isEmpty)
    }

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
        let parsed = AssistantEvidence.parse(reply, in: source)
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

    func testAnalysisKeepsEvidenceForEveryFinding() {
        let quotes = (1...25).map { "value-\($0)." }
        let answer = quotes.map { "[fact] Reading [[cite:\($0)]]" }.joined(separator: "\n")
        let parsed = AssistantEvidence.parse(answer, in: quotes.joined(separator: "\n"))
        XCTAssertEqual(parsed.evidence.map(\.quote), quotes)
        XCTAssertFalse(parsed.answer.contains("[[cite:"))
    }

    func testLongMultilingualQuoteAndLaterCitationsKeepTheirTargets() {
        let long = String(repeating: "é", count: 2048)
        let lines = (1...7).map { "Claim. [[cite:part\($0)]]" }
        let context = long + (1...7).map { " part\($0)" }.joined()
        let parsed = AssistantEvidence.parse("Start. [[cite:\(long)]] " + lines.joined(separator: " "), in: context)
        XCTAssertEqual(parsed.evidence.map(\.quote), [long] + (1...7).map { "part\($0)" })
        XCTAssertFalse(parsed.answer.contains("[["))
        XCTAssertTrue(parsed.answer.hasSuffix("Claim. [7] Claim. [8]"))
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
