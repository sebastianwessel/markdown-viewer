import AppKit
import XCTest

@testable import ReaderRendering

@MainActor
final class MarkdownWritingStyleTests: XCTestCase {
    private func editor(_ source: String) -> NSTextView {
        _ = NSApplication.shared
        let view = NSTextView()
        view.isRichText = false
        view.allowsUndo = true
        view.string = source
        return view
    }

    private func attribute<T>(_ key: NSAttributedString.Key, _ token: String, in view: NSTextView) throws -> T {
        let location = (view.string as NSString).range(of: token).location
        let index = try XCTUnwrap(location == NSNotFound ? nil : location, token)
        return try XCTUnwrap(view.textStorage?.attribute(key, at: index, effectiveRange: nil) as? T, token)
    }

    func testLiveSelectionAndSourceSwitchPreserveExactTextAndSelection() throws {
        let source = "# Café 🧭\r\n\r\n**bold** and _italic_ ~~old~~ [Guide](a.md)\r\nEdit"
        let view = editor(source)
        let style = MarkdownWritingStyle()
        let edit = (source as NSString).range(of: "Edit")
        let bold = (source as NSString).range(of: "bold")
        view.setSelectedRange(edit)
        style.apply(to: view, selection: edit, live: true, textSize: .standard)
        XCTAssertEqual(try attribute(.foregroundColor, "#", in: view) as NSColor, .clear)
        XCTAssertEqual(try attribute(.foregroundColor, "**", in: view) as NSColor, .clear)
        XCTAssertEqual(try attribute(.foregroundColor, "a.md", in: view) as NSColor, .clear)
        XCTAssertEqual(try attribute(.foregroundColor, "Guide", in: view) as NSColor, .linkColor)
        let body: NSFont = try attribute(.font, "Edit", in: view)
        XCTAssertGreaterThan((try attribute(.font, "Café", in: view) as NSFont).pointSize, body.pointSize)
        XCTAssertTrue(NSFontManager.shared.traits(of: try attribute(.font, "bold", in: view)).contains(.boldFontMask))
        XCTAssertTrue(
            NSFontManager.shared.traits(of: try attribute(.font, "italic", in: view)).contains(.italicFontMask))
        XCTAssertEqual(try attribute(.strikethroughStyle, "old~~", in: view) as Int, NSUnderlineStyle.single.rawValue)
        XCTAssertEqual(view.selectedRange(), edit)
        view.setSelectedRange(bold)
        style.apply(to: view, selection: bold, live: true, textSize: .standard)
        XCTAssertNotEqual(try attribute(.foregroundColor, "**", in: view) as NSColor, .clear)
        style.apply(to: view, selection: bold, live: false, textSize: .large)
        XCTAssertTrue((try attribute(.font, "Café", in: view) as NSFont).isFixedPitch)
        XCTAssertNotEqual(try attribute(.foregroundColor, "#", in: view) as NSColor, .clear)
        XCTAssertEqual(view.selectedRange(), bold)
        XCTAssertEqual(Array(view.string.utf8), Array(source.utf8))
    }

    func testEditingFrontMatterDelimiterRedrawsFollowingLinesWithTheNewFont() throws {
        let view = editor("---\ntitle: Atlas rollout\nrelease: 2.4\n---\n\n# Atlas")
        let style = MarkdownWritingStyle()
        let layout = try XCTUnwrap(view.layoutManager)
        func titleGlyphs() -> [NSGlyph] {
            let title = (view.string as NSString).range(of: "title: Atlas rollout")
            layout.ensureLayout(forCharacterRange: title)
            let glyphs = layout.glyphRange(forCharacterRange: title, actualCharacterRange: nil)
            return (glyphs.location..<glyphs.upperBound).map { layout.glyph(at: $0) }
        }
        style.apply(to: view, selection: NSRange(), live: true, textSize: .standard)
        XCTAssertFalse(titleGlyphs().isEmpty)
        XCTAssertTrue((try attribute(.font, "title", in: view) as NSFont).isFixedPitch)
        view.insertText("Revised ", replacementRange: NSRange(2..<2))
        style.apply(to: view, selection: view.selectedRange(), live: true, textSize: .standard)
        XCTAssertFalse((try attribute(.font, "title", in: view) as NSFont).isFixedPitch)
        let immediately = titleGlyphs()
        layout.invalidateGlyphs(
            forCharacterRange: NSRange(0..<view.string.utf16.count), changeInLength: 0, actualCharacterRange: nil)
        XCTAssertEqual(immediately, titleGlyphs())
    }

