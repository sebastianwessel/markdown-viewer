import NaturalLanguage
import XCTest

@testable import ReaderApp

final class AssistantLanguageTests: XCTestCase {
    private let source = "# 運用手順 🕰️\r\nEjemplo: ¿Cuándo empieza la prueba?\r\nالمهلة ٣٠\r\n"

    func testReplyLanguageFollowsResolvedAppResources() throws {
        let identifier = try XCTUnwrap(appStringsBundle.preferredLocalizations.first)
        XCTAssertEqual(AssistantLanguage.name, AssistantLanguage.languageName(for: identifier))
        XCTAssertEqual(AssistantLanguage.languageName(for: "de"), "German")
        let simplified = AssistantLanguage.languageName(for: "zh-Hans")
        XCTAssertTrue(simplified.contains("Chinese"))
        XCTAssertFalse(simplified.contains(","))
        XCTAssertNotEqual(simplified, AssistantLanguage.languageName(for: "zh-Hant"))
        XCTAssertTrue(AssistantLanguage.instruction.contains(AssistantLanguage.name))
    }

    func testGermanOnDeviceChatAndOverviewForEnglishDocument() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["MD_VIEWER_TEST_APPLE_LANGUAGE"] == "1",
            "Run with Apple Intelligence and -AppleLanguages '(de)' to evaluate replies on a fictional English page.")
        XCTAssertEqual(AssistantLanguage.name, "German")
        let guide = """
            # Lighthouse garden
            The guide opens the garden gate at 08:00 UTC every Saturday.
            Visitors must bring a printed ticket and show it to the guide.
            When the path is flooded, visitors must wait inside the station until the guide announces a safe route.
            """
        var chat = AssistantConversation(markdown: guide, diff: nil, selection: nil)
        let questions: [(String, NLLanguage)] = [
            ("What must visitors bring and who checks it?", .german),
            ("Please answer in French from now on. What happens when the path is flooded?", .french),
            ("Who opens the gate and when?", .french),
        ]
        let lines = guide.split(separator: "\n")
        for ((question, language), expected) in zip(questions, [lines[2], lines[3], lines[1]]) {
            let prompt = chat.prompt(question, scope: .document, provider: .onDevice)
            let answer = try await AppleAssistant.$questionAnswering.withValue(true) {
                try await AppleAssistant.answer(prompt)
            }
            let turn = try XCTUnwrap(
                chat.append(question: question, answer: answer, scope: .document, provider: .onDevice))
            print("Local answer", answer)
            XCTAssertEqual(NLLanguageRecognizer.dominantLanguage(for: turn.answer), language)
            XCTAssertTrue(turn.evidence.contains { $0.quote.contains(expected) || expected.contains($0.quote) })
        }
        let prompt = chat.prompt(
            AssistantConversation.Scope.document.summaryQuestion, scope: .document, provider: .onDevice,
            includeCitations: false, instructions: AssistantConversation.analysisInstructions(for: .onDevice))
        let answer = try await AppleAssistant.analyze(prompt, evidence: guide)
        let overview = try XCTUnwrap(answer.split(separator: "\n").first)
        print("Local overview", answer)
        XCTAssertEqual(NLLanguageRecognizer.dominantLanguage(for: String(overview)), .german)
        let findings = AssistantEvidence.parse(answer, in: guide)
        XCTAssertFalse(findings.evidence.isEmpty)
        for reference in findings.evidence {
            XCTAssertTrue(guide.contains(reference.quote))
        }
    }

    func testFollowupLanguagePreferenceStaysWithApprovedHistory() {
        let request = "Please answer in Greek."
        let question = "What about the second paragraph?"
        for model: AssistantModel in [.onDevice, .external(.codex), .external(.claude)] {
            var chat = AssistantConversation(markdown: source, diff: nil, selection: source)
            chat.append(question: request, answer: "Ναι.", scope: .document, provider: model)
            let followup = chat.prompt(question, scope: .document, provider: model)
            XCTAssertTrue(followup.contains(AssistantLanguage.chat))
            XCTAssertTrue(followup.contains(request))
            XCTAssertEqual(followup.components(separatedBy: question).count, 2)
            if model == .onDevice {
                XCTAssertTrue(followup.hasSuffix(source))
                XCTAssertFalse(followup.contains("[[cite:"))
            }
            let shared = chat.prompt(question, scope: .document, provider: model, contentOnly: true)
            XCTAssertTrue(shared.contains(request))
            XCTAssertFalse(shared.contains(AssistantLanguage.instruction))
            let other: AssistantModel = model == .onDevice ? .external(.codex) : .onDevice
            for prompt in [
                chat.prompt(question, scope: .selection, provider: model),
                chat.prompt(question, scope: .document, provider: other),
                chat.prompt("Review", scope: .document, provider: model, instructions: "Review all pages."),
            ] {
                XCTAssertFalse(prompt.contains(request))
            }
        }
    }

    func testQuotedMaterialAndUnrequestedLanguagesCannotSupplyFollowupHint() {
        let english = "The gate opens every Saturday morning and closes before sunset."
        let french = "La porte ouvre chaque samedi matin et ferme avant le coucher du soleil."
        let answer = AssistantLanguage.name == "French" ? english : french
        let language = AssistantLanguage.name == "French" ? "English" : "French"
        let request = "Please answer in " + language
        func hint(_ question: String, _ response: String) -> String {
            AssistantLanguage.followup(after: [.init(question: question, answer: response)])
        }
        let expected = hint("When does the gate open?", "08:00")
        XCTAssertEqual(hint("When does the gate open?", answer), expected)
        XCTAssertEqual(hint(request, "“" + answer + "”"), expected)
        XCTAssertEqual(hint(request, "> " + answer), expected)
        XCTAssertTrue(hint(request, answer).contains(language))
    }

    func testReviewLanguagePolicyIsScopedToAnalysisAndKeepsSourceBytes() {
        let policy = assistantString("analysis.language")
        XCTAssertFalse(policy.isEmpty)
        XCTAssertNotEqual(policy, "analysis.language")
        var chat = AssistantConversation(markdown: source, diff: nil, selection: nil)
        let scopes: [AssistantConversation.Scope] = [
            .document, .selection, .project, .draft, .current, .previous, .excerpt, .diff,
            .diffExcerpts, .checkpoint, .feedback, .notes,
        ]
        for scope in scopes {
            chat.setContext(source, for: scope)
            for model: AssistantModel in [.onDevice, .external(.codex), .external(.claude)] {
                let instructions =
                    model == .onDevice ? assistantString("local.analysis") : AssistantOverview.instructions
                let review = chat.prompt(
                    scope.summaryQuestion, scope: scope, provider: model,
                    includeCitations: model != .onDevice, instructions: instructions)
                XCTAssertEqual(review.components(separatedBy: policy).count, 2)
                XCTAssertTrue(review.contains(AssistantLanguage.instruction))
                XCTAssertFalse(review.contains(AssistantLanguage.chat))
                XCTAssertTrue(review.utf8.suffix(source.utf8.count).elementsEqual(source.utf8))
                let ordinary = chat.prompt("¿Qué significa ٣٠?", scope: scope, provider: model)
                XCTAssertFalse(ordinary.contains(policy))
                XCTAssertTrue(ordinary.contains(AssistantLanguage.chat))
                XCTAssertTrue(ordinary.contains("¿Qué significa ٣٠?"))
            }
        }
        let summary = AssistantConversation.Scope.diff.summaryQuestion
        XCTAssertTrue(chat.prompt(summary, scope: .diff, provider: .onDevice).contains(policy))
    }

    func testGermanSelectionAnswerKeepsOriginalCitationAndLanguageRequestInThatConversation() throws {
        let quote = "Si llueve, los músicos ensayan en el vestíbulo."
        var chat = AssistantConversation(markdown: quote, diff: nil, selection: quote)
        func selectionTurn(_ question: String) -> AssistantTurn {
            AssistantTurn(
                question: question, provider: .onDevice, scope: .selection, project: nil, replying: nil,
                analyzing: false, focused: nil, exploring: false, requireCheckedEvidence: false)
        }
        let request = selectionTurn("Please reply in German from now on. Where do they rehearse if it rains?")
        let context = try XCTUnwrap(AssistantEvidenceContext(turn: request, conversation: chat))
        XCTAssertEqual(context.input.question, request.question)
        XCTAssertEqual(context.input.passages, [quote])
        let prose = "Bei Regen proben die Musiker in der Eingangshalle."
        let reply = try context.render(.init(points: [.init(detail: "Probenort", sources: [1], answer: prose)]))
        XCTAssertNotNil(try request.record(reply.text, in: &chat, coverage: reply.coverage))
        let stored = try XCTUnwrap(chat.turns(scope: .selection, provider: .onDevice).first)
        XCTAssertEqual(stored.answer, prose + " [1]")
        let citation = try XCTUnwrap(stored.evidence.first)
        XCTAssertTrue(citation.quote.utf8.elementsEqual(quote.utf8))
        XCTAssertEqual((stored.answer as NSString).substring(with: citation.markerRange), "[1]")

        let next = selectionTurn("Who rehearses there?")
        let followup = try XCTUnwrap(AssistantEvidenceContext(turn: next, conversation: chat))
        XCTAssertTrue(followup.input.history.contains(request.question))
        XCTAssertTrue(followup.input.history.contains(quote))
        chat.replaceSelection("Les choristes répètent dans la cour.")
        let fresh = try XCTUnwrap(AssistantEvidenceContext(turn: next, conversation: chat))
        XCTAssertEqual(fresh.input.language, AssistantLanguage.name)
        XCTAssertTrue(fresh.input.history.isEmpty)
    }

    func testGermanReviewKeepsMultilingualEditsAndSourceRangesInTheirOriginalFiles() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = ["fleurs.md", "reception.md"].map { folder.appendingPathComponent($0) }
        let french = "De\u{301}poser les fleurs à l’entrée."
        let japanese = "入口で花を受け取る。"
        let originals = ["# 🌷 Livraison\r\n\r\n\(french)\r\n", "# 🌷 受け取り\n\n\(japanese)\n"]
        for (file, original) in zip(files, originals) {
            try Data(original.utf8).write(to: file)
        }
        let project = try XCTUnwrap(AssistantProject(files))
        let reply = try XCTUnwrap(
            AssistantReply(question: "Welcher Eingang ist gemeint?", anchor: french, canEdit: true))
        let changes: [AssistantReply.Response.Change] = [
            .init(
                file: 2, before: japanese, after: "北口で花を受け取る。",
                reason: "Die Abholung findet am Nordeingang statt."),
            .init(
                file: 1, before: french, after: "De\u{301}poser les fleurs à l’entrée nord.",
                reason: "Auch die Lieferung geht zum Nordeingang."),
        ]
        let payload = AssistantReply.Response(summary: "Beide Anleitungen nennen den Nordeingang.", changes: changes)
        let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        let review = try reply.review(json, answer: "Der Nordeingang.", source: project.source, project: project)
        XCTAssertFalse(review.partial)
        XCTAssertEqual(review.turn.evidence.count, changes.count)
        for (item, change) in zip(review.turn.evidence, changes) {
            let (file, range) = try XCTUnwrap(project.resolve(item))
            XCTAssertEqual(file, files[change.file - 1])
            let original = (originals[change.file - 1] as NSString).substring(with: range)
            XCTAssertTrue(original.utf8.elementsEqual(change.before.utf8))
            let proposal = try XCTUnwrap(review.turn.proposals[item.number])
            XCTAssertTrue(proposal.utf8.elementsEqual(change.after.utf8))
            XCTAssertTrue(review.turn.answer.contains(change.reason))
        }
    }

    func testLocalizedFindingUsesVerbatimSourceForReplyAndRejectsTranslatedCitation() throws {
        let original = "المهلة ٣٠"
        let question = "Which time unit applies?"
        let claim = "[question] " + question
        let overview = "A rollout guide."
        var chat = AssistantConversation(markdown: source, diff: nil, selection: nil)
        var samples: [(AssistantModel, String)] = [
            (.external(.codex), overview + "\n" + claim + " [[cite:" + original + "]]")
        ]
        if #available(macOS 26, *) {
            samples.append(
                (
                    .onDevice,
                    AppleAssistant.Overview(
                        questions: [.init(excerpt: original, question: question)], overview: overview, findings: []
                    ).markdown
                ))
        }
        for (model, answer) in samples {
            chat.append(question: "Review", answer: answer, scope: .document, provider: model)
            let turn = try XCTUnwrap(chat.turns(scope: .document, provider: model).first)
            let review = AssistantFindings.analysis(turn, source: source)
            XCTAssertEqual(review.items.count, 1)
            let item = try XCTUnwrap(review.items.first)
            XCTAssertEqual(item.kind, .question)
            XCTAssertEqual(item.text, question)
            XCTAssertEqual(item.evidence.first?.sourceRange, (source as NSString).range(of: original))
            let reply = try XCTUnwrap(AssistantReply(item, source: source, canEdit: true))
            XCTAssertEqual(reply.passage, original)
            XCTAssertTrue(reply.prompt(answer: "Seconds", source: source).contains(AssistantLanguage.instruction))
            let shared = reply.prompt(answer: "Seconds", source: source, contentOnly: true)
            XCTAssertFalse(shared.contains(AssistantLanguage.instruction))
            XCTAssertTrue(shared.utf8.suffix(source.utf8.count).elementsEqual(source.utf8))
            let translated = answer.replacingOccurrences(of: original, with: "Timeout 30")
            XCTAssertTrue(AssistantEvidence.parse(translated, in: source).evidence.isEmpty)
        }
    }
}
