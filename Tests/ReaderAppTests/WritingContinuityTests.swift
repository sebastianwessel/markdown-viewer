import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class WritingContinuityTests: XCTestCase {
    private func fixture(_ text: String) throws -> URL {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Guide.md")
        try Data(text.utf8).write(to: url)
        return url
    }

    private func waitUntil(_ ready: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Writer did not reach expected state", file: file, line: line)
    }

    func testCommittingMarkedTextWithoutInsertingAgainTracksChanges() async throws {
        let url = try fixture("# 🐈 Café\r\n\r\n**plan**")
        let owner = try ReaderWindow(url: url)
        defer { owner.close() }
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: url), owner: owner)
        let editor = writer.editor
        let selection = (editor.string as NSString).range(of: "plan")
        editor.setSelectedRange(selection)
        let automatic = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("とうきょう", selectedRange: NSRange(0..<5), replacementRange: automatic)
        editor.setMarkedText("東京", selectedRange: NSRange(0..<2), replacementRange: automatic)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertFalse(writer.canPerformCommands)
        editor.format(.italic)
        editor.unmarkText()
        let expected = "# 🐈 Café\n\n**東京**"
        XCTAssertTrue(writer.canPerformCommands)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(editor.string, expected)
        let undo = try XCTUnwrap(editor.undoManager)
        undo.undo()
        XCTAssertEqual(editor.string, writer.draft.text)
        XCTAssertFalse(writer.hasChanges)
        undo.redo()
        XCTAssertEqual(editor.string, expected)
        XCTAssertTrue(writer.hasChanges)
        let saved = await withCheckedContinuation { result in
            writer.save(asCopy: false) { result.resume(returning: $0) }
        }
        XCTAssertTrue(saved)
        XCTAssertEqual(try Data(contentsOf: url), Data("# 🐈 Café\r\n\r\n**東京**".utf8))
    }

    func testClosingOrRevertingDraftCanBeCancelledAndRevertCanBeUndone() async throws {
        let url = try fixture("# Staff guide\n")
        let owner = try ReaderWindow(url: url)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: url), owner: owner)
        writer.editor.insertText("Edited ", replacementRange: NSRange(location: 2, length: 0))
        let local = writer.editor.string
        let saved = try Data(contentsOf: url)
        func press(_ label: String, on sheet: NSWindow, destructive: Bool) throws {
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let buttons = descendants(try XCTUnwrap(sheet.contentView)).compactMap { $0 as? NSButton }
            let button = try XCTUnwrap(buttons.first { $0.title == writingString(label) })
            XCTAssertEqual(button.hasDestructiveAction, destructive)
            if destructive { XCTAssertTrue(button.keyEquivalent.isEmpty) }
            button.performClick(nil)
        }
        var close: Bool?
        writer.confirmClose { close = $0 }
        let closing = try XCTUnwrap(window.attachedSheet)
        try await captureExploreWindow(closing, named: "close-unsaved")
        try press("cancel", on: closing, destructive: false)
        try await waitUntil { window.attachedSheet == nil && close == false }
        XCTAssertEqual(writer.editor.string, local)
        writer.revertToSaved(nil)
        let reverting = try XCTUnwrap(window.attachedSheet)
        try await captureExploreWindow(reverting, named: "revert-unsaved")
        try press("cancel", on: reverting, destructive: false)
        try await waitUntil { window.attachedSheet == nil }
        XCTAssertEqual(writer.editor.string, local)
        writer.revertToSaved(nil)
        try press("discardAction", on: XCTUnwrap(window.attachedSheet), destructive: true)
        try await waitUntil { !writer.hasChanges && window.attachedSheet == nil }
        XCTAssertEqual(writer.editor.string, "# Staff guide\n")
        writer.editor.undoManager?.undo()
        XCTAssertEqual(writer.editor.string, local)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(try Data(contentsOf: url), saved)
    }

    func testExternalReplacementPreservesEditAndBackReturnsToChangedOriginal() async throws {
        let url = try fixture("# First\r\n")
        let copy = url.deletingLastPathComponent().appendingPathComponent("Copy.md")
        let owner = try ReaderWindow(url: url)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: url), owner: owner)
        writer.editor.insertText("Local ", replacementRange: NSRange(location: 2, length: 0))
        let external = Data("# External".utf8)
        try external.write(to: url, options: .atomic)
        var response: Bool?
        writer.save(asCopy: false) { response = $0 }
        try await waitUntil { window.attachedSheet != nil }
        let alert = try XCTUnwrap(window.attachedSheet)
        try await captureExploreWindow(alert, named: "save-conflict")
        XCTAssertFalse(writer.isSaving)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertTrue(writer.editor.window === window)
        XCTAssertFalse(writer.windowShouldClose(window))
        XCTAssertEqual(sessions.prepareToQuit(), .terminateCancel)
        window.endSheet(alert, returnCode: .alertSecondButtonReturn)
        try await waitUntil { response != nil }
        XCTAssertEqual(response, false)
        XCTAssertTrue(writer.canPerformCommands)
        XCTAssertTrue(writer.editor.isEditable)
        XCTAssertEqual(writer.editor.string, "# Local First\n")
        let saved = await withCheckedContinuation { result in
            writer.write(to: copy) { result.resume(returning: $0) }
        }
        XCTAssertTrue(saved)
        XCTAssertFalse(writer.hasChanges)
        XCTAssertEqual(owner.documentURL, copy)
        XCTAssertEqual(try Data(contentsOf: copy), Data("# Local First\r\n".utf8))
        XCTAssertEqual(try Data(contentsOf: url), external)
        owner.editMarkdown(nil)
        owner.goBack(nil)
        XCTAssertEqual(owner.documentURL, url)
        XCTAssertEqual(owner.reader.rawMarkdown, "# External")
    }
}
