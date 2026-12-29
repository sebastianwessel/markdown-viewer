import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantFindingQueueTests: XCTestCase {
    private let source = "First hall.\nSecond hall.\nExhibit."

    private func answer(_ text: String, edits: [Int: String] = [:]) -> AssistantConversation.Turn {
        let reply = AssistantEvidence.parse(text, in: source)
        return .init(question: "Review", answer: reply.answer, evidence: reply.evidence, proposals: edits)
    }

    func testReopeningKeepsTheOriginalNoteAndStaleCallbacksDoNotRelinkIt() throws {
        let model = AssistantOverview()
        model.grouped = true
        model.canComment = true
        let question = answer("[question] Who opens? [[cite:First hall.]]")
        model.load(source: source, turn: question)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        let store = ReviewStore(document: file)
        let note = ReviewNote(anchor: .document, comment: "Private message", isDocument: true)
        let other = ReviewNote(anchor: .document, comment: note.comment, isDocument: true)
        _ = try store.update { $0 = [note, other] }
        defer { _ = try? store.update { $0.removeAll() } }
        let passage = try XCTUnwrap(model.findings.items.first?.evidence.first)
        let link = FindingComment(store: store, note: note, passage: passage)
        let revision = model.revision
        model.recordComment(link, at: 0, revision: revision)
        XCTAssertEqual(model.status[0], .commented)
        XCTAssertEqual(model.aiRemaining, 0)
        XCTAssertFalse(model.findings.items[0].text.contains(note.comment))
        let handled = model.copyForTab()
        model.mark(0, nil, revision: revision)
        var actions: [AssistantOverview.Action] = []
        model.onAction = { actions.append($0) }
        model.perform(.comment, at: 0, revision: revision)
        XCTAssertEqual(actions, [.editComment(0)])
        _ = try store.update { $0[0].comment = "Revised by the user" }
        model.refreshComments()
        XCTAssertEqual(model.comments[0]?.note.comment, "Revised by the user")
        let copy = model.copyForTab()
        XCTAssertEqual(copy.comments[0]?.note.id, note.id)
        _ = try store.update { $0.removeAll { $0.id == note.id } }
        handled.refreshComments()
        XCTAssertNil(handled.status[0])
        XCTAssertEqual(handled.aiRemaining, 1)
        model.refreshComments()
        XCTAssertTrue(model.comments.isEmpty)
        XCTAssertEqual(model.aiRemaining, 1)
        model.load(source: source, turn: question)
        model.recordComment(link, at: 0, revision: revision)
        XCTAssertTrue(model.comments.isEmpty)
        XCTAssertFalse(model.stale)
    }

    func testSkipLeavesWorkOpenAndAdvancesInPresentationOrder() throws {
        let model = AssistantOverview()
        model.grouped = true
        model.load(
            source: source,
            turn: answer(
                """
                [task] Set a date [[cite:Exhibit.]]
                [question] Who opens? [[cite:First hall.]]
                [risk] No exit [[cite:Second hall.]]
                [fact] Location [[cite:Exhibit.]]
                """))
        let revision = model.revision
        let first = model.selection
        let second = try XCTUnwrap(model.nextOpen)
        let last = try XCTUnwrap(model.previousOpen)
        XCTAssertEqual(model.openInterpretations, ["No exit", "Who opens?", "Set a date"])
        model.stepOpen(previous: false, revision: revision)
        XCTAssertEqual(model.selection, second)
        XCTAssertTrue(model.status.isEmpty)
        XCTAssertEqual(model.openCountLabel, String(format: briefString("openCount"), 3))

        model.mark(second, .reviewed, revision: revision)
        XCTAssertEqual(model.selection, last)
        XCTAssertFalse(model.displayedBrief.sections.contains { $0.id == .questions })
        model.mark(last, .dismissed, revision: revision)
        XCTAssertEqual(model.selection, first)
        XCTAssertEqual(model.openInterpretations, ["No exit"])
        XCTAssertNil(model.nextOpen)
        XCTAssertEqual(model.displayedBrief.sections.last?.id, .handled)
        XCTAssertEqual(model.displayedBrief.order.sorted(), Array(model.visible))

        model.mark(second, nil, revision: revision)
        XCTAssertEqual(model.selection, second)
        XCTAssertEqual(model.previousOpen, first)
        XCTAssertEqual(model.openInterpretations, ["No exit", "Who opens?"])
        model.stepOpen(previous: true, revision: revision)
        XCTAssertEqual(model.selection, first)
    }

    func testOnlyApprovedHunksAdvanceAndTheirQuestionReturnsOnDecline() throws {
        _ = NSApplication.shared
        let model = AssistantOverview()
        model.grouped = true
        model.canEdit = true
        model.load(source: source, turn: answer("[question] Which halls? [[cite:First hall.]]"))
        let origin = (revision: model.revision, index: model.selection)
        model.reviewProposals(
            answer("Name it [[cite:First hall.]]\nName it [[cite:Second hall.]]", edits: [1: "A", 2: "B"]),
            source: source, project: nil, partial: false, origin: origin)
        let revision = model.revision
        let question = try XCTUnwrap(model.findings.items.firstIndex { $0.kind == .question })
        XCTAssertFalse(model.displayedBrief.sections.contains { $0.id == .questions })
        XCTAssertEqual(model.aiRemaining, 2)
        XCTAssertEqual(model.aiTotal, 2)
        let review = try XCTUnwrap(
            AssistantProposalReview(
                model: model, index: 0, project: nil, document: URL(fileURLWithPath: "/Exhibit.md"), source: source))
        review.selected = [0]
        let first = try XCTUnwrap(model.findings.items.first?.evidence.first)
        model.approveSelection(review) { _ in
            XCTAssertEqual(model.chosenIndices(for: first), [0])
            XCTAssertEqual(model.proposals(for: first).compactMap(\.replacement), ["A"])
            model.markDraftOpened(model.chosenIndices(for: first), revision: revision)
        }
        XCTAssertEqual(model.selection, 1)
        XCTAssertEqual(model.aiRemaining, 1)
        XCTAssertEqual(model.status[0], .draftOpened)
        XCTAssertNil(model.status[question])
        model.mark(1, .dismissed, revision: revision)
        XCTAssertEqual(model.selection, question)
        XCTAssertEqual(model.openInterpretations, ["Which halls?"])
        model.mark(1, nil, revision: revision)
        model.markDraftOpened([1], revision: revision)
        XCTAssertEqual(model.status[question], .reviewed)
        XCTAssertEqual(model.aiRemaining, 0)
        XCTAssertNil(model.nextOpen)
        model.mark(1, nil, revision: revision)
        XCTAssertNil(model.status[question])
        XCTAssertEqual(model.aiRemaining, 1)
    }

    func testMissingEditsNeverCloseTheQuestionWhenVisibleChangesAreApproved() throws {
        let model = AssistantOverview()
        model.grouped = true
        model.canEdit = true
        model.load(source: source, turn: answer("[question] Which halls? [[cite:First hall.]]"))
        var partial = answer("Name it [[cite:First hall.]]", edits: [1: "A"])
        partial.unmatchedEdits = [2]
        model.reviewProposals(
            partial, source: source, project: nil, partial: true,
            origin: (model.revision, model.selection))
        model.markDraftOpened([0], revision: model.revision)
        XCTAssertEqual(model.openInterpretations, ["Which halls?"])
        let question = model.findings.items[model.selection]
        XCTAssertTrue(model.canSuggest(question))
        model.canRequestSuggestions = false
        XCTAssertFalse(model.canSuggest(question))
    }

    func testRefiningOneEditRetainsAnIndependentApprovalForTheOtherEdit() throws {
        let model = AssistantOverview()
        model.grouped = true
        model.load(source: source, turn: answer("[question] Which halls? [[cite:First hall.]]"))
        model.reviewProposals(
            answer("Name it [[cite:First hall.]]\nName it [[cite:Second hall.]]", edits: [1: "A", 2: "B"]),
            source: source, project: nil, partial: false, origin: (model.revision, model.selection))
        let origin = try XCTUnwrap(model.findings.items.firstIndex { $0.kind == .question })
        model.reviewProposals(
            answer("Refine [[cite:First hall.]]", edits: [1: "North entrance"]),
            source: source, project: nil, partial: false, origin: (model.revision, origin))
        let question = try XCTUnwrap(model.findings.items.firstIndex { $0.kind == .question })
        let refined = try XCTUnwrap(model.findings.items.first?.evidence.first)
        XCTAssertEqual(model.chosenIndices(for: refined), [0])
        model.markDraftOpened([0], revision: model.revision)
        XCTAssertNil(model.status[question])
        let sibling = try XCTUnwrap(model.pendingProposal(for: model.findings.items[question]))
        XCTAssertEqual(model.findings.items[sibling].replacement, "B")
        XCTAssertEqual(model.aiRemaining, 1)
        model.markDraftOpened([sibling], revision: model.revision)
        XCTAssertEqual(model.status[question], .reviewed)
        XCTAssertEqual(model.aiRemaining, 0)
    }

    func testInlineFixCompletesOnlyTheActivatedRowWithoutCreatingABatch() throws {
        let model = AssistantOverview()
        model.grouped = true
        model.load(
            source: source,
            turn: answer(
                """
                [task] Clarify the entrance [[cite:First hall.]] => Enter the first hall.
                [task] Add the guide [[cite:Exhibit.]] => Exhibit with guide.
                """))
        let index = model.selection
        let edit = try XCTUnwrap(model.findings.items[index].evidence.first)
        XCTAssertTrue(model.proposals(for: edit).isEmpty)
        let chosen = model.chosenIndices(for: edit)
        XCTAssertEqual(chosen, [index])
        model.markDraftOpened(chosen, revision: model.revision)
        XCTAssertEqual(model.aiRemaining, 1)
        XCTAssertNotEqual(model.selection, index)
        XCTAssertTrue(model.chosenIndices(for: edit).isEmpty)
    }

    func testNavigationIgnoresOldAndBusyAnswersAndDoesNotInventWorkForContext() {
        let model = AssistantOverview()
        model.grouped = true
        let previous = model.revision
        model.load(
            source: source, turn: answer("[fact] Location [[cite:First hall.]]\n[fact] Exhibit [[cite:Exhibit.]]"))
        XCTAssertEqual(model.openCountLabel, "")
        XCTAssertNotNil(model.nextOpen)
        model.stepOpen(previous: false, revision: previous)
        model.markDraftOpened([0], revision: previous)
        model.markDraftOpened([0, model.total], revision: model.revision)
        XCTAssertTrue(model.status.isEmpty)
        XCTAssertEqual(model.selection, 0)
        model.briefBusy = true
        model.stepOpen(previous: true, revision: model.revision)
        XCTAssertEqual(model.selection, 0)
        model.briefBusy = false
        model.stale = true
        XCTAssertNil(model.nextOpen)
        XCTAssertNil(model.previousOpen)
        model.markDraftOpened([0], revision: model.revision)
        XCTAssertTrue(model.status.isEmpty)
    }
}
