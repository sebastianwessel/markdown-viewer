import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class MarkdownPairingTests: XCTestCase {
    private func editor(_ source: String = "") -> MarkdownWritingTextView {
        _ = NSApplication.shared
        let view = MarkdownWritingTextView()
        view.isRichText = false
        view.string = source
        view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
        return view
    }

    private func type(_ text: String, in view: MarkdownWritingTextView) {
        for character in text {
            view.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    func testLiveBoldFromFirstLetterAndTabIntoOrdinaryProse() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let view = writer.editor
        XCTAssertTrue(writer.host?.makeFirstResponder(view) == true)
        type("🚲 **A", in: view)
        XCTAssertEqual(view.string, "🚲 **A**")
        let font = try XCTUnwrap(view.textStorage?.attribute(.font, at: 5, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
        type("tlas ", in: view)
        XCTAssertEqual(view.textStorage?.attribute(.font, at: 5, effectiveRange: nil) as? NSFont, font)
        type("Map", in: view)
        view.insertTab(nil)
        type("!", in: view)
        XCTAssertEqual(view.string, "🚲 **Atlas Map**!")
        XCTAssertEqual(view.selectedRange().location, view.string.utf16.count)
    }

    func testLiveListContinuesAndFenceKeepsLiteralCode() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let view = writer.editor
        XCTAssertTrue(writer.host?.makeFirstResponder(view) == true)
        type("* item", in: view)
        view.insertNewline(nil)
        XCTAssertEqual(view.string, "* item\n* ")
        view.insertNewline(nil)
        type("```swift", in: view)
        view.insertNewline(nil)
        type("let start = \"**[\"", in: view)
        XCTAssertEqual(view.string, "* item\n```swift\nlet start = \"**[\"\n```")
    }

    func testSelectionWrapAndFormatCommandsShareTabBehavior() {
        let view = editor("🐈")
        view.selectAll(nil)
        type("**", in: view)
        view.insertTab(nil)
        type(" ", in: view)
        view.format(.italic)
        type("cat", in: view)
        view.insertTab(nil)
        type(".", in: view)
        XCTAssertEqual(view.string, "**🐈** *cat*.")
    }

    func testNestedClosersAndCommittingMarkedText() {
        let view = editor()
        type("**[Guide", in: view)
        view.insertTab(nil)
        type("(guide.md", in: view)
        view.insertTab(nil)
        view.insertTab(nil)
        type(".", in: view)
        XCTAssertEqual(view.string, "**[Guide](guide.md)**.")
        let marked = editor()
        marked.setMarkedText("x", selectedRange: NSRange(0..<1), replacementRange: NSRange())
        type("(", in: marked)
        XCTAssertEqual(marked.string, "(")
    }

    func testTabCommitsEmphasisBeforeATrailingSpace() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let view = writer.editor
        let window = try XCTUnwrap(writer.host)
        XCTAssertTrue(window.makeFirstResponder(view))
        type("**one ", in: view)
        let tab = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        view.keyDown(with: tab)
        type("two", in: view)
        XCTAssertEqual(view.string, "**one** two")
    }

    func testTypeThroughOrRemoveGeneratedClosersOnly() {
        for (start, end) in [("**", "**"), ("__", "__"), ("~~", "~~"), ("`", "`"), ("[", "]"), ("(", ")"), ("{", "}")] {
            let view = editor()
            type(start, in: view)
            XCTAssertEqual(view.string, start + end)
            view.deleteBackward(nil)
            XCTAssertEqual(view.string, "")
            type(start + "café 🐈" + end + ".", in: view)
            XCTAssertEqual(view.string, start + "café 🐈" + end + ".")
        }
        let existing = editor("[]")
        existing.setSelectedRange(NSRange(location: 1, length: 0))
        existing.deleteBackward(nil)
        XCTAssertEqual(existing.string, "]")
        type("]", in: existing)
        XCTAssertEqual(existing.string, "]]")
    }

    func testTypedEmphasisClosersMoveTrailingSpaceLikeTab() {
        for marker in ["**", "__", "~~"] {
            let view = editor()
            type(marker + "one " + marker + "two", in: view)
            XCTAssertEqual(view.string, marker + "one" + marker + " two")
        }
    }

    func testCompletionUsesMatchingCodeDelimitersAndHonorsEscapes() {
        for prefix in ["``example ", "``one ` literal ", "`code \\"] {
            let view = editor(prefix)
            type("[", in: view)
            XCTAssertEqual(view.string, prefix + "[")
        }
        for prefix in ["\\` literal ", "``one ` literal`` ", "\\\\"] {
            let view = editor(prefix)
            type("[", in: view)
            XCTAssertEqual(view.string, prefix + "[]")
        }
    }

    func testBulletsFencesEscapesAndCodeStayLiteral() {
        for text in ["* item", "***", "~~~swift", "```swift", #"\**"#, #"\["#, "a_b__", "2**", "`**[]`"] {
            let view = editor()
            type(text, in: view)
            XCTAssertEqual(view.string, text)
        }
        let view = editor("```swift\n")
        type("**[", in: view)
        XCTAssertEqual(view.string, "```swift\n**[")
        let paste = editor()
        paste.insertText("**", replacementRange: NSRange())
        XCTAssertEqual(paste.string, "**")
    }

    func testWrappingSelectionPreservesUnicodeAndUndo() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        writer.setLive(false)
        let view = writer.editor
        let original = "Check 🐈 café"
        view.insertText(original, replacementRange: NSRange())
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        let selection = (original as NSString).range(of: "🐈 café")
        view.setSelectedRange(selection)
        type("[", in: view)
        XCTAssertEqual(view.string, "Check [🐈 café]")
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "🐈 café")
        let undo = try XCTUnwrap(view.undoManager)
        undo.undo()
        XCTAssertEqual(view.string, original)
        undo.redo()
        XCTAssertEqual(view.string, "Check [🐈 café]")
    }
}
