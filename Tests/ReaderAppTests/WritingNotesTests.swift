import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class WritingNotesTests: XCTestCase {
    func testDraftNotesKeepLateChangesAndDeletedPassagesReadable() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Musikschule")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = folder.appendingPathComponent("Konzert.md")
        let schedule = """
            15:00 Aufbau
            16:00 Tonprobe
            17:00 Generalprobe
            18:00 Einlass
            18:30 Konzertbeginn
            20:15 Abholung am Westtor
            """
        let source = "# Sommerkonzert\n\n" + schedule
        try Data(source.utf8).write(to: file)
        let range = (source as NSString).range(of: schedule)
        let digest = PassageAnchor.fingerprint(source)
        let anchor = try XCTUnwrap(PassageAnchor(text: source, selection: range, sourceRange: range, digest: digest))
        let note = ReviewNote(
            anchor: anchor, comment: "Wo holen die Eltern ihre Kinder ab?",
            source: ReviewSource(digest: digest, range: range))
        let store = ReviewStore(document: file)
        _ = try store.update { $0 = [note] }
        defer { _ = try? store.update { $0 = [] } }
        let reader = try ReaderWindow(url: file)
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1050, height: 660))
        reader.showWindow(nil)
        let sessions = WritingSessions()
        defer { withExtendedLifetime(sessions) {} }
        let writer = try sessions.show(MarkdownDraft(contentsOf: file), owner: reader)
        let notes = try XCTUnwrap(writer.writingNotes)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let item = try XCTUnwrap(split.splitViewItems.last)
        item.isCollapsed = false
        try XCTUnwrap(item.viewController as? ContentsSidebar).showNotes()

        let editor = writer.editor
        editor.insertText("Osttor", replacementRange: (editor.string as NSString).range(of: "Westtor"))
        await Task.yield()
        let updated = schedule.replacingOccurrences(of: "Westtor", with: "Osttor")
        XCTAssertEqual(notes.rows.first?.draft, updated)
        notes.show(note.id)
        XCTAssertEqual(editor.selectedRange(), (editor.string as NSString).range(of: updated))
        try await captureExploreWindow(window, named: "draft-notes-late-change")

        editor.insertText("", replacementRange: editor.selectedRange())
        await Task.yield()
        XCTAssertEqual(notes.rows.first?.state, .unplaced)
        XCTAssertEqual(notes.rows.first?.note.anchor.quote, schedule)
        try await captureExploreWindow(window, named: "draft-notes-long-unplaced")
    }

    func testDraftInspectorDistinguishesChangedAndUnavailablePassages() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Programs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = folder.appendingPathComponent("Gallery.md")
        let source = """
            # Gallery opening

            ## Arrival

            Volunteers meet at 08:15 in the courtyard.

            Use the north entrance.

            ## First tour

            Welcome the families at 10:00.
            """
        try Data(source.utf8).write(to: file)
        let digest = PassageAnchor.fingerprint(source)
        func comment(_ quote: String, _ body: String, document: Bool = false) throws -> ReviewNote {
            let range = (source as NSString).range(of: quote)
            let anchor = try XCTUnwrap(
                PassageAnchor(text: source, selection: range, sourceRange: range, digest: digest))
            return ReviewNote(
                anchor: anchor, comment: body, source: ReviewSource(digest: digest, range: range), isDocument: document)
        }
        let meeting = try comment("08:15 in the courtyard", "Does this leave time to set up?")
        let entrance = try comment("Use the north entrance.", "The ramp is on the other side.")
        let tour = try comment("Welcome the families at 10:00.", "Who leads the first tour?")
        let whole = try comment("Gallery opening", "Share a copy with the volunteers.", document: true)
        let store = ReviewStore(document: file)
        _ = try store.update { $0 = [meeting, entrance, tour, whole] }
        defer { _ = try? store.update { $0 = [] } }
        let reader = try ReaderWindow(url: file)
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1050, height: 660))
        reader.showWindow(nil)
        let sessions = WritingSessions()
        defer { withExtendedLifetime(sessions) {} }
        let writer = try sessions.show(MarkdownDraft(contentsOf: file), owner: reader)
        let editor = writer.editor
        let notes = try XCTUnwrap(writer.writingNotes)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let item = try XCTUnwrap(split.splitViewItems.last)
        let inspector = try XCTUnwrap(item.viewController as? ContentsSidebar)
        item.isCollapsed = false
        inspector.showNotes()
        XCTAssertTrue(inspector.showsNotes)

        func replace(_ text: String, with replacement: String) async throws {
            let range = (editor.string as NSString).range(of: text)
            guard range.location != NSNotFound else { return XCTFail("Missing passage") }
            editor.breakUndoCoalescing()
            editor.insertText(replacement, replacementRange: range)
            await Task.yield()
        }
        try await replace("08:15", with: "07:45")
        try await replace(entrance.anchor.quote, with: "")
        XCTAssertEqual(notes.rows.map(\.state), [.changed, .unplaced, .current, .document])
        XCTAssertEqual(notes.rows.map(\.canReveal), [true, false, true, false])
        XCTAssertEqual(notes.rows.first?.draft, "07:45 in the courtyard")
        notes.show(tour.id)
        let tourRange = (editor.string as NSString).range(of: tour.anchor.quote)
        XCTAssertEqual(editor.selectedRange(), tourRange)
        notes.show(entrance.id)
        notes.show(whole.id)
        XCTAssertEqual(editor.selectedRange(), tourRange)
        try await captureExploreWindow(window, named: "draft-notes")

        notes.visible = false
        try await replace("07:45", with: "07:30")
        notes.show(meeting.id)
        XCTAssertEqual(editor.selectedRange(), (editor.string as NSString).range(of: "07:30 in the courtyard"))
        XCTAssertEqual(notes.rows.first?.draft, "07:30 in the courtyard")
        try await captureExploreWindow(window, named: "draft-notes-hidden")

        reader.showWorkspace(.comments)
        _ = try store.update { list in
            for index in list.indices { list[index].resolved = true }
        }
        try XCTUnwrap(reader.commentsWorkspace.onChange)(file)
        reader.showWorkspace(.work)
        XCTAssertTrue(notes.entries.isEmpty)
        XCTAssertTrue(notes.rows.isEmpty)
        XCTAssertFalse(inspector.showsNotes)
        XCTAssertTrue(editor.string.contains("07:30 in the courtyard"))
        try await captureExploreWindow(window, named: "draft-notes-resolved")
        try await replace("## Arrival", with: "## Volunteer arrival")
        reader.showWorkspace(.comments)
        _ = try store.update { $0[0].resolved = false }
        try XCTUnwrap(reader.commentsWorkspace.onChange)(file)
        reader.showWorkspace(.work)
        inspector.showNotes()
        XCTAssertTrue(inspector.showsNotes)
        XCTAssertTrue(writer.writingNotes === notes)
        XCTAssertFalse(notes.visible)
        XCTAssertEqual(notes.rows.map(\.note.id), [meeting.id])
        XCTAssertEqual(notes.rows.first?.draft, "07:30 in the courtyard")
        notes.show(meeting.id)
        XCTAssertEqual(editor.selectedRange(), (editor.string as NSString).range(of: "07:30 in the courtyard"))
        XCTAssertEqual(try Data(contentsOf: file), Data(source.utf8))
    }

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
        // Typing elsewhere leaves the painted highlight alone.
        let probe = NSAttributedString.Key.backgroundColor
        editor.layoutManager?.addTemporaryAttribute(probe, value: NSColor.red, forCharacterRange: moved)
        func color(_ index: Int) -> NSColor? {
            editor.layoutManager?.temporaryAttribute(probe, atCharacterIndex: index, effectiveRange: nil) as? NSColor
        }
        editor.breakUndoCoalescing()
        editor.insertText("x", replacementRange: NSRange(location: 3, length: 0))
        await Task.yield()
        XCTAssertEqual(color(moved.location + 1), .red)
        editor.insertText("", replacementRange: NSRange(location: 3, length: 1))
        await Task.yield()
        XCTAssertEqual(notes.entries.first?.range, moved)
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
