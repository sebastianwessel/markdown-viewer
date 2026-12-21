import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class WritingNotesTests: XCTestCase {
    func testNotesFollowActualTextStorageWithoutChangingTheReviewOrUndo() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("pilot.md")
        let source = "# East Quay pilot\r\n\r\nSet the request timeout to 30.\r\n"
        try Data(source.utf8).write(to: file)
        let range = (source as NSString).range(of: "request timeout to 30")
        let digest = PassageAnchor.fingerprint(source)
        let anchor = try XCTUnwrap(PassageAnchor(text: source, selection: range, sourceRange: range, digest: digest))
        let note = ReviewNote(
            anchor: anchor, comment: "Is the timeout in seconds or milliseconds?",
            source: ReviewSource(digest: digest, range: range))
        let store = ReviewStore(document: file)
        _ = try store.update { $0 = [note] }
        defer { _ = try? store.update { $0 = [] } }
        let reader = try ReaderWindow(url: file)
        defer { reader.close() }
        let sessions = WritingSessions()
        reader.onEditMarkdown = { [weak reader] target, selection, source in
            if let reader { sessions.edit(target, selection: selection, source: source, owner: reader) }
        }
        reader.editMarkdown(nil)
        for _ in 0..<200 where reader.writer == nil { try await Task.sleep(for: .milliseconds(10)) }
        let writer = try XCTUnwrap(reader.writer)
        let editor = writer.editor
        let notes = try XCTUnwrap(writer.writingNotes)
        let opening = "## Prerequisites 🗺️\n\n"
        editor.insertText(opening, replacementRange: NSRange(location: 0, length: 0))
        await Task.yield()
        let moved = (editor.string as NSString).range(of: "request timeout to 30")
        XCTAssertEqual(notes.entries.first?.range, moved)
        notes.show(note.id)
        XCTAssertEqual(editor.selectedRange(), moved)
        notes.visible = false
        XCTAssertNil(
            editor.layoutManager?.temporaryAttribute(
                .backgroundColor, atCharacterIndex: moved.location, effectiveRange: nil))
        editor.breakUndoCoalescing()
        editor.insertText("45", replacementRange: (editor.string as NSString).range(of: "30"))
        await Task.yield()
        notes.visible = true
        XCTAssertEqual(notes.entries.first?.state, .changed)
        XCTAssertNotNil(
            editor.layoutManager?.temporaryAttribute(
                .backgroundColor, atCharacterIndex: moved.location, effectiveRange: nil))
        XCTAssertNil(editor.textStorage?.attribute(.backgroundColor, at: moved.location, effectiveRange: nil))
        editor.undoManager?.undo()
        await Task.yield()
        XCTAssertEqual(notes.entries.first?.state, .current)
        XCTAssertEqual(notes.entries.first?.range, moved)
        XCTAssertEqual(try store.load(), [note])
        XCTAssertEqual(try Data(contentsOf: file), Data(source.utf8))
        editor.undoManager?.undo()
    }
}
