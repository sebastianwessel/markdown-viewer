import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

final class ComparisonGutterTests: XCTestCase {
    @MainActor
    func testMirroredReadersKeepRibbonHitsOnTheirRevision() async throws {
        _ = NSApplication.shared
        let url = URL(fileURLWithPath: "/sample/Directions.md")
        let before = "# Hall\n\nRead the notice.\n\n## Exit\n\nUse the south door."
        let after =
            "# Hall\n\nRead the visitor notice.\n\n## Exit\n\nUse the south door.\n\n"
            + "Take the stairs to the garden. The lift near the courtyard is closed until the evening."
        let previous = ReaderView()
        let current = ReaderView()
        let gutter = ComparisonGutter(earlier: previous, current: current, increasedContrast: { _ in true })
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 684, height: 420))
        let window = NSWindow(contentRect: root.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = root
        for view in [previous, gutter, current] as [NSView] { root.addSubview(view) }
        gutter.frame = NSRect(x: 320, y: 0, width: 44, height: 420)
        let left = NSRect(x: 0, y: 0, width: 320, height: 420)
        let right = left.offsetBy(dx: 364, dy: 0)
        previous.frame = left
        current.frame = right
        let earlier = try previous.showComparedSnapshot(
            before, at: url, against: after, otherURL: url, isCurrent: false, raw: false)
        let newer = try current.showComparedSnapshot(
            after, at: url, against: before, otherURL: url, isCurrent: true, raw: false)
        gutter.setChanges(earlier: earlier, current: newer)
        for mirrored in [false, true] {
            previous.frame = mirrored ? right : left
            current.frame = mirrored ? left : right
            root.layoutSubtreeIfNeeded()
            let insertion = try XCTUnwrap(gutter.visibleRibbons().first { $0.kind == .added })
            let textY = (insertion.current.lowerBound + insertion.current.upperBound) / 2
            let textPoint = NSPoint(x: mirrored ? 2 : 42, y: textY)
            let emptyPoint = NSPoint(x: mirrored ? 42 : 2, y: textY)
            XCTAssertEqual(gutter.ribbon(at: textPoint)?.index, insertion.index)
            XCTAssertNil(gutter.ribbon(at: emptyPoint))
            XCTAssertTrue(insertion.earlierAnchor)
            XCTAssertFalse(insertion.currentAnchor)
        }
        try await captureExploreWindow(window, named: "comparison-mirrored-contrast")

        let change = try XCTUnwrap(gutter.visibleRibbons().first { $0.kind == .modified })
        let middle = (change.current.lowerBound + change.current.upperBound) / 2
        let point = NSPoint(x: gutter.bounds.midX, y: middle)
        func pointer(_ position: NSPoint, type: NSEvent.EventType = .mouseMoved) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: gutter.convert(position, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        var selections: [Int] = []
        var comments: [Int] = []
        var available = true
        gutter.onSelect = { selections.append($0) }
        gutter.onComment = { comments.append($0) }
        gutter.commentTitle = { _ in available ? reviewControlsString("reviewControls.commentCurrent") : nil }
        let button = try XCTUnwrap(gutter.subviews.compactMap { $0 as? NSButton }.first)
        gutter.mouseMoved(with: try pointer(point))
        try await captureExploreWindow(window, named: "comparison-comment-hover")
        XCTAssertFalse(button.isHidden)
        XCTAssertFalse(button.frame.intersects(change.path(width: gutter.bounds.width).bounds))
        XCTAssertTrue(
            gutter.hitTest(gutter.convert(point, to: root)) === gutter,
            "Hovering should not turn a click on the change into a comment.")
        let buttonPoint = NSPoint(x: button.frame.midX, y: button.frame.midY)
        XCTAssertTrue(gutter.hitTest(gutter.convert(buttonPoint, to: root)) === button)
        gutter.mouseDown(with: try pointer(point, type: .leftMouseDown))
        XCTAssertEqual(selections, [change.index])
        XCTAssertTrue(comments.isEmpty)
        gutter.mouseMoved(with: try pointer(point))
        available = false
        button.performClick(nil)
        XCTAssertTrue(comments.isEmpty, "A stale comment action must recheck the revision's availability.")
        gutter.mouseMoved(with: try pointer(point))
        XCTAssertTrue(button.isHidden)
        available = true
        gutter.mouseMoved(with: try pointer(point))
        XCTAssertFalse(button.isHidden)
        button.performClick(nil)
        XCTAssertEqual(comments, [change.index])

        // Offset the panes to form a sloping ribbon. Move through every point
        // between its center and the button, including the empty gutter.
        previous.frame.origin.y -= ReaderChrome.actionSize * 2
        root.layoutSubtreeIfNeeded()
        let slope = try XCTUnwrap(gutter.visibleRibbons().first { $0.index == change.index })
        let start =
            (slope.earlier.lowerBound + slope.earlier.upperBound
                + slope.current.lowerBound + slope.current.upperBound) / 4
        gutter.mouseMoved(with: try pointer(NSPoint(x: gutter.bounds.midX, y: start)))
        XCTAssertFalse(button.isHidden)
        var crossedGap = false
        for y in stride(from: start, through: button.frame.midY, by: 1) {
            let step = NSPoint(x: gutter.bounds.midX, y: y)
            if !button.frame.contains(step), gutter.ribbon(at: step) == nil { crossedGap = true }
            gutter.mouseMoved(with: try pointer(step))
            XCTAssertFalse(button.isHidden)
        }
        XCTAssertTrue(crossedGap)
        button.performClick(nil)
        XCTAssertEqual(comments, [change.index, change.index])
        XCTAssertEqual(selections, [change.index])
    }

    @MainActor
    func testScrollLandmarksMatchRepeatedHeadingsAcrossDifferentPresentations() throws {
        _ = NSApplication.shared
        let url = URL(fileURLWithPath: "/sample/Rollback.md")
        let previous = ReaderView()
        let current = ReaderView()
        previous.frame = NSRect(x: 0, y: 0, width: 360, height: 245)
        current.frame = NSRect(x: 0, y: 0, width: 420, height: 245)
        let procedures = String(repeating: "Verify **Atlas** status and record the time.\n\n", count: 18)
        let intro = "# Atlas\n\n## Verify\n\n"
        let end = "## Verify\n\n" + procedures
        try previous.showDocument(intro + "### Previous only\n\n" + procedures + end, at: url)
        try current.showRawMarkdown(intro + procedures + procedures + end, at: url)
        let link = ComparisonScrollLink(earlier: previous, current: current)
        let from = try XCTUnwrap(previous.verticalPosition(forHeading: "verify-1"))
        let to = try XCTUnwrap(current.verticalPosition(forHeading: "verify-1"))
        XCTAssertNotEqual(from, to)
        previous.restoreScrollPosition(CGPoint(x: 0, y: from))
        // No change boundaries. Only the matching heading can pin this position.
        link.start(earlier: [], current: [])
        link.synchronize(from: previous)
        XCTAssertEqual(current.contentView.bounds.minY, to, accuracy: 1)
        current.restoreScrollPosition(.zero)
        current.restoreScrollPosition(CGPoint(x: 0, y: to))
        link.synchronize(from: current)
        XCTAssertEqual(previous.contentView.bounds.minY, from, accuracy: 1)
    }

    @MainActor
    func testBidirectionalScrollingAcrossAnInsertionAndDeletion() {
        // The text between 20 and 40 exists only in Current. That between
        // 70 and 90 exists only in Previous. Snap to the unchanged text.
        let boundaries: [(CGFloat, CGFloat)] = [(0, 0), (20, 20), (20, 40), (70, 90), (90, 90), (100, 100)]
        func fromEarlier(_ y: CGFloat) -> CGFloat {
            ComparisonScrollLink.map(y, through: boundaries, from: 100, to: 100)
        }
        func fromCurrent(_ y: CGFloat) -> CGFloat {
            ComparisonScrollLink.map(y, through: boundaries, from: 100, to: 100, reversed: true)
        }
        XCTAssertEqual(fromEarlier(19.75), 40)
        XCTAssertEqual(fromEarlier(20), 40)
        XCTAssertEqual(fromCurrent(30), 20)
        XCTAssertEqual(fromEarlier(75), 90)
        XCTAssertEqual(fromCurrent(90), 90)
        for y in [CGFloat(0), 10, 35, 95, 100] {
            XCTAssertEqual(fromCurrent(fromEarlier(y)), y, accuracy: 0.001)
        }
        XCTAssertEqual(fromEarlier(-1), 0)
        XCTAssertEqual(fromCurrent(101), 100)
        XCTAssertEqual(ComparisonScrollLink.map(15, through: [], from: 30, to: 240), 120)
        XCTAssertEqual(ComparisonScrollLink.map(15, through: [], from: 0, to: 20), 0)
    }

    @MainActor
    func testConnectionsFollowActualSpansAfterResizeAndScroll() throws {
        _ = NSApplication.shared
        let url = URL(fileURLWithPath: "/sample/Guide.md")
        let tail = (0..<35).map { "Stable procedure \($0) with a few words.\n\n" }.joined()
        let old =
            "# Release guide\n\nA paragraph to remove.\n\n## Shared\n\nKeep the previous route available.\n\nStable paragraph.\n\n## End\n\n"
            + tail
        let new =
            "# Release guide\n\n## Shared\n\nKeep the updated route available.\n\nStable paragraph.\n\nAdd the new reference documentation with additional instructions that wrap naturally.\n\n## End\n\n"
            + tail
        let left = ReaderView()
        let right = ReaderView()
        let gutter = ComparisonGutter(earlier: left, current: right)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 764, height: 600))
        let window = NSWindow(contentRect: root.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer { window.close() }
        root.wantsLayer = true
        for reader in [left, right] {
            reader.showsInlineDocumentProperties = false
            root.addSubview(reader)
        }
        root.addSubview(gutter)
        func size(_ width: CGFloat) {
            left.frame = NSRect(x: 0, y: 0, width: width, height: 576)
            gutter.frame = NSRect(x: width, y: 0, width: 44, height: 600)
            right.frame = NSRect(x: width + 44, y: 0, width: width, height: 576)
            root.layoutSubtreeIfNeeded()
        }
        size(360)
        let before = try left.showComparedSnapshot(
            old, at: url, against: new, otherURL: url, isCurrent: false, raw: false)
        let after = try right.showComparedSnapshot(
            new, at: url, against: old, otherURL: url, isCurrent: true, raw: false)
        XCTAssertEqual(before.map(\.kind), [.removed, .modified, .added])
        gutter.setChanges(earlier: before, current: after)
        left.restoreScrollPosition(.zero)
        right.restoreScrollPosition(.zero)
        let clip = try XCTUnwrap(gutter.viewport)
        XCTAssertEqual(clip.lowerBound, 24, accuracy: 1)
        let initial = gutter.visibleRibbons()
        XCTAssertEqual(initial.map(\.kind), [.removed, .modified, .added])
        let removed = try XCTUnwrap(initial.first)
        let modified = try XCTUnwrap(initial.first { $0.kind == .modified })
        let added = try XCTUnwrap(initial.last)
        XCTAssertTrue(removed.currentAnchor)
        XCTAssertTrue(added.earlierAnchor)
        XCTAssertEqual(removed.current.upperBound - removed.current.lowerBound, 3, accuracy: 0.1)
        XCTAssertEqual(added.earlier.upperBound - added.earlier.lowerBound, 3, accuracy: 0.1)
        XCTAssertGreaterThan(modified.earlier.upperBound - modified.earlier.lowerBound, 3)
        let rightSpan = try XCTUnwrap(right.verticalSpans(for: [after[1].range])[0])
        XCTAssertEqual(
            modified.current.lowerBound, gutter.convert(NSPoint(x: 0, y: rightSpan.lowerBound), from: right.textView).y,
            accuracy: 1)
        let mid = NSPoint(
            x: 22,
            y: (modified.earlier.lowerBound + modified.earlier.upperBound + modified.current.lowerBound
                + modified.current.upperBound) / 4)
        XCTAssertTrue(modified.path(width: 44).contains(mid))
        gutter.selectedIndex = modified.index
        XCTAssertEqual(gutter.ribbon(at: mid)?.index, modified.index)
        var clicked: Int?
        gutter.onSelect = { clicked = $0 }
        let event = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: gutter.convert(mid, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        gutter.mouseDown(with: event)
        XCTAssertEqual(clicked, modified.index)
        var commented: Int?
        gutter.commentTitle = { _ in "Comment on Current" }
        gutter.onComment = { commented = $0 }
        let button = try XCTUnwrap(gutter.subviews.compactMap { $0 as? NSButton }.first)
        XCTAssertTrue(button.isHidden)
        gutter.mouseMoved(with: event)
        XCTAssertFalse(button.isHidden)
        XCTAssertFalse(button.frame.contains(mid))
        button.performClick(nil)
        XCTAssertEqual(commented, modified.index)
        gutter.mouseMoved(with: event)
        gutter.invalidateGeometry()
        XCTAssertTrue(button.isHidden)
        // Optional native bitmap for visual inspection; no screenshot in regular tests.
        if let path = ProcessInfo.processInfo.environment["MDVIEWER_RIBBON_PROBE"] {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                root.appearance = NSAppearance(named: appearance)
                root.appearance?.performAsCurrentDrawingAppearance {
                    root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                }
                root.layoutSubtreeIfNeeded()
                root.displayIfNeeded()
                let rep = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
                root.cacheDisplay(in: root.bounds, to: rep)
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(
                    to: URL(fileURLWithPath: path + "-" + appearance.rawValue + ".png"))
            }
        }
        size(250)
        left.restoreScrollPosition(.zero)
        right.restoreScrollPosition(.zero)
        let wrapped = try XCTUnwrap(gutter.visibleRibbons().last)
        XCTAssertGreaterThan(
            wrapped.current.upperBound - wrapped.current.lowerBound, added.current.upperBound - added.current.lowerBound
        )
        left.restoreScrollPosition(CGPoint(x: 0, y: 900))
        let clipped = try XCTUnwrap(gutter.visibleRibbons().first)
        XCTAssertTrue(clipped.earlierAnchor)
        XCTAssertEqual(clipped.earlier.lowerBound, try XCTUnwrap(gutter.viewport).lowerBound, accuracy: 1)
        right.restoreScrollPosition(CGPoint(x: 0, y: 900))
        XCTAssertTrue(gutter.visibleRibbons().isEmpty)
        // TextKit refines its estimate of document height while scrolling.
        // On return the visible ribbons must realign to the same lines.
        size(360)
        left.restoreScrollPosition(.zero)
        let start = try XCTUnwrap(gutter.visibleRibbons().first)
        XCTAssertFalse(start.earlierAnchor)
        XCTAssertTrue(start.currentAnchor)
        right.restoreScrollPosition(.zero)
        let restored = gutter.visibleRibbons()
        XCTAssertEqual(restored.map(\.kind), initial.map(\.kind))
        for (original, returned) in zip(initial, restored) {
            XCTAssertEqual(returned.earlier.lowerBound, original.earlier.lowerBound, accuracy: 1)
            XCTAssertEqual(returned.current.lowerBound, original.current.lowerBound, accuracy: 1)
        }
    }
}
