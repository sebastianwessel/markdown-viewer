import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class WritingFileMenuTests: XCTestCase {
    private func waitUntil(_ ready: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The expected editor state was not reached", file: file, line: line)
    }

    private func fixture() throws -> URL {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Runbook.md")
        try Data("# Atlas\r\n".utf8).write(to: url)
        return url
    }

    func testRevertUsesTheLatestSavedBytesWithoutWritingAndCanBeUndone() async throws {
        let url = try fixture()
        let reader = try ReaderWindow(url: url)
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        let writers = WritingSessions()
        let writer = writers.show(try MarkdownDraft(contentsOf: url), owner: reader)
        let editor = writer.editor
        XCTAssertFalse(writer.canRevertToSaved)
        XCTAssertEqual(writer.revertTitle, writingString("revertToSaved"))
        editor.insertText("Local ", replacementRange: NSRange(location: 2, length: 0))
        XCTAssertTrue(writer.canRevertToSaved)
        writer.revertToSaved(nil)
        let cancel = try XCTUnwrap(window.attachedSheet)
        XCTAssertFalse(writer.canRevertToSaved)
        window.endSheet(cancel, returnCode: .alertFirstButtonReturn)
        try await waitUntil { writer.canRevertToSaved }
        XCTAssertEqual(editor.string, "# Local Atlas\n")
        let external = Data("\u{feff}# External 🧭\r\n".utf8)
        try external.write(to: url, options: .atomic)
        var saves = 0
        writers.onSave = { _ in saves += 1 }
        writer.revertToSaved(nil)
        let confirm = try XCTUnwrap(window.attachedSheet)
        window.endSheet(confirm, returnCode: .alertSecondButtonReturn)
        try await waitUntil { !writer.hasChanges }
        XCTAssertEqual(editor.string, "# External 🧭\n")
        XCTAssertEqual(writer.draft.savedBytes, external)
        XCTAssertEqual(try Data(contentsOf: url), external)
        XCTAssertEqual(saves, 0)
        XCTAssertFalse(writer.canRevertToSaved)
        writer.undoMarkdown(nil)
        XCTAssertEqual(editor.string, "# Local Atlas\n")
        XCTAssertTrue(writer.hasChanges)
        writer.redoMarkdown(nil)
        XCTAssertEqual(editor.string, "# External 🧭\n")
        XCTAssertFalse(writer.hasChanges)
        editor.insertText("New ", replacementRange: NSRange(location: 2, length: 0))
        writer.saveMarkdown(nil)
        try await waitUntil { saves == 1 }
        XCTAssertEqual(try Data(contentsOf: url), Data("\u{feff}# New External 🧭\r\n".utf8))
    }

    func testDiscardKeepsAnUntitledDraftOpenAndIsolatedFromOtherTabs() async throws {
        let url = try fixture()
        let first = try ReaderWindow(url: url)
        let second = try ReaderWindow(root: url.deletingLastPathComponent())
        defer {
            second.close()
            first.close()
        }
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: url), owner: first)
        let other = sessions.show(owner: second)
        let services = NSApp.servicesMenu
        let windows = NSApp.windowsMenu
        let help = NSApp.helpMenu
        defer {
            NSApp.servicesMenu = services
            NSApp.windowsMenu = windows
            NSApp.helpMenu = help
        }
        let app = Application()
        let menu = app.makeMenu()
        let file = try XCTUnwrap(menu.item(withTitle: localized("File"))?.submenu)
        let edit = try XCTUnwrap(menu.item(withTitle: localized("Edit"))?.submenu)
        let save = try XCTUnwrap(file.items.first { $0.action == #selector(WritingWindow.saveMarkdown(_:)) })
        let saveAs = try XCTUnwrap(file.items.first { $0.action == #selector(WritingWindow.saveMarkdownAs(_:)) })
        let revert = try XCTUnwrap(file.items.first { $0.action == #selector(WritingWindow.revertToSaved(_:)) })
        XCTAssertEqual(save.keyEquivalent, "s")
        XCTAssertEqual(save.keyEquivalentModifierMask, [.command])
        XCTAssertEqual(saveAs.keyEquivalent, "s")
        XCTAssertEqual(saveAs.keyEquivalentModifierMask, [.command, .shift])
        XCTAssertEqual(revert.keyEquivalent, "")
        XCTAssertEqual(edit.items.prefix(2).map(\.keyEquivalent), ["z", "z"])
        XCTAssertEqual(edit.items.prefix(2).map(\.keyEquivalentModifierMask), [[.command], [.command, .shift]])
        app.updateDocumentMenus(for: first)
        XCTAssertFalse(writer.validateMenuItem(save))
        XCTAssertTrue(writer.validateMenuItem(saveAs))
        XCTAssertFalse(writer.validateMenuItem(revert))
        XCTAssertEqual(revert.title, writingString("revertToSaved"))
        XCTAssertTrue(revert.target === writer)
        app.updateDocumentMenus(for: second)
        for command in [save, saveAs, revert] {
            XCTAssertTrue(command.target === other)
            XCTAssertFalse(command.isHidden)
        }
        XCTAssertEqual(revert.title, writingString("discardChanges"))
        let window = try XCTUnwrap(second.window)
        XCTAssertTrue(window.makeFirstResponder(other.editor))
        other.editor.insertText("Untitled idea", replacementRange: NSRange())
        let undo = try XCTUnwrap(edit.item(at: 0))
        let redo = try XCTUnwrap(edit.item(at: 1))
        XCTAssertTrue(undo.target === other)
        XCTAssertTrue(redo.target === other)
        XCTAssertTrue(other.validateMenuItem(undo))
        XCTAssertFalse(other.validateMenuItem(redo))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(undo.action), to: undo.target, from: undo))
        XCTAssertTrue(other.editor.string.isEmpty)
        XCTAssertTrue(other.validateMenuItem(redo))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(redo.action), to: redo.target, from: redo))
        XCTAssertEqual(other.editor.string, "Untitled idea")
        let question = ReviewDraftTextView(frame: .zero)
        window.contentView?.addSubview(question)
        XCTAssertTrue(window.makeFirstResponder(question))
        app.updateDocumentMenus(for: second)
        XCTAssertNil(undo.target)
        XCTAssertNil(redo.target)
        XCTAssertEqual(undo.action, Selector(("undo:")))
        XCTAssertEqual(redo.action, Selector(("redo:")))
        XCTAssertTrue(window.makeFirstResponder(other.editor))
        question.removeFromSuperview()
        app.updateDocumentMenus(for: second)
        XCTAssertTrue(other.validateMenuItem(revert))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(revert.action), to: revert.target, from: revert))
        let sheet = try XCTUnwrap(window.attachedSheet)
        app.updateDocumentMenus(for: second)
        XCTAssertTrue(revert.isHidden)
        XCTAssertNil(revert.target)
        window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        try await waitUntil { !other.hasChanges }
        XCTAssertTrue(second.writer === other)
        XCTAssertTrue(other.editor.string.isEmpty)
        other.undoMarkdown(nil)
        XCTAssertEqual(other.editor.string, "Untitled idea")
        XCTAssertTrue(other.hasChanges)
        XCTAssertNil(other.draft.fileURL)
        XCTAssertEqual(writer.editor.string, "# Atlas\n")
        XCTAssertFalse(writer.hasChanges)
        other.revertToSaved(nil)
        let pending = try XCTUnwrap(window.attachedSheet)
        other.editor.insertLiteral("Newer text", replacing: NSRange(0..<other.editor.string.utf16.count))
        window.endSheet(pending, returnCode: .alertSecondButtonReturn)
        try await waitUntil { other.canPerformCommands }
        XCTAssertEqual(other.editor.string, "Newer text")
        XCTAssertTrue(other.hasChanges)
        app.updateDocumentMenus(for: nil)
        for command in [save, saveAs, revert] {
            XCTAssertTrue(command.isHidden)
            XCTAssertNil(command.target)
        }
    }

    func testOpeningAnotherMenuKeepsReviewWhileStateChangesRebuildIt() throws {
        let reader = try ReaderWindow(url: fixture())
        defer { reader.close() }
        let services = NSApp.servicesMenu
        let windows = NSApp.windowsMenu
        let help = NSApp.helpMenu
        defer {
            NSApp.servicesMenu = services
            NSApp.windowsMenu = windows
            NSApp.helpMenu = help
        }
        let app = Application()
        let review = try XCTUnwrap(app.makeMenu().item(withTitle: localized("Review"))?.submenu)
        func comment() -> NSMenuItem? {
            review.items.first { $0.keyEquivalent == "m" && $0.keyEquivalentModifierMask == [.command, .shift] }
        }
        app.updateDocumentMenus(for: reader)
        let original = try XCTUnwrap(comment())
        app.updateDocumentMenus(for: reader, rebuildingReview: false)
        XCTAssertIdentical(comment(), original)
        reader.showWorkspace(.comments)
        app.updateDocumentMenus(for: reader)
        XCTAssertNil(comment())
        reader.showWorkspace(.work)
        app.updateDocumentMenus(for: reader)
        XCTAssertNotNil(comment())
        app.updateDocumentMenus(for: nil, rebuildingReview: false)
        XCTAssertEqual(review.numberOfItems, 0)
        app.updateDocumentMenus(for: reader, rebuildingReview: false)
        XCTAssertNotNil(comment())
    }

    func testOpenPanelsStayWithTheDraftAndCancellationRestoresCommands() async throws {
        let url = try fixture()
        let reader = try ReaderWindow(url: url)
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        let app = Application()
        let menu = app.makeMenu()
        let file = try XCTUnwrap(menu.item(withTitle: localized("File"))?.submenu)
        let writers = WritingSessions()
        let writer = writers.show(try MarkdownDraft(contentsOf: url), owner: reader)
        window.makeKeyAndOrderFront(nil)
        try await waitUntil { window.isVisible && writer.canPerformCommands }
        writer.editor.insertText("Local ", replacementRange: NSRange(location: 2, length: 0))
        let selection = writer.editor.selectedRange()
        for (command, documents) in [("Open…", true), ("Open Folder…", false)] {
            let item = try XCTUnwrap(file.item(withTitle: localized(command)))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: reader))
            try await waitUntil { window.attachedSheet is NSOpenPanel }
            let panel = try XCTUnwrap(window.attachedSheet as? NSOpenPanel)
            XCTAssertTrue(panel.canChooseDirectories)
            XCTAssertEqual(panel.canChooseFiles, documents)
            XCTAssertEqual(panel.allowsMultipleSelection, documents)
            XCTAssertFalse(writer.canPerformCommands)
            app.showOpenPanel(reader)
            XCTAssertTrue(window.attachedSheet === panel)
            panel.cancel(nil)
            try await waitUntil { writer.canPerformCommands }
            XCTAssertEqual(writer.editor.string, "# Local Atlas\n")
            XCTAssertEqual(writer.editor.selectedRange(), selection)
            XCTAssertTrue(writer.hasChanges)
            XCTAssertEqual(try Data(contentsOf: url), Data("# Atlas\r\n".utf8))
        }
    }

    func testSaveAsCancellationKeepsEdits() async throws {
        let url = try fixture()
        let reader = try ReaderWindow(url: url)
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        let writers = WritingSessions()
        let writer = writers.show(try MarkdownDraft(contentsOf: url), owner: reader)
        // The system Save panel is hosted out of process. Present it on a
        // visible document window as the File menu does in the app.
        window.makeKeyAndOrderFront(nil)
        try await waitUntil { window.isVisible && writer.canPerformCommands }
        writer.editor.insertText("Local ", replacementRange: NSRange(location: 2, length: 0))
        writer.saveMarkdownAs(nil)
        try await waitUntil { window.attachedSheet is NSSavePanel }
        let panel = try XCTUnwrap(window.attachedSheet as? NSSavePanel)
        XCTAssertEqual(panel.nameFieldStringValue, url.lastPathComponent)
        XCTAssertFalse(writer.canPerformCommands)
        panel.cancel(nil)
        try await waitUntil { writer.canPerformCommands }
        XCTAssertEqual(try Data(contentsOf: url), Data("# Atlas\r\n".utf8))
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(writer.editor.string, "# Local Atlas\n")
        XCTAssertEqual(writer.draft.fileURL, url)
    }

    func testMissingOriginalDoesNotClearDraft() async throws {
        let url = try fixture()
        let reader = try ReaderWindow(url: url)
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        let writers = WritingSessions()
        let writer = writers.show(try MarkdownDraft(contentsOf: url), owner: reader)
        writer.editor.insertText("Local ", replacementRange: NSRange(location: 2, length: 0))
        try FileManager.default.removeItem(at: url)
        writer.revertToSaved(nil)
        let confirm = try XCTUnwrap(window.attachedSheet)
        window.endSheet(confirm, returnCode: .alertSecondButtonReturn)
        try await waitUntil { window.attachedSheet != nil && window.attachedSheet !== confirm }
        window.endSheet(try XCTUnwrap(window.attachedSheet))
        XCTAssertEqual(writer.editor.string, "# Local Atlas\n")
        XCTAssertEqual(writer.draft.text, "# Atlas\n")
        XCTAssertTrue(writer.hasChanges)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testConflictOffersAnUnusedCopyAndCancellingLeavesBothVersionsIntact() async throws {
        let url = try fixture()
        let folder = url.deletingLastPathComponent()
        let sibling = folder.appendingPathComponent("Runbook 2.md")
        try Data("Another copy".utf8).write(to: sibling)
        let reader = try ReaderWindow(url: url)
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        let writers = WritingSessions()
        let writer = writers.show(try MarkdownDraft(contentsOf: url), owner: reader)
        window.makeKeyAndOrderFront(nil)
        try await waitUntil { window.isVisible && writer.canPerformCommands }
        writer.editor.insertText("Local ", replacementRange: NSRange(location: 2, length: 0))
        try Data("Other changes".utf8).write(to: url, options: .atomic)
        var saved: Bool?
        writer.save(asCopy: false) { saved = $0 }
        try await waitUntil { window.attachedSheet != nil }
        let conflict = try XCTUnwrap(window.attachedSheet)
        let saveAs = try XCTUnwrap(conflict.defaultButtonCell?.controlView as? NSButton)
        XCTAssertEqual(saveAs.title, writingString("saveAs"))
        saveAs.performClick(nil)
        try await waitUntil { window.attachedSheet is NSSavePanel }
        let panel = try XCTUnwrap(window.attachedSheet as? NSSavePanel)
        XCTAssertEqual(panel.nameFieldStringValue, "Runbook 3.md")
        XCTAssertNil(saved)
        panel.cancel(nil)
        try await waitUntil { saved == false && writer.canPerformCommands }
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(writer.editor.string, "# Local Atlas\n")
        XCTAssertEqual(writer.draft.fileURL, url)
        XCTAssertEqual(try Data(contentsOf: url), Data("Other changes".utf8))
        XCTAssertEqual(try Data(contentsOf: sibling), Data("Another copy".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Runbook 3.md").path))
    }
}
