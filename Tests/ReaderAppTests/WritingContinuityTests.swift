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

    private func controls(in sheet: NSWindow) throws -> [NSView] {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        return descendants(try XCTUnwrap(sheet.contentView))
    }

    private func escape(_ sheet: NSWindow) throws {
        let key = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: sheet.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        XCTAssertTrue(sheet.performKeyEquivalent(with: key))
    }

    private func assertRecovery(_ sheet: NSWindow, for url: URL, detail: String) throws {
        let views = try controls(in: sheet)
        let labels = views.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(labels.contains { $0.contains(url.lastPathComponent) })
        XCTAssertTrue(labels.contains(writingString(detail)))
        let buttons = views.compactMap { $0 as? NSButton }
        let save = try XCTUnwrap(buttons.first { $0.title == writingString("saveAs") })
        XCTAssertFalse(save.hasDestructiveAction)
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(save.visibleRect.contains(save.bounds))
        let cancel = try XCTUnwrap(buttons.first { $0.title == writingString("cancel") })
        XCTAssertEqual(cancel.keyEquivalent, "\u{1b}")
        XCTAssertTrue(cancel.visibleRect.contains(cancel.bounds))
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
            let buttons = try controls(in: sheet).compactMap { $0 as? NSButton }
            let button = try XCTUnwrap(buttons.first { $0.title == writingString(label) })
            XCTAssertEqual(button.hasDestructiveAction, destructive)
            if destructive { XCTAssertTrue(button.keyEquivalent.isEmpty) }
            button.performClick(nil)
        }
        var close: Bool?
        writer.confirmClose { close = $0 }
        let closing = try XCTUnwrap(window.attachedSheet)
        try await captureExploreWindow(closing, named: "close-unsaved")
        let discard = try XCTUnwrap(
            controls(in: closing).compactMap { $0 as? NSButton }.first { $0.title == writingString("discard") })
        XCTAssertTrue(discard.hasDestructiveAction)
        // AppKit can assign ⌘D to Don't Save. Plain Return must always save.
        XCTAssertTrue(discard.keyEquivalent.isEmpty || discard.keyEquivalentModifierMask.contains(.command))
        XCTAssertEqual((closing.defaultButtonCell?.controlView as? NSButton)?.title, writingString("save"))
        try escape(closing)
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
        try assertRecovery(alert, for: url, detail: "saveConflict")
        XCTAssertFalse(writer.isSaving)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertTrue(writer.editor.window === window)
        XCTAssertFalse(writer.windowShouldClose(window))
        XCTAssertEqual(sessions.prepareToQuit(), .terminateCancel)
        try escape(alert)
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

    func testBusySaveAsNamesTheOtherDocumentAndKeepsBothDrafts() async throws {
        let file = try fixture("Monday")
        let destination = file.deletingLastPathComponent().appendingPathComponent("Équipe 東京.md")
        try Data("Tuesday".utf8).write(to: destination)
        let first = try ReaderWindow(url: file)
        let second = try ReaderWindow(url: destination)
        defer {
            second.close()
            first.close()
        }
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), owner: first)
        let other = sessions.show(try MarkdownDraft(contentsOf: destination), owner: second)
        writer.editor.insertText("Next ", replacementRange: NSRange())
        other.editor.insertText("Last ", replacementRange: NSRange())
        let window = try XCTUnwrap(first.window)
        window.makeKeyAndOrderFront(nil)
        var saved: Bool?
        writer.write(to: destination, replacing: true) { saved = $0 }
        let alert = try XCTUnwrap(window.attachedSheet)
        try await captureExploreWindow(alert, named: "save-busy")
        try assertRecovery(alert, for: destination, detail: "alreadyEditingDetail")
        try escape(alert)
        try await waitUntil { saved == false && writer.canPerformCommands }
        XCTAssertEqual(writer.editor.string, "Next Monday")
        XCTAssertEqual(other.editor.string, "Last Tuesday")
        XCTAssertEqual(try Data(contentsOf: file), Data("Monday".utf8))
        XCTAssertEqual(try Data(contentsOf: destination), Data("Tuesday".utf8))
    }

    func testFailedReloadOffersCopyAndLeavesTheDraftEditable() async throws {
        let file = try fixture("Departure")
        let owner = try ReaderWindow(url: file)
        defer { owner.close() }
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), owner: owner)
        let window = try XCTUnwrap(owner.window)
        writer.editor.insertText("New ", replacementRange: NSRange())
        let invalid = Data([0xFF, 0xFE, 0x00])
        try invalid.write(to: file)
        writer.revertToSaved(nil)
        let confirm = try XCTUnwrap(window.attachedSheet)
        window.endSheet(confirm, returnCode: .alertSecondButtonReturn)
        try await waitUntil { window.attachedSheet != nil && window.attachedSheet !== confirm }
        let sheet = try XCTUnwrap(window.attachedSheet)
        try await captureExploreWindow(sheet, named: "revert-failed")
        let buttons = try controls(in: sheet).compactMap { $0 as? NSButton }
        XCTAssertTrue(buttons.contains { $0.title == writingString("saveAs") && $0.isEnabled })
        try escape(sheet)
        try await waitUntil { writer.canPerformCommands }
        XCTAssertEqual(writer.editor.string, "New Departure")
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(try Data(contentsOf: file), invalid)
    }

    func testGuidanceDistinguishesTheCurrentDraftFromItsOriginalCommentAndProtectsSaving() async throws {
        let file = try fixture("Departure at noon")
        let owner = try ReaderWindow(url: file)
        defer { owner.close() }
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), owner: owner)
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 780, height: 520))
        window.makeKeyAndOrderFront(nil)
        let previous = "Departure at noon"
        let replacement = "Departure at 13:15"
        XCTAssertTrue(writer.editor.insertLiteral(replacement, replacing: NSRange(0..<previous.utf16.count)))
        writer.guideAppliedEdit(at: 0, replacement: replacement)
        let guidance = try XCTUnwrap(writer.guidance)
        guidance.recorded(in: previous)
        let bar = try XCTUnwrap(window.titlebarAccessoryViewControllers.last?.view as? NSStackView)
        bar.layoutSubtreeIfNeeded()
        let save = try XCTUnwrap(
            bar.arrangedSubviews.first { $0.identifier?.rawValue == "DraftGuidanceAction" } as? NSButton)
        let message = try XCTUnwrap(bar.arrangedSubviews.compactMap { $0 as? NSTextField }.first)
        let spinner = try XCTUnwrap(bar.arrangedSubviews.compactMap { $0 as? NSProgressIndicator }.first)
        XCTAssertFalse(message.stringValue.contains(previous))
        XCTAssertTrue(message.accessibilityHelp()?.contains(previous) == true)
        XCTAssertEqual(save.title, writingString("save"))
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(spinner.isHidden)
        XCTAssertTrue(bar.bounds.contains(save.frame))
        XCTAssertFalse(message.frame.intersects(save.frame))
        try await captureExploreWindow(window, named: "draft-action")
        try Data("Departure at 14:00".utf8).write(to: file)
        save.performClick(nil)
        XCTAssertTrue(writer.isSaving)
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(spinner.isHidden)
        try await waitUntil { window.attachedSheet != nil }
        try escape(XCTUnwrap(window.attachedSheet))
        try await waitUntil { writer.canPerformCommands }
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(spinner.isHidden)
        XCTAssertEqual(writer.editor.string, replacement)
        XCTAssertEqual(try Data(contentsOf: file), Data("Departure at 14:00".utf8))
    }
}
