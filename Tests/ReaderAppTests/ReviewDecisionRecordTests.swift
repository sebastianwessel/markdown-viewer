import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

final class ReviewDecisionRecordTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var document: URL { root.appendingPathComponent("guide.md") }
    private var store: ReviewStore { ReviewStore(document: document) }
    private var destination: URL { root.appendingPathComponent("proposal.md") }
    private let note = ReviewNote(
        anchor: .document, comment: "Use one queue.\n## Preserve order",
        intent: .change, resolved: true, isDocument: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "Original text".write(to: document, atomically: true, encoding: .utf8)
        let personal = ReviewNote(anchor: .document, comment: "Personal memo", isDocument: true)
        try store.update { $0 = [note, personal] }
    }

    override func tearDownWithError() throws {
        try store.update { $0 = [] }
        try FileManager.default.removeItem(at: root)
    }

    func testProposalIsExactPreviewForOneResolvedRequest() throws {
        var record = try ReviewDecisionRecord(note: note, document: document, root: root)
        record.title = "Single queue"
        record.decision = "Use one queue to preserve ordering. 🦊"
        XCTAssertFalse(record.canSave)
        XCTAssertThrowsError(try record.save(to: destination))
        record.verified = true
        XCTAssertTrue(record.canSave)
        let preview = record.markdown
        XCTAssertTrue(preview.contains(decisionRecordString("Proposed")))
        XCTAssertTrue(preview.contains(note.id.uuidString))
        XCTAssertTrue(preview.contains("guide.md"))
        XCTAssertTrue(preview.contains("    ## Preserve order"))
        XCTAssertTrue(preview.contains(record.decision))
        for secret in [root.path, "Personal memo", "Original text"] { XCTAssertFalse(preview.contains(secret)) }
        try record.save(to: destination)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), preview)
        XCTAssertEqual(try store.load().first, note)
    }

    func testSharedQuestionIsExplicitAndKeepsUserSuppliedLinks() throws {
        var record = try ReviewDecisionRecord(note: note, document: document, root: root)
        record.title = "Stockage"
        record.decision = "Un seul site."
        record.verified = true
        XCTAssertFalse(record.markdown.contains("- [ ]"))
        record.reviewQuestion = "Que prévoit le [guide](../opérations/guide.md#retour)\n pour les colis ?"
        XCTAssertTrue(record.markdown.contains("- [ ] Que prévoit le [guide](../opérations/guide.md#retour)"))
        try record.save(to: destination)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), record.markdown)
    }

    func testRejectsPrivateReopenedEditedDeletedAndBlankRequests() throws {
        var record = try ReviewDecisionRecord(note: note, document: document, root: root)
        record.verified = true
        record.title = "Single queue"
        record.decision = "  \n "
        XCTAssertThrowsError(try record.save(to: destination))
        record.decision = "Preserve ordering."
        for mutation: (inout ReviewNote) -> Void in [
            { $0.intent = .note }, { $0.resolved = false }, { $0.comment = " " },
        ] {
            var changed = note
            mutation(&changed)
            try store.update { $0 = [changed] }
            XCTAssertThrowsError(try ReviewDecisionRecord(note: changed, document: document, root: root))
            XCTAssertThrowsError(try record.save(to: destination))
        }
        try store.update {
            $0 = [note]
            $0[0].comment = "Changed"
        }
        XCTAssertThrowsError(try record.save(to: destination))
        try store.update { $0 = [] }
        XCTAssertThrowsError(try record.save(to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testExistingFilesAndAliasesArePreserved() throws {
        var record = try ReviewDecisionRecord(note: note, document: document, root: root)
        record.verified = true
        record.title = "Single queue"
        record.decision = "Preserve ordering."
        XCTAssertThrowsError(try record.save(to: document))
        try "Keep me".write(to: destination, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try record.save(to: destination))
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "Keep me")
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: document)
        XCTAssertThrowsError(try record.save(to: destination))
        XCTAssertEqual(try String(contentsOf: document, encoding: .utf8), "Original text")
        try FileManager.default.removeItem(at: document)
        XCTAssertThrowsError(try record.save(to: document))
        XCTAssertThrowsError(try record.save(to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: document.path))
    }

    @MainActor
    func testSheetHasRoomForEditorAndPreview() async throws {
        _ = NSApplication.shared
        let sheet = try ReviewDecisionRecord(note: note, document: document, root: root).makePanel()
        defer { sheet.close() }
        let content = try XCTUnwrap(sheet.contentView)
        content.layoutSubtreeIfNeeded()
        let fitting = content.fittingSize
        XCTAssertFalse(content.bounds.isEmpty)
        XCTAssertGreaterThanOrEqual(content.bounds.width, fitting.width)
        XCTAssertGreaterThanOrEqual(content.bounds.height, fitting.height)
        try await captureExploreWindow(sheet, named: "decision-record-empty")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    @MainActor
    func testDecisionWithQuestionCanBeInspectedWithoutWriting() async throws {
        _ = NSApplication.shared
        var record = try ReviewDecisionRecord(note: note, document: document, root: root)
        record.title = "Single queue"
        record.decision = "Use one queue to preserve ordering."
        record.reviewQuestion = "Does this apply to urgent requests too?"
        record.verified = true
        let panel = record.makePanel()
        defer { panel.close() }
        try await captureExploreWindow(panel, named: "decision-record-review")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
}
