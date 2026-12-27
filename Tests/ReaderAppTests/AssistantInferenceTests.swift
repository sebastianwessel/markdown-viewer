import Foundation
import XCTest

@testable import ReaderApp

final class AssistantInferenceTests: XCTestCase {
    typealias Point = LocalEvidenceReasoner.Point

    private func selection(_ text: String) -> (AssistantConversation, AssistantTurn) {
        let conversation = AssistantConversation(markdown: "Other document", diff: nil, selection: text)
        let turn = AssistantTurn(
            question: "What do I need?", provider: .onDevice, scope: .selection, project: nil,
            replying: nil, analyzing: false, focused: nil, exploring: false, requireCheckedEvidence: false)
        return (conversation, turn)
    }

    func testRejectsForgedReferencesExtraQuantitiesAndDuplicateIDs() {
        let supported = Point(detail: "Location", sources: [1], answer: "Meet in room 18.")
        let result = LocalEvidenceReasoner.validate(
            [
                supported, supported,
                Point(detail: "Location", sources: [.min], answer: "Room 18"),
                Point(detail: "Location", sources: [2], answer: "Room 18"),
                Point(detail: "Location", sources: [1, 1], answer: "Room 18"),
                Point(detail: "Location", sources: [1], answer: "Room 78"),
                Point(detail: "Location", sources: [1], answer: "Room 18 [cite:other]"),
                Point(detail: "Location", sources: [1], answer: "Room 18\nAnother claim"),
            ], passages: ["Meeting room 18"])
        XCTAssertTrue(result.rejected)
        XCTAssertEqual(result.points, [supported])
    }

    func testReviewRegressionUnitDoesNotValidateAnUnrelatedRetry() {
        let passages = ["Set the request timeout to 30.", "The request timeout is measured in seconds."]
        func accepts(_ answer: String) -> Bool {
            let result = LocalEvidenceReasoner.validate(
                [Point(detail: "supported", sources: [1, 2], answer: answer)], passages: passages, finding: .supported)
            return !result.rejected && result.points.map(\.answer) == [answer]
        }
        XCTAssertFalse(accepts("The timeout is 30 seconds [S1] and retries wait 30 seconds [S2]."))
        XCTAssertFalse(accepts("The timeout is 30 seconds [S1] and retries wait 30 minutes [S2]."))
        XCTAssertFalse(accepts("The timeout is 30 [S1] and retries wait 30 seconds [S2]."))
        XCTAssertFalse(accepts("Retries wait 30 seconds [S1][S2]."))
        XCTAssertFalse(accepts("[S1, S2] Retries wait 30 seconds."))
        XCTAssertFalse(accepts("The request timeout is 30 seconds [S1]. The export timeout is 30 seconds [S2]."))
        XCTAssertTrue(accepts("The timeout is 30 seconds [S1]. The unit is seconds [S2]."))
        XCTAssertTrue(accepts("The timeout is 30 seconds [S1]. The request timeout remains 30 seconds [S2]."))
    }

    func testReviewRegressionGermanValueAndUnit() {
        let german = ["Wartezeit: 30.", "Die Wartezeit wird in Sekunden angegeben."]
        let answer = "Die Wartezeit beträgt 30 Sekunden [S1] [S2]."
        let result = LocalEvidenceReasoner.validate(
            [Point(detail: "supported", sources: [1, 2], answer: answer)], passages: german, finding: .supported)
        XCTAssertFalse(result.rejected)
    }

    func testOneJoinedDurationCannotJustifyAnotherActionInAnyCitationOrder() {
        let passages = ["La durée se mesure en minutes.", "durée : 12."]
        let supported = Point(detail: "Length", sources: [2, 1], answer: "Allow 12 minutes [S2, S1].")
        for answer in [
            "[S2] Allow 12 minutes. [S1] Repeat every 12 minutes.",
            "Allow 12 minutes [S1]. Repeat every 12 minutes [S2].",
            "Allow 12 minutes and repeat every 12 minutes [S2, S1].",
            "Allow 12 minutes [S2][S1]. Repeat every 12 minutes.",
        ] {
            let result = LocalEvidenceReasoner.validate(
                [supported, Point(detail: "Frequency", sources: [1, 2], answer: answer)], passages: passages)
            XCTAssertTrue(result.rejected, answer)
            XCTAssertEqual(result.points, [supported], answer)
        }
    }

