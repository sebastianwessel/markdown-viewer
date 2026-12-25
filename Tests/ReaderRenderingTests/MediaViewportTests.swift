import AppKit
import XCTest
@testable import ReaderRendering

final class MediaViewportTests: XCTestCase {
    private final class CursorWindow: NSWindow {
        var invalidated = Set<ObjectIdentifier>()

        override func invalidateCursorRects(for view: NSView) {
            invalidated.insert(ObjectIdentifier(view))
            super.invalidateCursorRects(for: view)
        }
    }

    @MainActor
    func testAppearanceChangeUpdatesZoomAndPanCursorWithoutResizing() throws {
        _ = NSApplication.shared
        let large = NSImage(size: NSSize(width: 400, height: 300))
        let small = NSImage(size: NSSize(width: 8, height: 6))
        let media = ReaderMedia(title: "Plan", image: large, appearanceImages: [false: large, true: small])
        let viewport = MediaViewport(media: media, openWindow: {}, toggleFullScreen: {})
        let window = CursorWindow(
            contentRect: NSRect(origin: .zero, size: large.size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = viewport
        viewport.layoutSubtreeIfNeeded()
        viewport.setAccessibilityFocused(true)
        let canvas = try XCTUnwrap(viewport.subviews.first as? MediaCanvas)
        let zoomOut = try XCTUnwrap(
            viewport.accessibilityChildren()?.compactMap { $0 as? NSButton }.first {
                $0.action == NSSelectorFromString("zoomOut")
            })
        let item = try XCTUnwrap(canvas.menu?.items.first { $0.action == zoomOut.action })
        canvas.zoom(by: 2)
        let size = canvas.bounds.size
        XCTAssertTrue(viewport.framing.canPan)
        XCTAssertTrue(zoomOut.isEnabled)
        for dark in [true, false] {
            window.invalidated.removeAll()
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            canvas.viewDidChangeEffectiveAppearance()
            XCTAssertEqual(canvas.bounds.size, size)
            XCTAssertEqual(viewport.framing.imageSize, dark ? small.size : large.size)
            XCTAssertEqual(viewport.framing.manualScale, 2)
            XCTAssertEqual(viewport.framing.canPan, !dark)
            XCTAssertEqual(zoomOut.isEnabled, !dark)
            XCTAssertEqual(item.isEnabled, !dark)
            XCTAssertTrue(window.invalidated.contains(ObjectIdentifier(canvas)))
        }
    }

    @MainActor
    func testDetachedDiagramHasStableMarginsWithoutChangingInlineFraming() throws {
        _ = NSApplication.shared
        let diagram = try ReaderMedia.mermaid(
            "flowchart LR\nA --> B", filename: "Atlas", appearance: NSApp.effectiveAppearance)
        for detached in [false, true] {
            let open: (() -> Void)? = detached ? nil : {}
            let viewport = MediaViewport(media: diagram, openWindow: open, toggleFullScreen: {})
            viewport.frame.size = CGSize(width: 720, height: 480)
            viewport.layoutSubtreeIfNeeded()
            let canvas = try XCTUnwrap(viewport.subviews.first as? MediaCanvas)
            let margin = detached ? ReaderChrome.inset : 0
            let expected = viewport.bounds.insetBy(dx: margin, dy: margin)
            XCTAssertEqual(canvas.frame, expected)
            viewport.setAccessibilityFocused(true)
            viewport.layoutSubtreeIfNeeded()
            XCTAssertEqual(canvas.frame, expected)
            XCTAssertNotNil(canvas.menu?.items.first?.image)
        }
    }

    func testSmallAndLargeMediaFitAndStayCenteredDuringResize() {
        for size in [CGSize(width: 50, height: 100), CGSize(width: 3000, height: 1200)] {
            var framing = MediaFraming(imageSize: size)
            for viewport in [CGSize(width: 800, height: 500), CGSize(width: 500, height: 800)] {
                framing.resize(viewport)
                let rect = framing.imageRect
                XCTAssertTrue(rect.width == viewport.width || rect.height == viewport.height)
                XCTAssertEqual(rect.midX, viewport.width / 2)
                XCTAssertEqual(rect.midY, viewport.height / 2)
                XCTAssertLessThanOrEqual(rect.width, viewport.width)
                XCTAssertLessThanOrEqual(rect.height, viewport.height)
            }
        }
    }

    func testZoomAnchorPanLimitsAndRestoringFit() {
        var framing = MediaFraming(imageSize: CGSize(width: 500, height: 200))
        framing.resize(CGSize(width: 500, height: 200))
        XCTAssertFalse(framing.canPan)
        framing.zoom(by: 2, around: CGPoint(x: 125, y: 50))
        XCTAssertTrue(framing.canPan)
        XCTAssertEqual(framing.imageRect.origin, CGPoint(x: -125, y: -50))
        framing.pan(dx: -2000, dy: 3000)
        XCTAssertEqual(framing.imageRect.origin, CGPoint(x: -500, y: 0))
        framing.resize(CGSize(width: 800, height: 600))
        XCTAssertEqual(framing.scale, 2)
        framing.fit()
        XCTAssertEqual(framing.scale, 1.6)
        XCTAssertEqual(framing.imageRect, CGRect(x: 0, y: 140, width: 800, height: 320))
    }

    func testZoomNeverReversesDirectionWhenResizingAtALimit() {
        var framing = MediaFraming(imageSize: CGSize(width: 400, height: 300))
        framing.resize(framing.imageSize)
        framing.zoom(by: 1, around: .zero)
        XCTAssertNil(framing.manualScale)
        framing.zoom(by: .greatestFiniteMagnitude, around: .zero)
        let maximum = framing.scale
        framing.resize(CGSize(width: 200, height: 150))
        XCTAssertFalse(framing.canZoomIn)
        framing.zoom(by: 1.25, around: .zero)
        XCTAssertEqual(framing.scale, maximum)
        framing.zoom(by: 0.8, around: .zero)
        XCTAssertEqual(framing.scale, maximum * 0.8)
        framing.zoom(by: 0, around: .zero)
        let minimum = framing.scale
        framing.resize(framing.imageSize)
        XCTAssertFalse(framing.canZoomOut)
        framing.zoom(by: 0.8, around: .zero)
        XCTAssertEqual(framing.scale, minimum)
        framing.zoom(by: 1.25, around: .zero)
        XCTAssertEqual(framing.scale, minimum * 1.25)
    }

    @MainActor
    func testRestoredInspectorKeepsCurrentImageDimensionsAndSupportsCopy() throws {
        _ = NSApplication.shared
        let image = NSImage(size: NSSize(width: 50, height: 100))
        var old = MediaFraming(imageSize: NSSize(width: 200, height: 100))
        old.resize(NSSize(width: 400, height: 300))
        old.zoom(by: 2, around: .zero)
        let viewport = MediaViewport(media: ReaderMedia(title: "Trail", image: image), toggleFullScreen: {})
        viewport.restoreFraming(old)
        viewport.frame.size = old.viewportSize
        viewport.layoutSubtreeIfNeeded()
        XCTAssertEqual(viewport.framing.manualScale, old.manualScale)
        XCTAssertEqual(viewport.framing.imageSize, image.size)
        let canvas = try XCTUnwrap(viewport.nextKeyView as? MediaCanvas)
        let copy = #selector(NSText.copy(_:))
        XCTAssertTrue(canvas.responds(to: copy))
        XCTAssertTrue(canvas.menu?.items.first(where: { $0.action == copy })?.target === canvas)
    }

    @MainActor
    func testVisibleAttachmentsHaveHitTestableControls() throws {
        _ = NSApplication.shared
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let view = ReaderView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 1400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        try view.openDocument(at: examples.appendingPathComponent("Field-Notes.md"))
        view.layoutSubtreeIfNeeded()
        let layout = try XCTUnwrap(view.textView.textLayoutManager)
        layout.ensureLayout(for: layout.documentRange)
        layout.textViewportLayoutController.layoutViewport()
        view.layoutSubtreeIfNeeded()
        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
        }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let viewports = descendants(view.textView).compactMap { $0 as? MediaViewport }
        XCTAssertEqual(viewports.count, 2)
        for viewport in viewports {
            let canvas = try XCTUnwrap(viewport.subviews.first as? MediaCanvas)
            let point = canvas.convert(NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: view.superview)
            XCTAssertTrue(view.hitTest(point) === canvas, "Expected the rendered diagram or image to receive pointer events.")
        }
    }

    @MainActor
    func testAccessibilityTreeExposesMediaGroupsAndWorkingActions() throws {
        _ = NSApplication.shared
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let view = ReaderView()
        view.onMedia = { _ in }
        view.onFullScreenMedia = { _ in }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 1400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        try view.openDocument(at: examples.appendingPathComponent("Field-Notes.md"))
        view.layoutSubtreeIfNeeded()
        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
        }
        func tree(_ element: NSAccessibilityProtocol) -> [NSAccessibilityProtocol] {
            [element] + (element.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityProtocol }.flatMap(tree)
        }
        let accessible = tree(window)
        XCTAssertTrue(accessible.contains { $0 as AnyObject === view.textView })
        let groups = accessible.compactMap { $0 as? MediaViewport }
        XCTAssertEqual(groups.count, 2)
        for group in groups {
            XCTAssertFalse(group.accessibilityLabel()?.isEmpty ?? true)
            XCTAssertTrue(group.accessibilityParent() as AnyObject === view)
            group.setAccessibilityFocused(true)
            let buttons = tree(group).compactMap { $0 as? NSButton }
            XCTAssertEqual(buttons.count, 5)
            let zoom = try XCTUnwrap(buttons.first { $0.action == NSSelectorFromString("zoomIn") })
            let fit = try XCTUnwrap(buttons.first { $0.action == NSSelectorFromString("fit") })
            XCTAssertFalse(fit.isEnabled)
            XCTAssertFalse(
                try XCTUnwrap(group.accessibilityCustomActions()).contains { $0.name == fit.accessibilityLabel() })
            XCTAssertFalse(zoom.accessibilityLabel()?.isEmpty ?? true)
            let original = group.framing.scale
            _ = zoom.accessibilityPerformPress()
            XCTAssertGreaterThan(group.framing.scale, original)
            XCTAssertTrue(fit.isEnabled)
            XCTAssertTrue(
                try XCTUnwrap(group.accessibilityCustomActions()).contains { $0.name == fit.accessibilityLabel() })
            group.setAccessibilityFocused(false)
        }
    }

