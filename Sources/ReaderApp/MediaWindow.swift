import AppKit
import ReaderRendering

@MainActor
final class MediaWindow: NSWindowController, NSWindowDelegate {
    private let closeAfterFullScreen: Bool
    var didClose: (() -> Void)?

    /// Fit the aspect ratio of both portrait diagrams and wide photographs
    /// on the active screen while keeping the native window controls usable.
    static func initialSize(for image: NSSize, visibleFrame: NSRect) -> NSSize {
        let width = min(1100, visibleFrame.width * 0.8)
        let height = min(840, visibleFrame.height * 0.8)
        guard image.width > 0, image.height > 0 else { return NSSize(width: width, height: height) }
        let scale = min(width / image.width, height / image.height)
        return NSSize(
            width: min(width, max(360, floor(image.width * scale))),
            height: min(height, max(240, floor(image.height * scale))))
    }

    init(_ media: ReaderMedia, closeAfterFullScreen: Bool = false) {
        self.closeAfterFullScreen = closeAfterFullScreen
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let available = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1000, height: 750)
        let size = Self.initialSize(for: media.image.size, visibleFrame: available)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false, screen: screen)
        super.init(window: window)
        let viewport = MediaViewport(media: media) { [weak window] in window?.toggleFullScreen(nil) }
        window.contentView = viewport
        window.initialFirstResponder = viewport.nextKeyView
        window.minSize = NSSize(width: 220, height: 160)
        window.title = media.title.split(whereSeparator: \.isNewline).first.map(String.init) ?? localized("Media")
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.delegate = self
        window.setFrameOrigin(
            NSPoint(
                x: floor(available.midX - window.frame.width / 2), y: floor(available.midY - window.frame.height / 2)))
    }

    required init?(coder: NSCoder) { nil }

    func windowDidExitFullScreen(_ notification: Notification) {
        if closeAfterFullScreen { close() }
    }

    func windowWillClose(_ notification: Notification) { didClose?() }
}