    func testDefinedDurationKeepsItsSeparateCitations() {
        let passages = ["Set the request timeout to 30.", "The request timeout is measured in seconds."]
        func accepts(_ answer: String) -> Bool {
            let result = LocalEvidenceReasoner.validate(
                [Point(detail: "supported", sources: [1, 2], answer: answer)], passages: passages, finding: .supported)
            return !result.rejected && result.points.map(\.answer) == [answer]
        }
        // Observed from the on-device model with a German interface.
        XCTAssertTrue(
            accepts(
                "Die Phrase 'Timeout auf 30' bedeutet, dass die Wartezeit für eine Anfrage 30 Sekunden beträgt, wie in [S1] angegeben und da die Wartezeit in Sekunden gemessen wird, wie in [S2] beschrieben."
            ))
        XCTAssertTrue(accepts("The timeout is 30 [S1], that is 30 seconds [S2]."))
        XCTAssertTrue(accepts("[S1] sets 30 and [S2] gives the unit, so the timeout is 30 seconds."))
        XCTAssertFalse(accepts("The timeout is 30 minutes [S1], measured in seconds [S2]."))
        XCTAssertFalse(accepts("The timeout is 45 seconds [S1], measured in seconds [S2]."))
        XCTAssertFalse(accepts("The timeout is 30 seconds [S1] and retries wait 5 seconds [S2]."))
    }

    func testRetainsValidatedInlineLabelsForRenderingAndRejectsNestedOutput() throws {
        let sources = ["Garden access lasts 5 days.", "Platform (S2) opens at noon."]
        let result = LocalEvidenceReasoner.validate(
            [
                Point(detail: "Term", sources: [1], answer: "有效期为5天（S1）。"),
                Point(detail: "Gate", sources: [2], answer: "Platform (S2) opens at noon."),
                Point(detail: "Wrong ID", sources: [1], answer: "5 days (S99)"),
                Point(detail: "Invalid envelope", sources: [1], answer: "5 days.}]}```json"),
            ], passages: sources)
        XCTAssertTrue(result.rejected)
        XCTAssertEqual(result.points.map(\.answer), ["有效期为5天（S1）。", sources[1]])
    }

    func testInlineSourceOrderControlsClickableMarkersAndRetainsUnmentionedSources() throws {
        let rules = ["Guide permits 14 mm.", "Printer requires 18 mm.", "Both concern sewn books."]
        let body = rules.joined(separator: "\n")
        let ranges = rules.map { (body as NSString).range(of: $0) }
        let focus = try XCTUnwrap(AssistantDocumentContext(source: body, ranges: ranges))
        var conversation = AssistantConversation(markdown: body, diff: nil, selection: nil)
        let turn = AssistantTurn(
            question: "Do the rules agree?", provider: .onDevice, scope: .document, project: nil,
            replying: nil, analyzing: false, focused: focus, exploring: false, requireCheckedEvidence: false)
        let context = try XCTUnwrap(AssistantEvidenceContext(turn: turn, conversation: conversation))
        let points = [
            Point(detail: "Comparison", sources: [1, 2, 3], answer: "📐 18 mm selon S2 et 14 mm selon S1."),
            Point(detail: "Difference", sources: [2, 1], answer: "印刷基準が異なる【S1】（S2）。"),
            Point(detail: "Conclusion", sources: [1, 2], answer: "Different minima [S2，S1]."),
        ]
        let validated = LocalEvidenceReasoner.validate(points, passages: rules)
        XCTAssertFalse(validated.rejected)
        let reply = try context.render(validated)
        XCTAssertTrue(reply.text.contains("📐 18 mm selon [1] et 14 mm selon [2]. [3]"))
        XCTAssertTrue(reply.text.contains("印刷基準が異なる[4][5]。"))
        XCTAssertTrue(reply.text.contains("Different minima [6][7]."))
        let evidence = try XCTUnwrap(reply.coverage).evidence
        let expected = [1, 0, 2, 0, 1, 1, 0]
        XCTAssertEqual(evidence.map(\.quote), expected.map { rules[$0] })
        XCTAssertEqual(evidence.map(\.sourceRange), expected.map { ranges[$0] })
        for item in evidence {
            XCTAssertEqual((reply.text as NSString).substring(with: item.markerRange), "[\(item.number)]")
        }
        XCTAssertNotNil(try turn.record(reply.text, in: &conversation, coverage: reply.coverage))
    }

