import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class CommentComposerTests: XCTestCase {
    private func passage(_ comment: String = "") throws -> ReviewNote {
        let quote = "Use `--only` and preserve the original order of all command line options including long filenames."
        let selection = NSRange(location: 0, length: quote.utf16.count)
        let digest = PassageAnchor.fingerprint(quote)
        let anchor = try XCTUnwrap(
            PassageAnchor(text: quote, selection: selection, sourceRange: selection, digest: digest))
        return ReviewNote(
            anchor: anchor, comment: comment, intent: .change,
            source: .init(digest: digest, range: selection, side: "previous", commit: "a1b2c3d4"))
    }

    private func send(_ control: NSControl) throws {
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
    }

    func testPassageAndDocumentCommentsKeepTheDraftThroughEditingAndFailedSave() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session.")
        _ = NSApplication.shared
        let reader = ReaderView()
        let source = """
            # Visiting the gallery

            Groups arriving before the gallery opens must wait in the courtyard.
            When it rains, the host may instead invite groups inside.

            Guides collect passes for each visitor.
            """
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try source.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        try reader.openDocument(at: file)
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 500),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        if let appearance = ProcessInfo.processInfo.environment["MD_EXPLORE_APPEARANCE"] {
            parent.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
        }
        parent.contentView = reader
        parent.center()
        parent.makeKeyAndOrderFront(nil)
        defer { parent.close() }
        reader.layoutSubtreeIfNeeded()
        let page = reader.textView
        let location = (page.string as NSString).range(of: "Groups arriving").location
        guard location != NSNotFound else { return XCTFail("Missing passage") }
        let range = NSRange(location: location, length: page.string.utf16.count - location)
        page.setSelectedRange(range)
        let anchor = try XCTUnwrap(reader.selectionAnchorRect(for: range))
        let context = ReviewCaptureContext(reader: reader, raw: source)
        for document in [false, true] {
            let note = try XCTUnwrap(context.capture(wholeDocument: document))
            var saves: [String] = []
            let composer = CommentSheet(draft: note) { value, intent in
                XCTAssertEqual(intent, .question)
                saves.append(value)
                return saves.count == 2
            }
            let root = try XCTUnwrap(composer.window?.contentView)
            let choices = try XCTUnwrap(root.subviews.compactMap { $0 as? NSSegmentedControl }.first)
            let scroll = try XCTUnwrap(root.subviews.compactMap { $0 as? NSScrollView }.first)
            let input = try XCTUnwrap(scroll.documentView as? NSTextView)
            let footer = try XCTUnwrap(root.subviews.compactMap { $0 as? NSStackView }.first)
            let save = try XCTUnwrap(footer.arrangedSubviews.compactMap { $0 as? NSButton }.last)
            let closed = expectation(description: "Close after saving")
            composer.present(on: parent, anchor: document ? nil : (page, anchor)) { closed.fulfill() }
            defer { if composer.isPresented { composer.dismiss() } }
            let window = try XCTUnwrap(input.window)
            // A key equivalent is dispatched only after AppKit orders the new
            // popover or sheet on screen. Complete that step without sleeping.
            window.makeKeyAndOrderFront(nil)
            root.layoutSubtreeIfNeeded()
            let prefix = document ? "comment-document" : "comment-passage"
            try await captureExploreWindow(window, named: prefix + "-empty")
            if !document {
                let quote = try XCTUnwrap(root.subviews.compactMap { $0 as? NSTextField }.first)
                XCTAssertFalse(quote.stringValue.contains(where: \.isNewline))
                XCTAssertEqual(quote.toolTip, note.anchor.quote)
                XCTAssertEqual(quote.accessibilityValue(), quote.stringValue)
                XCTAssertTrue(quote.stringValue.contains("Guides collect passes"))
                XCTAssertLessThan(choices.frame.maxY, quote.frame.minY)
            }
            XCTAssertEqual(parent.attachedSheet === window, document)
            XCTAssertTrue(window.firstResponder === input)
            XCTAssertFalse(save.isEnabled)
            let question = "Who meets the group?\nWhere do guides leave the passes?"
            input.insertText(question, replacementRange: input.selectedRange())
            let selection = (question as NSString).range(of: "guides")
            input.setSelectedRange(selection)
            choices.selectedSegment = try XCTUnwrap(ReviewIntent.allCases.firstIndex(of: .question))
            try send(choices)
            try await captureExploreWindow(window, named: prefix + "-question")
            XCTAssertEqual(input.string, question)
            XCTAssertEqual(input.selectedRange(), selection)
            XCTAssertTrue(window.firstResponder === input)
            XCTAssertTrue(save.isEnabled)
            XCTAssertEqual(choices.accessibilityHelp(), input.accessibilityHelp())
            XCTAssertTrue(footer.visibleRect.contains(footer.bounds))
            let shortcut = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            XCTAssertTrue(window.performKeyEquivalent(with: shortcut))
            XCTAssertEqual(saves, [question])
            XCTAssertTrue(composer.isPresented)
            XCTAssertEqual(input.string, question)
            save.performClick(nil)
            await fulfillment(of: [closed], timeout: 5)
            XCTAssertFalse(composer.isPresented)
            XCTAssertEqual(saves, [question, question])
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), source)
    }

    func testCompactEditorGeometryAndTypeChangesKeepText() throws {
        _ = NSApplication.shared
        let draft = try passage()
        var saved: (String, ReviewIntent)?
        let composer = CommentSheet(draft: draft) {
            saved = ($0, $1)
            return false
        }
        let root = try XCTUnwrap(composer.window?.contentView)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.identifier, CommentSheet.editorID)
        let choices = try XCTUnwrap(root.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        let scroller = try XCTUnwrap(root.subviews.compactMap { $0 as? NSScrollView }.first)
        let field = try XCTUnwrap(scroller.documentView as? NSTextView)
        let footer = try XCTUnwrap(root.subviews.compactMap { $0 as? NSStackView }.first)
        let save = try XCTUnwrap(footer.arrangedSubviews.compactMap { $0 as? NSButton }.last)
        XCTAssertTrue(root.bounds.contains(choices.frame))
        XCTAssertTrue(root.bounds.contains(footer.frame))
        XCTAssertGreaterThanOrEqual(choices.frame.width, choices.intrinsicContentSize.width)
        XCTAssertLessThan(scroller.frame.maxY, choices.frame.minY)
        XCTAssertLessThan(footer.frame.maxY, scroller.frame.minY)
        XCTAssertFalse(scroller.documentVisibleRect.isEmpty)
        XCTAssertEqual(choices.label(forSegment: choices.selectedSegment), ReviewIntent.change.reviewTitle)
        XCTAssertEqual(save.keyEquivalent, "\r")
        XCTAssertEqual(save.keyEquivalentModifierMask, [.command])
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(composer.hasChanges)
        field.setMarkedText(
            "し", selectedRange: NSRange(location: 1, length: 0), replacementRange: field.selectedRange())
        XCTAssertTrue(field.hasMarkedText())
        XCTAssertFalse(composer.textView(field, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        save.performClick(nil)
        XCTAssertNil(saved)
        field.insertText("", replacementRange: field.markedRange())
        XCTAssertFalse(field.hasMarkedText())
        let originalHelp = field.accessibilityHelp()
        let originalPrompt = field.accessibilityPlaceholderValue()
        XCTAssertFalse((originalPrompt ?? "").isEmpty)
        let text = "Keep the `--only` option.\n\nWhat about Unicode 🦊?"
        field.insertText(text, replacementRange: field.selectedRange())
        XCTAssertTrue(composer.hasChanges)
        XCTAssertFalse(composer.requestClose())
        XCTAssertFalse(composer.popoverShouldClose(NSPopover()))
        XCTAssertNil(saved)
        choices.selectedSegment = 0
        try send(choices)
        XCTAssertNotEqual(field.accessibilityPlaceholderValue(), originalPrompt)
        XCTAssertNotEqual(field.accessibilityHelp(), originalHelp)
        try send(save)
        XCTAssertEqual(saved?.0, text)
        XCTAssertEqual(saved?.1, .note)
        XCTAssertEqual(field.string, text)
        XCTAssertTrue(composer.hasChanges)
    }

    func testResolveAndReopenRespectPendingEdits() async throws {
        _ = NSApplication.shared
        var draft = try passage("Check this before release.")
        for resolved in [false, true] {
            draft.resolved = resolved
            let composer = CommentSheet(draft: draft) { _, _ in
                XCTFail("Editing must require Save")
                return false
            }
            var toggled = 0
            composer.onToggleResolved = {
                toggled += 1
                return true
            }
            composer.onDelete = {
                XCTFail("Deleting must require confirmation")
                return false
            }
            let root = try XCTUnwrap(composer.window?.contentView)
            root.layoutSubtreeIfNeeded()
            let choices = try XCTUnwrap(root.subviews.compactMap { $0 as? NSSegmentedControl }.first)
            let footer = try XCTUnwrap(root.subviews.compactMap { $0 as? NSStackView }.first)
            let buttons = footer.arrangedSubviews.compactMap { $0 as? NSButton }
            let toggle = try XCTUnwrap(buttons.first { $0.title == reviewString(resolved ? "Reopen" : "Resolve") })
            let delete = try XCTUnwrap(buttons.first { $0.toolTip == reviewString("Delete Annotation") })
            XCTAssertFalse(toggle.isHidden)
            XCTAssertFalse(delete.isHidden)
            XCTAssertEqual(buttons.filter(\.hasDestructiveAction), [delete])
            XCTAssertTrue(delete.keyEquivalent.isEmpty)
            XCTAssertFalse(delete.visibleRect.isEmpty)
            XCTAssertGreaterThanOrEqual(toggle.visibleRect.width, toggle.intrinsicContentSize.width)
            let panel = try XCTUnwrap(composer.window)
            defer { panel.orderOut(nil) }
            try await captureExploreWindow(panel, named: resolved ? "comment-reopen" : "comment-edit")
            XCTAssertFalse(composer.hasChanges)
            let originalIndex = choices.selectedSegment
            choices.selectedSegment = 1
            try send(choices)
            XCTAssertTrue(composer.hasChanges)
            XCTAssertFalse(toggle.isEnabled)
            choices.selectedSegment = originalIndex
            try send(choices)
            XCTAssertTrue(toggle.isEnabled)
            try send(toggle)
            XCTAssertEqual(toggled, 1)
            let alert = CommentSheet.deleteAlert(draft)
            XCTAssertEqual(alert.informativeText, draft.comment)
            let edited = CommentSheet.deleteAlert(draft, hasChanges: true)
            XCTAssertTrue(edited.informativeText.hasPrefix(draft.comment))
            XCTAssertNotEqual(edited.informativeText, alert.informativeText)
            if !resolved { try await captureAlert(edited, named: "comment-delete-edited") }
            XCTAssertFalse(alert.buttons[0].hasDestructiveAction)
            XCTAssertTrue(alert.buttons[1].hasDestructiveAction)
            XCTAssertNil(alert.window.defaultButtonCell)
            XCTAssertTrue(alert.buttons[1].keyEquivalent.isEmpty)
            XCTAssertEqual(alert.buttons[0].keyEquivalent, "\u{1b}")
        }
        let highlight = try passage()
        XCTAssertEqual(CommentSheet.deleteAlert(highlight).informativeText, highlight.anchor.quote)
    }

    func testCleanDismissalDoesNotWrite() throws {
        _ = NSApplication.shared
        let composer = CommentSheet(draft: try passage()) { _, _ in
            XCTFail()
            return false
        }
        XCTAssertFalse(composer.isPresented)
        XCTAssertTrue(composer.requestClose())
        XCTAssertTrue(composer.popoverShouldClose(NSPopover()))
        XCTAssertTrue(composer.textView(NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertFalse(composer.textView(NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
    }
}
