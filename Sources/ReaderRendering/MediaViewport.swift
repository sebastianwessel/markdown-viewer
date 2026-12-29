import AppKit

/// Zoom is absolute while inspecting and follows the available area while fitted.
struct MediaFraming {
    var imageSize: CGSize
    private(set) var viewportSize: CGSize = .zero
    private(set) var manualScale: CGFloat?
    private var offset: CGPoint = .zero

    var fitScale: CGFloat {
        guard imageSize.width > 0, imageSize.height > 0, viewportSize.width > 0, viewportSize.height > 0 else {
            return 1
        }
        return min(viewportSize.width / imageSize.width, viewportSize.height / imageSize.height)
    }

    var scale: CGFloat { manualScale ?? fitScale }
    private var minimumScale: CGFloat { fitScale / 16 }
    private var maximumScale: CGFloat { fitScale * 32 }
    var canZoomIn: Bool { scale < maximumScale }
    var canZoomOut: Bool { scale > minimumScale }

    var canPan: Bool {
        imageRect.width > viewportSize.width + 0.5 || imageRect.height > viewportSize.height + 0.5
    }

    var imageRect: CGRect {
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(
            x: (viewportSize.width - size.width) / 2 + offset.x,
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
        // A resize can leave the manual scale outside the new fit-relative
        // range. Never reverse a zoom gesture to get back into that range.
        guard factor.isFinite, factor != 1 else { return }
        let previous = scale
        if factor > 1 {
            guard canZoomIn else { return }
            manualScale = min(maximumScale, previous * factor)
        } else {
            guard canZoomOut else { return }
            manualScale = max(minimumScale, previous * factor)
        }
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
    private let zoomLabel = NSTextField(labelWithString: "")
    private lazy var tray = ReaderChrome.glass(around: actionsView)
    private var controls: [MediaButton] = []
    private let more = MediaButton()
    private let actions = NSMenu()
    private var pointerArea: NSTrackingArea?
    private var pointerInside = false
    private var keyboardFocus = false
    private var accessibilityFocus = Set<ObjectIdentifier>()

    public convenience init(media: ReaderMedia, openWindow: (() -> Void)? = nil, toggleFullScreen: @escaping () -> Void)
    {
        self.init(media: media, inline: openWindow != nil, openWindow: openWindow, toggleFullScreen: toggleFullScreen)
    }

    // An embedded preview can allow zoom and pan without owning inspector windows.
    init(media: ReaderMedia, inline: Bool, openWindow: (() -> Void)?, toggleFullScreen: (() -> Void)?) {
        canvas = MediaCanvas(media: media, inline: inline)
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(canvas)
        tray.identifier = NSUserInterfaceItemIdentifier("MediaControls")
        tray.isHidden = true
        tray.setAccessibilityElement(false)
        addSubview(tray)
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        zoomLabel.setAccessibilityElement(false)
        actionsView.addSubview(zoomLabel)
        actions.autoenablesItems = false
        let copy = actions.addItem(
            withTitle: NSLocalizedString("Copy", comment: "Copy the image"),
            action: #selector(NSText.copy(_:)), keyEquivalent: ""
        )
        copy.target = canvas
        copy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        actions.addItem(.separator())
        addControl("Zoom Out", symbol: "minus.magnifyingglass", key: "−", action: #selector(zoomOut))
        addControl("Zoom In", symbol: "plus.magnifyingglass", key: "+", action: #selector(zoomIn))
        addControl(
            "Zoom to Fit", symbol: "arrow.up.left.and.down.right.magnifyingglass", key: "0", action: #selector(fit))
        if openWindow != nil {
            addControl("Open in Separate Window", symbol: "macwindow.on.rectangle", key: "O", action: #selector(detach))
        }
        if toggleFullScreen != nil {
            addControl(
                "Toggle Full Screen", symbol: "arrow.up.left.and.arrow.down.right", key: "F",
                action: #selector(fullScreen))
        }
        configure(
            more, title: NSLocalizedString("Media Controls", comment: "Compact media menu"),
            symbol: "ellipsis", action: #selector(showMenu))
        canvas.menu = actions
        canvas.onFullScreen = toggleFullScreen
        canvas.onOpenWindow = openWindow
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(media.title)
        nextKeyView = canvas
        updateZoomControls()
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

    private func addControl(_ title: String, symbol: String, key: String, action: Selector) {
        let name = NSLocalizedString(title, comment: "Media navigation")
        let button = MediaButton()
        configure(button, title: name, symbol: symbol, action: action)
        button.toolTip = "\(name) (\(key))"
        controls.append(button)
        let item = actions.addItem(withTitle: name, action: action, keyEquivalent: "")
        button.command = item
        item.target = self
        item.image = button.image
    }

    private func updateZoomControls() {
        // Keep the compact menu, direct buttons and spoken actions in sync.
        var changed = false
        for button in controls {
            let enabled: Bool
            switch button.action {
            case #selector(zoomOut): enabled = framing.canZoomOut
            case #selector(zoomIn): enabled = framing.canZoomIn
            case #selector(fit): enabled = framing.manualScale != nil
            default: continue
            }
            guard button.isEnabled != enabled else { continue }
            button.isEnabled = enabled
            button.command?.isEnabled = enabled
            changed = true
        }
        if changed {
            setAccessibilityCustomActions(
                actions.items.compactMap { item in
                    guard item.isEnabled, let action = item.action else { return nil }
                    return NSAccessibilityCustomAction(name: item.title) { [weak self, weak item] in
                        guard let self, let item, item.isEnabled, let target = item.target else { return false }
                        self.window?.makeFirstResponder(self.canvas)
                        self.revealForKeyboard()
                        return NSApp.sendAction(action, to: target, from: self)
                    }
                })
        }
        let value =
            framing.manualScale.map { Double($0).formatted(.percent.precision(.significantDigits(1...4))) } ?? ""
        if zoomLabel.stringValue != value {
            zoomLabel.stringValue = value
            canvas.setAccessibilityValue(value.isEmpty ? nil : value)
            NSAccessibility.post(element: canvas, notification: .valueChanged)
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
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

    // Inline media must stay anchored to its text attachment while scrolling.
    private var viewingArea: NSRect {
        canvas.inline || window == nil ? bounds : safeAreaRect
    }

    public override func layout() {
        super.layout()
        layoutControls()
    }

    fileprivate func layoutControls() {
        let area = viewingArea
        let target = ReaderChrome.actionSize
        let padding: CGFloat = 4
        let diameter = target + 2 * padding
        let inset = min(ReaderChrome.gap, max(0, (min(area.width, area.height) - diameter) / 2))
        let usableWidth = max(0, area.width - 2 * inset)
        let fullWidth = CGFloat(controls.count) * target + 2 * padding
        let compact = usableWidth < fullWidth || area.height < target
        let height = min(diameter, max(0, area.height - 2 * inset))
        let margin = canvas.inline ? 0 : min(ReaderChrome.inset, min(area.width, area.height) / 12)
        var artwork = area.insetBy(dx: margin, dy: margin)
        // The small menu can cover an entire label. Keep a stable space for it
        // in a narrow inspector, even while the pointer is outside the window.
        if !canvas.inline && compact {
            let bottom = area.minY + inset + height + ReaderChrome.gap
            if artwork.maxY - bottom >= height {
                artwork = NSRect(x: artwork.minX, y: bottom, width: artwork.width, height: artwork.maxY - bottom)
            }
        }
        if canvas.frame != artwork { canvas.frame = artwork }
        updateZoomControls()
        let labelSize = zoomLabel.intrinsicContentSize
        // The percent sign can extend past a text field's alignment rect.
        let labelWidth = ceil(labelSize.width) + padding
        let labelSpace = labelWidth + ReaderChrome.gap
        zoomLabel.isHidden = compact || zoomLabel.stringValue.isEmpty || usableWidth < fullWidth + labelSpace
        let extra: CGFloat = zoomLabel.isHidden ? 0 : labelSpace
        let width = min(usableWidth, compact ? diameter : fullWidth + extra)
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let x = rtl ? area.minX + inset : area.maxX - inset - width
        tray.frame = NSRect(x: x, y: area.minY + inset, width: width, height: height)
        // Add scale feedback on the leading side so controls never move under the pointer.
        if !zoomLabel.isHidden {
            let labelX = rtl ? width - labelWidth - ReaderChrome.gap : ReaderChrome.gap
            zoomLabel.frame = NSRect(
                x: labelX, y: floor((height - labelSize.height) / 2), width: labelWidth, height: labelSize.height)
        }
        more.isHidden = !compact
        more.frame = tray.bounds
        for (index, button) in controls.enumerated() {
            button.isHidden = compact
            let hitHeight = min(height, target)
            let leading = padding + extra + CGFloat(index) * target
            button.frame = NSRect(
                x: rtl ? width - leading - target : leading, y: (height - hitHeight) / 2,
                width: target, height: hitHeight)
        }
    }

    @objc private func showMenu() {
        actions.popUp(positioning: nil, at: NSPoint(x: more.bounds.minX, y: more.bounds.maxY), in: more)
    }

    var framing: MediaFraming { canvas.framing }

    func restoreFraming(_ framing: MediaFraming?) { canvas.framingToRestore = framing }

    // A click in an inline palette should let the reader pan with the arrow
    // keys immediately. Leave keyboard focus on a button reached with Tab.
    private func focusCanvasIfNeeded() {
        guard let window else { return }
        if let focus = window.firstResponder as? NSView, focus.isDescendant(of: self) { return }
        window.makeFirstResponder(canvas)
    }

    @objc private func zoomOut() {
        focusCanvasIfNeeded()
        canvas.zoom(by: 1 / 1.25)
    }

    @objc private func zoomIn() {
        focusCanvasIfNeeded()
        canvas.zoom(by: 1.25)
    }

    @objc private func fit() {
        focusCanvasIfNeeded()
        canvas.fit()
    }
    @objc private func detach() { canvas.onOpenWindow?() }
    @objc private func fullScreen() { canvas.onFullScreen?() }
}

@MainActor
private final class MediaButton: ReaderActionButton {
    weak var viewport: MediaViewport?
    weak var command: NSMenuItem?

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
    fileprivate let inline: Bool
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
        if framing.imageSize != displayedImage.size {
            // A picture can provide a different resolution for each appearance.
            // Its limits and pan cursor can change without a view resize.
            framing.imageSize = displayedImage.size
            framing.resize(bounds.size)
            refreshFraming()
        } else {
            needsDisplay = true
        }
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
        refreshFraming()
    }

    func zoom(by factor: CGFloat, around point: NSPoint? = nil) {
        framing.zoom(by: factor, around: point ?? NSPoint(x: bounds.midX, y: bounds.midY))
        refreshFraming()
    }

    private func refreshFraming() {
        (superview as? MediaViewport)?.layoutControls()
        window?.invalidateCursorRects(for: self)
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
            case "f" where onFullScreen != nil:
                if !event.isARepeat { onFullScreen?() }
            case "o" where onOpenWindow != nil:
                if !event.isARepeat { onOpenWindow?() }
            default: super.keyDown(with: event)
            }
        }
    }
}
