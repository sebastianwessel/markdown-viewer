import AppKit
import XCTest

@testable import ReaderRendering

@MainActor
final class ReviewDiffRenderingTests: XCTestCase {
    let url = URL(fileURLWithPath: "/sample/Guide.md")

    private func reader() -> (NSWindow, ReaderView) {
        _ = NSApplication.shared
        let view = ReaderView()
        view.showsInlineDocumentProperties = false
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 345, height: 410),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.selectionActions = {
            ReaderSelectionActions(commentTitle: "Comment", highlightTitle: "Highlight", comment: {}, highlight: {})
        }
        return (window, view)
    }

    private func capture(_ view: ReaderView) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let text = view.textView
        text.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let bitmap = try XCTUnwrap(text.bitmapImageRepForCachingDisplay(in: text.visibleRect))
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            text.cacheDisplay(in: text.visibleRect, to: bitmap)
        }
        return bitmap
    }

    func testSplitMarkersAndHighlightsDoNotMoveChangesOrEraseCodeTints() throws {
        let old = "# Setup\n\n```swift\nlet name = \"🦊\"\nlet count = 2\nprint(name)\n```"
        let new = old.replacingOccurrences(of: "count = 2", with: "count = 3")
        let (window, view) = reader()
        defer { window.close() }
        for current in [true, false] {
            for raw in [false, true] {
                let source = current ? new : old
                let changes = try view.showComparedSnapshot(
                    source, at: url, against: current ? old : new,
                    otherURL: url, isCurrent: current, raw: raw)
                let host = try XCTUnwrap(view.textView as? MediaTextView)
                let ranges = changes.map(\.range)
                let selection = (host.string as NSString).range(of: current ? "count = 3" : "count = 2")
                let marker = ReaderCommentMarker(id: UUID(), range: selection, comment: "Confirm the count")
                let original = NSAttributedString(attributedString: try XCTUnwrap(host.textStorage))
                let width = host.textContainerInset.width
                for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                    window.appearance = NSAppearance(named: appearance)
                    let clean = try capture(view)
                    let anchors = view.verticalSpans(for: ranges)
                    let bars = host.changeMarkSegments(in: host.bounds).map(\.frame)
                    XCTAssertFalse(bars.isEmpty)
                    let invalid = NSRange(location: NSNotFound, length: 1)
                    let partial = NSRange(location: selection.location, length: 3)
                    view.setCommentMarkers([marker], highlights: [selection, partial, invalid], comparison: true)
                    let marked = try capture(view)
                    XCTAssertEqual(host.commentMargin.highlights, [selection])
                    XCTAssertEqual(host.textContainerInset.width, width)
                    XCTAssertEqual(view.verticalSpans(for: ranges), anchors)
                    XCTAssertEqual(host.changeMarkSegments(in: host.bounds).map(\.frame), bars)
                    XCTAssertEqual(host.textStorage, original)
                    let button = try XCTUnwrap(host.subviews.compactMap { $0 as? CommentMarkerButton }.first)
                    let point = button.convert(
                        NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: view.superview)
                    XCTAssertTrue(view.hitTest(point) === button)
                    let box = try XCTUnwrap(view.selectionAnchorRect(for: selection))
                    XCTAssertGreaterThan(button.frame.minX, box.maxX)
                    // Compare only pixels in the actual passage, excluding the margin button.
                    let x = Int(
                        (box.midX - host.visibleRect.minX) * CGFloat(marked.pixelsWide) / host.visibleRect.width)
                    let y = Int(
                        (box.minY + 2 - host.visibleRect.minY) * CGFloat(marked.pixelsHigh) / host.visibleRect.height)
                    XCTAssertNotEqual(clean.colorAt(x: x, y: y), marked.colorAt(x: x, y: y))
                    view.setCommentMarkers([])
                    let restored = try capture(view)
                    XCTAssertEqual(clean.colorAt(x: x, y: y), restored.colorAt(x: x, y: y))
                    XCTAssertNil(button.superview)
                }
            }
        }
    }

    func testMatchingPassagesSurviveRenderingButHiddenSyntaxAndMixedDeletionsDoNot() throws {
        let (window, view) = reader()
        defer { window.close() }
        let source =
            "---\r\nversion: 2\r\n---\r\n\r\n# Guide\r\n\r\nRead **this 🦊** first.\r\n\r\nRead **this 🦊** carefully."
        let baseline = source.replacingOccurrences(of: "carefully", with: "again")
        let raw = source as NSString
        let repeated = raw.range(of: "this 🦊", options: .backwards)
        let across = raw.range(of: "🦊** carefully")
        let literal = raw.range(of: "**this 🦊**")
        for rawMode in [false, true] {
            try view.showComparedSnapshot(
                source, at: url, against: baseline, otherURL: url, isCurrent: true, raw: rawMode)
            let rendered = view.textView.string as NSString
            XCTAssertEqual(
                view.displayRange(forSourceRange: repeated), rendered.range(of: "this 🦊", options: .backwards))
            XCTAssertEqual(
                view.displayRange(forSourceRange: across), rawMode ? across : rendered.range(of: "🦊 carefully"))
            XCTAssertEqual(view.displayRange(forSourceRange: literal), rawMode ? literal : nil)
            XCTAssertNil(view.displayRange(forSourceRange: NSRange(location: NSNotFound, length: 1)))
            XCTAssertNil(view.displayRange(forSourceRange: NSRange(location: 0, length: 0)))
            if rawMode {
                try view.showRawComparison(source, at: url, comparedWith: baseline)
            } else {
                try view.showDocument(source, at: url, comparedWith: baseline)
                XCTAssertNil(view.displayRange(forSourceRange: across))
                XCTAssertNil(view.displayRange(forSourceRange: raw.range(of: "version")))
            }
            let inline = view.textView.string as NSString
            let current = raw.range(of: "carefully")
            XCTAssertEqual(view.displayRange(forSourceRange: current), inline.range(of: "carefully"))
            XCTAssertEqual(view.displayRange(forSourceRange: repeated), inline.range(of: "this 🦊", options: .backwards))
            XCTAssertNil(view.sourceRange(for: inline.range(of: "again")))
        }
    }

    func testTransformedPassagesAndExplicitCommandsRetainTheirOwnSource() throws {
        let (window, view) = reader()
        defer { window.close() }
        let source = "Read :fox_face: carefully.\r\n\r\n```sh\r\necho fox\r\n```"
        try view.showDocument(source, at: url)
        let raw = source as NSString
        let rendered = view.textView.string as NSString
        let alias = raw.range(of: ":fox_face:")
        let code = raw.range(of: "echo fox\r\n")
        XCTAssertEqual(view.displayRange(forSourceRange: alias), rendered.range(of: "🦊"))
        XCTAssertNil(view.displayRange(forSourceRange: raw.range(of: "fox_face")))
        XCTAssertEqual(view.displayRange(forSourceRange: code), rendered.range(of: "echo fox\n"))
        var count = 0
        view.selectionActions = {
            ReaderSelectionActions(
                commentTitle: "Comment", highlightTitle: "Highlight",
                comment: { count += 1 }, highlight: { XCTFail() })
        }
        XCTAssertFalse(view.commentOnSelection())
        view.textView.setSelectedRange(rendered.range(of: "carefully"))
        XCTAssertTrue(view.commentOnSelection())
        XCTAssertEqual(count, 1)
        view.setCommentMarkers([], highlights: [rendered.range(of: "carefully")], comparison: true)
        let host = try XCTUnwrap(view.textView as? MediaTextView)
        XCTAssertFalse(host.commentMargin.highlights.isEmpty)
        try view.showRawMarkdown("Other page", at: url)
        XCTAssertTrue(host.commentMargin.highlights.isEmpty)
        XCTAssertFalse(view.commentOnSelection())
    }
}
