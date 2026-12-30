import AppKit

/// The same disclosure occupies the existing top margin in Read and Live.
@MainActor
package final class DocumentHeaderButton: ReaderActionButton {
    package init(title: String, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        ReaderChrome.configureAction(self, title: title, symbol: "chevron.forward")
        self.title = title + " · YAML"
        imagePosition = .imageLeading
        font = .preferredFont(forTextStyle: .callout)
        contentTintColor = .secondaryLabelColor
        lineBreakMode = .byTruncatingTail
        self.target = target
        self.action = action
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    package func position(origin: NSPoint, width: CGFloat, expanded: Bool) {
        if isAccessibilityExpanded() != expanded {
            image = NSImage(
                systemSymbolName: expanded ? "chevron.down" : "chevron.forward", accessibilityDescription: nil)
            setAccessibilityExpanded(expanded)
        }
        let height = min(origin.y, ReaderChrome.actionSize)
        let rect = NSRect(
            x: origin.x - ReaderChrome.gap, y: (origin.y - height) / 2,
            width: min(fittingSize.width + ReaderChrome.gap, max(0, width - origin.x * 2)), height: height)
        if frame != rect { frame = rect }
    }

    package static func drawPanel(_ rect: NSRect) {
        let panel = NSBezierPath(roundedRect: rect, xRadius: ReaderChrome.gap, yRadius: ReaderChrome.gap)
        MarkdownWritingBlocks.panelColor.setFill()
        panel.fill()
        NSColor.separatorColor.setStroke()
        panel.stroke()
    }
}

/// Keep properties outside the rendered string, so opening the header never
/// changes source offsets for selections, comments, citations or Find.
@MainActor
final class ReadDocumentHeader {
    let button: DocumentHeaderButton
    private(set) var preview: NSTextView?
    private var measuredWidth: CGFloat?
    private var measuredSize: ReaderTextSize?
    private var reservedHeight: CGFloat = 0

    init(button: DocumentHeaderButton) {
        self.button = button
    }

    func close() {
        if let preview, let window = preview.window, window.firstResponder === preview {
            window.makeFirstResponder(preview.superview)
        }
        preview?.removeFromSuperview()
        preview = nil
        measuredWidth = nil
        reservedHeight = 0
    }

    func layout(
        in host: MediaTextView, source: String, header: DocumentFrontMatter, size: ReaderTextSize,
        inset: NSSize, width: CGFloat, expanded: Bool
    ) -> CGFloat {
        let origin = NSPoint(x: inset.width, y: inset.height)
        let raw = source as NSString
        let body = header.bodyStart(in: raw)
        let hasBody = body < raw.length
        if button.isHidden == hasBody { button.isHidden = !hasBody }
        button.position(origin: origin, width: width, expanded: expanded)
        guard expanded || !hasBody else {
            close()
            return 0
        }

        let column = max(1, width - inset.width * 2)
        if measuredWidth == column, measuredSize == size, let preview {
            preview.setFrameOrigin(NSPoint(x: origin.x - ReaderChrome.gap, y: origin.y))
            return reservedHeight
        }
        let view = preview ?? NSTextView(frame: .zero)
        if preview == nil {
            view.isEditable = false
            view.isSelectable = true
            view.drawsBackground = false
            view.usesAdaptiveColorMappingForDarkAppearance = false
            view.textContainerInset = NSSize(width: ReaderChrome.gap, height: 0)
            view.textContainer?.lineFragmentPadding = 0
            view.isVerticallyResizable = false
            view.setAccessibilityLabel(button.title)
            host.addSubview(view)
            preview = view
        }
        guard let storage = view.textStorage, let layout = view.layoutManager, let container = view.textContainer else {
            return 0
        }
        let scale = CGFloat(size.rawValue) / ReaderTextStyle.bodySize
        if measuredSize != size || measuredWidth == nil {
            let code = raw.substring(with: header.headerRange).trimmingCharacters(in: .newlines)
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = MarkdownWritingStyle.liveLineHeight * scale
            storage.setAttributedString(
                NSAttributedString(
                    string: code,
                    attributes: [
                        .font: MarkdownWritingStyle.liveCodeFont(scale: scale),
                        .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
                    ]))
            CodeHighlighter.highlight(storage, range: NSRange(0..<storage.length), language: "yaml")
        }
        container.widthTracksTextView = false
        container.size = NSSize(width: column, height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let height = ceil(layout.usedRect(for: container).height)
        view.frame = NSRect(
            x: origin.x - ReaderChrome.gap, y: origin.y, width: column + 2 * ReaderChrome.gap, height: height)
        let separator = raw.substring(with: NSRange(header.headerRange.upperBound..<body))
        reservedHeight = height + CGFloat(separator.count) * MarkdownWritingStyle.liveLineHeight * scale
        measuredWidth = column
        measuredSize = size
        return reservedHeight
    }
}
