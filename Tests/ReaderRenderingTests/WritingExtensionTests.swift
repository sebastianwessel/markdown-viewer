import AppKit
import XCTest

@testable import ReaderRendering

@MainActor
final class WritingExtensionTests: XCTestCase {
    private let style = MarkdownWritingStyle()
    private func render(_ source: String) throws -> NSTextStorage {
        _ = NSApplication.shared
        let view = NSTextView()
        view.string = source
        style.apply(
            to: view, selection: NSRange(location: source.utf16.count, length: 0), live: true, textSize: .standard)
        return try XCTUnwrap(view.textStorage)
    }

    func testExamplesDoNotBecomeAlertsOrSeparators() throws {
        let sample = """
            ---
            name: Atlas
            ---

            > [!TIP] is an example

            > > [!WARNING]
            > > Nested

            > Ordinary
            > [!NOTE]

            ~~~md
            > [!IMPORTANT]
            ***
            ~~~

            Real title
            -----------

            > [!caution]
            > Wait for **approval**.
            >
            > - Check the time.
            """
        let text = try render(sample)
        for word in ["TIP", "WARNING", "NOTE", "IMPORTANT", "Real title", "name: Atlas"] {
            let index = text.mutableString.range(of: word).location
            XCTAssertNil(text.attribute(MarkdownWritingBlocks.title, at: index, effectiveRange: nil))
        }
        text.enumerateAttribute(MarkdownWritingBlocks.divider, in: NSRange(0..<text.length)) { attr, _, _ in
            XCTAssertNil(attr)
        }
        let index = text.mutableString.range(of: "Check the time").location
        XCTAssertEqual(
            text.attribute(ReaderTextStyle.quoteTint, at: index, effectiveRange: nil) as? NSColor,
            GitHubAlert.caution.color)
        XCTAssertEqual(text.string, sample)
    }

    func testRichHTMLAndMathStayLiteralInsideCode() throws {
        let sample = """
            H<sub>two</sub>O and x<sup>three</sup>. <ins>Changed</ins> and <kbd>Enter</kbd>.
            Price $5 for a ticket and $10 per family. Metric $a_b$.

            `<sup>literal</sup>`

            <details>
            <summary>Policy</summary>

            **Keep** the last index.

            </details>
            """
        let text = try render(sample)
        func attr(_ name: NSAttributedString.Key, _ token: String) -> Any? {
            text.attribute(name, at: text.mutableString.range(of: token).location, effectiveRange: nil)
        }
        XCTAssertLessThan(try XCTUnwrap(attr(.baselineOffset, "two") as? CGFloat), 0)
        XCTAssertGreaterThan(try XCTUnwrap(attr(.baselineOffset, "three") as? CGFloat), 0)
        XCTAssertNil(attr(.baselineOffset, "literal"))
        XCTAssertNotNil(attr(.underlineStyle, "Changed"))
        XCTAssertTrue(try XCTUnwrap(attr(.font, "Enter") as? NSFont).isFixedPitch)
        XCTAssertNotNil(attr(.backgroundColor, "a_b"))
        XCTAssertNil(attr(.backgroundColor, "ticket"))
        XCTAssertTrue(
            NSFontManager.shared.traits(of: try XCTUnwrap(attr(.font, "Policy") as? NSFont)).contains(.boldFontMask))
        XCTAssertEqual(text.string, sample)
    }

    func testRemovingDefinitionRetiresAllFootnotePreviews() throws {
        let view = NSTextView()
        let suffix = "\n\n[^a]: Approved at noon."
        let prefix = "Receipt[^a] and order[^a].\n\nAnother paragraph."
        view.string = prefix + suffix
        let text = try XCTUnwrap(view.textStorage)
        func refresh() { style.apply(to: view, selection: NSRange(), live: true, textSize: .standard) }
        refresh()
        let start = (prefix as NSString).range(of: "[^a]").location
        XCTAssertEqual(text.attribute(.toolTip, at: start, effectiveRange: nil) as? String, "Approved at noon.")
        text.replaceCharacters(in: NSRange(prefix.utf16.count..<text.length), with: "")
        refresh()
        XCTAssertNil(text.attribute(.toolTip, at: start, effectiveRange: nil))
        XCTAssertNil(text.attribute(.baselineOffset, at: start, effectiveRange: nil))
    }
}

