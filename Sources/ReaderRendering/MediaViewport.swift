import AppKit

/// Zoom is absolute while inspecting and follows the available area while fitted.
struct MediaFraming {
    var imageSize: CGSize
    private(set) var viewportSize: CGSize = .zero
    private(set) var manualScale: CGFloat?
    private var offset: CGPoint = .zero

    var fitScale: CGFloat {
        guard imageSize.width > 0, imageSize.height > 0, viewportSize.width > 0, viewportSize.height > 0 else { return 1 }
        return min(viewportSize.width / imageSize.width, viewportSize.height / imageSize.height)
    }

    var scale: CGFloat { manualScale ?? fitScale }

    var canPan: Bool {
        imageRect.width > viewportSize.width + 0.5 || imageRect.height > viewportSize.height + 0.5
    }

    var imageRect: CGRect {
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: (viewportSize.width - size.width) / 2 + offset.x,
                      y: (viewportSize.height - size.height) / 2 + offset.y,
                      width: size.width, height: size.height)
    }

    init(imageSize: CGSize) { self.imageSize = imageSize }

    mutating func resize(_ size: CGSize) {
        viewportSize = size
        constrainOffset()
    }

    mutating func fit() {
        manualScale = nil
        offset = .zero
    }

    mutating func zoom(by factor: CGFloat, around anchor: CGPoint) {
        let previous = scale
        manualScale = min(max(fitScale / 16, previous * factor), fitScale * 32)
        let ratio = scale / previous
        let dx = anchor.x - viewportSize.width / 2
        let dy = anchor.y - viewportSize.height / 2
        offset = CGPoint(x: dx + (offset.x - dx) * ratio, y: dy + (offset.y - dy) * ratio)
        constrainOffset()
    }

    mutating func pan(dx: CGFloat, dy: CGFloat) {
        offset.x += dx
        offset.y += dy
        constrainOffset()
    }

    private mutating func constrainOffset() {
        let x = max(0, (imageSize.width * scale - viewportSize.width) / 2)
        let y = max(0, (imageSize.height * scale - viewportSize.height) / 2)
        offset.x = min(max(-x, offset.x), x)
        offset.y = min(max(-y, offset.y), y)
    }
}

/// Shared native inspector for a TextKit attachment or an independent window.
@MainActor
public final class MediaViewport: NSView {
    private let canvas: MediaCanvas
    private let actionsView = NSView()
    private lazy var tray = ReaderChrome.glass(around: actionsView)
    private var controls: [MediaButton] = []
    private let more = MediaButton()
    private let actions = NSMenu()
    private let openWindow: (() -> Void)?
    private let toggleFullScreen: () -> Void
    private var pointerArea: NSTrackingArea?
    private var pointerInside = false
    private var keyboardFocus = false
    private var accessibilityFocus = Set<ObjectIdentifier>()

