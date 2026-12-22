import AppKit
import XCTest

@testable import ReaderRendering

@MainActor
final class RawCodeHighlightTests: XCTestCase {
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("Code.md")

    private func ink(_ token: String, in text: NSAttributedString) throws -> NSColor {
        let index = (text.string as NSString).range(of: token).location
        let start = try XCTUnwrap(index == NSNotFound ? nil : index, "Missing token \(token)")
        return try XCTUnwrap(text.attribute(.foregroundColor, at: start, effectiveRange: nil) as? NSColor)
    }

    func testRawParseSkipsMediaBeforeProjectingSourceStyles() throws {
        let source = """
            # ![Map](https://example.org/atlas.png)

            ```mermaid
            graph TD
              A --> B
            ```
            """
        let parsed = try MarkdownDocument(source: source, directory: nil)
        XCTAssertTrue(parsed.downloads.isEmpty)
        XCTAssertTrue(parsed.themedMedia.isEmpty)
        XCTAssertFalse(parsed.text.string.contains("\u{fffc}"))
        XCTAssertTrue(parsed.text.string.contains("A --> B"))
        let raw = try MarkdownDocument(raw: source)
        XCTAssertEqual(raw.headings.map(\.title), ["Map"])
        XCTAssertEqual(raw.text.string, source)
        XCTAssertNotEqual(try ink("# !", in: raw.text), .labelColor)
    }

    func testHighlightedFencesRetainColorsCopyTextAndOffsetsAcrossReviewModes() throws {
        _ = NSApplication.shared
        let snippets = [
            (
                "language-TSX:Example.tsx", "tsx",
                "const card = (name: string) => <span data-label=\"winter 🦊\">{name}</span>;\r\n",
                ["const", "card", "name:", "string", "<span", "data-label", "\"winter"]
            ),
            (
                "{.Bash linenos}", "bash", "export VERSION=\"winter 🦊\"\r\ngit status --short\r\n# note\r\n",
                ["export", "VERSION", "\"winter", "git", "--short", "# note"]
            ),
            (
                "env title=.env", "env", "APP_NAME=\"winter 🦊\"\r\nPORT=8080\r\n# note\r\n",
                ["APP_NAME", "\"winter", "PORT", "# note"]
            ),
        ]
        for (hint, language, code, tokens) in snippets {
            let source = "# Preview 🏔\r\n\r\n```\(hint)\r\n\(code)```"
            let old = source.replacingOccurrences(of: "winter", with: "spring")
            let rendered = try MarkdownDocument(source: source, directory: url.deletingLastPathComponent())
            let block = try XCTUnwrap(rendered.codeBlocks.values.first)
            XCTAssertEqual(block.language, language)
            XCTAssertEqual(Array(block.contents.utf8), Array(code.utf8))
            let palette = try tokens.map { try ink($0, in: rendered.text) }
            XCTAssertFalse(palette.contains(.labelColor), hint)
            XCTAssertGreaterThanOrEqual(Set(palette).count, 3)
            let view = ReaderView()
            let storage = try XCTUnwrap(view.textView.textStorage)
            for raw in [true, false] {
                try view.showComparedSnapshot(
                    source, at: url, against: old, otherURL: url, isCurrent: true,
                    raw: raw, otherRaw: !raw)
                XCTAssertEqual(try tokens.map { try ink($0, in: storage) }, palette)
                if raw { XCTAssertEqual(Array(storage.string.utf8), Array(source.utf8)) }
                let selection = storage.mutableString.range(of: "winter 🦊")
                XCTAssertEqual(view.sourceRange(for: selection), (source as NSString).range(of: "winter 🦊"))
            }
            try view.showRawComparison(source, at: url, comparedWith: old)
            XCTAssertEqual(try tokens.map { try ink($0, in: storage) }, palette)
            XCTAssertEqual(try ink("\"spring", in: storage), try ink("\"winter", in: storage))
            let removed = storage.mutableString.range(of: "spring 🦊")
            XCTAssertNil(view.sourceRange(for: removed))
            XCTAssertNotNil(storage.attribute(ReaderChangeMark.rawCode, at: removed.location, effectiveRange: nil))
            XCTAssertNil(storage.attribute(ReaderTextStyle.codeBlock, at: removed.location, effectiveRange: nil))
            let fence = storage.mutableString.range(of: "```")
            XCTAssertNil(storage.attribute(ReaderChangeMark.rawCode, at: fence.location, effectiveRange: nil))
        }
    }

