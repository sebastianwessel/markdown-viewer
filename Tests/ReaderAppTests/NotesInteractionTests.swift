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
        _ = sidebar.view
        let inspector = NSViewController()
        inspector.view = sidebar.notesView
        let window = NSWindow(contentViewController: inspector)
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
        sidebar.notesView.layoutSubtreeIfNeeded()
        return try XCTUnwrap(controls(NSTableView.self, sidebar.notesView).first { !$0.isHiddenOrHasHiddenAncestor })
    }

    private func button(_ title: String, _ sidebar: ReviewSidebar) throws -> NSButton {
        try XCTUnwrap(
            controls(NSButton.self, sidebar.notesView).first {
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

    func testInlineDeleteConfirmsOnlyTheClickedRowWithoutMovingReadingContext() throws {
        let (sidebar, window) = start()
        defer { window.close() }
        window.setContentSize(NSSize(width: 205, height: 420))
        window.center()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        let store = ReviewStore(document: url)
        let comment = try note("Use the approved retention policy and document the exception.")
        let highlight = try note("")
        let reader = ReaderView()
        try reader.showDocument("Retain backups for 7 days.", at: url)
        let review = ReviewController(reader: reader, window: window)
        review.sidebar = sidebar
        review.load()
        try store.update { $0 = [comment, highlight] }
        review.openDocument(at: url)
        sidebar.selectSilently(comment.id)
        window.orderFront(nil)
        let selection = NSRange(location: 1, length: 5)
        reader.textView.setSelectedRange(selection)
        let table = try list(sidebar)
        func trash(at row: Int, for note: ReviewNote) throws -> NSButton {
            sidebar.notesView.layoutSubtreeIfNeeded()
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)
            let button = try XCTUnwrap(controls(NSButton.self, cell).first)
            XCTAssertEqual(button.identifier?.rawValue, note.id.uuidString)
            let title = notesUIString(note.comment.isEmpty ? "Remove Highlight…" : "Delete Comment…")
            XCTAssertEqual(button.toolTip, title)
            XCTAssertTrue(button.hasDestructiveAction)
            XCTAssertTrue(button.accessibilityLabel()?.hasPrefix(title) == true)
            XCTAssertGreaterThanOrEqual(button.frame.width, try XCTUnwrap(button.image).size.width)
            XCTAssertLessThanOrEqual(button.frame.maxX, cell.bounds.maxX)
            let label = try XCTUnwrap(cell.textField)
            let text = label.convert(label.bounds, to: cell)
            if cell.userInterfaceLayoutDirection == .rightToLeft {
                XCTAssertLessThanOrEqual(button.frame.maxX, text.minX)
            } else {
                XCTAssertLessThanOrEqual(text.maxX, button.frame.minX)
            }
            let center = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
            let point = button.convert(center, to: table)
            XCTAssertTrue(table.visibleRect.contains(point), "Delete must be inside visible row \(row)")
            // NSTableView routes a mouse-down differently from hover or release.
            // Check the target during both phases even when tests run in isolation.
            for target in [button, label] as [NSView] {
                let targetCenter = NSPoint(x: target.bounds.midX, y: target.bounds.midY)
                // Posting sets AppKit's event phase. Hit-test the view's actual position
                // without converting a queued event back through screen coordinates.
                let clip = try XCTUnwrap(table.superview)
                let point = target.convert(targetCenter, to: clip)
                XCTAssertTrue(clip.bounds.contains(point), "row \(row), point \(point), clip \(clip.bounds)")
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try XCTUnwrap(
                        NSEvent.mouseEvent(
                            with: type, location: target.convert(targetCenter, to: nil), modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                    NSApp.postEvent(event, atStart: true)
                    let current = try XCTUnwrap(
                        NSApp.nextEvent(
                            matching: type == .leftMouseDown ? .leftMouseDown : .leftMouseUp, until: .distantPast,
                            inMode: .eventTracking, dequeue: true))
                    XCTAssertEqual(current.windowNumber, window.windowNumber)
                    XCTAssertEqual(current.type, type)
                    let hit = try XCTUnwrap(
                        table.hitTest(point),
                        "row \(row), \(type), point \(point), table \(table.frame), clip \(clip.bounds)")
                    XCTAssertEqual(
                        hit === button, target === button,
                        "row \(row), \(type), point \(point), label \(label.frame), button \(button.frame), hit \(hit)")
                }
            }
            return button
        }
        var prompted: [ReviewNote] = []
        var confirm: (() -> Void)?
        review.confirmDeletion = { note, _, commit in
            prompted.append(note)
            confirm = commit
        }
        let button = try trash(at: 1, for: highlight)
        sidebar.enableEditing(false)
        XCTAssertFalse(button.isEnabled)
        try press(button)
        XCTAssertTrue(prompted.isEmpty)
        sidebar.enableEditing(true)
        XCTAssertTrue(button.isEnabled)
        button.performClick(nil)
        XCTAssertEqual(prompted, [highlight])
        XCTAssertEqual(try store.load(), [comment, highlight])
        XCTAssertEqual(sidebar.selectedNote, comment)
        try XCTUnwrap(confirm)()
        XCTAssertEqual(try store.load(), [comment])
        XCTAssertEqual(sidebar.selectedNote, comment)
        XCTAssertEqual(reader.textView.selectedRange(), selection)
        XCTAssertEqual(table.numberOfRows, 1)

        let remaining = try trash(at: 0, for: comment)
        remaining.performClick(nil)
        XCTAssertEqual(prompted, [highlight, comment])
        review.closeDocument()
        try XCTUnwrap(confirm)()
        XCTAssertEqual(try store.load(), [comment])
    }

    func testActionsFollowSelectedNoteWithoutExtraJumpsOrStaleMenuActions() throws {
        let (sidebar, window) = start()
        defer { window.close() }
        var events: [String] = []
        sidebar.selectNote = { events.append("jump " + $0.comment) }
        sidebar.editSelected = { [weak sidebar] in events.append("edit " + (sidebar?.selectedNote?.comment ?? "")) }
        sidebar.requestDeletion = { events.append("delete " + $0.comment) }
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

    func testEmptyGuidanceDocumentActionAndInspectorVisibility() throws {
        let (sidebar, window) = start()
        defer { window.close() }
        var requests = 0
        var documents = 0
        sidebar.onShowNotes = { [weak sidebar] in
            requests += 1
            sidebar?.setNotesVisible(true)
        }
        sidebar.addDocumentComment = { documents += 1 }
        let root = URL(fileURLWithPath: "/sample-docs")
        sidebar.setChangedFiles([], root: root)
        sidebar.showChangedFiles()
        sidebar.showNotes()
        sidebar.guidedIntent = .question
        sidebar.notesView.layoutSubtreeIfNeeded()
        let guide = try XCTUnwrap(
            controls(NSTextField.self, sidebar.notesView).first {
                $0.stringValue == ReviewIntent.question.example
            })
        XCTAssertFalse(guide.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(
            controls(NSTextField.self, sidebar.notesView).contains { $0.stringValue == ReviewIntent.question.modeTitle }
        )
        try press(button(reviewString("Add Document Comment…"), sidebar))
        let request = try note("Use the approved 30-day retention policy.")
        sidebar.display([request], ranges: [:], reveal: request.id)
        XCTAssertTrue(guide.isHiddenOrHasHiddenAncestor)
        try press(button(reviewString("Add Document Comment…"), sidebar))
        XCTAssertEqual(documents, 2)
        sidebar.setNotesVisible(false)
        XCTAssertNil(sidebar.selectedNote)
        XCTAssertTrue(sidebar.isShowingChangedFiles)
        sidebar.selectSilently(request.id)
        XCTAssertFalse(sidebar.isShowingNotes)
        let previousRequests = requests
        sidebar.showNotes()
        XCTAssertEqual(requests, previousRequests + 1)
        XCTAssertTrue(sidebar.isShowingNotes)
        XCTAssertEqual(sidebar.selectedNote?.id, request.id)
        sidebar.setNotesVisible(false)
        XCTAssertNil(sidebar.selectedNote)
        XCTAssertEqual(requests, previousRequests + 1)
    }

    func testACompleteDocumentCommentAppearsOnceUntilTheRowTruncates() throws {
        let (sidebar, window) = start()
        defer { window.close() }
        let document = ReviewNote(
            anchor: .document, comment: "Is the timeout in seconds or milliseconds?", isDocument: true)
        window.setContentSize(NSSize(width: 445, height: 525))
        sidebar.display([document], ranges: [:], reveal: document.id)
        let table = try list(sidebar)
        let detail = try XCTUnwrap(controls(NSTextView.self, sidebar.notesView).first)
        XCTAssertTrue(detail.isHiddenOrHasHiddenAncestor)
        sidebar.notesView.layoutSubtreeIfNeeded()
        let edit = try button(reviewString("Edit Comment…"), sidebar)
        let resolve = try button(reviewString("Resolve"), sidebar)
        let list = try XCTUnwrap(table.enclosingScrollView)
        let row = table.convert(table.rect(ofRow: 0), to: nil)
        let commands = edit.convert(edit.bounds, to: nil)
        XCTAssertLessThanOrEqual(commands.maxY, row.minY)
        XCTAssertLessThan(row.minY - commands.maxY, table.rowHeight)
        XCTAssertEqual(commands.midY, resolve.convert(resolve.bounds, to: nil).midY, accuracy: 1)
        XCTAssertTrue(table.visibleRect.contains(table.rect(ofRow: 0)))
        XCTAssertNotNil(try menu(0, table).item(withTitle: localized("Copy")))
        window.setContentSize(NSSize(width: 180, height: 525))
        sidebar.notesView.layoutSubtreeIfNeeded()
        XCTAssertFalse(detail.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(detail.string.contains(document.comment))
        sidebar.notesView.layoutSubtreeIfNeeded()
        XCTAssertTrue(table.visibleRect.contains(table.rect(ofRow: 0)))
        XCTAssertGreaterThanOrEqual(
            edit.convert(edit.bounds, to: nil).minY, detail.convert(detail.visibleRect, to: nil).maxY)
        XCTAssertFalse(list.frame.isEmpty)
        window.setContentSize(NSSize(width: 445, height: 525))
        sidebar.notesView.layoutSubtreeIfNeeded()
        XCTAssertTrue(detail.isHiddenOrHasHiddenAncestor)
        let multiline = ReviewNote(anchor: .document, comment: "First\nSecond", isDocument: true)
        sidebar.display([multiline], ranges: [:], reveal: multiline.id)
        sidebar.notesView.layoutSubtreeIfNeeded()
        XCTAssertFalse(detail.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(detail.string.contains(multiline.comment))
    }

    func testLongListScrollsAndCommandsActOnTheLastQuestion() async throws {
        let (sidebar, window) = start()
        defer { window.close() }
        let notes = (1...24).map {
            ReviewNote(anchor: .document, comment: "Can we reopen desk \($0)?", isDocument: true)
        }
        let last = try XCTUnwrap(notes.last)
        window.makeKeyAndOrderFront(nil)
        let size = window.frame.size
        sidebar.display(notes, ranges: [:], reveal: last.id)
        let table = try list(sidebar)
        let edit = try button(reviewString("Edit Comment…"), sidebar)
        let resolve = try button(reviewString("Resolve"), sidebar)
        let visible = table.convert(table.visibleRect, to: nil)
        XCTAssertLessThan(visible.height, table.bounds.height)
        XCTAssertEqual(window.frame.size, size)
        XCTAssertTrue(table.visibleRect.contains(table.rect(ofRow: notes.count - 1)))
        XCTAssertGreaterThanOrEqual(visible.minY, edit.convert(edit.bounds, to: nil).maxY)
        var edited: UUID?
        var resolved: UUID?
        sidebar.editSelected = { edited = sidebar.selectedNote?.id }
        sidebar.resolveSelected = { resolved = sidebar.selectedNote?.id }
        defer {
            sidebar.editSelected = nil
            sidebar.resolveSelected = nil
        }
        sidebar.deselectNote()
        sidebar.notesView.layoutSubtreeIfNeeded()
        table.selectRowIndexes(IndexSet(integer: notes.count - 1), byExtendingSelection: false)
        XCTAssertTrue(table.visibleRect.contains(table.rect(ofRow: notes.count - 1)))
        sidebar.deselectNote()
        sidebar.notesView.layoutSubtreeIfNeeded()
        _ = try menu(notes.count - 1, table)
        XCTAssertTrue(table.visibleRect.contains(table.rect(ofRow: notes.count - 1)))
        try await captureExploreWindow(window, named: "notes-many")
        try press(edit)
        try press(resolve)
        XCTAssertEqual(edited, last.id)
        XCTAssertEqual(resolved, last.id)
    }

    func testRecoveryLabelFitsWithAPersistentScrollbarAndReturnsItsSymbolWhenWidened() throws {
        let (sidebar, window) = start()
        defer { window.close() }
        let notes = try (1...24).map { try note("Check section \($0)") }
        sidebar.attachSelected = {}
        window.setContentSize(NSSize(width: 180, height: 420))
        sidebar.display(notes, ranges: [:], reveal: notes[0].id)
        let table = try list(sidebar)
        let scroll = try XCTUnwrap(table.enclosingScrollView)
        scroll.scrollerStyle = .legacy
        sidebar.notesView.layoutSubtreeIfNeeded()
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? SidebarSummaryCell)
        let status = try XCTUnwrap(
            controls(NSTextField.self, cell).first {
                $0.stringValue == notesUIString("Check passage")
            })
        XCTAssertGreaterThanOrEqual(status.frame.width, status.intrinsicContentSize.width)
        window.setContentSize(NSSize(width: 340, height: 420))
        sidebar.notesView.layoutSubtreeIfNeeded()
        XCTAssertFalse(try XCTUnwrap(cell.imageView).isHidden)
    }

    func testHighlightAndMissingPassageControlsFitAtMinimumWidth() async throws {
        let (sidebar, window) = start()
        defer { window.close() }
        let highlight = try note("")
        let request = try note("Use the approved 30-day retention policy.")
        var attached = 0
        var removed = 0
        sidebar.addDocumentComment = {}
        sidebar.attachSelected = { attached += 1 }
        sidebar.requestDeletion = { _ in removed += 1 }
        sidebar.isComparisonActive = true
        sidebar.display([request, highlight], ranges: [:], reveal: request.id)
        let table = try list(sidebar)
        let attach = try button(reviewString("Attach to Selection"), sidebar)
        XCTAssertFalse(attach.isEnabled)
        let details = try XCTUnwrap(
            controls(NSTextView.self, sidebar.notesView).first { !$0.isHiddenOrHasHiddenAncestor })
        let help = notesUIString("Select the replacement text, then click the link button.")
        XCTAssertTrue(details.string.hasPrefix(help), "Reattachment guidance must precede long comments and quotes.")
        sidebar.enableAttaching(true)
        try press(attach)
        XCTAssertEqual(attached, 1)
        let edit = try button(reviewString("Edit Comment…"), sidebar)
        let resolve = try button(reviewString("Resolve"), sidebar)
        for width in [180, 205, 340, 260] {
            window.setContentSize(NSSize(width: width, height: 420))
            sidebar.notesView.layoutSubtreeIfNeeded()
            let frames = [edit, attach, resolve].map { sidebar.notesView.convert($0.bounds, from: $0) }
            for (button, frame) in zip([edit, attach, resolve], frames) {
                XCTAssertFalse(button.visibleRect.isEmpty)
                if let icon = button.image { XCTAssertGreaterThanOrEqual(frame.width, icon.size.width) }
                if button.imagePosition == .imageLeading {
                    XCTAssertGreaterThanOrEqual(frame.width, button.intrinsicContentSize.width)
                }
                XCTAssertGreaterThanOrEqual(frame.minX, 0)
                XCTAssertLessThanOrEqual(frame.maxX, sidebar.notesView.bounds.width)
                XCTAssertGreaterThan(frame.minY, sidebar.actions.frame.maxY)
            }
            let trash = controls(NSButton.self, sidebar.notesView).filter {
                !$0.isHiddenOrHasHiddenAncestor && $0.toolTip == notesUIString("Delete Comment…")
            }
            XCTAssertEqual(trash.count, 1)
            XCTAssertEqual(trash.first?.identifier?.rawValue, request.id.uuidString)
            XCTAssertGreaterThanOrEqual(table.visibleRect.height, table.rowHeight)
            // Edit leads the group in either language direction.
            if sidebar.notesView.userInterfaceLayoutDirection == .rightToLeft {
                XCTAssertGreaterThanOrEqual(frames[0].minX, max(frames[1].maxX, frames[2].maxX))
            } else {
                XCTAssertLessThanOrEqual(frames[0].maxX, min(frames[1].minX, frames[2].minX))
            }
            XCTAssertFalse(frames[1].intersects(frames[2]))
            if width == 340 {
                XCTAssertEqual(edit.imagePosition, .imageLeading)
                try await captureExploreWindow(window, named: "notes-lost-passage-wide")
            }
            if width == 180 {
                try await captureExploreWindow(window, named: "notes-lost-passage")
                let status = try XCTUnwrap(
                    controls(NSTextField.self, table).first {
                        $0.stringValue == notesUIString("Check passage")
                    })
                XCTAssertGreaterThanOrEqual(
                    status.bounds.width, status.intrinsicContentSize.width,
                    "table \(table.bounds), column \(table.tableColumns[0].width), row \(table.frameOfCell(atColumn: 0, row: 1))"
                )
                let comment = (details.string as NSString).range(of: request.comment)
                XCTAssertNotEqual(comment.location, NSNotFound)
                let layout = try XCTUnwrap(details.layoutManager)
                let container = try XCTUnwrap(details.textContainer)
                layout.ensureLayout(for: container)
                let glyphs = layout.glyphRange(forCharacterRange: comment, actualCharacterRange: nil)
                let text = layout.boundingRect(forGlyphRange: glyphs, in: container)
                XCTAssertLessThanOrEqual(text.maxY + details.textContainerOrigin.y, details.visibleRect.maxY)
            }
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
