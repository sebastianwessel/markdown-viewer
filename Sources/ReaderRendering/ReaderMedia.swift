import AppKit
import UniformTypeIdentifiers

public struct ReaderMedia {
    public let title: String
    public let image: NSImage
    let diagram: DiagramArtwork?
    let appearanceImages: [Bool: NSImage]

    /// Keep a standalone illustration at the same scale in Read and Live.
    package static func illustrationHeight(for size: CGSize, width: CGFloat) -> CGFloat {
        min(420, max(64, width * size.height / size.width))
    }

    package static func isMermaidFile(_ url: URL) -> Bool {
        ["mmd", "mermaid"].contains(url.pathExtension.lowercased())
    }

    @MainActor
    package static func mermaid(_ source: String, filename: String, appearance: NSAppearance) throws -> ReaderMedia {
        let diagram = try DiagramArtwork(source: source, appearance: appearance)
        let image = try diagram.requiredImage(for: appearance)
        // The inspector titles the window with the first line and exposes the full description to VoiceOver.
        return ReaderMedia(title: filename + "\n" + diagram.accessibilityDescription, image: image, diagram: diagram)
    }

    @MainActor
    package var diagramWarning: String? { diagram?.warnings.first?.diagnostic }

    @MainActor
    public func image(for appearance: NSAppearance) -> NSImage {
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return diagram?.image(for: appearance) ?? appearanceImages[dark] ?? image
    }

    init(title: String, image: NSImage, diagram: DiagramArtwork? = nil, appearanceImages: [Bool: NSImage] = [:]) {
        self.title = title
        self.image = image
        self.diagram = diagram
        self.appearanceImages = appearanceImages
    }
}

/// Reader and inspector share the same vector art. Render a second palette only
/// when a window actually displays the diagram in the other appearance.
@MainActor
final class DiagramArtwork {
    /// Parsing, layout and PDFs of recently shown sources. Reloads, history and
    /// comparisons often present the same diagram again.
    @MainActor
    final class Drawing {
        fileprivate let renderer: MermaidRenderer
        private var variants: [Bool: NSImage] = [:]

        fileprivate init(_ source: String) throws { renderer = try MermaidRenderer(source) }

        fileprivate func image(dark: Bool) throws -> NSImage {
            if let image = variants[dark] { return image }
            let image = try renderer.image(dark: dark)
            variants[dark] = image
            return image
        }
    }

    private static let drawings: NSCache<NSString, Drawing> = {
        let cache = NSCache<NSString, Drawing>()
        cache.countLimit = 64
        cache.totalCostLimit = 1024 * 1024
        return cache
    }()

    let drawing: Drawing
    var warnings: [MermaidRenderingError] { drawing.renderer.warnings }
    var accessibilityDescription: String { drawing.renderer.accessibilityDescription }
    /// An attachment labels its own image, so never share one between views.
    private var variants: [Bool: NSImage] = [:]

    init(source: String, appearance: NSAppearance) throws {
        // The palette includes the system accent color.
        var accent: NSColor?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            accent = NSColor.controlAccentColor.usingColorSpace(.sRGB)
        }
        let key = "\(accent?.description ?? "")\n\(source)" as NSString
        if let known = Self.drawings.object(forKey: key) {
            drawing = known
        } else {
            drawing = try Drawing(source)
        }
        _ = try requiredImage(for: appearance)
        Self.drawings.setObject(drawing, forKey: key, cost: source.utf8.count)
    }

    func image(for appearance: NSAppearance) -> NSImage? { try? requiredImage(for: appearance) }

    func requiredImage(for appearance: NSAppearance) throws -> NSImage {
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if let image = variants[dark] { return image }
        guard let image = try drawing.image(dark: dark).copy() as? NSImage else {
            throw MermaidRenderingError(message: diagramString("draw"))
        }
        variants[dark] = image
        return image
    }
}

enum ReaderFiles {
    static func image(_ path: String, below directory: URL) -> URL? {
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let url = root.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
        guard url.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/") else { return nil }
        let ext = url.pathExtension.lowercased()
        // Launch Services can be unavailable to a Quick Look extension.
        let commonFormats = ["jpg", "jpeg", "png", "svg", "gif", "webp", "avif"]
        guard commonFormats.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .image) == true else {
            return nil
        }
        return url
    }
}

