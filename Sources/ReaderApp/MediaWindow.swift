import AppKit
import ReaderRendering

@MainActor
final class MediaWindow: NSWindowController, NSWindowDelegate {
    private let closeAfterFullScreen: Bool
    var didClose: (() -> Void)?

    init(_ media: ReaderMedia, closeAfterFullScreen: Bool = false) {
        self.closeAfterFullScreen = closeAfterFullScreen
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        let viewport = MediaViewport(media: media) { [weak window] in window?.toggleFullScreen(nil) }
        window.contentView = viewport
        window.initialFirstResponder = viewport.nextKeyView
        window.minSize = NSSize(width: 220, height: 160)
        window.title = media.title.split(whereSeparator: \.isNewline).first.map(String.init) ?? localized("Media")
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.delegate = self
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    func windowDidExitFullScreen(_ notification: Notification) {
        if closeAfterFullScreen { close() }
    }

    func windowWillClose(_ notification: Notification) { didClose?() }
}
