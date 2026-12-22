import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantWritingToolsTests: XCTestCase {
    func testReadOnlyWritingToolsKeepBothPresentationsSelectable() throws {
        guard #available(macOS 15.0, *) else { throw XCTSkip("Writing Tools requires macOS 15.") }
        _ = NSApplication.shared
        let reader = ReaderView()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Example.md")
        let source = "# Review\n\nCheck **the rollout** before Friday."
        for raw in [false, true] {
            if raw { try reader.showRawMarkdown(source, at: url) } else { try reader.showDocument(source, at: url) }
            let text = reader.textView
            text.setSelectedRange((text.string as NSString).range(of: "the rollout"))
            XCTAssertTrue(text.isSelectable)
            XCTAssertFalse(text.isEditable)
            XCTAssertEqual(text.writingToolsBehavior, .limited)
            XCTAssertNotNil(reader.selectedPassageRange)
            XCTAssertEqual(reader.rawMarkdown, source)
        }
    }

    func testDraftsOnlyAcceptPlainTextAndNeedExplicitSave() throws {
        guard #available(macOS 15.0, *) else { throw XCTSkip("Writing Tools requires macOS 15.") }
        _ = NSApplication.shared
        let chat = AssistantPanel(document: URL(fileURLWithPath: "/tmp/Example.md"))
        let draft = ReviewNote(anchor: .document, comment: "Can you check this?", isDocument: true)
        var saved: String?
        let composer = CommentSheet(draft: draft) { value, _ in
            saved = value
            return false
        }
        let root = try XCTUnwrap(composer.window?.contentView)
        let scroll = try XCTUnwrap(root.subviews.compactMap { $0 as? NSScrollView }.first)
        let field = try XCTUnwrap(scroll.documentView as? NSTextView)
        XCTAssertEqual(chat.question.writingToolsBehavior, .limited)
        XCTAssertEqual(field.writingToolsBehavior, .complete)
        for view in [field, chat.question] {
            XCTAssertFalse(view.isRichText)
            XCTAssertEqual(view.allowedWritingToolsResultOptions, [.plainText])
        }
        let footer = try XCTUnwrap(root.subviews.compactMap { $0 as? NSStackView }.first)
        let buttons = footer.arrangedSubviews.compactMap { $0 as? NSButton }
        let save = try XCTUnwrap(buttons.last)
        let cancel = try XCTUnwrap(buttons.first { $0.keyEquivalent == "\u{1b}" })
        let purpose = try XCTUnwrap(root.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        for value in ["  \n", "Please check this step."] {
            field.delegate?.textViewWritingToolsWillBegin?(field)
            field.insertText(value, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
            XCTAssertTrue(buttons.allSatisfy { !$0.isEnabled })
            XCTAssertFalse(purpose.isEnabled)
            XCTAssertFalse(composer.requestClose())
            XCTAssertFalse(composer.popoverShouldClose(NSPopover()))
            XCTAssertFalse(composer.textView(field, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
            field.delegate?.textViewWritingToolsDidEnd?(field)
            XCTAssertTrue(cancel.isEnabled)
            XCTAssertTrue(purpose.isEnabled)
            XCTAssertEqual(save.isEnabled, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertNil(saved)
        }
        save.performClick(nil)
        XCTAssertEqual(saved, field.string)
    }
}