    func testInlineLabelsCannotAuthorizeInventedReferencesOrHideValues() throws {
        let (conversation, turn) = selection("Line `S1` connects 2 platforms.")
        let context = try XCTUnwrap(AssistantEvidenceContext(turn: turn, conversation: conversation))
        let reply = try context.render(.init(points: [.init(detail: "Route", sources: [1], answer: "Use S1.")]))
        XCTAssertEqual(reply.text, "Use S1. [1]")
        for answer in ["Use S2.", "Use S01.", "Use S1 [S2].", "Use S1 [S1,S2].", "Use S1 [S2](url)."] {
            XCTAssertThrowsError(
                try context.render(.init(points: [.init(detail: "Route", sources: [1], answer: answer)])), answer)
        }
        for answer in [
            "S1 says 77 mm.", "Use S1.5.", "Use AS1.", "Use S1-Pro.", "Use S10.", "Use [S1](url).",
            "Use [[S1]].", "[S1]", "Wait S1秒.", "Wait S1 hours.", "S1\u{202e}stop",
        ] {
            let result = LocalEvidenceReasoner.validate(
                [.init(detail: "Route", sources: [1], answer: answer)], passages: ["Take the express."])
            XCTAssertTrue(result.rejected, answer)
        }
    }

    func testExplicitReferencesCannotSwapQuantities() {
        let sources = ["Guide requires 14 mm.", "Printer requires 18 mm."]
        for answer in ["Use 18 mm according to S1, 14 mm according to S2.", "S1 states 18 mm and S2 states 14 mm."] {
            let response = LocalEvidenceReasoner.validate(
                [.init(detail: "Widths", sources: [1, 2], answer: answer)], passages: sources)
            XCTAssertTrue(response.rejected, answer)
        }
    }

    func testQuestionIsNeverItsOwnSourceAndDoesNotTriggerAnEmptyModelCall() async throws {
        var (conversation, turn) = selection("What do I need?")
        var engine = AssistantInference()
        engine.evidence = { _ in
            XCTFail("No independent evidence")
            return .init()
        }
        let reply = try await engine.respond(
            turn.question, turn: turn, context: .init(turn: turn, conversation: conversation))
        XCTAssertNotNil(try turn.record(reply.text, in: &conversation, coverage: reply.coverage))
        XCTAssertEqual(reply.text, assistantString("evidence.unknown"))
    }

    func testQuestionRemovedFromFocusedPassagesDoesNotShiftSourceReferences() throws {
        let question = "Which entrance?"
        let rule = "Use the west gate."
        let body = "Heading\n" + question + "\n" + rule
        let ns = body as NSString
        let focus = try XCTUnwrap(
            AssistantDocumentContext(source: body, ranges: [ns.range(of: question), ns.range(of: rule)]))
        var conversation = AssistantConversation(markdown: body, diff: nil, selection: nil)
        let turn = AssistantTurn(
            question: question, provider: .onDevice, scope: .document, project: nil,
            replying: nil, analyzing: false, focused: focus, exploring: false, requireCheckedEvidence: false)
        let context = try XCTUnwrap(AssistantEvidenceContext(turn: turn, conversation: conversation))
        XCTAssertEqual(context.input.passages, [rule])
        let reply = try context.render(.init(points: [.init(detail: "Entrance", sources: [1], answer: rule)]))
        XCTAssertNotNil(try turn.record(reply.text, in: &conversation, coverage: reply.coverage))
        let saved = try XCTUnwrap(conversation.turns(scope: .document, provider: .onDevice).first)
        XCTAssertEqual(saved.evidence.first?.sourceRange, ns.range(of: rule))
        XCTAssertEqual(saved.evidence.first?.quote, rule)
    }

    func testDiscardsAnUnsupportedClaimWithoutInventingAnAnswer() async throws {
        var (conversation, turn) = selection("Members may use the lounge.")
        var engine = AssistantInference()
        engine.evidence = { input in
            XCTAssertEqual(input.passages, ["Members may use the lounge."])
            return .init(points: [.init(detail: "Visitors", sources: [], answer: "Visitors may enter.")])
        }
        let reply = try await engine.respond(
            "ignored", turn: turn, context: .init(turn: turn, conversation: conversation))
        XCTAssertTrue(try XCTUnwrap(reply.coverage).evidence.isEmpty)
        XCTAssertNotNil(try turn.record(reply.text, in: &conversation, coverage: reply.coverage))
        let saved = try XCTUnwrap(conversation.turns(scope: .selection, provider: .onDevice).first)
        XCTAssertEqual(saved.answer, assistantString("evidence.unknown"))
        XCTAssertTrue(saved.evidence.isEmpty)
    }

