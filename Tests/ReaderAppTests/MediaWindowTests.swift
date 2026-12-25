import AppKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class MediaWindowTests: XCTestCase {
    func testImageControlsFollowResizeAndKeyboardFocus() async throws {
        _ = NSApplication.shared
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let view = ReaderView()
        let reader = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 640), styleMask: [.titled],
            backing: .buffered, defer: false)
        reader.isReleasedWhenClosed = false
        defer { reader.close() }
        reader.contentView = view
        var detached: MediaWindow?
        view.onMedia = { detached = MediaWindow($0) }
        try view.openDocument(at: examples.appendingPathComponent("Field-Notes.md"))
        view.layoutSubtreeIfNeeded()
        let layout = try XCTUnwrap(view.textView.textLayoutManager)
        layout.ensureLayout(for: layout.documentRange)
        layout.textViewportLayoutController.layoutViewport()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let inline = try XCTUnwrap(
            view.textView.subviews.compactMap { $0 as? MediaViewport }.min { $0.frame.minY < $1.frame.minY })
        inline.setAccessibilityFocused(true)
        let detach = try XCTUnwrap(
            inline.accessibilityChildren()?.compactMap { $0 as? NSButton }.first {
                $0.action == NSSelectorFromString("detach")
            })
        let original = inline.framing.imageRect
        detach.performClick(nil)
        let window = try XCTUnwrap(detached?.window)
        defer { detached?.close() }
        let viewport = try XCTUnwrap(window.contentView as? MediaViewport)
        let canvas = try XCTUnwrap(viewport.subviews.first as? MediaCanvas)
        window.setContentSize(NSSize(width: 520, height: 310))
        viewport.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.frame, viewport.bounds.insetBy(dx: ReaderChrome.inset, dy: ReaderChrome.inset))
        let tray = try XCTUnwrap(viewport.subviews.first { $0.identifier?.rawValue == "MediaControls" })
        XCTAssertTrue(tray.isHidden)
        try await captureExploreWindow(window, named: "image-fitted")
        XCTAssertTrue(window.makeFirstResponder(canvas))
        func press(_ character: String) throws {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: character,
                    charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0))
            canvas.keyDown(with: event)
        }
        try press("+")
        XCTAssertFalse(tray.isHidden)
        let buttons = try XCTUnwrap(viewport.accessibilityChildren()).compactMap { $0 as? NSButton }
        let zoom = try XCTUnwrap(buttons.first { $0.action == NSSelectorFromString("zoomIn") })
        let fit = try XCTUnwrap(buttons.first { $0.action == NSSelectorFromString("fit") })
        let rtl = viewport.userInterfaceLayoutDirection == .rightToLeft
        XCTAssertEqual(tray.frame.midX < viewport.bounds.midX, rtl)
        XCTAssertEqual(zoom.frame.midX > fit.frame.midX, rtl)
        XCTAssertTrue(fit.isEnabled)
        let point = zoom.convert(NSPoint(x: zoom.bounds.midX, y: zoom.bounds.midY), to: viewport.superview)
        XCTAssertTrue(viewport.hitTest(point) === zoom)
        zoom.performClick(nil)
        let scale = viewport.framing.scale
        XCTAssertGreaterThan(scale, viewport.framing.fitScale)
        XCTAssertFalse((canvas.accessibilityValue() as? String ?? "").isEmpty)
        try await captureExploreWindow(window, named: "image-zoomed")
        window.setContentSize(NSSize(width: 220, height: 160))
        viewport.layoutSubtreeIfNeeded()
        XCTAssertEqual(viewport.framing.scale, scale)
        try await captureExploreWindow(window, named: "image-resized")
        try press("0")
        XCTAssertFalse(fit.isEnabled)
        XCTAssertNil(viewport.framing.manualScale)
        XCTAssertEqual(viewport.framing.scale, viewport.framing.fitScale)
        try await captureExploreWindow(window, named: "image-restored")
        XCTAssertEqual(inline.framing.imageRect, original)
    }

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