    @MainActor
    func testFloatingControlsDoNotReframeMediaAndCompactActionsRemainAvailable() throws {
        _ = NSApplication.shared
        let image = NSImage(size: NSSize(width: 25, height: 25))
        let media = ReaderMedia(title: "Trail", image: image)
        let viewport = MediaViewport(media: media, openWindow: {}, toggleFullScreen: {})
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 550, height: 390))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.addSubview(viewport)
        viewport.frame = host.bounds
        viewport.layoutSubtreeIfNeeded()
        let canvas = try XCTUnwrap(viewport.subviews.first as? MediaCanvas)
        let tray = try XCTUnwrap(viewport.subviews.first { $0.identifier?.rawValue == "MediaControls" })
        func buttons(in view: NSView) -> [NSButton] {
            view.subviews.compactMap { $0 as? NSButton } + view.subviews.flatMap { buttons(in: $0) }
        }
        let zoom = try XCTUnwrap(buttons(in: tray).first { $0.action == NSSelectorFromString("zoomIn") })
        XCTAssertEqual(zoom.frame.width, ReaderChrome.actionSize)
        XCTAssertEqual(zoom.frame.height, ReaderChrome.actionSize)
        if #available(macOS 26, *) { XCTAssertTrue(tray is NSGlassEffectView) }
        let center = zoom.convert(NSPoint(x: zoom.bounds.midX, y: zoom.bounds.midY), to: host)
        XCTAssertTrue(tray.isHidden)
        XCTAssertEqual(canvas.frame, viewport.bounds)
        XCTAssertTrue(viewport.hitTest(center) === canvas)
        let initialFit = canvas.framing.imageRect
        func tracking(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: center, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 1, trackingNumber: 1, userData: nil))
        }
        viewport.mouseEntered(with: try tracking(.mouseEntered))
        XCTAssertFalse(tray.isHidden)
        XCTAssertTrue(viewport.hitTest(center) === zoom)
        XCTAssertEqual(canvas.framing.imageRect, initialFit)
        zoom.performClick(nil)
        let manualRect = canvas.framing.imageRect
        XCTAssertTrue(window.firstResponder === canvas)
        XCTAssertTrue(viewport.hitTest(center) === zoom)
        let scale = try XCTUnwrap(zoom.superview?.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertFalse(scale.isHidden)
        XCTAssertEqual(scale.stringValue, canvas.accessibilityValue() as? String)
        XCTAssertFalse(scale.frame.intersects(zoom.frame))
        XCTAssertGreaterThan(manualRect.width, initialFit.width)
        viewport.mouseExited(with: try tracking(.mouseExited))
        XCTAssertTrue(tray.isHidden)
        XCTAssertTrue(viewport.hitTest(center) === canvas)
        XCTAssertEqual(canvas.framing.imageRect, manualRect)
        let down = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\u{f701}",
                charactersIgnoringModifiers: "\u{f701}", isARepeat: false, keyCode: 125))
        window.firstResponder?.keyDown(with: down)
        XCTAssertGreaterThan(canvas.framing.imageRect.minY, manualRect.minY)
        XCTAssertFalse(tray.isHidden)
        let plus = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, characters: "+",
                                                  charactersIgnoringModifiers: "+", isARepeat: false, keyCode: 24))
        canvas.keyDown(with: plus)
        XCTAssertFalse(tray.isHidden)
        XCTAssertGreaterThan(canvas.framing.imageRect.width, manualRect.width)
        viewport.frame.size = NSSize(width: 65, height: 38)
        viewport.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.frame, viewport.bounds)
        let buttons = try XCTUnwrap(viewport.accessibilityChildren()).compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.count, 1)
        XCTAssertEqual(buttons.first?.action, NSSelectorFromString("showMenu"))
        XCTAssertTrue(scale.isHidden)
        let menu = try XCTUnwrap(canvas.menu)
        canvas.zoom(by: .greatestFiniteMagnitude)
        let item = try XCTUnwrap(menu.items.first { $0.action == zoom.action })
        XCTAssertFalse(item.isEnabled)
        XCTAssertFalse(zoom.isEnabled)
        let actions = try XCTUnwrap(viewport.accessibilityCustomActions())
        XCTAssertEqual(actions.map(\.name), menu.items.filter { !$0.isSeparatorItem && $0.isEnabled }.map(\.title))
        canvas.fit()
        XCTAssertTrue(item.isEnabled)
        XCTAssertTrue(zoom.isEnabled)
    }

    @MainActor
    func testKeyboardTraversalRevealsControlsUntilFocusLeaves() async throws {
        _ = NSApplication.shared
        let image = NSImage(size: NSSize(width: 50, height: 50))
        let viewport = MediaViewport(media: ReaderMedia(title: "Trail", image: image), toggleFullScreen: {})
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
        host.addSubview(field)
        host.addSubview(viewport)
        viewport.frame = NSRect(x: 0, y: 25, width: 400, height: 275)
        host.layoutSubtreeIfNeeded()
        let canvas = try XCTUnwrap(viewport.subviews.first as? MediaCanvas)
        let tray = try XCTUnwrap(viewport.subviews.first { $0.identifier?.rawValue == "MediaControls" })
        field.nextKeyView = canvas
        window.makeFirstResponder(field)
        XCTAssertTrue(tray.isHidden)
        window.selectKeyView(following: field)
        XCTAssertTrue(window.firstResponder === canvas)
        XCTAssertFalse(tray.isHidden)
        window.makeFirstResponder(field)
        await Task.yield()
        XCTAssertTrue(tray.isHidden)
    }

    @MainActor
    func testInlineZoomSurvivesScrollingOffscreenAndBack() throws {
        _ = NSApplication.shared
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let view = ReaderView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 360),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        try view.openDocument(at: examples.appendingPathComponent("Field-Notes.md"))
        func updateLayout() {
            view.layoutSubtreeIfNeeded()
            view.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
            }
        }
        updateLayout()
        let first = try XCTUnwrap(view.textView.subviews.compactMap { $0 as? MediaViewport }.first)
        let canvas = try XCTUnwrap(first.subviews.first as? MediaCanvas)
        canvas.zoom(by: 2)
        let scale = canvas.framing.scale
        view.scrollToHeading(id: "equipment-1")
        updateLayout()
        XCTAssertNil(first.superview)
        view.textView.scrollToBeginningOfDocument(nil)
        updateLayout()
        let restored = try XCTUnwrap(view.textView.subviews.compactMap { $0 as? MediaViewport }.first)
        XCTAssertEqual(restored.framing.scale, scale)
    }

    @MainActor
    func testReaderProvidesInteractiveMediaWhilePreviewAndLinkedImagesStayStatic() throws {
        _ = NSApplication.shared
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let view = ReaderView()
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 800)
        for enabled in [true, false] {
            view.allowsMediaInspection = enabled
            try view.openDocument(at: examples.appendingPathComponent("Field-Notes.md"))
            let text = view.textView.attributedString()
            var attachments: [MediaAttachment] = []
            text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                if let media = value as? MediaAttachment { attachments.append(media) }
            }
            XCTAssertEqual(attachments.count, 2)
            for attachment in attachments {
                XCTAssertEqual(attachment.isInteractive, enabled)
            }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.copyItem(at: examples.appendingPathComponent("Assets/Trail profile.svg"),
                                         to: directory.appendingPathComponent("trail.svg"))
        let file = directory.appendingPathComponent("linked.md")
        try "[![Trail](trail.svg)](https://example.org)".write(to: file, atomically: true, encoding: .utf8)
        view.allowsMediaInspection = true
        try view.openDocument(at: file)
        let text = view.textView.attributedString()
        let linked = try XCTUnwrap(text.attribute(.attachment, at: 0, effectiveRange: nil) as? MediaAttachment)
        XCTAssertFalse(linked.isInteractive)
        XCTAssertEqual((text.attribute(.link, at: 0, effectiveRange: nil) as? URL)?.host, "example.org")
    }
}
