import AppKit
import XCTest

@testable import ReaderRendering

@MainActor
final class CommentMarkerTests: XCTestCase {
    private func reader(for source: String, size: NSSize) throws -> (NSWindow, ReaderView) {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try source.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let view = ReaderView()
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = view
        try view.openDocument(at: url)
        return (window, view)
    }

    private func layout(_ view: ReaderView) {
        view.layoutSubtreeIfNeeded()
        view.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
        }
    }

    private func lineCenter(at range: NSRange, in view: ReaderView) throws -> CGFloat {
        let manager = try XCTUnwrap(view.textView.textLayoutManager)
        let content = try XCTUnwrap(manager.textContentManager)
        let start = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: range.location))
        let character = (view.textView.string as NSString).rangeOfComposedCharacterSequence(at: range.location)
        let end = try XCTUnwrap(content.location(start, offsetBy: character.length))
        let span = try XCTUnwrap(NSTextRange(location: start, end: end))
        var center: CGFloat?
        manager.enumerateTextSegments(in: span, type: .standard, options: []) { _, frame, _, _ in
            center = frame.midY + view.textView.textContainerOrigin.y
            return false
        }
        return try XCTUnwrap(center)
    }

    func testNativeMarginButtonTracksWrappedPassageAndPreservesSelectedUnicode() throws {
        let paragraph = Array(repeating: "Winding trail past the woods", count: 8).joined(separator: " ")
        let source = "# Trip\n\n" + paragraph + " **🦊 lookout** and home."
        let (window, view) = try reader(for: source, size: NSSize(width: 720, height: 900))
        let original = view.textView.string
        let passage = (original as NSString).range(of: "🦊 lookout")
        let marker = ReaderCommentMarker(id: UUID(), range: passage, comment: "Check the trail sign")
        view.textView.setSelectedRange(passage)
        view.setCommentMarkers([marker])
        var clicked: UUID?
        view.onCommentMarker = { clicked = $0 }
        var previousY: CGFloat?
        for width in [720, 340] {
            window.setContentSize(NSSize(width: width, height: 900))
            layout(view)
            let button = try XCTUnwrap(view.accessibilityChildren()?.compactMap { $0 as? CommentMarkerButton }.first)
            XCTAssertTrue(button.accessibilityLabel()?.contains(marker.comment) == true)
            XCTAssertGreaterThanOrEqual(
                button.frame.minX, view.textView.textContainerOrigin.x + (view.textView.textContainer?.size.width ?? 0))
            XCTAssertEqual(button.frame.midY, try lineCenter(at: passage, in: view), accuracy: 1)
            if let previousY { XCTAssertGreaterThan(button.frame.midY, previousY) }
            previousY = button.frame.midY
            let hit = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: view.superview)
            XCTAssertTrue(view.hitTest(hit) === button)
            button.performClick(nil)
            XCTAssertEqual(clicked, marker.id)
            XCTAssertEqual(view.textView.selectedRange(), passage)
            XCTAssertEqual(view.textView.string, original)
        }
        view.textSize = .extraLarge
        layout(view)
        let enlarged = try XCTUnwrap(view.textView.subviews.compactMap { $0 as? CommentMarkerButton }.first)
        XCTAssertEqual(enlarged.frame.midY, try lineCenter(at: passage, in: view), accuracy: 1)
        XCTAssertEqual(view.sourceRange(for: passage), (source as NSString).range(of: "🦊 lookout"))
        view.setCommentMarkers([])
        layout(view)
        XCTAssertFalse(view.textView.subviews.contains { $0 is CommentMarkerButton })
    }

    func testOneDiscussionOnSeparateLinesLeavesNoStaleButtonsAfterRefreshOrClear() throws {
        let source = "Read the notice.\n\nCheck the map.\n\nCollect the key."
        let (window, view) = try reader(for: source, size: NSSize(width: 380, height: 300))
        defer { withExtendedLifetime(window) {} }
        let text = view.textView.string as NSString
        let issue = UUID()
        let first = ReaderCommentMarker(id: issue, range: text.range(of: "notice"), comment: "Check opening hours")
        let last = ReaderCommentMarker(id: issue, range: text.range(of: "key"), comment: "Check opening hours")
        func buttons() -> [CommentMarkerButton] {
            view.textView.subviews.compactMap { $0 as? CommentMarkerButton }
        }
        view.setCommentMarkers([last, first], highlights: [first.range, last.range])
        layout(view)
        let original = buttons()
        XCTAssertEqual(original.count, 2)
        view.setCommentMarkers([first, last], highlights: [last.range, first.range])
        layout(view)
        XCTAssertEqual(Set(buttons().map(ObjectIdentifier.init)), Set(original.map(ObjectIdentifier.init)))

        view.setCommentMarkers([last])
        layout(view)
        XCTAssertEqual(buttons().flatMap(\.markers), [last])
        view.setCommentMarkers([])
        layout(view)
        XCTAssertTrue(buttons().isEmpty)
        XCTAssertTrue(original.allSatisfy { $0.superview == nil })
    }

    func testCollapsedPassageShowsItsMarkerOnlyWhenRevealed() throws {
        let source = "<details><summary>More</summary>\n\nHidden trail\n\n</details>\n\nThe end."
        let (window, view) = try reader(for: source, size: NSSize(width: 440, height: 300))
        defer { withExtendedLifetime(window) {} }
        let range = (view.textView.string as NSString).range(of: "Hidden trail")
        let marker = ReaderCommentMarker(id: UUID(), range: range, comment: "Review this trail")
        view.setCommentMarkers([marker])
        layout(view)
        XCTAssertFalse(view.textView.subviews.contains { $0 is CommentMarkerButton })
        view.revealRange(range)
        layout(view)
        let button = try XCTUnwrap(view.textView.subviews.compactMap { $0 as? CommentMarkerButton }.first)
        XCTAssertEqual(button.markers, [marker])
    }

    func testOverlappingAnchorsExposeSeparateActionsAndFollowTheViewport() throws {
        let paragraphs = (0..<80).map { "Hiking stage \($0) follows the shoreline." }.joined(separator: "\n\n")
        let source = "Read these **two passages** together.\n\n" + paragraphs
        let (window, view) = try reader(for: source, size: NSSize(width: 380, height: 240))
        defer { withExtendedLifetime(window) {} }
        let content = view.textView.string as NSString
        let first = ReaderCommentMarker(id: UUID(), range: content.range(of: "Read"), comment: "First note")
        let second = ReaderCommentMarker(id: UUID(), range: content.range(of: "two passages"), comment: "Second note")
        let end = ReaderCommentMarker(id: UUID(), range: content.range(of: "stage 79"), comment: "Last stage")
        let missing = ReaderCommentMarker(
            id: UUID(), range: NSRange(location: NSNotFound, length: 1), comment: "Unavailable")
        let empty = ReaderCommentMarker(id: UUID(), range: first.range, comment: " ")
        view.setCommentMarkers([end, second, first, empty, missing])
        layout(view)
        let group = try XCTUnwrap(view.textView.subviews.compactMap { $0 as? CommentMarkerButton }.first)
        XCTAssertEqual(group.markers.map(\.id), [first.id, second.id])
        var selected: UUID?
        view.onCommentMarker = { selected = $0 }
        let actions = try XCTUnwrap(group.accessibilityCustomActions())
        XCTAssertEqual(actions.map(\.name), [first.comment, second.comment])
        XCTAssertTrue(actions[1].handler?() == true)
        XCTAssertEqual(selected, second.id)
        view.revealRange(end.range)
        layout(view)
        XCTAssertNil(group.superview)
        XCTAssertFalse(actions[0].handler?() ?? true)
        XCTAssertEqual(selected, second.id)
        let last = try XCTUnwrap(view.accessibilityChildren()?.compactMap { $0 as? CommentMarkerButton }.first)
        XCTAssertEqual(last.markers, [end])
        _ = last.accessibilityPerformPress()
        XCTAssertEqual(selected, end.id)
    }
}
