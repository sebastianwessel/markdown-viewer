import AppKit
import XCTest
@testable import ReaderRendering

final class MarkdownDocumentTests: XCTestCase {
    @MainActor
    func testContinuationSelectionsSurviveListAndQuoteIndentChanges() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        reader.frame = NSRect(x: 0, y: 0, width: 380, height: 500)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("orchard.md")
        for newline in ["\n", "\r\n"] {
            let source = """
                - [ ] Mark the crates
                - Count ripe pears
                Reserve three for tasting.
                  Keep **two** cold.

                103. North field
                🐝 Check the [hives](bees.md) today.
                 **Repeat** after rain.

                > Close the gate
                Walk back.
                > Leave a note.

                - Harvest
                  - Inventory
                `A34` is ready.
                    Recheck bins.
                """.replacingOccurrences(of: "\n", with: newline)
            try reader.showDocument(source, at: file)
            reader.layoutSubtreeIfNeeded()
            let text = reader.textView.string as NSString
            for phrase in [
                "Count ripe pears", "Reserve three for tasting.", "Reserve", "Keep", "two", "cold.",
                "🐝 Check", "hives", "today.", "Repeat", "after rain.", "Walk back.", "Leave a note.",
                "A34", "is ready.", "Recheck bins.",
            ] {
                let selected = text.range(of: phrase)
                let raw = (source as NSString).range(of: phrase)
                XCTAssertNotEqual(selected.location, NSNotFound, phrase)
                reader.textView.setSelectedRange(selected)
                XCTAssertEqual(reader.sourceRange(for: reader.textView.selectedRange()), raw, phrase)
                XCTAssertEqual(reader.displayRange(forSourceRange: raw), selected, phrase)
            }
        }
    }

    @MainActor
    func testNativeSelectionMapsAcrossUnicodeAndFormatting() throws {
        let source = "# Review\n\nBefore 🦊 **listen** [carefully](https://example.com) now."
        let doc = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
        let selection = doc.text.mutableString.range(of: "🦊 listen carefully")
        let mapped = try XCTUnwrap(doc.sourceRange(for: selection))
        XCTAssertEqual((source as NSString).substring(with: mapped), "🦊 **listen** [carefully")
        let interior = doc.text.mutableString.range(of: "iste")
        XCTAssertEqual(doc.sourceRange(for: interior), (source as NSString).range(of: "iste"))
        XCTAssertNil(doc.sourceRange(for: NSRange(location: NSNotFound, length: 1)))
    }

    @MainActor
    func testOutlineUsesImageDescriptionsWhileNavigationTargetsTheAttachment() throws {
        let doc = try MarkdownDocument(source: "# ![Trail](https://example.org/map.png) guide",
                                       directory: FileManager.default.temporaryDirectory)
        XCTAssertEqual(doc.headings.map(\.title), ["Trail guide"])
        let range = try XCTUnwrap(doc.destinations["trail-guide"])
        XCTAssertEqual(doc.text.attributedSubstring(from: range).string, "\u{fffc} guide")
    }

    @MainActor
    func testNativeTableAndDuplicateHeadings() throws {
        let doc = try MarkdownDocument(source: "# Trail\n## **Map**\n## Map\n\n| Tile | Label |\n| --- | --- |\n| A | B |",
                                       directory: FileManager.default.temporaryDirectory)
        XCTAssertEqual(doc.headings.map(\.id), ["trail", "map", "map-1"])
        let textView = NSTextView(usingTextLayoutManager: true)
        textView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        textView.textStorage?.setAttributedString(doc.text)
        let layout = try XCTUnwrap(textView.textLayoutManager)
        let content = try XCTUnwrap(layout.textContentManager)
        layout.ensureLayout(for: content.documentRange)
        func rect(of word: String, last: Bool = false) throws -> CGRect {
            let range = doc.text.mutableString.range(of: word, options: last ? .backwards : [])
            let start = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: range.location))
            let end = try XCTUnwrap(content.location(start, offsetBy: range.length))
            let textRange = try XCTUnwrap(NSTextRange(location: start, end: end))
            var result: CGRect?
            layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
                result = frame
                return false
            }
            return try XCTUnwrap(result)
        }
        let first = try rect(of: "Tile"), second = try rect(of: "Label")
        let lowerFirst = try rect(of: "A", last: true), lowerSecond = try rect(of: "B", last: true)
        XCTAssertEqual(first.midY, second.midY, accuracy: 1)
        XCTAssertGreaterThan(second.minX, first.maxX)
        XCTAssertGreaterThan(lowerFirst.minY, first.minY)
        XCTAssertEqual(lowerFirst.minX, first.minX, accuracy: 1)
        XCTAssertEqual(lowerSecond.minX, second.minX, accuracy: 1)
        let selected = doc.text.mutableString.range(of: "Label")
        XCTAssertEqual(doc.sourceRange(for: selected), (doc.source as NSString).range(of: "Label"))
    }
}