    func testRawCodeReusesRenderedTokensWithoutFormattingMarkdownOrMetadata() throws {
        let source = [
            "---", "example: |", "  ```swift", "  let metadata = 123", "  ```", "---",
            "# Café 🏔", "", "> ~~~~SWIFT title=Example", "> let value = 42", "> let name = \"🦊\"",
            "> // Note", "> ~~~~", "", "Regular text", "", "```unknown-xyz", "let plain = 321", "```",
        ].joined(separator: "\r\n")
        let document = try MarkdownDocument(
            source: source, directory: url.deletingLastPathComponent(), showsInlineDocumentProperties: false)
        let tokens = ["let value", "42", "\"🦊\"", "// Note"]
        let rendered = try tokens.map { try ink($0, in: document.text) }
        XCTAssertEqual(Set(rendered).count, tokens.count)
        XCTAssertFalse(rendered.contains(.labelColor))
        document.makeRaw()
        XCTAssertEqual(Array(document.text.string.utf8), Array(source.utf8))
        XCTAssertEqual(try tokens.map { try ink($0, in: document.text) }, rendered)
        XCTAssertEqual(document.headings.map(\.title), ["Café 🏔"])
        XCTAssertNotEqual(try ink("# Café", in: document.text), .labelColor)
        for token in ["let metadata", "> let value", "~~~~SWIFT", "Regular text", "let plain"] {
            XCTAssertEqual(try ink(token, in: document.text), .labelColor, token)
        }
        let selection = (source as NSString).range(of: "42\r\n> let name = \"🦊\"")
        XCTAssertEqual(document.sourceRange(for: selection), selection)
        XCTAssertTrue(document.codeBlocks.isEmpty)
    }

    func testInlineAndSplitPreserveWholeBlockLexerContextOnBothRevisions() throws {
        _ = NSApplication.shared
        let old = "# Intro\n\n```swift\n/* note\nold phrase\n*/\nlet count = 41\n```"
        let new = old.replacingOccurrences(of: "old phrase", with: "new phrase").replacingOccurrences(
            of: "41", with: "42")
        let view = ReaderView()
        try view.showRawMarkdown(old, at: url)
        let storage = try XCTUnwrap(view.textView.textStorage)
        let comment = try ink("/* note", in: storage)
        let number = try ink("41", in: storage)
        XCTAssertNotEqual(comment, .labelColor)
        XCTAssertNotEqual(number, .labelColor)
        XCTAssertNotEqual(comment, number)
        for current in [true, false] {
            for raw in [true, false] {
                try view.showComparedSnapshot(
                    current ? new : old, at: url,
                    against: current ? old : new, otherURL: url, isCurrent: current, raw: raw, otherRaw: !raw)
                XCTAssertEqual(try ink(current ? "new phrase" : "old phrase", in: storage), comment)
                XCTAssertEqual(try ink(current ? "42" : "41", in: storage), number)
            }
        }
        try view.showRawComparison(new, at: url, comparedWith: old)
        for token in ["old phrase", "new phrase"] { XCTAssertEqual(try ink(token, in: storage), comment) }
        for token in ["41", "42"] { XCTAssertEqual(try ink(token, in: storage), number) }
        let removed = storage.mutableString.range(of: "41")
        let added = storage.mutableString.range(of: "42")
        XCTAssertNotNil(storage.attribute(.strikethroughStyle, at: removed.location, effectiveRange: nil))
        XCTAssertNotNil(storage.attribute(.underlineStyle, at: added.location, effectiveRange: nil))
        XCTAssertNil(view.sourceRange(for: removed))
        XCTAssertEqual(view.sourceRange(for: added), (new as NSString).range(of: "42"))
    }
}
