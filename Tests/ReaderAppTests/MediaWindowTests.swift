import AppKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class MediaWindowTests: XCTestCase {
    private func mountDiagram(in reader: ReaderView) throws -> (NSWindow, MediaViewport, MediaCanvas) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 320), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = reader
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Workflow.md")
        try reader.showDocument(
            """
            # Order review

            ```mermaid
            flowchart LR
            Draft --> Review --> Approval
            ```
            """, at: url)
        reader.layoutSubtreeIfNeeded()
        let layout = try XCTUnwrap(reader.textView.textLayoutManager)
        layout.ensureLayout(for: layout.documentRange)
        layout.textViewportLayoutController.layoutViewport()
        let bitmap = try XCTUnwrap(reader.bitmapImageRepForCachingDisplay(in: reader.bounds))
        reader.cacheDisplay(in: reader.bounds, to: bitmap)
        let inline = try XCTUnwrap(reader.textView.subviews.compactMap { $0 as? MediaViewport }.first)
        inline.layoutSubtreeIfNeeded()
        let canvas = try XCTUnwrap(inline.subviews.first as? MediaCanvas)
        return (window, inline, canvas)
    }

    func testEmbeddedPreviewOffersOnlyAvailableMediaActions() async throws {
        _ = NSApplication.shared
        let (window, viewport, canvas) = try mountDiagram(in: ReaderView())
        defer { window.close() }
        viewport.setAccessibilityFocused(true)
        let buttons = try XCTUnwrap(viewport.accessibilityChildren()).compactMap { $0 as? NSButton }
        let unavailable = [NSSelectorFromString("detach"), NSSelectorFromString("fullScreen")]
        XCTAssertFalse(buttons.compactMap(\.action).contains(where: unavailable.contains))
        let menu = try XCTUnwrap(canvas.menu)
        XCTAssertFalse(menu.items.compactMap(\.action).contains(where: unavailable.contains))
        XCTAssertEqual(canvas.frame, viewport.bounds)
        let zoom = try XCTUnwrap(buttons.first { $0.action == NSSelectorFromString("zoomIn") })
        zoom.performClick(nil)
        XCTAssertGreaterThan(viewport.framing.scale, viewport.framing.fitScale)
        XCTAssertTrue(window.firstResponder === canvas)
        try await captureExploreWindow(window, named: "media-preview-controls")
    }

    func testInlineKeyboardInspectionIgnoresRepeatedWindowCommands() async throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        var commands = [String]()
        reader.onMedia = { _ in commands.append("open") }
        reader.onFullScreenMedia = { _ in commands.append("fullScreen") }
        let (window, viewport, canvas) = try mountDiagram(in: reader)
        defer { window.close() }
        XCTAssertTrue(window.makeFirstResponder(canvas))
        for key in ["o", "f", "+"] {
            for repeating in [false, true] {
                let event = try XCTUnwrap(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: key,
                        charactersIgnoringModifiers: key, isARepeat: repeating, keyCode: 0))
                let previous = viewport.framing.scale
                canvas.keyDown(with: event)
                if key == "+" { XCTAssertGreaterThan(viewport.framing.scale, previous) }
            }
        }
        XCTAssertEqual(commands, ["open", "fullScreen"])
        try await captureExploreWindow(window, named: "media-inline-inspection")
    }

    func testDetachedControlsStayInsideTheSafeAreaAndCompactMenuTracksZoom() async throws {
        _ = NSApplication.shared
        let diagram = try ReaderMedia.mermaid(
            "flowchart TD\nDraft --> Review", filename: "Order.mmd", appearance: NSApp.effectiveAppearance)
        let controller = MediaWindow(diagram)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let viewport = try XCTUnwrap(window.contentView as? MediaViewport)
        viewport.additionalSafeAreaInsets = NSEdgeInsets(top: 18, left: 60, bottom: 32, right: 60)
        controller.showWindow(nil)
        window.setContentSize(NSSize(width: 220, height: 260))
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        viewport.setAccessibilityFocused(true)
        let canvas = try XCTUnwrap(viewport.subviews.first as? MediaCanvas)
        let tray = try XCTUnwrap(viewport.subviews.first { $0.identifier?.rawValue == "MediaControls" })
        XCTAssertTrue(viewport.safeAreaRect.contains(canvas.frame))
        XCTAssertTrue(viewport.safeAreaRect.contains(tray.frame))
        let buttons = try XCTUnwrap(viewport.accessibilityChildren()).compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.compactMap(\.action), [NSSelectorFromString("showMenu")])
        let menu = try XCTUnwrap(canvas.menu)
        let fit = try XCTUnwrap(menu.items.first { $0.action == NSSelectorFromString("fit") })
        XCTAssertFalse(fit.isEnabled)
        canvas.zoom(by: 2)
        XCTAssertTrue(fit.isEnabled)
        XCTAssertFalse(canvas.frame.intersects(tray.frame))
        let zoomedFrame = canvas.frame
        viewport.setAccessibilityFocused(false)
        viewport.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.frame, zoomedFrame)
        viewport.setAccessibilityFocused(true)
        try await captureExploreWindow(window, named: "media-preview-compact")
        menu.performActionForItem(at: menu.index(of: fit))
        XCTAssertNil(viewport.framing.manualScale)
        XCTAssertFalse(fit.isEnabled)
        try await captureExploreWindow(window, named: "media-preview-fit")

        window.setContentSize(NSSize(width: 620, height: 440))
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        XCTAssertTrue(viewport.safeAreaRect.contains(canvas.frame))
        XCTAssertTrue(viewport.safeAreaRect.contains(tray.frame))
        XCTAssertGreaterThan(canvas.frame.width, 220)
        XCTAssertTrue(
            viewport.accessibilityChildren()?.contains {
                ($0 as? NSButton)?.action == NSSelectorFromString("zoomIn")
            } == true)
        try await captureExploreWindow(window, named: "media-preview-expanded")
    }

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
