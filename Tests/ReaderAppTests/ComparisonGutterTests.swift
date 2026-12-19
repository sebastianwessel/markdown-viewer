import AppKit
import XCTest
@testable import ReaderApp
import ReaderRendering

final class ComparisonGutterTests: XCTestCase {
    @MainActor
    func testConnectionsFollowActualSpansAfterResizeAndScroll() throws {
        _ = NSApplication.shared
        let url = URL(fileURLWithPath: "/sample/Guide.md")
        let tail = (0..<35).map { "Stable procedure \($0) with a few words.\n\n" }.joined()
        let old = "# Release guide\n\nA paragraph to remove.\n\n## Shared\n\nKeep the previous route available.\n\nStable paragraph.\n\n## End\n\n" + tail
        let new = "# Release guide\n\n## Shared\n\nKeep the updated route available.\n\nStable paragraph.\n\nAdd the new reference documentation with additional instructions that wrap naturally.\n\n## End\n\n" + tail
        let left = ReaderView(), right = ReaderView()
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
        let before = try left.showComparedSnapshot(old, at: url, against: new, otherURL: url, isCurrent: false, raw: false)
        let after = try right.showComparedSnapshot(new, at: url, against: old, otherURL: url, isCurrent: true, raw: false)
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
        XCTAssertEqual(modified.current.lowerBound, gutter.convert(NSPoint(x: 0, y: rightSpan.lowerBound), from: right.textView).y, accuracy: 1)
        let mid = NSPoint(x: 22, y: (modified.earlier.lowerBound + modified.earlier.upperBound + modified.current.lowerBound + modified.current.upperBound) / 4)
        XCTAssertTrue(modified.path(width: 44).contains(mid))
        gutter.selectedIndex = modified.index
        XCTAssertEqual(gutter.ribbon(at: mid)?.index, modified.index)
        var clicked: Int?
        gutter.onSelect = { clicked = $0 }
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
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
        XCTAssertTrue(button.frame.contains(mid))
        button.performClick(nil)
        XCTAssertEqual(commented, modified.index)
        gutter.mouseMoved(with: event)
        gutter.invalidateGeometry()
        XCTAssertTrue(button.isHidden)
        // Optional native bitmap for visual inspection; no screenshot in regular tests.
        if let path = ProcessInfo.processInfo.environment["MDVIEWER_RIBBON_PROBE"] {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                root.appearance = NSAppearance(named: appearance)
                root.appearance?.performAsCurrentDrawingAppearance { root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
                root.layoutSubtreeIfNeeded()
                root.displayIfNeeded()
                let rep = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
                root.cacheDisplay(in: root.bounds, to: rep)
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path + "-" + appearance.rawValue + ".png"))
            }
        }
        size(250)
        left.restoreScrollPosition(.zero)
        right.restoreScrollPosition(.zero)
        let wrapped = try XCTUnwrap(gutter.visibleRibbons().last)
        XCTAssertGreaterThan(wrapped.current.upperBound - wrapped.current.lowerBound, added.current.upperBound - added.current.lowerBound)
        left.restoreScrollPosition(CGPoint(x: 0, y: 900))
        let clipped = try XCTUnwrap(gutter.visibleRibbons().first)
        XCTAssertTrue(clipped.earlierAnchor)
        XCTAssertEqual(clipped.earlier.lowerBound, try XCTUnwrap(gutter.viewport).lowerBound, accuracy: 1)
        right.restoreScrollPosition(CGPoint(x: 0, y: 900))
        XCTAssertTrue(gutter.visibleRibbons().isEmpty)
    }
}
