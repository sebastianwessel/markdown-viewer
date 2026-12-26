import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ReaderWorkspaceTests: XCTestCase {
    func testEmptyCommentsReturnsToTheExactSelectionWithoutSaving() async throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".md")
        let source = "Set the request timeout to **30**."
        try Data(source.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = try ReaderWindow(url: file)
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        let review = try XCTUnwrap(reader.review)
        let comments = reader.commentsWorkspace
        let view = reader.reader.textView
        let range = (view.string as NSString).range(of: "30")
        let command = NSMenuItem(title: "", action: #selector(ReviewController.addComment), keyEquivalent: "m")
        view.setSelectedRange(NSRange())
        XCTAssertFalse(review.validateMenuItem(command))
        reader.showWorkspace(.comments)
        XCTAssertNil(comments.commentOnSelection)
        comments.onBack?()
        XCTAssertEqual(reader.workspaceDestination, .work)

        view.setSelectedRange(range)
        XCTAssertTrue(review.validateMenuItem(command))
        reader.showWorkspace(.comments)
        for _ in 0..<200 where comments.commentOnSelection == nil { try await Task.sleep(for: .milliseconds(10)) }
        let stale = try XCTUnwrap(comments.commentOnSelection)
        view.setSelectedRange((view.string as NSString).range(of: "timeout"))
        stale()
        XCTAssertFalse(review.isComposing)

        reader.showWorkspace(.work)
        view.setSelectedRange(range)
        reader.showWorkspace(.comments)
        try await captureExploreWindow(window, named: "comments-empty-selection")
        for _ in 0..<200 where comments.commentOnSelection == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(review.isComposing)
        try XCTUnwrap(comments.commentOnSelection)()
        XCTAssertEqual(reader.workspaceDestination, .work)
        XCTAssertEqual(view.selectedRange(), range)
        XCTAssertTrue(review.isComposing)
        review.dismissComposer()
        XCTAssertTrue(try ReviewStore(document: file).load().isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), Data(source.utf8))
    }

    func testShowAndEditFromCommentsReturnToTheTrackedPassageInTheSameDraft() async throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".md")
        let original = "Set the request timeout to 30."
        try Data(original.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let range = (original as NSString).range(of: "timeout")
        let digest = PassageAnchor.fingerprint(original)
        let anchor = try XCTUnwrap(PassageAnchor(text: original, selection: range, sourceRange: range, digest: digest))
        let note = ReviewNote(
            anchor: anchor, comment: "Seconds or milliseconds?",
            source: .init(digest: digest, range: range))
        let store = ReviewStore(document: file)
        try store.update { $0 = [note] }
        defer { _ = try? store.update { $0 = [] } }
        let reader = try ReaderWindow(url: file)
        defer { reader.close() }
        reader.onOpenSourceTab = { _ in
            XCTFail("A matching draft already owns this passage")
            return nil
        }
        let sessions = WritingSessions()
        let writer = try sessions.show(MarkdownDraft(contentsOf: file), owner: reader)
        let notes = try XCTUnwrap(writer.writingNotes)
        XCTAssertTrue(writer.editor.insertLiteral("Draft\n\n", replacing: NSRange()))
        let expected = writer.editor.string
        let moved = (expected as NSString).range(of: "timeout")
        let comments = reader.commentsWorkspace
        for mode in [ReaderDocumentMode.read, .compare] {
            reader.showDraftMode(mode)
            XCTAssertEqual(writer.mode, mode)
            reader.showWorkspace(.comments)
            for _ in 0..<200 where comments.items.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            let item = try XCTUnwrap(comments.items.first)
            try XCTUnwrap(mode == .read ? comments.onShow : comments.actions.edit)(item)
            XCTAssertEqual(reader.workspaceDestination, .work)
            XCTAssertTrue(reader.writer === writer)
            XCTAssertEqual(writer.mode, .edit)
            XCTAssertEqual(writer.editor.selectedRange(), moved)
            XCTAssertEqual(writer.editor.string, expected)
            XCTAssertNil(reader.window?.attachedSheet)
        }
        reader.showDraftMode(.read)
        notes.show(note.id)
        XCTAssertEqual(writer.mode, .edit)
        XCTAssertEqual(writer.editor.selectedRange(), moved)
        reader.showWorkspace(.comments)
        try store.update { $0[0].resolved = true }
        comments.onChange?(file)
        XCTAssertTrue(notes.entries.isEmpty)
        try store.update { $0[0].resolved = false }
        comments.onChange?(file)
        XCTAssertEqual(notes.entries.first?.range, moved)
        reader.showWorkspace(.work)
        XCTAssertEqual(try Data(contentsOf: file), Data(original.utf8))
        writer.undoMarkdown(nil)
        XCTAssertEqual(writer.editor.string, original)
    }

    func testVisitingCommentsPreservesThePaperAndItsSelection() throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".md")
        try Data("Remember the key.".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = try ReaderWindow(url: file)
        defer { reader.close() }
        let view = reader.reader.textView
        let range = (view.string as NSString).range(of: "key")
        view.setSelectedRange(range)
        let paper = NSView()
        var closed = 0
        reader.presentReviewBrief(paper, title: "Where is the key?") { closed += 1 }
        reader.showWorkspace(.comments)
        XCTAssertTrue(reader.reviewContent === reader.commentsWorkspace)
        XCTAssertNil(paper.window)
        XCTAssertEqual(closed, 0)
        XCTAssertNil(reader.reader.selectionActions?())
        reader.showWorkspace(.work)
        XCTAssertTrue(reader.reviewContent === paper)
        XCTAssertTrue(paper.window === reader.window)
        XCTAssertEqual(closed, 0)
        reader.closeReviewBrief()
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(view.selectedRange(), range)
        reader.showWorkspace(.reviews)
        XCTAssertEqual(reader.workspaceDestination, .work, "A local file has no review target")
    }

    func testAnOldCommentCannotAuthorizeAProposalAfterAnotherFileChanges() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let notes = try ["受付", "Gespräch"].map { name -> CommentItem in
            let file = root.appendingPathComponent(name + ".md")
            let text = "Rendez-vous à huit heures."
            try Data(text.utf8).write(to: file)
            let source = ReviewSource(digest: PassageAnchor.fingerprint(text), range: nil)
            let note = ReviewNote(anchor: .document, comment: "Quelle heure ?", source: source, isDocument: true)
            return CommentItem(url: file, note: note, path: file.lastPathComponent)
        }
        let batch = try XCTUnwrap(CommentReviewBatch(items: notes))
        XCTAssertEqual(batch.project.files.map(\.url), notes.map(\.url))
        XCTAssertFalse(batch.summary.contains(root.path))
        XCTAssertFalse(AssistantReply(comments: batch, editable: false).canEdit)
        XCTAssertTrue(batch.project.current)
        try Data("Rendez-vous à neuf heures.".utf8).write(to: notes[1].url)
        XCTAssertFalse(batch.project.current)
        XCTAssertNil(CommentReviewBatch(items: notes))
        XCTAssertNotNil(CommentReviewBatch(items: [notes[0]]))
    }
}