final class MediaAttachment: NSTextAttachment {
    let title: String
    weak var reader: ReaderView?
    var standsAlone = false
    var savedFraming: MediaFraming?
    var diagram: DiagramArtwork?
    var appearanceImages: [Bool: NSImage] = [:]
    var displayWidth: CGFloat?
    var displayHeight: CGFloat?
    var media: ReaderMedia? {
        resolvedImage.map { ReaderMedia(title: title, image: $0, diagram: diagram, appearanceImages: appearanceImages) }
    }
    private(set) var resolvedImage: NSImage?

    init(image: NSImage?, title: String) {
        self.title = title
        super.init(data: nil, ofType: nil)
        if let image {
            install(image)
        } else {
            // Reserve a single text position so loading cannot move a user's selection.
            let label = NSAttributedString(
                string: title,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 14),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ])
            self.image = NSImage(size: label.size(), flipped: false) { bounds in
                label.draw(in: bounds)
                return true
            }
            self.image?.accessibilityDescription = title
        }
    }

    func install(_ image: NSImage) {
        resolvedImage = image
        self.image = image
        image.accessibilityDescription = title
    }

    required init?(coder: NSCoder) { nil }

    var isInteractive: Bool { reader != nil && resolvedImage != nil }

    override func attachmentBounds(
        for textContainer: NSTextContainer?, proposedLineFragment lineFrag: NSRect,
        glyphPosition position: NSPoint, characterIndex charIndex: Int
    ) -> NSRect {
        fittedBounds(textContainer, width: lineFrag.width)
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any], location: NSTextLocation,
        textContainer: NSTextContainer?, proposedLineFragment: CGRect,
        position: CGPoint
    ) -> CGRect {
        fittedBounds(textContainer, width: proposedLineFragment.width)
    }

    func fittedBounds(_ textContainer: NSTextContainer?, width: CGFloat, standalone: Bool = false) -> CGRect {
        guard let size = image?.size, size.width > 0 else { return .zero }
        let padding = (textContainer?.lineFragmentPadding ?? 0) * 2
        let available = max(1, width - padding)
        // HTML dimensions size the image, never its alternative text. Small
        // badges still need a readable label while offline or loading.
        if resolvedImage != nil, displayWidth != nil || displayHeight != nil, size.height > 0 {
            let ratio = min(
                available / size.width, (displayWidth ?? .greatestFiniteMagnitude) / size.width,
                (displayHeight ?? .greatestFiniteMagnitude) / size.height)
            return NSRect(x: 0, y: 0, width: size.width * ratio, height: size.height * ratio)
        }
        if (isInteractive && standsAlone) || (standalone && resolvedImage != nil) {
            let frameWidth = diagram == nil ? min(available, max(size.width, 180)) : available
            let height = ReaderMedia.illustrationHeight(for: size, width: frameWidth)
            return NSRect(x: 0, y: 0, width: frameWidth, height: height)
        }
        let scale = min(1, available / size.width)
        return NSRect(origin: .zero, size: NSSize(width: size.width * scale, height: size.height * scale))
    }
}

/// Position interactive views at TextKit's attachment frames. Only attachments
/// in visible layout fragments need a native control hierarchy.
@MainActor
final class MediaTextView: NSTextView {
    var documentHeader: ReadDocumentHeader?
    var headerHeight: CGFloat = 0

    // NSTextView reserves its insets symmetrically. Shift that extra space to
    // the top, so a long header never creates a second blank page at the end.
    override var textContainerOrigin: NSPoint {
        var origin = super.textContainerOrigin
        origin.y += headerHeight / 2
        return origin
    }

    var printTextSize: ReaderTextSize?
    var readingScale: CGFloat {
        CGFloat((printTextSize ?? (enclosingScrollView as? ReaderView)?.textSize ?? .standard).rawValue)
            / ReaderTextStyle.bodySize
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        if let frame = documentHeader?.preview?.frame, frame.intersects(rect) {
            DocumentHeaderButton.drawPanel(frame)
        }
        drawMarkdownBlocks(in: rect)
        drawCodePanels(in: rect)
        drawChangeMarks(in: rect)
        commentMargin.drawHighlights(in: self, dirty: rect)
        (enclosingScrollView as? ReaderView)?.drawAssistantHighlights(in: rect)
    }

    let commentMargin = CommentMargin()
    var changeMarks: [ReaderChangeMark] = []
    var codeBlocks: [Int: ReaderCodeBlock] = [:]
    var codeButtons: [Int: CodeCopyButton] = [:]
    var allowsCodeCopy = true
    private var selectionBeforeClick: NSRange?

