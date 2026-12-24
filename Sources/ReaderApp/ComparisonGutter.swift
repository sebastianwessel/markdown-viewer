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

        func path(width: CGFloat) -> NSBezierPath {
            let x0: CGFloat = 1, x1 = max(x0, width - 1)
            let curve = (x1 - x0) * 0.47
            let shape = NSBezierPath()
            shape.move(to: NSPoint(x: x0, y: earlier.lowerBound))
            shape.curve(to: NSPoint(x: x1, y: current.lowerBound),
                        controlPoint1: NSPoint(x: x0 + curve, y: earlier.lowerBound),
                        controlPoint2: NSPoint(x: x1 - curve, y: current.lowerBound))
            shape.line(to: NSPoint(x: x1, y: current.upperBound))
            shape.curve(to: NSPoint(x: x0, y: earlier.upperBound),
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
    private var pairs: [Pair] = []
    private var geometry: [Geometry] = []
    private var geometryKey: ComparisonLayout?
    private var hovered: Int?
    private var tracking: NSTrackingArea?
    var onSelect: ((Int) -> Void)?
    var commentTitle: ((Int) -> String?)?
    var onComment: ((Int) -> Void)?
    private let comment = ReaderActionButton()

    var selectedIndex: Int? { didSet { if oldValue != selectedIndex { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    init(earlier: ReaderView, current: ReaderView) {
        earlierReader = earlier
        currentReader = current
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
        for reader in [earlier, current] {
            reader.contentView.postsBoundsChangedNotifications = true
            reader.contentView.postsFrameChangedNotifications = true
            reader.textView.postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification,
                               object: reader.contentView)
            for surface in [reader.contentView, reader.textView] as [NSView] {
                center.addObserver(self, selector: #selector(geometryChanged(_:)), name: NSView.frameDidChangeNotification,
                                   object: surface)
            }
            if let storage = reader.textView.textStorage {
                center.addObserver(self, selector: #selector(geometryChanged(_:)), name: NSTextStorage.didProcessEditingNotification,
                                   object: storage)
            }
        }
    }

    required init?(coder: NSCoder) { nil }
    deinit { NotificationCenter.default.removeObserver(self) }

    func setChanges(earlier: [ReaderChange], current: [ReaderChange]) {
        pairs = zip(earlier, current).enumerated().compactMap { index, pair in
            guard pair.0.kind == pair.1.kind else { return nil }
            return Pair(index: index, kind: pair.1.kind, title: pair.1.title,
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
              !after.isHiddenOrHasHiddenAncestor else { return nil }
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
                currentAnchor: item.pair.current.length == 0 || !currentVisible)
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
        NSBezierPath(rect: NSRect(x: bounds.minX, y: clip.lowerBound, width: bounds.width,
                                 height: clip.upperBound - clip.lowerBound)).addClip()
        let ribbons = ribbons(in: clip)
        // The active band remains visible where neighboring changed lines meet.
        for ribbon in ribbons where !emphasized(ribbon) {
            draw(ribbon, emphasized: false)
        }
        for ribbon in ribbons where emphasized(ribbon) {
            draw(ribbon, emphasized: true)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func draw(_ ribbon: Ribbon, emphasized: Bool) {
        let color: NSColor
        switch ribbon.kind {
        case .added: color = .systemGreen
        case .removed: color = .systemRed
        case .modified: color = .systemBlue
        }
        let shape = ribbon.path(width: bounds.width)
        color.withAlphaComponent(emphasized ? 0.44 : 0.27).setFill()
        shape.fill()
        color.withAlphaComponent(emphasized ? 0.94 : 0.72).setStroke()
        shape.lineWidth = emphasized ? 1.25 : 0.75
        shape.stroke()
        func cap(_ span: ClosedRange<CGFloat>, x: CGFloat, anchor: Bool, color: NSColor) {
            color.withAlphaComponent(emphasized ? 1 : 0.88).setFill()
            let width: CGFloat = anchor ? 4 : 2
            NSRect(x: x == 0 ? 0 : bounds.maxX - width, y: span.lowerBound,
                   width: width, height: span.upperBound - span.lowerBound).fill()
        }
        cap(ribbon.earlier, x: 0, anchor: ribbon.earlierAnchor,
            color: ribbon.kind == .modified ? .systemRed : color)
        cap(ribbon.current, x: bounds.maxX, anchor: ribbon.currentAnchor,
            color: ribbon.kind == .modified ? .systemGreen : color)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    func ribbon(at point: NSPoint) -> Ribbon? {
        let ribbons = visibleRibbons().reversed()
        return ribbons.first { emphasized($0) && $0.path(width: bounds.width).contains(point) }
            ?? ribbons.first { !emphasized($0) && $0.path(width: bounds.width).contains(point) }
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !comment.isHidden && comment.frame.contains(point) { return }
        guard let hit = ribbon(at: point) else {
            clearHover()
            NSCursor.arrow.set()
            return
        }
        if hit.index != hovered {
            hovered = hit.index
            toolTip = localized(labelKey(hit.kind)) + " · " + hit.title
            comment.isHidden = true
            if let title = commentTitle?(hit.index), let viewport, viewport.upperBound - viewport.lowerBound >= 28 {
                // Keep the affordance near the pointer, even for paragraph-sized edits.
                let y = min(max(point.y - 14, viewport.lowerBound), viewport.upperBound - 28)
                comment.frame = NSRect(x: bounds.midX - 14, y: y.rounded(), width: 28, height: 28)
                comment.toolTip = title
                comment.setAccessibilityLabel(title)
                comment.isHidden = false
            }
            needsDisplay = true
        }
        NSCursor.pointingHand.set()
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
        onComment?(index)
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        if let hit = ribbon(at: convert(event.locationInWindow, from: nil)) { onSelect?(hit.index) }
    }

    override func scrollWheel(with event: NSEvent) {
        if let currentReader, ComparisonScrollLink.maximumOffset(currentReader) > 0 {
            currentReader.scrollWheel(with: event)
        } else { earlierReader?.scrollWheel(with: event) }
    }

    private func labelKey(_ kind: ReaderChange.Kind) -> String {
        switch kind {
        case .added: return "comparison.added"
        case .removed: return "comparison.removed"
        case .modified: return "comparison.modified"
        }
    }
}
