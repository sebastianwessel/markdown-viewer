import AppKit
import ScreenCaptureKit
import XCTest

@MainActor
func captureExploreWindow(_ window: NSWindow, named name: String) async throws {
    guard let path = ProcessInfo.processInfo.environment["MD_EXPLORE_CAPTURE"], !path.isEmpty else { return }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    if let appearance = ProcessInfo.processInfo.environment["MD_EXPLORE_APPEARANCE"] {
        window.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
    }
    window.makeKeyAndOrderFront(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(500))
    // Mounted views are the reliable default for sheets, secondary windows
    // and localized test hosts. Opt into the window compositor only for glass.
    if ProcessInfo.processInfo.environment["MD_EXPLORE_CONTENT_ONLY"] != "0" {
        func capture(_ view: NSView, suffix: String) throws {
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            // Detached system materials cache with an empty backdrop. Use the
            // actual window color behind transparent pixels so labels stay legible.
            if let context = NSGraphicsContext(bitmapImageRep: bitmap) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                view.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    NSRect(origin: .zero, size: bitmap.size).fill(using: .destinationOver)
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: folder.appendingPathComponent(name + suffix + ".png"))
        }
        try capture(XCTUnwrap(window.contentView), suffix: "-content")
        if let titlebar = window.standardWindowButton(.closeButton)?.superview, !titlebar.bounds.isEmpty {
            try capture(titlebar, suffix: "-titlebar")
        }
        return
    }
    // Request just the mounted test window, including its composited toolbar,
    // tint, focus and materials. Never request a screen or another app's window.
    let number = try XCTUnwrap(CGWindowID(exactly: window.windowNumber))
    let available = try await SCShareableContent.currentProcess
    let ownWindow = try XCTUnwrap(available.windows.first { $0.windowID == number })
    let filter = SCContentFilter(desktopIndependentWindow: ownWindow)
    let configuration = SCStreamConfiguration()
    configuration.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
    configuration.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
    configuration.ignoreShadowsSingleWindow = true
    configuration.showsCursor = false
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    let bitmap = NSBitmapImageRep(cgImage: image)
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: folder.appendingPathComponent(name + ".png"))
}

@MainActor
func captureAlert(_ alert: NSAlert, named name: String) async throws {
    guard ProcessInfo.processInfo.environment["MD_EXPLORE_CAPTURE"]?.isEmpty == false else { return }
    alert.layout()
    defer { alert.window.orderOut(nil) }
    try await captureExploreWindow(alert.window, named: name)
}
