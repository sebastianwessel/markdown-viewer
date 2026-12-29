import AppKit
import XCTest

@testable import ReaderRendering

final class MarkdownFeatureTests: XCTestCase {
    @MainActor
    func testTasksKeepLiteralMarkersAndSourceSelections() throws {
        let source = #"""
            - [ ] **Open** the map
              - [x] x
            - [X] 🦊 done
            - \[x] escaped
            - `[x]` literal
            - [x](https://example.org) link
            - [x]word
            - [x]**word**

            1. [ ] Ordinal

            A paragraph with [x] inside.

            ```text
            - [x] code
            ```
            """#
        let doc = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
        let text = doc.text.string
        XCTAssertTrue(text.contains("☐\tOpen the map\n☑\tx\n☑\t🦊 done"))
        XCTAssertTrue(text.contains("•\t[x] escaped\n•\t[x] literal\n•\tx link\n•\t[x]word\n•\t[x]word"))
        XCTAssertTrue(text.contains("1. ☐\tOrdinal"))
        XCTAssertTrue(text.contains("A paragraph with [x] inside."))
        XCTAssertTrue(text.contains("- [x] code"))

        let selected = doc.text.mutableString.range(of: "☑\tx")
        let x = NSRange(location: NSMaxRange(selected) - 1, length: 1)
        XCTAssertEqual(doc.sourceRange(for: x)?.location, NSMaxRange((source as NSString).range(of: "[x] x")) - 1)
        let emoji = doc.text.mutableString.range(of: "🦊 done")
        XCTAssertEqual(doc.sourceRange(for: emoji), (source as NSString).range(of: "🦊 done"))
    }

    @MainActor
    func testTaskMarkerTakesPriorityOverReferenceWithTheSameLabel() throws {
        let source = "- [X] Done\n- [x](https://example.net) actual link\n\n[x]: https://example.org"
        let doc = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
        XCTAssertEqual(doc.text.string, "☑\tDone\n•\tx actual link\n")
        let done = doc.text.mutableString.range(of: "Done")
        XCTAssertEqual(doc.sourceRange(for: done), (source as NSString).range(of: "Done"))
        let link = doc.text.mutableString.range(of: "x actual link").location
        XCTAssertEqual(
            (doc.text.attribute(.link, at: link, effectiveRange: nil) as? URL)?.absoluteString, "https://example.net")
    }

    @MainActor
    func testCodeThroughReaderKeepsTokensAndLiteralTextSelectable() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        let source = #"""
            ```Swift title="Example"
            let name = "🦊 // string"
            // let count = 5
            let count = 12
            ```

            ```json
            {"name": "value", "ready": true}
            ```

            ```unrecognized
            let fallback = "plain"
            ```

            ~~Deleted~~\
            New line

            ---

            Tail
            """#
        try source.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let view = ReaderView()
        try view.openDocument(at: url)
        let text = view.textView.attributedString()
        let string = text.string as NSString
        func color(_ phrase: String, offset: Int = 0) throws -> NSColor {
            let location = string.range(of: phrase).location
            XCTAssertNotEqual(location, NSNotFound)
            return try XCTUnwrap(
                location == NSNotFound
                    ? nil : text.attribute(.foregroundColor, at: location + offset, effectiveRange: nil) as? NSColor)
        }
        let name = try color("name =")
        let keyword = try color("let name")
        let literal = try color("🦊")
        let comment = try color("// let")
        let number = try color("12")
        XCTAssertEqual(Set([name, keyword, literal, comment, number]).count, 5)
        XCTAssertEqual(try color("// string"), literal)
        XCTAssertEqual(try color("// let", offset: 3), comment)
        XCTAssertEqual(try color("let fallback"), try color("plain"))
        XCTAssertNotEqual(try color(#""name":"#), try color("value"))
        let selection = string.range(of: "🦊 // string")
        view.textView.setSelectedRange(selection)
        XCTAssertEqual(
            view.sourceRange(for: view.textView.selectedRange()), (source as NSString).range(of: "🦊 // string"))
        XCTAssertTrue(text.string.contains("Deleted\nNew line\n⸻\nTail"))
        XCTAssertNotNil(
            text.attribute(.strikethroughStyle, at: string.range(of: "Deleted").location, effectiveRange: nil))

        for token in [keyword, literal, comment, number] {
            var resolved: [NSColor] = []
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                    if let rgb = token.usingColorSpace(.sRGB) { resolved.append(rgb) }
                }
            }
            XCTAssertEqual(Set(resolved).count, 2)
        }
    }

    @MainActor
    func testCodeSelectionsUseBodyLinesAndOriginalLineEndings() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: url) }
        let view = ReaderView()
        for newline in ["\n", "\r\n"] {
            let source = [
                "```swift", "swift", "```", "", "~~~unknown", "this is 🦅", "~~~", "",
                "> ```swift", "> let cat = \"🐈\"", "> // ➡️", "> ```", "",
                "- Code", "", "  ```", "  first", "  second", "  ```",
            ].joined(separator: newline)
            try source.write(to: url, atomically: true, encoding: .utf8)
            try view.openDocument(at: url)
            let text = view.textView.string as NSString
            let raw = source as NSString
            for (visible, expected) in [
                ("this is 🦅", "this is 🦅"), ("🐈\"\n// ➡️", "🐈\"" + newline + "> // ➡️"),
                ("first\nsecond", "first" + newline + "  second"),
            ] {
                let selection = text.range(of: visible)
                XCTAssertNotEqual(selection.location, NSNotFound)
                XCTAssertEqual(view.sourceRange(for: selection), raw.range(of: expected))
            }
            let word = text.range(of: "swift")
            XCTAssertEqual(view.sourceRange(for: word), NSRange(location: 8 + (newline as NSString).length, length: 5))
            let fullLine = text.range(of: "this is 🦅\n")
            XCTAssertEqual(view.sourceRange(for: fullLine), raw.range(of: "this is 🦅" + newline))
        }
    }

    @MainActor
    func testSupportedLanguageGrammarsAndAliases() throws {
        let cases = [
            ("typescript", "interface"), ("jsx", "const"), ("py", "def"), ("sh", "export"),
            ("sql", "SELECT"), ("c", "int"), ("c++", "constexpr"), ("java", "public"),
            ("rs", "fn"), ("golang", "func"), ("yml", "field: value"), ("xml", "<item/>"),
        ]
        for (language, sample) in cases {
            let doc = try MarkdownDocument(
                source: "```\(language)\n\(sample)\n```", directory: FileManager.default.temporaryDirectory)
            let ink = doc.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            XCTAssertNotEqual(ink, .labelColor, language)
        }
    }
}