extension WritingExtensionTests {
    func testInlineCodeMatchesReadWithoutChangingEscapesOrBackticks() throws {
        let source = "Révision `cost` and `` a`b `` with :rocket:.\n\n| Key |\n| --- |\n| `one\\|two` |"
        let read = try MarkdownDocument(source: source, directory: nil).text
        let live = try render(source)
        for token in ["cost", "a`b", "one", "two"] {
            let before = read.mutableString.range(of: token).location
            let after = live.mutableString.range(of: token).location
            XCTAssertNotEqual(before, NSNotFound)
            guard before != NSNotFound else { continue }
            for key in [NSAttributedString.Key.font, .backgroundColor, .foregroundColor] {
                XCTAssertEqual(
                    read.attribute(key, at: before, effectiveRange: nil) as? NSObject,
                    live.attribute(key, at: after, effectiveRange: nil) as? NSObject, token)
            }
        }
        let padding = live.mutableString.range(of: " a`b ").location
        XCTAssertNil(live.attribute(.backgroundColor, at: padding, effectiveRange: nil))
        XCTAssertEqual(live.attribute(.foregroundColor, at: padding, effectiveRange: nil) as? NSColor, .clear)
        let alias = live.mutableString.range(of: ":rocket:").location
        XCTAssertEqual(
            (live.attribute(MarkdownWritingBlocks.substitution, at: alias, effectiveRange: nil)
                as? NSAttributedString)?.string, "🚀")
        XCTAssertEqual(live.string, source)
    }

    func testFootnoteOrderChangesAndSyntaxBoundaries() throws {
        let view = NSTextView()
        view.string = "One[^north] and two[^south].\n\n\u{60}[^north]\u{60}\n\n[^south]: A\n[^north]: B"
        let text = try XCTUnwrap(view.textStorage)
        func check(_ expected: [String]) {
            style.apply(to: view, selection: NSRange(), live: true, textSize: .standard)
            var seen = [String]()
            text.enumerateAttribute(MarkdownWritingBlocks.substitution, in: NSRange(0..<text.length)) { value, _, _ in
                if let label = value as? NSAttributedString { seen.append(label.string) }
            }
            XCTAssertEqual(seen, expected)
        }
        check(["1", "2"])
        text.replaceCharacters(in: NSRange(), with: "Before[^south].\n\n")
        check(["1", "2", "1"])
        text.replaceCharacters(in: text.mutableString.range(of: "Before[^south].\n\n"), with: "")
        check(["1", "2"])
    }

    func testSetextCommentsAndLinksStayDistinctFromExamples() throws {
        let source = """
            Heading
            =======

            <!-- note -->

            Write to hi@example.org then **continue**.

            - Start
              with `code` and [more](details.md)

            <details open>
            <summary>Fruits &amp; seeds</summary>

            `<!-- literal -->`

            </details>
            """
        let text = try render(source)
        func attr(_ key: NSAttributedString.Key, _ token: String) -> Any? {
            text.attribute(key, at: text.mutableString.range(of: token).location, effectiveRange: nil)
        }
        XCTAssertEqual(attr(.foregroundColor, "===") as? NSColor, .clear)
        XCTAssertEqual(attr(.foregroundColor, "note") as? NSColor, .clear)
        XCTAssertNotEqual(attr(.foregroundColor, "literal") as? NSColor, .clear)
        XCTAssertEqual(attr(.toolTip, "hi@") as? String, "mailto:hi@example.org")
        XCTAssertNotEqual(attr(.foregroundColor, "then") as? NSColor, .clear)
        XCTAssertTrue(try XCTUnwrap(attr(.font, "code") as? NSFont).isFixedPitch)
        XCTAssertEqual(attr(.toolTip, "more") as? String, "details.md")
        XCTAssertEqual((attr(MarkdownWritingBlocks.substitution, "&amp;") as? NSAttributedString)?.string, "&")
        XCTAssertEqual(text.string, source)
    }
}
