import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class EmbeddedWritingTests: XCTestCase {
    func testWriterUsesReadingPaneAndReleasesItsUndoHistory() throws {
        _ = NSApplication.shared
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Field-Notes.md")
        let reader = try ReaderWindow(url: url)
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        let draft = try MarkdownDraft(contentsOf: url)
        let writer = WritingWindow(draft: draft, owner: reader)
        let editor = writer.editor
        let edits = try XCTUnwrap(editor.undoManager)
        XCTAssertIdentical(writer.host, window)
        XCTAssertIdentical(editor.window, window)
        XCTAssertIdentical(window.firstResponder, editor)
        XCTAssertTrue(reader.reader.isHidden)
        XCTAssertNotIdentical(edits, window.undoManager)
        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        for width in [940, 1200, 520] {
            window.setContentSize(NSSize(width: width, height: 640))
            window.contentView?.layoutSubtreeIfNeeded()
            let pane = try XCTUnwrap(reader.reader.superview)
            let writingArea = pane.convert(pane.safeAreaLayoutGuide.frame, to: nil)
            XCTAssertEqual(scroll.convert(scroll.bounds, to: nil), writingArea)
            XCTAssertGreaterThan(scroll.bounds.width, 200)
        }
        editor.insertText("Introduction\n", replacementRange: NSRange())
        XCTAssertTrue(writer.hasChanges)
        XCTAssertTrue(edits.canUndo)
        edits.undo()
        XCTAssertFalse(writer.hasChanges)
        XCTAssertEqual(editor.string, draft.text)
        edits.redo()
        XCTAssertTrue(writer.hasChanges)
        writer.detach()
        XCTAssertFalse(edits.canUndo)
        XCTAssertNil(editor.window)
        XCTAssertFalse(window.isDocumentEdited)
        XCTAssertFalse(reader.reader.isHidden)
        XCTAssertIdentical(window.firstResponder, reader.reader.textView)
        XCTAssertEqual(reader.reader.rawMarkdown, draft.text)
    }

    func testEmbeddedSessionSavesInPlaceAndClosesWithOwner() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Title.md")
        let source = "# Title\n\nWest"
        try source.write(to: file, atomically: true, encoding: .utf8)
        let owner = try ReaderWindow(url: file)
        let sessions = WritingSessions()
        sessions.onSave = { owner.markdownSaved(at: $0) }
        let selection = (source as NSString).range(of: "West")
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), selection: selection, owner: owner)
        XCTAssertIdentical(writer, sessions.existing(for: file))
        XCTAssertIdentical(writer, sessions.show(writer.draft, owner: owner))
        XCTAssertEqual(writer.editor.selectedRange(), selection)
        let host = try XCTUnwrap(owner.window)
        host.setContentSize(NSSize(width: 520, height: 480))
        writer.togglePreview(nil)
        host.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(writer.showsPreview)
        XCTAssertGreaterThan(writer.preview.visibleRect.width, 200)
        XCTAssertGreaterThan(writer.editor.visibleRect.width, 200)
        XCTAssertEqual(writer.editor.selectedRange(), selection)
        writer.togglePreview(nil)
        writer.editor.insertText("East", replacementRange: selection)
        let saved = await withCheckedContinuation { result in
            writer.write(to: file) { result.resume(returning: $0) }
        }
        XCTAssertTrue(saved)
        XCTAssertTrue(owner.reader.isHidden)
        XCTAssertFalse(writer.hasChanges)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "# Title\n\nEast")
        XCTAssertEqual(sessions.prepareToQuit(), .terminateNow)
        XCTAssertTrue(owner.windowShouldClose(host))
        owner.close()
        XCTAssertNil(sessions.existing(for: file))
        XCTAssertNil(writer.editor.window)
    }
}
