import AppKit
import XCTest

@testable import ReaderRendering

@MainActor
final class RawInlineStyleTests: XCTestCase {
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("Notes.md")

    private func traits(_ token: String, in text: NSAttributedString) throws -> NSFontTraitMask {
        let start = (text.string as NSString).range(of: token).location
        let index = try XCTUnwrap(start == NSNotFound ? nil : start, token)
        let font = try XCTUnwrap(text.attribute(.font, at: index, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(font.isFixedPitch, token)
        return NSFontManager.shared.traits(of: font).intersection([.boldFontMask, .italicFontMask])
    }

    func testInlineStylesLeaveLiteralDelimitersCodeAndOffsetsIntact() throws {
        _ = NSApplication.shared
        let source = [
            "---", "title: '**metadata**'", "---", "# A *heading*", "",
            "🧭 **us–east** to __west__, _alone_ and **heavy *nested* text**",
            "~~retired~~ <u>underlined</u> [Read me](guide.md) `**sample**`",
            #"\*escaped\* and snake_case_names"#, "", "```bash", "# **example** <u>literal</u>", "```",
        ].joined(separator: "\r\n")
        let view = ReaderView()
        try view.showRawMarkdown(source, at: url)
        let text = try XCTUnwrap(view.textView.textStorage)
        for size in [ReaderTextSize.standard, .large] {
            view.textSize = size
            XCTAssertEqual(Array(text.string.utf8), Array(source.utf8))
            XCTAssertEqual(try traits("us–east", in: text), .boldFontMask)
            XCTAssertEqual(try traits("west", in: text), .boldFontMask)
            XCTAssertEqual(try traits("alone", in: text), .italicFontMask)
            XCTAssertEqual(try traits("nested", in: text), [.boldFontMask, .italicFontMask])
            XCTAssertTrue(try traits("heading", in: text).contains(.italicFontMask))
            for token in ["**us", "metadata", "sample", "escaped", "case", "example"] {
                XCTAssertTrue(try traits(token, in: text).isEmpty, token)
            }
            func attribute(_ key: NSAttributedString.Key, _ token: String) throws -> Any? {
                let start = (source as NSString).range(of: token).location
                let index = try XCTUnwrap(start == NSNotFound ? nil : start, token)
                return text.attribute(key, at: index, effectiveRange: nil)
            }
            XCTAssertNotNil(try attribute(.strikethroughStyle, "retired"))
            XCTAssertNil(try attribute(.strikethroughStyle, "~~"))
            XCTAssertNotNil(try attribute(.underlineStyle, "underlined"))
            XCTAssertNil(try attribute(.underlineStyle, "<u>"))
            XCTAssertNil(try attribute(.underlineStyle, "literal"))
            XCTAssertNotNil(try attribute(.underlineStyle, "Read me"))
            XCTAssertNil(try attribute(.link, "Read me"))
            XCTAssertNil(try attribute(.underlineStyle, "guide.md"))
            let selection = (source as NSString).range(of: "**us–east** to __west__")
            XCTAssertEqual(view.sourceRange(for: selection), selection)
        }
    }

    func testRawComparisonCombinesInlineEmphasisWithIndependentChangeMarks() throws {
        _ = NSApplication.shared
        let view = ReaderView()
        let old = "Deploy to **Denver**."
        let new = "Deploy to **Paris**."
        let text = try XCTUnwrap(view.textView.textStorage)
        try view.showComparedSnapshot(new, at: url, against: old, otherURL: url, isCurrent: true, raw: true)
        XCTAssertEqual(text.string, new)
        XCTAssertEqual(try traits("Paris", in: text), .boldFontMask)
        try view.showRawComparison(new, at: url, comparedWith: old)
        let removed = text.mutableString.range(of: "Denver")
        let added = text.mutableString.range(of: "Paris")
        XCTAssertEqual(try traits("Denver", in: text), .boldFontMask)
        XCTAssertEqual(try traits("Paris", in: text), .boldFontMask)
        XCTAssertNotNil(text.attribute(.strikethroughStyle, at: removed.location, effectiveRange: nil))
        XCTAssertNotNil(text.attribute(.underlineStyle, at: added.location, effectiveRange: nil))
        XCTAssertNil(view.sourceRange(for: removed))
        XCTAssertEqual(view.sourceRange(for: added), (new as NSString).range(of: "Paris"))
    }
}