    override func mouseDown(with event: NSEvent) {
        let reader = enclosingScrollView as? ReaderView
        reader?.dismissSelectionActions()
        selectionBeforeClick =
            reader?.selectionActions != nil
                && event.modifierFlags.intersection([.control, .command, .option]).isEmpty ? selectedRange() : nil
        super.mouseDown(with: event)
        // NSTextView can track the entire drag in mouseDown, consuming mouseUp.
        if NSEvent.pressedMouseButtons & 1 == 0 { finishSelection() }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        finishSelection()
    }

    private func finishSelection() {
        guard let before = selectionBeforeClick else { return }
        selectionBeforeClick = nil
        guard before != selectedRange() else { return }
        (enclosingScrollView as? ReaderView)?.finishSelection()
    }

    func setCodeBlocks(_ blocks: [Int: ReaderCodeBlock], allowsCopy: Bool) {
        for button in codeButtons.values { button.removeFromSuperview() }
        codeButtons.removeAll()
        codeBlocks = blocks
        allowsCodeCopy = allowsCopy
        needsLayout = true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let standard = super.menu(for: event)
        let menu = (enclosingScrollView as? ReaderView)?.selectionMenu(addingTo: standard, at: point) ?? standard
        guard allowsCodeCopy, let panel = codePanels(in: visibleRect).first(where: { $0.frame.contains(point) }) else {
            return menu
        }
        let result = (menu?.copy() as? NSMenu) ?? NSMenu()
        let item = NSMenuItem(
            title: NSLocalizedString("Copy Code Block", comment: "Copies the entire code block"),
            action: #selector(copyReaderCodeBlock(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = panel.id
        if result.numberOfItems > 0 { result.insertItem(.separator(), at: 0) }
        result.insertItem(item, at: 0)
        return result
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copyReaderCodeBlock(_:)) {
            if let id = menuItem.representedObject as? Int { return allowsCodeCopy && codeBlocks[id] != nil }
            return codeBlockID(at: selectedRange().location) != nil
        }
        return super.validateMenuItem(menuItem)
    }

    var hasInteractiveMedia = false
    private var mounted: [MediaAttachment: MediaViewport] = [:]

    func resetMedia() {
        for viewport in mounted.values { viewport.removeFromSuperview() }
        mounted.removeAll()
        hasInteractiveMedia = false
    }

    override func layout() {
        super.layout()
        mountVisibleMedia()
        mountCodeControls()
        commentMargin.update(in: self)
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        mountVisibleMedia()
        mountCodeControls()
        commentMargin.update(in: self)
    }

    private func mountVisibleMedia() {
        guard hasInteractiveMedia, let layout = textLayoutManager, let content = layout.textContentManager,
            let storage = textStorage
        else { return }
        let origin = textContainerOrigin
        let visible = visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let start = layout.textViewportLayoutController.viewportRange?.location
        var next: [MediaAttachment: MediaViewport] = [:]
        layout.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY > visible.maxY { return false }
            guard frame.intersects(visible) else { return true }
            let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let count = content.offset(from: fragment.rangeInElement.location, to: fragment.rangeInElement.endLocation)
            guard start >= 0, count > 0, start + count <= storage.length else { return true }
            storage.enumerateAttribute(.attachment, in: NSRange(location: start, length: count)) { value, range, _ in
                guard let attachment = value as? MediaAttachment, let reader = attachment.reader,
                    let media = attachment.media,
                    let location = content.location(content.documentRange.location, offsetBy: range.location)
                else { return }
                let rect = fragment.frameForTextAttachment(at: location)
                    .offsetBy(dx: origin.x + frame.minX, dy: origin.y + frame.minY)
                guard !rect.isEmpty else { return }
                let viewport =
                    self.mounted[attachment]
                    ?? MediaViewport(
                        media: media, inline: true,
                        openWindow: reader.onMedia.map { present in { present(media) } },
                        toggleFullScreen: reader.onFullScreenMedia.map { present in { present(media) } })
                if viewport.superview == nil {
                    viewport.restoreFraming(attachment.savedFraming)
                    self.addSubview(viewport)
                    viewport.setAccessibilityParent(reader)
                }
                if viewport.frame != rect { viewport.frame = rect }
                next[attachment] = viewport
            }
            return true
        }
        for (attachment, old) in mounted where next[attachment] == nil {
            attachment.savedFraming = old.framing.manualScale == nil ? nil : old.framing
            old.removeFromSuperview()
        }
        let changed = mounted.keys != next.keys
        mounted = next
        if changed, let reader = enclosingScrollView {
            NSAccessibility.post(element: reader, notification: .layoutChanged)
        }
    }
}
