import AppKit
import XCTest

@testable import ReaderRendering

@MainActor
final class AssistantHighlightTests: XCTestCase {
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("assistant.md")

    func testDiagramCitationSelectsOnlyTheMatchingGraphicAndSourceStaysLiteral() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        let source = "# Review\n\n```mermaid\nflowchart LR\nA --> B\n```\n\n```mermaid\nflowchart LR\nC --> D\n```\n"
        let quoted = (source as NSString).range(of: "C --> D")
        try reader.showDocument(source, at: url)
        XCTAssertNil(reader.displayRange(forSourceRange: quoted))
        XCTAssertTrue(reader.showAssistantHighlights([quoted], scroll: false))
        XCTAssertEqual(
            reader.focusedAssistantHighlight,
            (reader.textView.string as NSString).range(of: "\u{fffc}", options: .backwards))
        try reader.showDocument(source, at: url, comparedWith: "Removed\n\n" + source)
        XCTAssertTrue(reader.showAssistantHighlights([quoted], scroll: false))
        XCTAssertEqual(
            reader.focusedAssistantHighlight,
            (reader.textView.string as NSString).range(of: "\u{fffc}", options: .backwards))
        try reader.showRawMarkdown(source, at: url)
        XCTAssertTrue(reader.showAssistantHighlights([quoted], scroll: false))
        XCTAssertEqual(reader.focusedAssistantHighlight, quoted)
    }

    func testClipsOnlyTheVerifiedSourceAndPreservesOrdinaryAnchors() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        let source = "# Plan\n\nRead **the trail 🦊** carefully.\n\nSee [map](guide.md).\n\nRead the trail 🦊 again."
        try reader.showDocument(source, at: url)
        let raw = source as NSString
        let text = reader.textView.string as NSString
        let ranges = ["# Plan", "**the trail 🦊**", "[map](guide.md)"].map { raw.range(of: $0) }
        XCTAssertNil(reader.displayRange(forSourceRange: ranges[0]))
        XCTAssertTrue(reader.showAssistantHighlights(ranges, selected: 1, scroll: false))
        XCTAssertEqual(reader.assistantHighlights, ["Plan", "the trail 🦊", "map"].map { text.range(of: $0) })
        XCTAssertEqual(reader.focusedAssistantHighlight, text.range(of: "the trail 🦊"))
        XCTAssertNil(reader.assistantDisplayRange(forSourceRange: raw.range(of: "guide.md")))
        let later = raw.range(of: "the trail 🦊", options: .backwards)
        XCTAssertTrue(reader.showAssistantHighlights([later]))
        XCTAssertEqual(reader.focusedAssistantHighlight, text.range(of: "the trail 🦊", options: .backwards))
        try reader.showRawMarkdown(source, at: url)
        XCTAssertTrue(reader.assistantHighlights.isEmpty)
        XCTAssertTrue(reader.showAssistantHighlights(ranges, scroll: false))
        XCTAssertEqual(reader.assistantHighlights, ranges)
    }

    func testMarkerDrawsAndScrollsWithoutStealingSelectionOrChangingTextStorage() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 270),
            styleMask: [.borderless], backing: .buffered, defer: false)
        defer { withExtendedLifetime(window) {} }
        window.contentView = reader
        let paragraphs = (0..<48).map { "Section \($0) starts here." }.joined(separator: "\n\n")
        try reader.showDocument("# First edition\n\n" + paragraphs, at: url)
        let text = reader.textView
        reader.layoutSubtreeIfNeeded()
        text.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let original = NSAttributedString(attributedString: try XCTUnwrap(text.textStorage))
        let selection = (text.string as NSString).range(of: "First edition")
        text.setSelectedRange(selection)
        reader.setCommentMarkers([ReaderCommentMarker(id: UUID(), range: selection, comment: "Retain this")])
        let distant = (text.string as NSString).range(of: "Section 45")
        XCTAssertTrue(reader.showAssistantHighlights([distant, selection], source: false, scroll: false))
        XCTAssertEqual(reader.contentView.bounds.origin.y, 0)
        XCTAssertTrue(reader.showAssistantHighlights([distant, selection], source: false))
        XCTAssertGreaterThan(reader.contentView.bounds.origin.y, 0)
        reader.layoutSubtreeIfNeeded()
        text.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let ink = try XCTUnwrap(reader.selectionRects(for: distant).first)
        func capture() throws -> Data? {
            let bitmap = try XCTUnwrap(text.bitmapImageRepForCachingDisplay(in: ink))
            text.cacheDisplay(in: ink, to: bitmap)
            return bitmap.representation(using: .png, properties: [:])
        }
        let marked = try capture()
        reader.clearAssistantHighlights()
        XCTAssertNotEqual(try capture(), marked)
        XCTAssertNil(reader.focusedAssistantHighlight)
        XCTAssertEqual(text.selectedRange(), selection)
        XCTAssertEqual(text.textStorage, original)
    }

    func testMalformedOffsetsCannotReachTextKit() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        try reader.showDocument("🦊 trail", at: url)
        let invalid = [
            NSRange(location: -1, length: 1), NSRange(location: 1, length: Int.max),
            NSRange(location: NSNotFound, length: 2), NSRange(location: 1, length: 1),
            NSRange(location: 1, length: 0),
        ]
        for source in [true, false] {
            XCTAssertFalse(reader.showAssistantHighlights(invalid, source: source))
            XCTAssertEqual(reader.assistantHighlights, [])
        }
    }
}
