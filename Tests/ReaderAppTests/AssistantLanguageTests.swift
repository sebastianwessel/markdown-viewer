import XCTest

@testable import ReaderApp

final class AssistantLanguageTests: XCTestCase {
    private let source = "# 運用手順 🕰️\r\nEjemplo: ¿Cuándo empieza la prueba?\r\nالمهلة ٣٠\r\n"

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
                XCTAssertTrue(review.utf8.suffix(source.utf8.count).elementsEqual(source.utf8))
                let ordinary = chat.prompt("¿Qué significa ٣٠?", scope: scope, provider: model)
                XCTAssertFalse(ordinary.contains(policy))
                XCTAssertTrue(ordinary.contains("¿Qué significa ٣٠?"))
            }
        }
        let summary = AssistantConversation.Scope.diff.summaryQuestion
        XCTAssertTrue(chat.prompt(summary, scope: .diff, provider: .onDevice).contains(policy))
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
            let finding = AppleAssistant.Finding(
                kind: "question", claim: question, excerpt: original, otherExcerpt: nil)
            samples.append((.onDevice, AppleAssistant.Overview(overview: overview, findings: [finding]).markdown))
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
            let translated = answer.replacingOccurrences(of: original, with: "Timeout 30")
            XCTAssertTrue(AssistantEvidence.parse(translated, in: source).evidence.isEmpty)
        }
    }
}