    func testSetextTitleAndUnderlineReparseTogether() throws {
        for marker in ["===", "--"] {
            let view = editor("Intro\r\n\r\nTitle\r\nSubtitle\r\n\(marker)\r\n\r\nBody")
            let text = try XCTUnwrap(view.textStorage)
            let style = MarkdownWritingStyle()
            func check(_ heading: Bool) throws {
                style.apply(to: view, selection: NSRange(), live: true, textSize: .standard)
                let body: NSFont = try attribute(.font, "Body", in: view)
                for token in ["Title", "Subtitle"] {
                    let font: NSFont = try attribute(.font, token, in: view)
                    XCTAssertEqual(font.pointSize > body.pointSize, heading, token)
                }
            }
            try check(true)
            text.replaceCharacters(in: text.mutableString.range(of: "Title"), with: "New Title")
            try check(true)
            let underline = text.mutableString.range(of: marker)
            text.replaceCharacters(in: underline, with: "")
            try check(false)
            text.replaceCharacters(in: NSRange(location: underline.location, length: 0), with: marker)
            try check(true)
        }
    }

    func testCaretAtEndAndLiteralMarkdownInCodeAndProperties() throws {
        let source = [
            "---", "title: '**metadata**'", "---", "# Heading", "",
            #"\*escaped\* and `**example**`"#, "", "```swift", "let name = \"**sample**\"", "```", "Last",
        ].joined(separator: "\n")
        let view = editor(source)
        let style = MarkdownWritingStyle()
        let caret = NSRange(location: source.utf16.count, length: 0)
        style.apply(to: view, selection: caret, live: true, textSize: .standard)
        XCTAssertEqual(try attribute(.foregroundColor, "#", in: view) as NSColor, .clear)
        for token in ["**metadata", #"\*escaped"#, "**example", "**sample"] {
            XCTAssertNotEqual(try attribute(.foregroundColor, token, in: view) as NSColor, .clear)
            XCTAssertFalse(
                NSFontManager.shared.traits(of: try attribute(.font, token, in: view)).contains(.boldFontMask))
        }
        XCTAssertTrue((try attribute(.font, "let", in: view) as NSFont).isFixedPitch)
        XCTAssertNotEqual(try attribute(.foregroundColor, "let", in: view) as NSColor, .labelColor)
        XCTAssertEqual(view.string, source)
    }

    func testTaskAndQuoteStylesRespondToSameLengthAndStructuralEdits() throws {
        let view = editor("- [x] Done\n> Quoted\n- More\nLast")
        let text = try XCTUnwrap(view.textStorage)
        let style = MarkdownWritingStyle()
        func refresh() {
            style.apply(to: view, selection: NSRange(location: text.length, length: 0), live: true, textSize: .large)
        }
        refresh()
        XCTAssertEqual(try attribute(.strikethroughStyle, "Done", in: view) as Int, NSUnderlineStyle.single.rawValue)
        XCTAssertGreaterThan((try attribute(.paragraphStyle, "Quoted", in: view) as NSParagraphStyle).headIndent, 0)
        XCTAssertGreaterThan((try attribute(.paragraphStyle, "More", in: view) as NSParagraphStyle).headIndent, 0)
        text.replaceCharacters(in: text.mutableString.range(of: "x"), with: " ")
        refresh()
        XCTAssertNil(
            text.attribute(.strikethroughStyle, at: text.mutableString.range(of: "Done").location, effectiveRange: nil))
        text.replaceCharacters(in: NSRange(), with: "```\n")
        refresh()
        XCTAssertTrue((try attribute(.font, "Quoted", in: view) as NSFont).isFixedPitch)
        text.replaceCharacters(in: NSRange(0..<4), with: "")
        refresh()
        XCTAssertFalse((try attribute(.font, "Quoted", in: view) as NSFont).isFixedPitch)
    }
}
