import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantReviewNavigationTests: XCTestCase {
    func testReviewBelongsToTheOpenSessionAndCurrentSourceOnly() {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        let first = AssistantPanel(document: file)
        let second = AssistantPanel(document: file)
        let active = AssistantReviewNavigation(panel: first, document: file)
        let independent = AssistantReviewNavigation(panel: second, document: file)
        defer {
            active.close()
            independent.close()
            first.close()
            second.close()
        }
        func select(_ review: AssistantReviewNavigation, _ source: String) {
            review.configure(summary: nil, revision: "saved", pull: false)
            review.activate(
                scope: .document, provider: .onDevice, project: nil, source: source,
                isCurrent: true, configure: { _ in })
        }
        let original = "Wait 30 s."
        select(active, original)
        active.analysis.load(source: original, turn: .init(question: "Review", answer: "[task] Check timing"))
        active.analysis.mark(0, .reviewed, revision: active.analysis.revision)
        select(independent, original)
        XCTAssertFalse(independent.analysis.isAnalysis)
        select(active, original)
        XCTAssertTrue(active.analysis.isAnalysis)
        XCTAssertEqual(active.analysis.remaining, 0)
        select(active, "Wait 45 s.")
        XCTAssertFalse(active.analysis.isAnalysis)
        select(active, original)
        XCTAssertFalse(active.analysis.isAnalysis)
    }

    func testDecisionValidationStaysWithOneDiscussionEvenForTheSameFiles() throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("Wait 30 s.".utf8).write(to: file)
        let project = try XCTUnwrap(AssistantProject([file]))
        let panel = AssistantPanel(document: file)
        let navigation = AssistantReviewNavigation(panel: panel, document: file)
        navigation.configure(summary: nil, revision: "saved", pull: false)
        defer {
            navigation.close()
            panel.close()
        }
        func selectFiles() {
            navigation.detach()
            navigation.activate(
                scope: .project, provider: .onDevice, project: project, source: project.source,
                isCurrent: project.current, configure: { _ in })
        }
        selectFiles()
        navigation.analysis.load(
            source: project.source, turn: .init(question: "Review", answer: "[task] Check timing"), project: project)
        navigation.replaceProject(discussion: true)
        selectFiles()
        let decision = navigation.analysis
        XCTAssertFalse(decision.isAnalysis)
        let proposal = try AssistantReply(teamQuestion: "How long?").review(
            #"{"summary":"Shorter wait","changes":[{"file":1,"before":"30 s","after":"20 s","reason":"Pilot"}]}"#,
            answer: "Wait 20 s.", source: project.source, project: project)
        decision.reviewProposals(proposal.turn, source: project.source, project: project, partial: false)
        let batch = try XCTUnwrap(decision.findings.items.first?.proposalBatch)
        decision.decisionChecks[batch] = .init(requiresPull: true, validate: { false })
        XCTAssertFalse(decision.copyForTab().isAnalysis)

        navigation.activate(
            scope: .document, provider: .onDevice, project: nil, source: "Wait 30 s.",
            isCurrent: true, configure: { _ in })
        selectFiles()
        XCTAssertNotNil(navigation.analysis.decisionChecks[batch])
        navigation.replaceProject(discussion: true)
        selectFiles()
        XCTAssertTrue(navigation.analysis.decisionChecks.isEmpty)
        XCTAssertFalse(navigation.analysis.isAnalysis)
        navigation.resetConversation()
        navigation.replaceProject(discussion: false)
        selectFiles()
        XCTAssertEqual(navigation.analysis.findings.items.first?.text, "Check timing")
        XCTAssertTrue(navigation.analysis.decisionChecks.isEmpty)
        decision.load(source: project.source, turn: .init(question: "Check again", answer: "[task] Ask pilot"))
        XCTAssertTrue(decision.decisionChecks.isEmpty)
    }

    func testIdenticalVisibleExcerptsRemainBoundToTheirFileRangeAndRevision() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = root.appendingPathComponent("Origin.md")
        let panel = AssistantPanel(document: document)
        let navigation = AssistantReviewNavigation(panel: panel, document: document)
        defer {
            navigation.close()
            panel.close()
        }
        let visible = "Wait 30 s."
        func select(_ folder: String, _ text: String, offset: Int) throws -> AssistantMemory.Key {
            let directory = root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("Guide.md")
            let bytes = Data(text.utf8)
            try bytes.write(to: file)
            let passage = AssistantPassage(
                url: file, bytes: bytes, range: NSRange(location: offset, length: visible.utf16.count))
            let project = try XCTUnwrap(AssistantProject(passages: [passage]))
            navigation.detach()
            navigation.activate(
                scope: .project, provider: .onDevice, project: project, source: project.source,
                isCurrent: project.current, configure: { _ in })
            return try XCTUnwrap(navigation.memoryKey)
        }

        let source = visible + "\n" + visible
        let original = try select("one", source, offset: 0)
        XCTAssertNotEqual(original, try select("two", source, offset: 0))
        XCTAssertNotEqual(original, try select("one", source, offset: visible.utf16.count + 1))
        XCTAssertNotEqual(original, try select("one", source + "\nRevised", offset: 0))
        XCTAssertEqual(original, try select("one", source, offset: 0))
    }
}
