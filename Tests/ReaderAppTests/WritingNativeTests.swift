import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class WritingNativeTests: XCTestCase {
    func testSavingAfterFolderRemovalDoesNotRecreateTheFolderAsAnEmptyFile() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = folder.appendingPathComponent("Example.md")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        var draft = MarkdownDraft()
        try draft.save("First", to: file)
        try manager.removeItem(at: folder)
        XCTAssertThrowsError(try draft.save("Edited", to: file))
        XCTAssertFalse(manager.fileExists(atPath: folder.path))
        XCTAssertEqual(draft.text, "First")
    }

    func testDocumentModeAndToolbarCommands() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let window = try XCTUnwrap(writer.host)
        let toolbar = try XCTUnwrap(window.toolbar)
        XCTAssertTrue(window.makeFirstResponder(writer.editor))
        let mode = try XCTUnwrap(
            toolbar.items.first { $0.itemIdentifier.rawValue == "writingStyle" } as? NSToolbarItemGroup)
        XCTAssertFalse(mode.isNavigational)
        XCTAssertEqual(mode.selectedIndex, 0)
        writer.toggleSource(nil)
        XCTAssertEqual(mode.selectedIndex, 1)
        let menus = toolbar.items.compactMap { $0 as? NSMenuToolbarItem }.filter {
            $0.itemIdentifier.rawValue != "saveMarkdown"
        }
        XCTAssertEqual(menus.count, 2)
        for menu in menus {
            for item in menu.menu.items where !item.isSeparatorItem {
                XCTAssertFalse(item.isHidden, item.title)
                XCTAssertNotNil(item.image, item.title)
            }
        }
        let format = try XCTUnwrap(menus.first?.menu)
        XCTAssertEqual(format.items.first?.keyEquivalent, "b")
        XCTAssertEqual(menus.last?.menu.items.first?.keyEquivalent, "k")
        XCTAssertEqual(mode.controlRepresentation, .expanded)
        XCTAssertEqual(mode.subitems.map(\.label), [writingString("live"), writingString("source")])
        XCTAssertEqual(mode.menuFormRepresentation?.submenu?.items.map(\.title), mode.subitems.map(\.label))
        mode.selectedIndex = 0
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(mode.action), to: mode.target, from: mode))
        XCTAssertTrue(writer.live)
        let save = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "saveMarkdown" })
        XCTAssertGreaterThan(mode.visibilityPriority.rawValue, save.visibilityPriority.rawValue)
        let items = writer.toolbarDefaultItemIdentifiers(toolbar)
        let saveIndex = try XCTUnwrap(items.firstIndex(of: save.itemIdentifier))
        XCTAssertEqual(items[saveIndex - 1], .flexibleSpace)
        XCTAssertFalse(items.contains(.init("previewMarkdown")))
    }

    func testNativeEditingAndDiagramUsePlainText() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let diagram = InsertSheet(.mermaid, url: nil, selection: "")
        for view in [writer.editor, diagram.code] {
            XCTAssertFalse(view.isRichText)
            XCTAssertTrue(view.allowsUndo)
            XCTAssertFalse(view.isAutomaticQuoteSubstitutionEnabled)
            XCTAssertFalse(view.isAutomaticDashSubstitutionEnabled)
            XCTAssertFalse(view.isAutomaticTextReplacementEnabled)
        }
        if #available(macOS 15, *) {
            XCTAssertEqual(writer.editor.allowedWritingToolsResultOptions, [.plainText])
            XCTAssertEqual(diagram.code.writingToolsBehavior, .none)
        }
        XCTAssertEqual(diagram.confirm.keyEquivalentModifierMask, [.command])
        XCTAssertEqual(diagram.confirm.keyEquivalent, "\r")
    }

    func testNativeHeadingSubmenuRoutesEachShortcutToCurrentDraft() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let menu = NSMenu()
        WritingWindow.addCommands(to: menu, target: writer)
        let levels = try XCTUnwrap(menu.item(withTitle: writingString("heading"))?.submenu)
        XCTAssertEqual(levels.items.count, 6)
        writer.editor.insertText("Café", replacementRange: NSRange())
        for (index, item) in levels.items.enumerated() {
            XCTAssertEqual(item.keyEquivalent, String(index + 1))
            XCTAssertEqual(item.keyEquivalentModifierMask, [.option, .command])
            XCTAssertTrue(writer.validateMenuItem(item))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            XCTAssertEqual(writer.editor.string, String(repeating: "#", count: index + 1) + " Café")
        }
    }

    func testLiteralInsertionNormalizesLineEndingsAndUndoesAsOneEdit() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let view = writer.editor
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for (value, expected) in [("[", "["), ("/", "/"), ("🐈\r\n**bold**\rnext", "🐈\n**bold**\nnext")] {
            board.clearContents()
            if board.setString(value, forType: .string) {
                XCTAssertTrue(view.readSelection(from: board))
            } else {
                // This headless test process may not have a system pasteboard server.
                XCTAssertTrue(view.insertLiteral(value, replacing: view.selectedRange()))
            }
            XCTAssertEqual(Array(view.string.utf16), Array(expected.utf16))
            XCTAssertTrue(owner.window?.childWindows?.isEmpty ?? true)
            XCTAssertTrue(writer.hasChanges)
            let undo = try XCTUnwrap(view.undoManager)
            undo.undo()
            XCTAssertEqual(view.string, "")
            XCTAssertFalse(writer.hasChanges)
        }
    }

    func testMarkedTextBlocksSaveCloseAndQuitUntilCommitted() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let sessions = WritingSessions()
        let writer = sessions.show(owner: owner)
        let window = try XCTUnwrap(writer.host)
        writer.editor.setMarkedText("未", selectedRange: NSRange(0..<1), replacementRange: NSRange())
        XCTAssertTrue(writer.editor.hasMarkedText())
        XCTAssertFalse(writer.windowShouldClose(window))
        writer.save(asCopy: false) { XCTAssertFalse($0) }
        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(sessions.prepareToQuit(), .terminateCancel)
        writer.editor.unmarkText()
        XCTAssertTrue(writer.canPerformCommands)
        XCTAssertEqual(writer.editor.string, "未")
    }

    func testSameReadingMeasureInReaderAndWriter() throws {
        _ = NSApplication.shared
        let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Field-Notes.md")
        let owner = try ReaderWindow(url: example)
        defer { owner.close() }
        let writer = try WritingSessions().show(MarkdownDraft(contentsOf: example), owner: owner)
        let window = try XCTUnwrap(writer.host)
        let scroll = try XCTUnwrap(writer.editor.enclosingScrollView)
        let reader = ReaderView()
        // A persistent scrollbar occupies space in the populated writer but
        // not in the empty reader. Compare equal text viewports on both setups.
        reader.hasVerticalScroller = false
        for width in [940, 560] {
            window.appearance = NSAppearance(named: width == 940 ? .aqua : .darkAqua)
            window.setContentSize(NSSize(width: width, height: 480))
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(
                writer.editor.textContainerInset, writer.textSize.columnInsets(for: scroll.contentSize.width))
            for size in ReaderTextSize.allCases {
                writer.textSize = size
                reader.setFrameSize(scroll.contentSize)
                reader.textSize = size
                XCTAssertEqual(reader.contentSize.width, scroll.contentSize.width)
                XCTAssertEqual(writer.editor.textContainerInset, reader.textView.textContainerInset)
                XCTAssertEqual(writer.editor.visibleRect.width, scroll.contentSize.width, accuracy: 1)
            }
        }
        XCTAssertTrue(writer.editor.string.contains("Field notes"))
        XCTAssertFalse(writer.hasChanges)
    }

    func testFindAndReplaceUsesTheSameEditorAcrossModes() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let window = try XCTUnwrap(writer.host)
        let scroll = try XCTUnwrap(writer.editor.enclosingScrollView)
        let item = NSMenuItem(title: "", action: #selector(WritingWindow.findInDocument(_:)), keyEquivalent: "")
        item.tag = NSTextFinder.Action.setSearchString.rawValue
        XCTAssertTrue(window.makeFirstResponder(writer.editor))
        XCTAssertFalse(writer.validateMenuItem(item))
        writer.editor.insertText("One **two**", replacementRange: NSRange())
        writer.editor.setSelectedRange(NSRange(location: 0, length: 3))
        XCTAssertTrue(writer.validateMenuItem(item))
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        writer.findInDocument(item)
        XCTAssertTrue(scroll.isFindBarVisible)
        writer.toggleSource(nil)
        XCTAssertIdentical(writer.editor.enclosingScrollView, scroll)
        item.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        XCTAssertTrue(window.makeFirstResponder(writer.editor))
        XCTAssertTrue(writer.validateMenuItem(item))
        writer.findInDocument(item)
        XCTAssertTrue(scroll.isFindBarVisible)
    }
}
