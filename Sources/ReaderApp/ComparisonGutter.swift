import AppKit
import ReaderRendering

/// A read-only change map between two independently laid-out snapshots. Each
/// band uses its paired TextKit spans; the narrow end of an insertion or
/// deletion indicates the actual insertion point in the opposite revision.
@MainActor
final class ComparisonGutter: NSView {
    static let width: CGFloat = 44

    struct Ribbon {
        let index: Int
        let kind: ReaderChange.Kind
        let title: String
        let earlier: ClosedRange<CGFloat>
        let current: ClosedRange<CGFloat>
        let earlierAnchor: Bool
        let currentAnchor: Bool
        let earlierOnRight: Bool

        func path(width: CGFloat) -> NSBezierPath {
            let right = max(1, width - 1)
            let x0 = earlierOnRight ? right : 1
            let x1 = earlierOnRight ? 1 : right
            let curve = (x1 - x0) * 0.47
            let shape = NSBezierPath()
            shape.move(to: NSPoint(x: x0, y: earlier.lowerBound))
            shape.curve(
                to: NSPoint(x: x1, y: current.lowerBound),
                controlPoint1: NSPoint(x: x0 + curve, y: earlier.lowerBound),
                controlPoint2: NSPoint(x: x1 - curve, y: current.lowerBound))
            shape.line(to: NSPoint(x: x1, y: current.upperBound))
            shape.curve(
                to: NSPoint(x: x0, y: earlier.upperBound),
                controlPoint1: NSPoint(x: x1 - curve, y: current.upperBound),
                controlPoint2: NSPoint(x: x0 + curve, y: earlier.upperBound))
            shape.close()
            return shape
        }
    }

    private struct Pair {
        let index: Int
        let kind: ReaderChange.Kind
        let title: String
        let earlier: NSRange
        let current: NSRange
    }

    private struct Geometry {
        let pair: Pair
        let earlier: ClosedRange<CGFloat>
        let current: ClosedRange<CGFloat>
    }

    private weak var earlierReader: ReaderView?
    private weak var currentReader: ReaderView?
    private let increasedContrast: @MainActor (NSView) -> Bool
    private var pairs: [Pair] = []
    private var geometry: [Geometry] = []
    private var geometryKey: ComparisonLayout?
    private var hovered: Int?
    private var tracking: NSTrackingArea?
    var onSelect: ((Int) -> Void)?
    var commentTitle: ((Int) -> String?)?
    var onComment: ((Int) -> Void)?
    private let comment = ReaderActionButton()
    private var commentApproach = NSRect.zero