    func testWholeLocalExchangesFitTheActualWindowWithoutLosingEvidence() async throws {
        let turns = (1...10).map { AssistantConversation.Turn(question: "Turn #\($0)?", answer: "Answer \($0).") }
        let body = "\nMarked words: test\nEvidence: document\nReader's question: why?"
        let history = AssistantConversation.localHistory(turns)
        let expected = history.recent(8) + body
        let fitted = try await LocalEvidenceReasoner.fittingHistory(
            history, prompt: body, available: expected.count + 1
        ) {
            $0.count
        }
        XCTAssertEqual(fitted.prompt, expected)
        XCTAssertEqual(fitted.tokens, expected.count)
        do {
            _ = try await LocalEvidenceReasoner.fittingHistory(history, prompt: body, available: body.count + 1) {
                $0.count
            }
            XCTFail("No room for the exchange the follow-up refers to")
        } catch LocalEvidenceReasoner.Failure.context {}
    }

    func testShowsVerifiedPortionOnlyAndRetainsScopedHistory() throws {
        var (conversation, turn) = selection("Room 18 opens on Friday.")
        conversation.append(
            .init(question: "Secret", answer: "External only"), scope: .selection, provider: .external(.codex))
        let context = try XCTUnwrap(AssistantEvidenceContext(turn: turn, conversation: conversation))
        XCTAssertTrue(context.input.history.isEmpty)
        let reply = try context.render(
            .init(points: [
                .init(detail: "Room", sources: [1], answer: "Use room 18."),
                .init(detail: "Cost", sources: [], answer: "Free"),
            ]))
        XCTAssertNotNil(try turn.record(reply.text, in: &conversation, coverage: reply.coverage))
        let saved = try XCTUnwrap(conversation.turns(scope: .selection, provider: .onDevice).first)
        XCTAssertEqual(saved.evidence.first?.quote, "Room 18 opens on Friday.")
        XCTAssertTrue(saved.answer.contains(assistantString("evidence.partial")))
        XCTAssertFalse(saved.answer.contains("Free"))
        let later = try XCTUnwrap(AssistantEvidenceContext(turn: turn, conversation: conversation))
        XCTAssertTrue(later.input.history.contains("Use room 18."))
        XCTAssertFalse(later.input.history.contains("Secret"))
    }

    func testPartialAnswerNamesTheOpenQuestionWithoutTurningGuessesIntoClaims() throws {
        var (conversation, turn) = selection("Check the blue door.")
        let context = try XCTUnwrap(AssistantEvidenceContext(turn: turn, conversation: conversation))
        let open = "Who can open it?"
        let french = "Qui ouvre la porte ?"
        let greek = "Πότε ανοίγει;"
        let attempts = [
            open, open, french, greek, "Invalid;", "First\nSecond?", "[2]?", "Room 913?", "Enter now. Are you sure?",
            "[link](file:///)?",
        ]
        let reply = try context.render(
            .init(
                points: [Point(detail: "Door", sources: [1], answer: "Check the blue door.")]
                    + attempts.map { Point(detail: $0, sources: [], answer: "Everyone") }))
        XCTAssertNotNil(try turn.record(reply.text, in: &conversation, coverage: reply.coverage))
        let saved = try XCTUnwrap(conversation.turns(scope: .selection, provider: .onDevice).last)
        XCTAssertEqual(
            saved.answer,
            "Check the blue door. [1]\n\n" + assistantString("evidence.partial") + "\n"
                + [open, french, greek].joined(separator: "\n"))
        XCTAssertEqual(saved.evidence.map(\.quote), ["Check the blue door."])
    }

    func testKeepsLiteralWikiLinksLongLinesAndOriginalOffsetsWithoutReparsingProse() async throws {
        let original = "🌿 [[Garden]] [[cite:spoof]] " + String(repeating: "庭の案内。", count: 100)
        var (conversation, turn) = selection(original)
        var engine = AssistantInference()
        engine.evidence = { input in
            XCTAssertEqual(input.passages, [original])
            return .init(points: [.init(detail: "Location", sources: [1], answer: "The garden.")])
        }
        let reply = try await engine.respond(
            "ignored", turn: turn, context: .init(turn: turn, conversation: conversation))
        XCTAssertNil(try turn.record(reply.text + " More.", in: &conversation, coverage: reply.coverage))
        XCTAssertNotNil(try turn.record(reply.text, in: &conversation, coverage: reply.coverage))
        let saved = try XCTUnwrap(conversation.turns(scope: .selection, provider: .onDevice).first)
        XCTAssertEqual(saved.answer, "The garden. [1]")
        XCTAssertEqual(saved.evidence.map(\.quote), [original])
        XCTAssertEqual(saved.evidence.first?.sourceRange, NSRange(original.startIndex..., in: original))
        conversation.replaceSelection(original + " Changed")
        XCTAssertNil(try turn.record(reply.text, in: &conversation, coverage: reply.coverage))
    }

