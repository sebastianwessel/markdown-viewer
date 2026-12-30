import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class MarkdownWritingInputTests: XCTestCase {
    private func view(_ source: String, selecting text: String? = nil) -> MarkdownWritingTextView {
        _ = NSApplication.shared
        let view = MarkdownWritingTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        view.isRichText = false
        view.allowsUndo = true
        view.string = source
        view.setSelectedRange(
            text.map { (source as NSString).range(of: $0) } ?? NSRange(location: source.utf16.count, length: 0))
        return view
    }

    func testInlineFormatRetainsUnicodeSelectionAndToggles() {
        let view = view("🚲 café 🐈", selecting: "café 🐈")
        view.format(.bold)
        XCTAssertEqual(view.string, "🚲 **café 🐈**")
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "café 🐈")
        view.format(.bold)
        XCTAssertEqual(view.string, "🚲 café 🐈")
        view.format(.strike)
        XCTAssertEqual(view.string, "🚲 ~~café 🐈~~")
    }

    func testFormattingTaskLabelsKeepsPrefixesAndMixedState() {
        let original = "- [ ] **Bags**\r\n  + [X] Köln 🐈\r\n> 2. [ ] 緑茶"
        let editor = view(original, selecting: original)
        editor.format(.bold)
        XCTAssertEqual(editor.string, "- [ ] **Bags**\r\n  + [X] **Köln 🐈**\r\n> 2. [ ] **緑茶**")
        editor.format(.bold)
        XCTAssertEqual(editor.string, "- [ ] Bags\r\n  + [X] Köln 🐈\r\n> 2. [ ] 緑茶")
        let part = view("- [x] Tea now\n- [ ] Milk later", selecting: "now\n- [ ] Milk")
        part.format(.strike)
        XCTAssertEqual(part.string, "- [x] Tea ~~now~~\n- [ ] ~~Milk~~ later")
        part.format(.strike)
        XCTAssertEqual(part.string, "- [x] Tea now\n- [ ] Milk later")
        let single = view("* [ ] One", selecting: "* [ ] One")
        single.format(.italic)
        XCTAssertEqual(single.string, "* [ ] *One*")
        single.format(.italic)
        XCTAssertEqual(single.string, "* [ ] One")
    }

    func testTaskFormattingTogglesNestedStylesAndFoldedEdges() {
        let single = view("- [ ] Plan", selecting: "Plan")
        single.format(.bold)
        single.format(.strike)
        single.format(.bold)
        XCTAssertEqual(single.string, "- [ ] ~~Plan~~")
        single.format(.strike)
        XCTAssertEqual(single.string, "- [ ] Plan")
        let pair = view("- [ ] **Bags**\n- [x] **Keys**", selecting: "Bags**\n- [x] **Keys")
        pair.format(.bold)
        XCTAssertEqual(pair.string, "- [ ] Bags\n- [x] Keys")
        pair.format(.italic)
        pair.format(.bold)
        pair.format(.italic)
        XCTAssertEqual(pair.string, "- [ ] **Bags**\n- [x] **Keys**")
    }

    func testTaskFormattingCannotWrapOnlyMarkersOrCrossCodeAndHeadings() {
        for source in ["- [ ]", "- [X] ", "- [ ] One\n# Heading", "- [ ] One\n```md\n- [ ] Sample\n```"] {
            let editor = view(source, selecting: source)
            editor.format(.strike)
            XCTAssertEqual(editor.string, source)
        }
    }

    func testUnwrapSelectedMarkersPreservesUnicodeAndSelection() {
        let formats: [(String, MarkdownWritingTextView.Format)] = [
            ("**", .bold), ("*", .italic), ("~~", .strike), ("`", .code),
        ]
        for (marker, format) in formats {
            for content in ["café 🐈", "e\u{301} 👩‍👩‍👧‍👦", "\u{301}mark", "mark\u{301}"] {
                let marked = marker + content + marker
                let editor = view("Before " + marked + " after", selecting: marked)
                editor.format(format)
                XCTAssertEqual(editor.string, "Before " + content + " after")
                // AppKit expands a selection to include the preceding space when
                // a leading combining mark joins that space's grapheme cluster.
                let selected = (editor.string as NSString).substring(with: editor.selectedRange())
                XCTAssertEqual(selected, content.hasPrefix("\u{301}") ? " " + content : content)
            }
        }
    }

    func testFormattingAnInsertionPointAndMultilineSelection() {
        let view = view("Text ")
        view.format(.italic)
        XCTAssertEqual(view.string, "Text **")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 0))
        let list = self.view("One\r\nTwo\r\nThree", selecting: "One\r\nTwo\r\n")
        list.format(.numbered)
        XCTAssertEqual(list.string, "1. One\r\n2. Two\r\nThree")
        list.format(.numbered)
        XCTAssertEqual(list.string, "One\r\nTwo\r\nThree")
    }

    func testBlockFormatsApplyToAMixedSelectionBeforeRemovingFromAll() {
        for (format, source, applied, removed) in [
            (.bullet, "- one\ntwo\n\nthree", "- one\n- two\n\n- three", "one\ntwo\n\nthree"),
            (.numbered, "one\n\n2. two", "1. one\n\n2. two", "one\n\ntwo"),
            (.task, "- [x] one\n- two", "- [x] one\n- [ ] two", "one\ntwo"),
            (.heading(2), "## one\n# two\nthree", "## one\n## two\n## three", "one\ntwo\nthree"),
            (.quote, "> one\n\ntwo", "> one\n> \n> two", "one\n\ntwo"),
            (.quote, "> one\n>\n> two", "one\n\ntwo", "> one\n> \n> two"),
        ] as [(MarkdownWritingTextView.Format, String, String, String)] {
            let view = view(source, selecting: source)
            view.format(format)
            XCTAssertEqual(view.string, applied)
            view.format(format)
            XCTAssertEqual(view.string, removed)
        }
        let blank = view("One\n\n")
        blank.format(.bullet)
        XCTAssertEqual(blank.string, "One\n\n- ")
    }

    func testSurroundingSpacesStayOutsideSelectedEmphasis() {
        let view = view("See  🚲 café  here", selecting: "  🚲 café  ")
        view.format(.bold)
        XCTAssertEqual(view.string, "See  **🚲 café**  here")
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "🚲 café")
        view.format(.bold)
        XCTAssertEqual(view.string, "See  🚲 café  here")
    }

    func testContinueAndExitListsPreservingIndentationAndLineEndings() {
        let view = view("Title\r\n  - [x] Überprüfen 🐈")
        view.insertNewline(nil)
        XCTAssertEqual(view.string, "Title\r\n  - [x] Überprüfen 🐈\r\n  - [ ] ")
        view.insertNewline(nil)
        XCTAssertEqual(view.string, "Title\r\n  - [x] Überprüfen 🐈\r\n")
        let numbered = self.view("99) Check")
        numbered.insertNewline(nil)
        XCTAssertEqual(numbered.string, "99) Check\n100) ")
    }

    func testReturnKeepsFoldedTaskStylesWithTheFinishedItem() {
        let task = view("- [x] ~~Pack~~")
        task.setSelectedRange(NSRange(location: "- [x] ~~Pack".utf16.count, length: 0))
        task.applyWritingStyle(.standard)
        task.insertNewline(nil)
        XCTAssertEqual(task.string, "- [x] ~~Pack~~\n- [ ] ")
        let quoted = view("> 2. [X] Packed")
        quoted.insertNewline(nil)
        XCTAssertEqual(quoted.string, "> 2. [X] Packed\n> 3. [ ] ")
        quoted.insertNewline(nil)
        XCTAssertEqual(quoted.string, "> 2. [X] Packed\n> ")
        let code = view("- [ ] `Code`", selecting: "Code")
        code.format(.bold)
        XCTAssertEqual(code.string, "- [ ] **`Code`**")
        code.format(.bold)
        XCTAssertEqual(code.string, "- [ ] `Code`")
    }

    func testCodeBlockTogglePreservesEmbeddedBackticks() {
        let view = view("a ``` b", selecting: "a ``` b")
        view.format(.codeBlock)
        XCTAssertEqual(view.string, "````\na ``` b\n````")
        view.format(.codeBlock)
        XCTAssertEqual(view.string, "a ``` b")
    }

    func testFenceCompletionAndLiteralCode() {
        let view = view("```swift")
        view.insertNewline(nil)
        XCTAssertEqual(view.string, "```swift\n\n```")
        XCTAssertEqual(view.selectedRange().location, 9)
        for text in ["```\n- item", "~~~~\n```\n- item"] {
            let code = self.view(text)
            code.insertNewline(nil)
            XCTAssertEqual(code.string, text + "\n")
        }
        // A backtick after the run makes the line inline code.
        let inline = self.view("```foo```\n- item")
        inline.insertNewline(nil)
        XCTAssertEqual(inline.string, "```foo```\n- item\n- ")
        let ending = self.view("```foo```")
        ending.insertNewline(nil)
        XCTAssertEqual(ending.string, "```foo```\n")
    }

    func testCommandsOnlyAtBoundariesAndOutsideCode() throws {
        func command(_ source: String) -> NSRange? {
            MarkdownWritingInput(source: source, selection: NSRange(location: source.utf16.count, length: 0))
                .commandRange()
        }
        for source in ["https://foo", "a/b", "` /task", "`` /task", "~~~\n/task", "data /task "] {
            XCTAssertNil(command(source))
        }
        XCTAssertNotNil(command("```foo```\n/task"))
        XCTAssertNotNil(command("\\` /task"))
        XCTAssertNotNil(command("``one ` two`` /task"))
        let source = "🐈 /bold"
        let trigger = try XCTUnwrap(command(source))
        let edit = MarkdownWritingInput(source: source, selection: trigger).format(.bold, replacingCommand: true)
        XCTAssertEqual((source as NSString).replacingCharacters(in: edit.range, with: edit.text), "🐈 ****")
        XCTAssertEqual(edit.selection.location, 5)
        XCTAssertEqual(MarkdownWritingChooser.commands(matching: "code", allowInsert: true).first?.shortcut, "code")
        XCTAssertTrue(MarkdownWritingChooser.commands(matching: "mermaid", allowInsert: false).isEmpty)
    }

    func testNativeChooserFiltersDismissesAndAcceptsWithoutStealingFocus() async throws {
        let view = view("")
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        func type(_ text: String) {
            for letter in text { view.insertText(String(letter), replacementRange: view.selectedRange()) }
        }
        func key(_ code: UInt16) throws {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "",
                    charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: code))
            view.keyDown(with: event)
        }
        type("/")
        XCTAssertTrue(window.firstResponder === view)
        XCTAssertEqual(window.childWindows?.count, 1)
        let panel = try XCTUnwrap(window.childWindows?.first?.contentView)
        panel.layoutSubtreeIfNeeded()
        if #available(macOS 26, *) { XCTAssertTrue(panel is NSGlassEffectView) }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let list = try XCTUnwrap(descendants(panel).compactMap { $0 as? NSTableView }.first)
        XCTAssertGreaterThan(list.numberOfRows, 1)
        try key(126)
        XCTAssertEqual(list.selectedRow, list.numberOfRows - 1)
        try key(125)
        XCTAssertEqual(list.selectedRow, 0)
        try await captureExploreWindow(XCTUnwrap(panel.window), named: "writing-slash-commands")
        type("bold")
        XCTAssertEqual(list.numberOfRows, 1)
        XCTAssertEqual(list.selectedRow, 0)
        XCTAssertTrue(window.firstResponder === view)
        XCTAssertEqual(list.rowHeight, ReaderChrome.actionSize)
        XCTAssertTrue(list.visibleRect.intersects(list.rect(ofRow: 0)))
        let row = try XCTUnwrap(list.view(atColumn: 0, row: 0, makeIfNecessary: true))
        XCTAssertNotNil(descendants(row).compactMap { $0 as? NSImageView }.first?.image)
        type("x")
        XCTAssertTrue(window.childWindows?.isEmpty ?? true)
        view.deleteBackward(nil)
        XCTAssertTrue(window.childWindows?.first?.contentView === panel)
        XCTAssertEqual(list.numberOfRows, 1)
        XCTAssertTrue(window.firstResponder === view)
        try await captureExploreWindow(XCTUnwrap(panel.window), named: "writing-slash-corrected")
        try key(53)
        XCTAssertEqual(view.string, "/bold")
        XCTAssertTrue(window.childWindows?.isEmpty ?? true)
        view.deleteBackward(nil)
        type("d")
        XCTAssertTrue(window.childWindows?.isEmpty ?? true, "Explicit dismissal stays in effect.")
        type(" /italic")
        try key(36)
        XCTAssertEqual(view.string, "/bold **")
        XCTAssertEqual(view.selectedRange().location, 7)
        var inserted: MarkdownInsertController.Kind?
        view.onInsert = { kind, trigger in
            inserted = kind
            XCTAssertEqual((view.string as NSString).substring(with: trigger), "/mermaid")
        }
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        type(" /mermaid")
        try key(48)
        XCTAssertEqual(inserted, .mermaid)
        XCTAssertEqual(view.string, "/bold ** /mermaid")
    }

    func testFormatIsUndoable() throws {
        let view = view("My text", selecting: "text")
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeFirstResponder(view)
        view.format(.bold)
        let undo = try XCTUnwrap(view.undoManager)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(view.string, "My text")
        undo.redo()
        XCTAssertEqual(view.string, "My **text**")
    }
}
