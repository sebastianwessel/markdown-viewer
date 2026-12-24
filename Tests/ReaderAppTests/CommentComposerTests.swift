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
        XCTAssertLessThanOrEqual(root.bounds.width, 420)
        XCTAssertLessThanOrEqual(root.bounds.height, 270)
        let choices = try XCTUnwrap(root.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        let scroller = try XCTUnwrap(root.subviews.compactMap { $0 as? NSScrollView }.first)
        let field = try XCTUnwrap(scroller.documentView as? NSTextView)
        let footer = try XCTUnwrap(root.subviews.compactMap { $0 as? NSStackView }.first)
        let save = try XCTUnwrap(footer.arrangedSubviews.compactMap { $0 as? NSButton }.last)
        XCTAssertLessThan(scroller.frame.maxY, choices.frame.minY)
        XCTAssertLessThan(footer.frame.maxY, scroller.frame.minY)
        XCTAssertFalse(scroller.documentVisibleRect.isEmpty)
        XCTAssertEqual(choices.label(forSegment: choices.selectedSegment), ReviewIntent.change.reviewTitle)
        XCTAssertEqual(save.keyEquivalent, "\r")
        XCTAssertEqual(save.keyEquivalentModifierMask, [.command])
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(composer.hasChanges)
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
