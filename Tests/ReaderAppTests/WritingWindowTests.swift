import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class WritingWindowTests: XCTestCase {
    private func taskCommand(_ writer: WritingWindow) throws -> NSMenuItem {
        let menu = NSMenu()
        WritingWindow.addCommands(to: menu, target: writer)
        let item = try XCTUnwrap(menu.items.first { $0.keyEquivalent == "\r" })
        XCTAssertEqual(item.keyEquivalentModifierMask, [.command])
        return item
    }

    func testNestedTaskUsesNormalUndoAndSaveInLiveAndSource() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Checklist.md")
        let source = "\u{feff}- [x] Parent\r\n  - [ ] Child 🐈\r\n    - [X] **Deep**\r\n- [ ] Other\r\n"
        let changed = source.replacingOccurrences(of: "[X]", with: "[ ]")
        try source.write(to: url, atomically: true, encoding: .utf8)
        let owner = try ReaderWindow(url: url)
        defer { owner.close() }
        let sessions = WritingSessions()
        let writer = try sessions.show(MarkdownDraft(contentsOf: url), owner: owner)
        let editor = writer.editor
        let command = try taskCommand(writer)
        let action = try XCTUnwrap(command.action)
        let original = editor.string
        let selected = (original as NSString).range(of: "Deep")
        editor.setSelectedRange(selected)
        XCTAssertTrue(writer.validateMenuItem(command))
        XCTAssertEqual(command.title, writingString("reopenTask"))
        XCTAssertTrue(NSApp.sendAction(action, to: command.target, from: command))
        XCTAssertEqual(editor.string, original.replacingOccurrences(of: "[X]", with: "[ ]"))
        XCTAssertEqual(editor.selectedRange(), selected)
        XCTAssertTrue(writer.validateMenuItem(command))
        XCTAssertEqual(command.title, writingString("completeTask"))
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(try Data(contentsOf: url), Data(source.utf8))
        let undo = try XCTUnwrap(editor.undoManager)
        undo.undo()
        XCTAssertEqual(editor.string, original)
        XCTAssertFalse(writer.hasChanges)
        undo.redo()
        XCTAssertTrue(writer.hasChanges)
        let saved = await withCheckedContinuation { result in
            writer.save(asCopy: false) { result.resume(returning: $0) }
        }
        XCTAssertTrue(saved)
        XCTAssertFalse(writer.hasChanges)
        XCTAssertEqual(try Data(contentsOf: url), Data(changed.utf8))
        writer.setLive(false)
        let caret = NSRange(location: selected.location + 2, length: 0)
        editor.setSelectedRange(caret)
        XCTAssertTrue(writer.validateMenuItem(command))
        XCTAssertTrue(NSApp.sendAction(action, to: command.target, from: command))
        XCTAssertTrue(editor.string.contains("    - [x] **Deep**"))
        XCTAssertEqual(editor.selectedRange(), caret)
        XCTAssertTrue(writer.validateMenuItem(command))
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(try Data(contentsOf: url), Data(changed.utf8))
    }

    func testTaskCommandOnlyChangesRealTasksInTheFocusedEditor() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let command = try taskCommand(writer)
        let editor = writer.editor
        let source = [
            "---", "items:", "  - [ ] metadata", "---", "",
            "    - [ ] indented", "", "```md", "- [ ] example", "```", "",
            "- [ ]validity", "- [y] malformed", "- [x](guide.md)", "- \\[ ] escaped",
            "- `[ ]` literal", "Note: [ ] prose", "", "<!--", "- [ ] hidden", "-->", "", "1. [ ] Real", "2. [x] Next",
        ].joined(separator: "\n")
        editor.insertLiteral(source, replacing: NSRange())
        for live in [true, false] {
            writer.setLive(live)
            for token in [
                "metadata", "indented", "example", "validity", "malformed", "guide", "escaped", "literal", "prose",
                "hidden", "Real\n2.",
            ] {
                editor.setSelectedRange((source as NSString).range(of: token))
                XCTAssertFalse(writer.validateMenuItem(command), token)
                NSApp.sendAction(try XCTUnwrap(command.action), to: command.target, from: command)
                XCTAssertEqual(editor.string, source)
            }
            editor.setSelectedRange((source as NSString).range(of: "Real"))
            XCTAssertTrue(writer.validateMenuItem(command))
        }
        let menu = NSMenu()
        WritingWindow.addCommands(to: menu, target: writer)
        let key = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: try XCTUnwrap(owner.window).windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertTrue(menu.performKeyEquivalent(with: key))
        XCTAssertEqual(editor.string, source.replacingOccurrences(of: "1. [ ] Real", with: "1. [x] Real"))
        editor.insertLiteral("comment", replacing: (source as NSString).range(of: "hidden"))
        XCTAssertFalse(writer.validateMenuItem(command))
        editor.setSelectedRange((editor.string as NSString).range(of: "Real"))
        XCTAssertTrue(writer.validateMenuItem(command))
        writer.togglePreview(nil)
        XCTAssertEqual(writer.preview.rawMarkdown, editor.string)
        XCTAssertTrue(owner.window?.makeFirstResponder(writer.preview.textView) == true)
        XCTAssertFalse(writer.validateMenuItem(command))
    }

    func testLongDocumentStartsAtTopUnlessSelectionWasProvided() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Rollout.md")
        let source = "# Rollout\n\n" + String(repeating: "A paragraph.\n\n", count: 100) + "End"
        try source.write(to: url, atomically: true, encoding: .utf8)
        let draft = try MarkdownDraft(contentsOf: url)
        let end = (draft.text as NSString).range(of: "End")
        for selection in [nil, end] {
            let owner = try ReaderWindow(url: url)
            defer { owner.close() }
            let window = try XCTUnwrap(owner.window)
            window.setContentSize(NSSize(width: 1160, height: 700))
            let writer = WritingSessions().show(draft, selection: selection, owner: owner)
            window.contentView?.layoutSubtreeIfNeeded()
            let editor = writer.editor
            XCTAssertEqual(editor.selectedRange(), selection ?? NSRange())
            if selection == nil {
                XCTAssertEqual(editor.visibleRect.minY, 0, accuracy: 1)
            } else {
                XCTAssertGreaterThan(editor.visibleRect.minY, 0)
            }
        }
    }

    func testLiveSourceUndoAndRenderedPreviewShareOneText() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let window = try XCTUnwrap(writer.host)
        let editor = writer.editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertTrue(writer.live)
        XCTAssertFalse(writer.showsPreview)
        let source = "# Atlas\n\nMove **west** 🗺️.\n\nKeep this."
        editor.insertText(source, replacementRange: NSRange())
        // The keystroke and menu command arrive in separate AppKit event groups.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        XCTAssertTrue(writer.hasChanges)
        let selection = (source as NSString).range(of: "this")
        editor.setSelectedRange(selection)
        let menu = NSMenu()
        WritingWindow.addCommands(to: menu, target: writer)
        let bold = try XCTUnwrap(menu.items.first { $0.keyEquivalent == "b" })
        XCTAssertTrue(writer.validateMenuItem(bold))
        writer.formatMarkdown(bold)
        XCTAssertTrue(editor.string.contains("**this**"))
        let formatted = editor.string
        let after = editor.selectedRange()
        for _ in 0..<2 {
            writer.toggleSource(nil)
            XCTAssertFalse(writer.live)
            writer.toggleSource(nil)
            XCTAssertEqual(editor.selectedRange(), after)
            XCTAssertEqual(editor.string, formatted)
        }
        writer.togglePreview(nil)
        XCTAssertTrue(writer.showsPreview)
        XCTAssertFalse(writer.preview.allowsRemoteImages)
        XCTAssertEqual(writer.preview.rawMarkdown, formatted)
        XCTAssertTrue(writer.preview.textView.string.contains("Move west"))
        XCTAssertTrue(window.makeFirstResponder(writer.preview.textView))
        XCTAssertFalse(writer.validateMenuItem(bold))
        writer.togglePreview(nil)
        XCTAssertFalse(writer.showsPreview)
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, source)
        editor.undoManager?.redo()
        XCTAssertEqual(editor.string, formatted)
        XCTAssertTrue(window.toolbar?.items.contains { $0.itemIdentifier.rawValue == "saveMarkdown" } == true)
    }

    func testEditingSelectionAndSaveRefreshesReader() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Atlas.md")
        let source = "# Atlas\r\n\r\nMove **west** 🗺️."
        try source.write(to: url, atomically: true, encoding: .utf8)
        let reader = try ReaderWindow(url: url)
        defer { reader.close() }
        let draft = try MarkdownDraft(contentsOf: url)
        let session = WritingSessions()
        session.onSave = { reader.markdownSaved(at: $0) }
        var range: NSRange?
        reader.onEditMarkdown = { target, selection, original in
            XCTAssertEqual(target.path, url.path)
            range = draft.selection(selection, in: original)
        }
        let visible = reader.reader.textView
        visible.setSelectedRange((visible.string as NSString).range(of: "west"))
        reader.editMarkdown(nil)
        let selected = try XCTUnwrap(range)
        XCTAssertEqual((draft.text as NSString).substring(with: selected), "west")
        XCTAssertNil(draft.selection(selected, in: "stale"))
        let writer = session.show(draft, selection: selected, owner: reader)
        XCTAssertTrue(writer === session.show(draft, owner: reader))
        XCTAssertTrue(writer === session.existing(for: url))
        XCTAssertEqual(writer.editor.selectedRange(), selected)
        writer.editor.insertText("east", replacementRange: selected)
        XCTAssertTrue(writer.hasChanges)
        let success = await withCheckedContinuation { result in
            writer.write(to: url) { result.resume(returning: $0) }
        }
        XCTAssertTrue(success)
        XCTAssertFalse(writer.hasChanges)
        XCTAssertEqual(
            try String(contentsOf: url, encoding: .utf8), source.replacingOccurrences(of: "west", with: "east"))
        writer.editor.undoManager?.undo()
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(writer.editor.string, draft.text)
        writer.editor.undoManager?.redo()
        XCTAssertFalse(writer.hasChanges)
        XCTAssertTrue(writer.windowShouldClose(try XCTUnwrap(writer.host)))
        XCTAssertEqual(session.prepareToQuit(), .terminateNow)
        reader.editMarkdown(nil)
        XCTAssertTrue(visible.string.contains("east"))
        XCTAssertNil(reader.writer)
    }

    func testLargeDraftReturnsToLiveAfterUndo() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        writer.host?.makeFirstResponder(writer.editor)
        writer.editor.insertText(String(repeating: "A short line.\n", count: 21_000), replacementRange: NSRange())
        XCTAssertTrue(writer.largeDocument)
        XCTAssertFalse(writer.live)
        writer.togglePreview(nil)
        XCTAssertTrue(writer.preview.isHidden)
        writer.editor.undoManager?.undo()
        XCTAssertTrue(writer.live)
        XCTAssertTrue(writer.editor.string.isEmpty)
        XCTAssertFalse(writer.hasChanges)
    }

    func testUntitledWindowsHaveDistinctNames() throws {
        _ = NSApplication.shared
        let sessions = WritingSessions()
        let first = try ReaderWindow()
        let second = try ReaderWindow()
        defer {
            first.close()
            second.close()
        }
        let draft = sessions.show(owner: first)
        let other = sessions.show(owner: second)
        XCTAssertIdentical(draft.editor.window, first.window)
        XCTAssertIdentical(other.editor.window, second.window)
        XCTAssertFalse(draft.editor.isHiddenOrHasHiddenAncestor)
        XCTAssertNotEqual(first.window?.title, second.window?.title)
        XCTAssertEqual(first.window?.title, writingString("untitled"))
    }

    func testUntitledSessionAndSaveAs() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sessions = WritingSessions()
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = sessions.show(directory: folder, owner: owner)
        let first = folder.appendingPathComponent("First.md")
        let second = folder.appendingPathComponent("Copy.md")
        for destination in [first, second] {
            writer.editor.insertText("a\r\nb", replacementRange: writer.editor.selectedRange())
            XCTAssertTrue(writer.hasChanges)
            let saved = await withCheckedContinuation { result in
                writer.write(to: destination) { result.resume(returning: $0) }
            }
            XCTAssertTrue(saved)
            XCTAssertEqual(owner.documentURL?.path, destination.path)
            XCTAssertEqual(writer.host?.representedURL?.path, destination.path)
            XCTAssertEqual(writer.editor.documentURL, destination)
            XCTAssertFalse(writer.hasChanges)
            XCTAssertTrue(writer === sessions.existing(for: destination))
        }
        XCTAssertNil(sessions.existing(for: first))
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "a\nb")
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "a\nba\nb")
        owner.editMarkdown(nil)
        XCTAssertNil(owner.writer)
        XCTAssertFalse(owner.reader.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(owner.reader.rawMarkdown, "a\nba\nb")
    }
}
