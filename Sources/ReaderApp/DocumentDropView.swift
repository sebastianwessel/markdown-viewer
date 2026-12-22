import AppKit
import ReaderRendering
import SwiftUI

/// A document drop opens one local file in a separate tab. Never interpret
/// dragged text, links or promised files as a request to read a document.
@MainActor
final class DocumentDropView: NSView {
    var canOpen: (() -> Bool)?
    var openTab: ((URL) -> Bool)?
    private var feedback: NSView?
    private var pending: URL?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    private func candidate(_ pasteboard: NSPasteboard) -> URL? {
        guard canOpen?() == true, let items = pasteboard.pasteboardItems, items.count == 1,
            let value = items[0].string(forType: .fileURL),
            let url = URL(string: value), url.isFileURL, (url.host ?? "").isEmpty,
            !url.hasDirectoryPath, ReaderView.isMarkdownFile(url)
        else { return nil }
        let file = url.standardizedFileURL
        return ReaderWindow.isReadableOriginal(file) ? file : nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        preview(sender.draggingPasteboard, actions: sender.draggingSourceOperationMask)
    }

    func preview(_ pasteboard: NSPasteboard, actions: NSDragOperation) -> NSDragOperation {
        guard !actions.isDisjoint(with: [.link, .copy]), let file = candidate(pasteboard) else {
            hideFeedback()
            return []
        }
        if pending != file {
            hideFeedback()
            pending = file
            showFeedback(for: file)
        }
        return actions.contains(.link) ? .link : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { hideFeedback() }
    override func draggingEnded(_ sender: NSDraggingInfo) { hideFeedback() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        open(sender.draggingPasteboard)
    }

    func open(_ pasteboard: NSPasteboard) -> Bool {
        defer { hideFeedback() }
        guard let pending, let file = candidate(pasteboard), pending == file else { return false }
        return openTab?(file) == true
    }

    private func showFeedback(for file: URL) {
        let target = NSView(frame: safeAreaRect.insetBy(dx: 6, dy: 6))
        target.autoresizingMask = [.width, .height]
        target.wantsLayer = true
        target.layer?.borderColor = NSColor.controlAccentColor.cgColor
        target.layer?.borderWidth = 2
        target.layer?.cornerRadius = 16
        target.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
        let label = NSTextField(labelWithString: sidebarString("Open in New Tab"))
        label.font = .preferredFont(forTextStyle: .headline)
        let document = NSTextField(labelWithString: file.lastPathComponent)
        document.font = .preferredFont(forTextStyle: .callout)
        document.textColor = .secondaryLabelColor
        let content = NSView()
        // Include the line fragment padding used by truncating text cells.
        let natural = max(label.intrinsicContentSize.width, document.intrinsicContentSize.width)
        let width = min(max(0, target.bounds.width - 56), 320, ceil(natural) + 8)
        var y: CGFloat = 10
        for field in [document, label] {
            field.alignment = .center
            field.maximumNumberOfLines = 1
            field.lineBreakMode = .byTruncatingMiddle
            field.frame = NSRect(x: 16, y: y, width: width, height: field.intrinsicContentSize.height)
            content.addSubview(field)
            y = field.frame.maxY + 2
        }
        content.frame.size = NSSize(width: width + 32, height: y + 8)
        let badge = ReaderChrome.glass(around: content)
        badge.frame.size = content.frame.size
        let center = NSPoint(x: target.bounds.midX - badge.bounds.midX, y: target.bounds.midY - badge.bounds.midY)
        badge.setFrameOrigin(center)
        badge.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        target.addSubview(badge)
        addSubview(target)
        feedback = target
        if window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            badge.setFrameOrigin(NSPoint(x: center.x, y: center.y - 8))
            NSAnimationContext.animate(.snappy(duration: 0.22)) { badge.setFrameOrigin(center) }
        }
    }

    private func hideFeedback() {
        pending = nil
        feedback?.removeFromSuperview()
        feedback = nil
    }
}
