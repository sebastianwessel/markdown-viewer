import AppKit
import XCTest

@testable import ReaderRendering

@MainActor
final class CodeChangeContrastTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/sample/Guide.md")
    private let previous = "```swift\nlet count = 1 // previous value\n```"
    private let current = "```swift\nlet count = 2 // updated value\n```"

    func testSplitCodeChangesKeepSyntaxLegibleInBothThemes() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        for raw in [false, true] {
            for otherRaw in [false, true] {
                for isCurrent in [false, true] {
                    try reader.showComparedSnapshot(
                        isCurrent ? current : previous, at: url,
                        against: isCurrent ? previous : current, otherURL: url,
                        isCurrent: isCurrent, raw: raw, otherRaw: otherRaw)
                    let text = try XCTUnwrap(reader.textView.textStorage)
                    let edit = isCurrent ? "updated" : "previous"
                    for token in ["let", edit, isCurrent ? "2" : "1"] {
                        let attrs = try checkContrast(of: token, in: text, raw: raw)
                        XCTAssertEqual(attrs[ReaderChangeMark.codeTint] != nil, !raw)
                        XCTAssertEqual(attrs[.underlineStyle] != nil, token != "let")
                        if token != "let" {
                            XCTAssertNotNil(attrs[.underlineColor])
                            XCTAssertNotNil(attrs[.backgroundColor])
                        }
                    }
                }
            }
        }
    }

    func testInlineCodeChangesKeepSyntaxAndRevisionCuesInBothThemes() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        for raw in [false, true] {
            if raw {
                try reader.showRawComparison(current, at: url, comparedWith: previous)
            } else {
                try reader.showDocument(current, at: url, comparedWith: previous)
            }
            let text = try XCTUnwrap(reader.textView.textStorage)
            for token in ["previous", "updated"] {
                let attrs = try checkContrast(of: token, in: text, raw: raw)
                XCTAssertNotNil(attrs[token == "previous" ? .strikethroughStyle : .underlineStyle])
                XCTAssertNotNil(attrs[.backgroundColor])
                XCTAssertNil(attrs[ReaderChangeMark.codeTint])
            }
        }
    }

    private func checkContrast(of token: String, in text: NSTextStorage, raw: Bool) throws
        -> [NSAttributedString.Key: Any]
    {
        let index = try XCTUnwrap(text.string.range(of: token)?.lowerBound.utf16Offset(in: text.string), token)
        let attrs = text.attributes(at: index, effectiveRange: nil)
        let ink = try XCTUnwrap(attrs[.foregroundColor] as? NSColor)
        XCTAssertNotEqual(ink, .labelColor)
        let base = raw ? NSColor.textBackgroundColor : ReaderTextStyle.codeBackground
        let overlays = [ReaderChangeMark.codeTint, .backgroundColor].compactMap { attrs[$0] as? NSColor }
        let surface = NSColor(name: nil) { _ in
            overlays.reduce(base) { under, overlay in
                let bg = under.usingColorSpace(.sRGB)!
                let fg = overlay.usingColorSpace(.sRGB)!
                let alpha = fg.alphaComponent
                return NSColor(
                    srgbRed: bg.redComponent * (1 - alpha) + fg.redComponent * alpha,
                    green: bg.greenComponent * (1 - alpha) + fg.greenComponent * alpha,
                    blue: bg.blueComponent * (1 - alpha) + fg.blueComponent * alpha, alpha: 1)
            }
        }
        try assertContrast(ink, on: surface)
        return attrs
    }
}
