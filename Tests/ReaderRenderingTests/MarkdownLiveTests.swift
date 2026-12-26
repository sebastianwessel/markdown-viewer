import AppKit
import XCTest

@testable import ReaderRendering

@MainActor
final class MarkdownLiveTests: XCTestCase {
    private func editor(_ source: String) -> NSTextView {
        _ = NSApplication.shared
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 660, height: 480))
        view.isRichText = false
        view.string = source
        return view
    }

    func testLiveMatchesReaderWhileEditingFormattedText() throws {
        let source = "## Café 🧭\n\n**bold** and _italic_ ~~gone~~ [Guide](a.md)\n\n> Quoted"
        let view = editor(source)
        let style = MarkdownWritingStyle()
        let text = try XCTUnwrap(view.textStorage)
        let reader = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
        for token in ["Café", "bold", "italic", "gone", "Guide", "Quoted"] {
            let position = text.mutableString.range(of: token).location
            let rendered = reader.text.mutableString.range(of: token).location
            let caret = NSRange(location: position + 1, length: 0)
            view.setSelectedRange(caret)
            style.apply(to: view, selection: caret, live: true, textSize: .standard)
            let live = text.attributes(at: position, effectiveRange: nil)
            let final = reader.text.attributes(at: rendered, effectiveRange: nil)
            for key: NSAttributedString.Key in [.font, .foregroundColor, .strikethroughStyle, .underlineStyle] {
                XCTAssertEqual(live[key] as? NSObject, final[key] as? NSObject, token)
            }
            let paragraph = try XCTUnwrap(live[.paragraphStyle] as? NSParagraphStyle)
            let reference = try XCTUnwrap(final[.paragraphStyle] as? NSParagraphStyle)
            XCTAssertEqual(paragraph.minimumLineHeight, reference.minimumLineHeight, token)
            XCTAssertEqual(paragraph.headIndent, reference.headIndent, token)
            XCTAssertEqual(view.selectedRange(), caret)
            for marker in ["##", "**", "_", "~~", "a.md", ">"] {
                let index = text.mutableString.range(of: marker).location
                XCTAssertEqual(
                    text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor, .clear, marker)
            }
        }
        XCTAssertEqual(view.string, source)
    }

    func testRevealOnlySyntaxBeingEditedAndKeepTrailingSpaceVisible() throws {
        let view = editor("**Hello** [Guide](path.md) ")
        let style = MarkdownWritingStyle()
        let text = try XCTUnwrap(view.textStorage)
        let path = text.mutableString.range(of: "path.md")
        func move(_ location: Int) {
            view.setSelectedRange(NSRange(location: location, length: 0))
            style.apply(to: view, selection: view.selectedRange(), live: true, textSize: .standard)
        }
        func color(_ index: Int) -> NSColor? {
            text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
        }
        move(path.location + 2)
        XCTAssertNotEqual(color(path.location), .clear)
        XCTAssertEqual(color(0), .clear)
        move(text.length)
        XCTAssertEqual(color(path.location), .clear)
        XCTAssertNotEqual(color(text.length - 1), .clear)
        move(1)
        XCTAssertNotEqual(color(0), .clear)
        XCTAssertEqual(color(path.location), .clear)
        move(2)
        XCTAssertEqual(color(0), .clear)
        let visible = try XCTUnwrap(text.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(try XCTUnwrap(view.typingAttributes[.font] as? NSFont).pointSize, visible.pointSize)
    }

    func testAutoPairStaysFormattedAcrossSpacesAndRestoresLiteralSource() throws {
        let view = editor("****")
        let style = MarkdownWritingStyle()
        let text = try XCTUnwrap(view.textStorage)
        func refresh() {
            let caret = NSRange(location: text.length - 2, length: 0)
            view.setSelectedRange(caret)
            style.apply(
                to: view, selection: caret, live: true, textSize: .standard,
                pendingClosingMarker: NSRange(location: caret.location, length: 2))
        }
        refresh()
        XCTAssertTrue(
            NSFontManager.shared.traits(of: try XCTUnwrap(view.typingAttributes[.font] as? NSFont)).contains(
                .boldFontMask))
        XCTAssertEqual(text.attribute(.foregroundColor, at: 2, effectiveRange: nil) as? NSColor, .clear)
        for word in ["Café", " ", "🍎", " "] {
            text.replaceCharacters(in: view.selectedRange(), with: word)
            refresh()
            let face = try XCTUnwrap(text.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)
            XCTAssertTrue(NSFontManager.shared.traits(of: face).contains(.boldFontMask))
            XCTAssertEqual(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .clear)
        }
        view.setSelectedRange(NSRange(location: text.length, length: 0))
        style.apply(to: view, selection: view.selectedRange(), live: true, textSize: .standard)
        XCTAssertNotEqual(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .clear)
        XCTAssertEqual(view.string, "**Café 🍎 **")
    }

    func testEmptyStrikePairDoesNotTurnTheDocumentIntoCode() throws {
        let view = editor("~~~~\n\n# Heading")
        let text = try XCTUnwrap(view.textStorage)
        let style = MarkdownWritingStyle()
        style.apply(
            to: view, selection: NSRange(location: 2, length: 0), live: true, textSize: .standard,
            pendingClosingMarker: NSRange(location: 2, length: 2))
        let index = text.mutableString.range(of: "Heading").location
        XCTAssertEqual((text.attribute(.font, at: index, effectiveRange: nil) as? NSFont)?.pointSize, 32)
        style.apply(to: view, selection: NSRange(location: text.length, length: 0), live: true, textSize: .standard)
        XCTAssertTrue(try XCTUnwrap(text.attribute(.font, at: index, effectiveRange: nil) as? NSFont).isFixedPitch)
    }

    func testCaretStaysFullHeightAtCollapsedMarkers() throws {
        let view = editor("**Hello** 🧭")
        let host = NSWindow(contentRect: view.frame, styleMask: .titled, backing: .buffered, defer: false)
        host.contentView = view
        XCTAssertTrue(host.makeFirstResponder(view))
        let style = MarkdownWritingStyle()
        for index in [0, 2, 4, 7, 9] {
            let caret = NSRange(location: index, length: 0)
            view.setSelectedRange(caret)
            style.apply(to: view, selection: caret, live: true, textSize: .standard)
            let rect = view.firstRect(forCharacterRange: caret, actualRange: nil)
            let insideWord = view.firstRect(forCharacterRange: NSRange(location: 4, length: 0), actualRange: nil)
            XCTAssertFalse(insideWord.height.isZero)
            XCTAssertGreaterThanOrEqual(rect.height, insideWord.height, "Caret at UTF-16 offset \(index)")
        }
    }
}

extension MarkdownLiveTests {
    func testLinkTargetIsVisibleOnHoverWithoutStealingTextSelection() throws {
        let source = #"[Guide](doc(v2).md "Setup")"#
        let view = editor(source)
        let style = MarkdownWritingStyle()
        let text = try XCTUnwrap(view.textStorage)
        for live in [true, false] {
            style.apply(to: view, selection: NSRange(location: 2, length: 0), live: live, textSize: .standard)
            let attributes = text.attributes(at: 2, effectiveRange: nil)
            XCTAssertEqual(attributes[.toolTip] as? String, "doc(v2).md")
            XCTAssertNil(attributes[.link])
            XCTAssertEqual(view.string, source)
        }
    }
}