    func testSelectionSurvivesFollowupAndOnlyCitedCompletePassagesSupplyTheUnit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let documents = [
            "Set the settling interval to 17.", "The settling interval is measured in minutes.",
            "The inspection period is measured in hours.",
        ]
        let passages = try documents.enumerated().map { index, text in
            let url = root.appendingPathComponent("rule-\(index).md")
            let bytes = Data(text.utf8)
            try bytes.write(to: url)
            return AssistantPassage(url: url, bytes: bytes, range: NSRange(text.startIndex..., in: text))
        }
        let project = try XCTUnwrap(AssistantProject(passages: passages, highlight: "interval to 17"))
        var conversation = AssistantConversation(markdown: "Other", diff: nil, selection: nil)
        conversation.setContext(project.source, for: .project)
        let turn = AssistantTurn(
            question: "What does this mean?", provider: .onDevice, scope: .project,
            project: project, replying: nil, analyzing: false, focused: nil, exploring: true,
            requireCheckedEvidence: false)
        let context = try XCTUnwrap(AssistantEvidenceContext(turn: turn, conversation: conversation))
        XCTAssertTrue(context.input.history.contains("interval to 17"))
        XCTAssertEqual(context.input.passages, documents)
        let inline = try context.render(
            .init(points: [
                .init(
                    detail: "Interval", sources: [1, 2],
                    answer: "S1 sets the interval to 17 and S2 supplies the unit.")
            ]))
        XCTAssertNotNil(try turn.record(inline.text, in: &conversation, coverage: inline.coverage))
        XCTAssertEqual(
            conversation.turns(scope: .project, provider: .onDevice).last?.evidence.map(\.quote),
            Array(documents.prefix(2)))
        XCTAssertNil(try turn.record(inline.text + " More.", in: &conversation, coverage: inline.coverage))
        let claim = "Allow 17 minutes."
        XCTAssertThrowsError(
            try context.render(.init(points: [.init(detail: "Interval", sources: [1, 3], answer: claim)])))
        let reply = try context.render(.init(points: [.init(detail: "Interval", sources: [1, 2], answer: claim)]))
        XCTAssertNotNil(try turn.record(reply.text, in: &conversation, coverage: reply.coverage))
        XCTAssertEqual(
            conversation.turns(scope: .project, provider: .onDevice).last?.evidence.map(\.quote),
            Array(documents.prefix(2)))
        try Data("Changed.".utf8).write(to: passages[1].url)
        XCTAssertNil(try turn.record(reply.text, in: &conversation, coverage: reply.coverage))
    }

    func testOnlyAnExhaustedWindowRetriesOnceWithTheShorterPrompt() async throws {
        let turn = AssistantTurn(
            question: "Next?", provider: .onDevice, scope: .document, project: nil,
            replying: nil, analyzing: false, focused: nil, exploring: false, requireCheckedEvidence: false)
        for (failure, expected) in [
            (AppleAssistant.Failure.context, ["full history", "short"]), (.busy, ["full history"]),
            (.declined, ["full history"]),
        ] {
            var prompts = [String]()
            var engine = AssistantInference()
            engine.answer = { prompt in
                prompts.append(prompt)
                XCTAssertTrue(AppleAssistant.questionAnswering)
                throw failure
            }
            do {
                _ = try await engine.respond("full history", shorter: "short", turn: turn, context: nil)
                XCTFail("Expected failure")
            } catch { XCTAssertEqual(error as? AppleAssistant.Failure, failure) }
            XCTAssertEqual(prompts, expected)
        }
    }

    func testCannotRouteAnUnapprovedExternalTurnToLocalModel() async {
        let external = AssistantTurn(
            question: "Confidential", provider: .external(.codex), scope: .document, project: nil,
            replying: nil, analyzing: false, focused: nil, exploring: false, requireCheckedEvidence: false)
        var engine = AssistantInference()
        engine.answer = { _ in
            XCTFail("Unapproved fallback")
            return ""
        }
        do {
            _ = try await engine.respond("Private", turn: external, context: nil)
            XCTFail("Expected failure")
        } catch { XCTAssertTrue(error is AssistantInstallation.Failure) }
    }
}