    public init(media: ReaderMedia, openWindow: (() -> Void)? = nil, toggleFullScreen: @escaping () -> Void) {
        canvas = MediaCanvas(media: media, inline: openWindow != nil)
        self.openWindow = openWindow
        self.toggleFullScreen = toggleFullScreen
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(canvas)
        tray.identifier = NSUserInterfaceItemIdentifier("MediaControls")
        tray.isHidden = true
        tray.setAccessibilityElement(false)
        addSubview(tray)
        let copy = actions.addItem(
            withTitle: NSLocalizedString("Copy", comment: "Copy the image"),
            action: #selector(NSText.copy(_:)), keyEquivalent: ""
        )
        copy.target = canvas
        copy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        actions.addItem(.separator())
        addControl("Zoom Out", symbol: "minus.magnifyingglass", action: #selector(zoomOut))
        addControl("Zoom In", symbol: "plus.magnifyingglass", action: #selector(zoomIn))
        addControl("Zoom to Fit", symbol: "arrow.up.left.and.down.right.magnifyingglass", action: #selector(fit))
        if openWindow != nil {
            addControl("Open in Separate Window", symbol: "macwindow.on.rectangle", action: #selector(detach))
        }
        addControl("Toggle Full Screen", symbol: "arrow.up.left.and.arrow.down.right", action: #selector(fullScreen))
        configure(more, title: NSLocalizedString("Media Controls", comment: "Compact media menu"),
                  symbol: "ellipsis", action: #selector(showMenu))
        canvas.menu = actions
        canvas.onFullScreen = toggleFullScreen
        canvas.onOpenWindow = openWindow
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(media.title)
        setAccessibilityCustomActions(controls.compactMap { button in
            guard let name = button.accessibilityLabel(), let action = button.action else { return nil }
            return NSAccessibilityCustomAction(name: name) { [weak self] in
                guard let self else { return false }
                self.window?.makeFirstResponder(self.canvas)
                self.revealForKeyboard()
                return NSApp.sendAction(action, to: self, from: self)
            }
        })
        nextKeyView = canvas
    }

    required init?(coder: NSCoder) { nil }

    private func configure(_ button: MediaButton, title: String, symbol: String, action: Selector) {
        ReaderChrome.configureAction(button, title: title, symbol: symbol)
        button.viewport = self
        button.target = self
        button.action = action
        button.setAccessibilityParent(self)
        actionsView.addSubview(button)
    }

    private func addControl(_ key: String, symbol: String, action: Selector) {
        let name = NSLocalizedString(key, comment: "Media navigation")
        let button = MediaButton()
        configure(button, title: name, symbol: symbol, action: action)
        controls.append(button)
        let item = actions.addItem(withTitle: name, action: action, keyEquivalent: "")
        item.target = self
        item.image = button.image
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        pointerInside = true
        updateControls()
    }

    public override func mouseExited(with event: NSEvent) {
        pointerInside = false
        updateControls()
    }

    fileprivate func revealForKeyboard() {
        keyboardFocus = true
        updateControls()
    }

    fileprivate func checkFocusAfterMoving() {
        // AppKit sets the window's new first responder after the old one resigns.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let responder = self.window?.firstResponder as? NSView, responder.isDescendant(of: self) { return }
            self.keyboardFocus = false
            self.updateControls()
        }
    }

    fileprivate func assistiveFocus(_ element: NSView, focused: Bool) {
        let key = ObjectIdentifier(element)
        if focused { accessibilityFocus.insert(key) } else { accessibilityFocus.remove(key) }
        updateControls()
    }

    private func updateControls() {
        let hidden = !pointerInside && !keyboardFocus && accessibilityFocus.isEmpty
        guard tray.isHidden != hidden else { return }
        tray.isHidden = hidden
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    public override func accessibilityChildren() -> [Any]? {
        guard !tray.isHidden else { return [canvas] }
        return more.isHidden ? [canvas] + controls : [canvas, more]
    }

    public override func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        super.setAccessibilityFocused(accessibilityFocused)
        assistiveFocus(self, focused: accessibilityFocused)
    }

    public override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.intersection(dirtyRect).fill()
    }

    public override func layout() {
        super.layout()
        // Detached diagrams can have rules right on the artwork boundary. Keep
        // them clear of rounded window corners even when the controls hide.
        let margin =
            openWindow == nil && canvas.isDiagram
            ? min(ReaderChrome.inset, min(bounds.width, bounds.height) / 12) : 0
        canvas.frame = bounds.insetBy(dx: margin, dy: margin)
        let target = ReaderChrome.actionSize
        let padding: CGFloat = 4
        let diameter = target + 2 * padding
        let inset = min(ReaderChrome.gap, max(0, (min(bounds.width, bounds.height) - diameter) / 2))
        let usableWidth = max(0, bounds.width - 2 * inset)
        let fullWidth = CGFloat(controls.count) * target + 2 * padding
        let compact = usableWidth < fullWidth
        let width = min(usableWidth, compact ? diameter : fullWidth)
        let height = min(diameter, max(0, bounds.height - 2 * inset))
        tray.frame = NSRect(x: bounds.maxX - inset - width, y: inset, width: width, height: height)
        more.isHidden = !compact
        more.frame = tray.bounds
        for (index, button) in controls.enumerated() {
            button.isHidden = compact
            let hitHeight = min(height, target)
            button.frame = NSRect(
                x: padding + CGFloat(index) * target, y: (height - hitHeight) / 2,
                width: target, height: hitHeight)
        }
    }

    @objc private func showMenu() {
        actions.popUp(positioning: nil, at: NSPoint(x: more.bounds.minX, y: more.bounds.maxY), in: more)
    }

    var framing: MediaFraming { canvas.framing }

    func restoreFraming(_ framing: MediaFraming?) { canvas.framingToRestore = framing }

    @objc private func zoomOut() { canvas.zoom(by: 1 / 1.25) }
    @objc private func zoomIn() { canvas.zoom(by: 1.25) }
    @objc private func fit() { canvas.fit() }
    @objc private func detach() { openWindow?() }
    @objc private func fullScreen() { toggleFullScreen() }
}

@MainActor
private final class MediaButton: ReaderActionButton {
    weak var viewport: MediaViewport?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { viewport?.revealForKeyboard() }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { viewport?.checkFocusAfterMoving() }
        return accepted
    }

    override func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        super.setAccessibilityFocused(accessibilityFocused)
        viewport?.assistiveFocus(self, focused: accessibilityFocused)
    }
}

@MainActor
final class MediaCanvas: NSView {
    private let media: ReaderMedia
    var isDiagram: Bool { media.diagram != nil }
    private let inline: Bool
    var onFullScreen: (() -> Void)?
    var onOpenWindow: (() -> Void)?
    var framingToRestore: MediaFraming?
    private(set) var framing: MediaFraming
    private var lastDragPoint = NSPoint.zero
    private var displayedImage: NSImage

    init(media: ReaderMedia, inline: Bool) {
        self.media = media
        self.inline = inline
        framing = MediaFraming(imageSize: media.image.size)
        displayedImage = media.image
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(media.title)
        focusRingType = .exterior
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        // A newly opened inspector initially targets the canvas for shortcuts.
        // Keyboard traversal reveals its actions when the user reaches it via Tab.
        if accepted, let direction = window?.keyViewSelectionDirection, direction != .directSelection {
            (superview as? MediaViewport)?.revealForKeyboard()
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { (superview as? MediaViewport)?.checkFocusAfterMoving() }
        return accepted
    }

    override func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        super.setAccessibilityFocused(accessibilityFocused)
        (superview as? MediaViewport)?.assistiveFocus(self, focused: accessibilityFocused)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { bounds.fill() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateImage()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateImage()
    }

    private func updateImage() {
        displayedImage = media.image(for: effectiveAppearance)
        framing.imageSize = displayedImage.size
        framing.resize(bounds.size)
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if let remembered = framingToRestore, newSize.width > 0, newSize.height > 0 {
            framing = remembered
            framing.imageSize = displayedImage.size
            framingToRestore = nil
        }
        framing.resize(bounds.size)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.imageInterpolation = .high
        displayedImage.draw(in: framing.imageRect, from: .zero, operation: .sourceOver, fraction: 1)
    }

    func fit() {
        framing.fit()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    func zoom(by factor: CGFloat, around point: NSPoint? = nil) {
        defer { window?.invalidateCursorRects(for: self) }
        framing.zoom(by: factor, around: point ?? NSPoint(x: bounds.midX, y: bounds.midY))
        needsDisplay = true
    }

    private func pan(dx: CGFloat, dy: CGFloat) {
        framing.pan(dx: dx, dy: dy)
        needsDisplay = true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if framing.canPan { addCursorRect(visibleRect, cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        lastDragPoint = event.locationInWindow
        if event.clickCount == 2 { fit() }
        if framing.canPan { NSCursor.closedHand.set() }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        pan(dx: point.x - lastDragPoint.x, dy: point.y - lastDragPoint.y)
        lastDragPoint = point
    }

    override func mouseUp(with event: NSEvent) {
        if framing.canPan && visibleRect.contains(convert(event.locationInWindow, from: nil)) {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        if inline && !event.modifierFlags.contains(.command) {
            enclosingScrollView?.scrollWheel(with: event)
        } else if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.command) {
            pan(dx: event.scrollingDeltaX, dy: -event.scrollingDeltaY)
        } else if event.scrollingDeltaY != 0 {
            zoom(by: event.scrollingDeltaY > 0 ? 1.15 : 1 / 1.15, around: convert(event.locationInWindow, from: nil))
        }
    }

    @objc func copy(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if !pasteboard.writeObjects([displayedImage]) { NSSound.beep() }
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            return super.keyDown(with: event)
        }
        (superview as? MediaViewport)?.revealForKeyboard()
        switch event.keyCode {
        case 123: pan(dx: 30, dy: 0)
        case 124: pan(dx: -30, dy: 0)
        case 125: pan(dx: 0, dy: 30)
        case 126: pan(dx: 0, dy: -30)
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "+", "=": zoom(by: 1.25)
            case "-": zoom(by: 1 / 1.25)
            case "0": fit()
            case "f": onFullScreen?()
            case "o" where inline: onOpenWindow?()
            default: super.keyDown(with: event)
            }
        }
    }
}
