import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class MediaWindowTests: XCTestCase {
    func testDetachedDiagramRevealsLabeledControlsWithoutPointerAndClosesOnce() async throws {
        _ = NSApplication.shared
        let diagram = try ReaderMedia.mermaid(
            "flowchart LR\n Request --> Approval --> Delivery", filename: "Schedule.mmd",
            appearance: NSApp.effectiveAppearance)
        let controller = MediaWindow(diagram)
        let window = try XCTUnwrap(controller.window)
        let viewport = try XCTUnwrap(window.contentView as? MediaViewport)
        var closed = 0
        controller.didClose = { closed += 1 }
        XCTAssertEqual(window.title, "Schedule.mmd")
        for size in [NSSize(width: 620, height: 320), NSSize(width: 220, height: 160)] {
            window.setContentSize(size)
            viewport.layoutSubtreeIfNeeded()
            viewport.setAccessibilityFocused(true)
            let buttons = viewport.accessibilityChildren()?.compactMap { $0 as? NSButton } ?? []
            XCTAssertFalse(buttons.isEmpty)
            for button in buttons {
                XCTAssertFalse(button.accessibilityLabel()?.isEmpty ?? true)
                XCTAssertTrue(viewport.bounds.contains(button.convert(button.bounds, to: viewport)))
            }
            try await captureExploreWindow(window, named: "diagram-\(Int(size.width))")
        }
        controller.close()
        XCTAssertEqual(closed, 1)
    }

    func testDetachedMediaRespectsImageAspectAndScreenSize() {
        let display = NSRect(x: -1000, y: 120, width: 1000, height: 700)
        let landscape = MediaWindow.initialSize(for: NSSize(width: 1280, height: 720), visibleFrame: display)
        XCTAssertEqual(landscape, NSSize(width: 800, height: 450))
        let portrait = MediaWindow.initialSize(for: NSSize(width: 600, height: 840), visibleFrame: display)
        XCTAssertEqual(portrait, NSSize(width: 400, height: 560))
        let tall = MediaWindow.initialSize(for: NSSize(width: 10, height: 2560), visibleFrame: display)
        XCTAssertGreaterThanOrEqual(tall.width, 220)
        XCTAssertLessThan(tall.height, display.height)
    }
}