    var selectedIndex: Int? { didSet { if oldValue != selectedIndex { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    init(
        earlier: ReaderView, current: ReaderView,
        increasedContrast: @escaping @MainActor (NSView) -> Bool = ReaderChrome.increasedContrast(in:)
    ) {
        earlierReader = earlier
        currentReader = current
        self.increasedContrast = increasedContrast
        super.init(frame: .zero)
        clipsToBounds = true
        comment.bezelStyle = .circular
        comment.image = NSImage(systemSymbolName: "plus.bubble.fill", accessibilityDescription: nil)
        comment.imagePosition = .imageOnly
        comment.contentTintColor = .controlAccentColor
        comment.target = self
        comment.action = #selector(commentHere)
        comment.isHidden = true
        addSubview(comment)
        // Every change already has an accessible, named row in the change list
        // and can be reached with the keyboard. Do not duplicate those stops.
        setAccessibilityElement(false)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        for reader in [earlier, current] {
            reader.contentView.postsBoundsChangedNotifications = true
            reader.contentView.postsFrameChangedNotifications = true
            reader.textView.postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(
                self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification,
                object: reader.contentView)
            for surface in [reader.contentView, reader.textView] as [NSView] {
                center.addObserver(
                    self, selector: #selector(geometryChanged(_:)), name: NSView.frameDidChangeNotification,
                    object: surface)
            }
            if let storage = reader.textView.textStorage {
                center.addObserver(
                    self, selector: #selector(geometryChanged(_:)), name: NSTextStorage.didProcessEditingNotification,
                    object: storage)
            }
        }
    }

    required init?(coder: NSCoder) { nil }
    deinit { NotificationCenter.default.removeObserver(self) }

    func setChanges(earlier: [ReaderChange], current: [ReaderChange]) {
        pairs = zip(earlier, current).enumerated().compactMap { index, pair in
            guard pair.0.kind == pair.1.kind else { return nil }
            return Pair(
                index: index, kind: pair.1.kind, title: pair.1.title,
                earlier: pair.0.range, current: pair.1.range)
        }
        invalidateGeometry()
    }

    func invalidateGeometry() {
        clearHover()
        geometryKey = nil
        geometry = []
        needsDisplay = true
    }

    @objc private func scrolled(_ notification: Notification) {
        clearHover()
        needsDisplay = true
    }
    @objc private func geometryChanged(_ notification: Notification) { invalidateGeometry() }
    @objc private func displayOptionsChanged(_ notification: Notification) { needsDisplay = true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private func rebuildIfNeeded(_ before: ReaderView, _ after: ReaderView) {
        guard geometryKey != ComparisonLayout(before, after) else { return }
        let a = before.verticalSpans(for: pairs.map(\.earlier))
        let b = after.verticalSpans(for: pairs.map(\.current))
        geometry = pairs.indices.compactMap { index in
            guard let left = a[index], let right = b[index] else { return nil }
            return Geometry(pair: pairs[index], earlier: left, current: right)
        }
        // TextKit may grow during layout. Capture final, not estimated, metrics.
        geometryKey = ComparisonLayout(before, after)
    }

    /// The common vertical viewport excludes the two fixed version headers.
    var viewport: ClosedRange<CGFloat>? {
        guard let before = earlierReader, let after = currentReader,
            !isHiddenOrHasHiddenAncestor, !before.isHiddenOrHasHiddenAncestor,
            !after.isHiddenOrHasHiddenAncestor
        else { return nil }
        func visible(_ reader: ReaderView) -> NSRect {
            var rect = reader.contentView.bounds
            rect.origin.y += reader.contentInsets.top
            rect.size.height -= reader.contentInsets.top + reader.contentInsets.bottom
            return convert(rect, from: reader.contentView)
        }
        let a = visible(before)
        let b = visible(after)
        let top = max(bounds.minY, a.minY, b.minY)
        let bottom = min(bounds.maxY, a.maxY, b.maxY)
        return bottom > top ? top...bottom : nil
    }

    /// Viewport spans are derived from cached document geometry. A scrolled-out
    /// counterpart tapers to the nearest viewport edge, rather than inventing
    /// an unrelated destination in the visible text.
    func visibleRibbons() -> [Ribbon] {
        guard let clip = viewport else { return [] }
        return ribbons(in: clip)
    }

    private func ribbons(in clip: ClosedRange<CGFloat>) -> [Ribbon] {
        guard let before = earlierReader, let after = currentReader, !pairs.isEmpty, bounds.width > 2 else { return [] }
        rebuildIfNeeded(before, after)
        // Check the viewport in each document once. Only visible changes
        // need individual AppKit conversions on a scroll or mouse move.
        func documentClip(_ reader: ReaderView) -> ClosedRange<CGFloat> {
            let top = convert(NSPoint(x: 0, y: clip.lowerBound), to: reader.textView).y
            let bottom = convert(NSPoint(x: 0, y: clip.upperBound), to: reader.textView).y
            return min(top, bottom)...max(top, bottom)
        }
        let earlierClip = documentClip(before)
        let currentClip = documentClip(after)
        // Auto Layout mirrors leading and trailing in RTL. Keep the semantic
        // spans intact and use the mounted panes for drawing and hit testing.
        let earlierOnRight = convert(before.bounds, from: before).midX > convert(after.bounds, from: after).midX
        func convertSpan(_ span: ClosedRange<CGFloat>, from reader: ReaderView) -> ClosedRange<CGFloat> {
            let a = convert(NSPoint(x: 0, y: span.lowerBound), from: reader.textView).y
            let b = convert(NSPoint(x: 0, y: span.upperBound), from: reader.textView).y
            return min(a, b)...max(a, b)
        }
        func clipped(_ span: ClosedRange<CGFloat>) -> ClosedRange<CGFloat> {
            let low = min(clip.upperBound, max(clip.lowerBound, span.lowerBound))
            let high = min(clip.upperBound, max(clip.lowerBound, span.upperBound))
            if high - low >= 3 { return low...high }
            let mid = (low + high) * 0.5
            let start = max(clip.lowerBound, min(clip.upperBound - 3, mid - 1.5))
            return start...min(clip.upperBound, start + 3)
        }
        return geometry.compactMap { item in
            let earlierVisible = earlierClip.overlaps(item.earlier)
            let currentVisible = currentClip.overlaps(item.current)
            guard earlierVisible || currentVisible else { return nil }
            let left = convertSpan(item.earlier, from: before)
            let right = convertSpan(item.current, from: after)
            return Ribbon(
                index: item.pair.index, kind: item.pair.kind, title: item.pair.title,
                earlier: clipped(left), current: clipped(right),
                earlierAnchor: item.pair.earlier.length == 0 || !earlierVisible,
                currentAnchor: item.pair.current.length == 0 || !currentVisible, earlierOnRight: earlierOnRight)
        }
    }

    private func emphasized(_ ribbon: Ribbon) -> Bool {
        ribbon.index == selectedIndex || ribbon.index == hovered
    }

    override func draw(_ dirtyRect: NSRect) {
        // An invalidated rectangle can extend across both neighboring readers.
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.intersection(bounds).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.minY, width: 0.5, height: bounds.height).fill()
        NSRect(x: bounds.maxX - 0.5, y: bounds.minY, width: 0.5, height: bounds.height).fill()
        guard let clip = viewport else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(
            rect: NSRect(
                x: bounds.minX, y: clip.lowerBound, width: bounds.width,
                height: clip.upperBound - clip.lowerBound)
        ).addClip()
        let ribbons = ribbons(in: clip)
        let contrast = increasedContrast(self)
        let signs = contrast || NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
        // The active band remains visible where neighboring changed lines meet.
        for ribbon in ribbons where !emphasized(ribbon) {
            draw(ribbon, emphasized: false, contrast: contrast, signs: signs)
        }
        for ribbon in ribbons where emphasized(ribbon) {
            draw(ribbon, emphasized: true, contrast: contrast, signs: signs)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func draw(_ ribbon: Ribbon, emphasized: Bool, contrast: Bool, signs: Bool) {
        let color: NSColor
        switch ribbon.kind {
        case .added: color = .systemGreen
        case .removed: color = .systemRed
        case .modified: color = .systemBlue
        }
        let shape = ribbon.path(width: bounds.width)
        color.withAlphaComponent(emphasized ? 0.44 : 0.27).setFill()
        shape.fill()
        let border = contrast ? NSColor.labelColor : color.withAlphaComponent(emphasized ? 0.94 : 0.72)
        border.setStroke()
        shape.lineWidth = contrast ? (emphasized ? 2 : 1) : (emphasized ? 1.25 : 0.75)
        shape.stroke()
        func cap(_ span: ClosedRange<CGFloat>, onRight: Bool, anchor: Bool, current: Bool) {
            let edgeColor = ribbon.kind == .modified ? (current ? NSColor.systemGreen : .systemRed) : color
            edgeColor.withAlphaComponent(emphasized ? 1 : 0.88).setFill()
            let width: CGFloat = anchor ? 4 : 2
            NSRect(
                x: onRight ? bounds.maxX - width : 0, y: span.lowerBound,
                width: width, height: span.upperBound - span.lowerBound
            ).fill()
            // Only a visible text span earns a sign. Never label an empty
            // insertion point or a clipped end as changed content.
            guard signs, !anchor, span.upperBound - span.lowerBound >= 12 else { return }
            let x = onRight ? bounds.maxX - 9 : 9
            let y = ((span.lowerBound + span.upperBound) / 2).rounded()
            NSColor.labelColor.setFill()
            NSRect(x: x - 4, y: y - 1, width: 8, height: 2).fill()
            if current { NSRect(x: x - 1, y: y - 4, width: 2, height: 8).fill() }
        }
        cap(ribbon.earlier, onRight: ribbon.earlierOnRight, anchor: ribbon.earlierAnchor, current: false)
        cap(ribbon.current, onRight: !ribbon.earlierOnRight, anchor: ribbon.currentAnchor, current: true)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    func ribbon(at point: NSPoint) -> Ribbon? {
        let ribbons = visibleRibbons().reversed()
        return ribbons.first { emphasized($0) && $0.path(width: bounds.width).contains(point) }
            ?? ribbons.first { !emphasized($0) && $0.path(width: bounds.width).contains(point) }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !comment.isHidden && comment.frame.contains(point) { return }
        guard let hit = ribbon(at: point) else {
            NSCursor.arrow.set()
            // A sloping ribbon can leave empty space on the way to its button.
            // Keep it open there, but give another ribbon its own hover and click.
            if !comment.isHidden && commentApproach.contains(point) { return }
            clearHover()
            return
        }
        if hit.index != hovered {
            hovered = hit.index
            toolTip = localized(labelKey(hit.kind)) + " · " + hit.title
            comment.isHidden = true
            needsDisplay = true
        }
        if comment.isHidden, onComment != nil, let title = commentTitle?(hit.index),
            let frame = commentFrame(for: hit, near: point)
        {
            comment.frame = frame
            commentApproach = frame.union(NSRect(origin: point, size: NSSize(width: 1, height: 1)))
            comment.toolTip = title
            comment.setAccessibilityLabel(title)
            comment.isHidden = false
        }
        (onSelect == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
    }

    // The pointer is over a navigation target. Don't replace it with a different
    // action between the hover and the click, even at either viewport edge.
    private func commentFrame(for ribbon: Ribbon, near point: NSPoint) -> NSRect? {
        guard let viewport else { return nil }
        let size = ReaderChrome.actionSize
        // Clear the outline and contrast marks on a short change. For tall
        // paragraphs, keep the button within reach of the actual hover.
        let edge = ribbon.path(width: bounds.width).bounds
        let below = ceil(min(edge.maxY, point.y + size)) + 1
        let above = floor(max(edge.minY, point.y - size)) - size - 1
        let y = below + size <= viewport.upperBound ? below : above
        guard y >= viewport.lowerBound else { return nil }
        return NSRect(x: bounds.midX - size / 2, y: y, width: size, height: size)
    }

    private func clearHover() {
        guard hovered != nil else { return }
        hovered = nil
        comment.isHidden = true
        toolTip = nil
        needsDisplay = true
    }

    @objc private func commentHere() {
        guard let index = hovered, !comment.isHidden else { return }
        clearHover()
        guard commentTitle?(index) != nil else { return }
        onComment?(index)
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard let hit = ribbon(at: convert(event.locationInWindow, from: nil)) else { return }
        clearHover()
        onSelect?(hit.index)
    }

    override func scrollWheel(with event: NSEvent) {
        if let currentReader, ComparisonScrollLink.maximumOffset(currentReader) > 0 {
            currentReader.scrollWheel(with: event)
        } else {
            earlierReader?.scrollWheel(with: event)
        }
    }

    private func labelKey(_ kind: ReaderChange.Kind) -> String {
        switch kind {
        case .added: return "comparison.added"
        case .removed: return "comparison.removed"
        case .modified: return "comparison.modified"
        }
    }
}
