import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class NotesInteractionTests: XCTestCase {
    private func controls<T: NSView>(_ type: T.Type, _ view: NSView) -> [T] {
        view.subviews.flatMap { child in
            ((child as? T).map { [$0] } ?? []) + controls(type, child)
        }
    }

    private func start() -> (ReviewSidebar, NSWindow) {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let window = NSWindow(contentViewController: sidebar)
        window.setContentSize(NSSize(width: 260, height: 525))
        sidebar.revealFile(URL(fileURLWithPath: "/sample-docs/Backup guide.md"))
        sidebar.enableEditing(true)
        sidebar.showNotes()
        return (sidebar, window)
    }

    private func note(_ comment: String) throws -> ReviewNote {
        let quote = "Retain backups for 7 days."
        let range = NSRange(location: 0, length: quote.utf16.count)
        let anchor = try XCTUnwrap(PassageAnchor(text: quote, selection: range, sourceRange: nil, digest: "fixture"))
        return ReviewNote(anchor: anchor, comment: comment, intent: comment.isEmpty ? .note : .change)
    }

    private func list(_ sidebar: ReviewSidebar) throws -> NSTableView {
        sidebar.view.layoutSubtreeIfNeeded()
        return try XCTUnwrap(controls(NSTableView.self, sidebar.view).first { !$0.isHiddenOrHasHiddenAncestor })
    }

    private func button(_ title: String, _ sidebar: ReviewSidebar) throws -> NSButton {
        try XCTUnwrap(
            controls(NSButton.self, sidebar.view).first {
                !$0.isHiddenOrHasHiddenAncestor && ($0.title == title || $0.toolTip == title)
            })
    }

    private func menu(_ row: Int, _ table: NSTableView) throws -> NSMenu {
        let rect = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let event = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: table.window?.windowNumber ?? 0, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
        return try XCTUnwrap(table.menu(for: event))
    }

    private func key(_ code: UInt16, in table: NSTableView, repeatKey: Bool = false) throws {
        let event = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: table.window?.windowNumber ?? 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: repeatKey, keyCode: code))
        table.keyDown(with: event)
    }

    private func press(_ control: NSControl) throws {
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
    }

    private func press(_ item: NSMenuItem) throws {
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    }

    func testActionsFollowSelectedNoteWithoutExtraJumpsOrStaleMenuActions() throws {
        let (sidebar, window) = start()
        defer { window.close() }
        var events: [String] = []
        sidebar.selectNote = { events.append("jump " + $0.comment) }
        sidebar.editSelected = { [weak sidebar] in events.append("edit " + (sidebar?.selectedNote?.comment ?? "")) }
        sidebar.deleteSelected = { [weak sidebar] in events.append("delete " + (sidebar?.selectedNote?.comment ?? "")) }
        sidebar.resolveSelected = { [weak sidebar] in events.append("resolve " + (sidebar?.selectedNote?.comment ?? ""))
        }
        let first = try note("First")
        var second = try note("Second")
        let ranges = [first.id: NSRange(location: 0, length: 5), second.id: NSRange(location: 10, length: 2)]
        sidebar.display([first, second], ranges: ranges)
        let table = try list(sidebar)
        sidebar.selectSilently(first.id)
        XCTAssertEqual(sidebar.selectedNote?.id, first.id)
        XCTAssertNotNil(sidebar.selectedNoteAnchor)
        let menu = try menu(1, table)
        XCTAssertEqual(sidebar.selectedNote?.id, second.id)
        XCTAssertTrue(events.isEmpty)
        try press(XCTUnwrap(menu.item(withTitle: notesUIString("Show in Document"))))
        try press(XCTUnwrap(menu.item(withTitle: reviewString("Edit Comment…"))))
        try press(XCTUnwrap(menu.item(withTitle: reviewString("Resolve"))))
        let delete = try XCTUnwrap(menu.item(withTitle: notesUIString("Delete Comment…")))
        try press(delete)
        XCTAssertEqual(events, ["jump Second", "edit Second", "resolve Second", "delete Second"])
        second.resolved = true
        sidebar.display([first, second], ranges: ranges)
        try press(delete)
        try press(button(reviewString("Reopen"), sidebar))
        XCTAssertEqual(events.suffix(2), ["delete Second", "resolve Second"])
        sidebar.selectSilently(first.id)
        try press(delete)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(table.doubleAction), to: table.target, from: table))
        try key(36, in: table)
        try key(51, in: table)
        try key(51, in: table, repeatKey: true)
        XCTAssertEqual(events.suffix(4), ["resolve Second", "edit First", "edit First", "delete First"])
        sidebar.enableEditing(false)
        try key(76, in: table)
        try key(117, in: table)
        XCTAssertEqual(events.count, 8)
        sidebar.deselectNote()
        XCTAssertNil(sidebar.selectedNoteAnchor)
        XCTAssertNil(sidebar.selectedNote)
    }

    func testEmptyGuidanceDocumentActionAndProgrammaticTabChanges() throws {
        let (sidebar, window) = start()
        defer { window.close() }
        var changes = [Bool]()
        var documents = 0
        sidebar.onTabChange = { changes.append($0) }
        sidebar.addDocumentComment = { documents += 1 }
        let root = URL(fileURLWithPath: "/sample-docs")
        sidebar.setChangedFiles([], root: root)
        sidebar.showChangedFiles()
        sidebar.showNotes()
        sidebar.guidedIntent = .question
        sidebar.view.layoutSubtreeIfNeeded()
        let guide = try XCTUnwrap(
            controls(NSTextField.self, sidebar.view).first {
                $0.stringValue == ReviewIntent.question.example
            })
        XCTAssertFalse(guide.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(
            controls(NSTextField.self, sidebar.view).contains { $0.stringValue == ReviewIntent.question.modeTitle })
        try press(button(reviewString("Add Document Comment…"), sidebar))
        let request = try note("Use the approved 30-day retention policy.")
        sidebar.display([request], ranges: [:], reveal: request.id)
        XCTAssertTrue(guide.isHiddenOrHasHiddenAncestor)
        try press(button(reviewString("Add Document Comment…"), sidebar))
        XCTAssertEqual(documents, 2)
        sidebar.showFiles()
        XCTAssertNil(sidebar.selectedNote)
        XCTAssertTrue(sidebar.isShowingChangedFiles)
        sidebar.selectSilently(request.id)
        XCTAssertFalse(sidebar.isShowingNotes)
        XCTAssertTrue(changes.isEmpty)
        let tabs = try XCTUnwrap(sidebar.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        tabs.selectedSegment = 1
        try press(tabs)
        XCTAssertTrue(sidebar.isShowingNotes)
        XCTAssertEqual(sidebar.selectedNote?.id, request.id)
        tabs.selectedSegment = 0
        try press(tabs)
        XCTAssertEqual(changes, [true, false])
    }

    func testHighlightAndMissingPassageControlsFitAtMinimumWidth() throws {
        let (sidebar, window) = start()
        defer { window.close() }
        let highlight = try note("")
        let request = try note("Use the approved 30-day retention policy.")
        var attached = 0
        var removed = 0
        sidebar.addDocumentComment = {}
        sidebar.attachSelected = { attached += 1 }
        sidebar.deleteSelected = { removed += 1 }
        sidebar.isComparisonActive = true
        sidebar.display([request, highlight], ranges: [:], reveal: request.id)
        let table = try list(sidebar)
        let attach = try button(reviewString("Attach to Selection"), sidebar)
        XCTAssertFalse(attach.isEnabled)
        let details = try XCTUnwrap(controls(NSTextView.self, sidebar.view).first { !$0.isHiddenOrHasHiddenAncestor })
        let help = notesUIString("Select the replacement text, then click the link button.")
        XCTAssertTrue(details.string.contains(help))
        sidebar.enableAttaching(true)
        try press(attach)
        XCTAssertEqual(attached, 1)
        let edit = try button(reviewString("Edit Comment…"), sidebar)
        let trash = try button(notesUIString("Delete Comment…"), sidebar)
        let resolve = try button(reviewString("Resolve"), sidebar)
        for width in [205, 340, 260] {
            window.setContentSize(NSSize(width: width, height: 420))
            sidebar.view.layoutSubtreeIfNeeded()
            let frames = [edit, attach, resolve, trash].map { sidebar.view.convert($0.bounds, from: $0) }
            for frame in frames {
                XCTAssertGreaterThan(frame.width, 20)
                XCTAssertGreaterThanOrEqual(frame.minX, 0)
                XCTAssertLessThanOrEqual(frame.maxX, sidebar.view.bounds.width)
                XCTAssertGreaterThan(frame.minY, sidebar.actions.frame.maxY)
            }
            XCTAssertGreaterThan(table.visibleRect.height, 40)
            XCTAssertLessThanOrEqual(frames[0].maxX, frames[1].minX)
        }
        let highlightMenu = try menu(1, table)
        XCTAssertNil(highlightMenu.item(withTitle: reviewString("Resolve")))
        XCTAssertNotNil(highlightMenu.item(withTitle: reviewString("Add Comment…")))
        XCTAssertTrue(resolve.isHidden)
        try press(button(notesUIString("Remove Highlight…"), sidebar))
        XCTAssertEqual(removed, 1)
        sidebar.display([request, highlight], ranges: [highlight.id: NSRange(location: 1, length: 2)])
        XCTAssertTrue(attach.isHidden)
        XCTAssertFalse(details.string.contains(help))

        let document = ReviewNote(anchor: .document, comment: "Change the title", isDocument: true)
        sidebar.display([document], ranges: [:], reveal: document.id)
        XCTAssertTrue(attach.isHidden)
        XCTAssertTrue(details.string.contains(reviewString("Whole document")))
        let documentMenu = try menu(0, table)
        XCTAssertNil(documentMenu.item(withTitle: notesUIString("Show in Document")))
    }
}
