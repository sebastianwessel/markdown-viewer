import AppKit
import ReaderRendering

/// TextKit spans are in document coordinates. A scroll changes the viewport
/// origin, but only a reflow or an inset change moves those spans.
struct ComparisonLayout: Equatable {
    private struct Pane: Equatable {
        let viewport: CGSize
        let document: CGSize
        let origin: CGPoint
        let top: CGFloat
        let bottom: CGFloat
        let textSize: ReaderTextSize

        @MainActor init(_ reader: ReaderView) {
            viewport = reader.contentView.bounds.size
            document = reader.textView.frame.size
            origin = reader.textView.textContainerOrigin
            top = reader.contentInsets.top
            bottom = reader.contentInsets.bottom
            textSize = reader.textSize
        }
    }

    private let earlier: Pane
    private let current: Pane

    @MainActor init(_ earlier: ReaderView, _ current: ReaderView) {
        self.earlier = Pane(earlier)
        self.current = Pane(current)
    }
}

/// Maps viewport positions between matching change boundaries rather than simply
/// copying the scroll offset. Unchanged sections stay together when a hunk has
/// a different height on the two sides.
@MainActor
final class ComparisonScrollLink: NSObject {
    private weak var earlier: ReaderView?
    private weak var current: ReaderView?
    private var earlierRanges: [NSRange] = []
    private var currentRanges: [NSRange] = []
    private var observing = false
    private var updating = false
    private var geometry: ComparisonLayout?
    private var anchors: [(CGFloat, CGFloat)] = []

    init(earlier: ReaderView, current: ReaderView) {
        self.earlier = earlier
        self.current = current
        super.init()
        for reader in [earlier, current] {
            reader.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(scrolled(_:)),
                name: NSView.boundsDidChangeNotification, object: reader.contentView)
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    func start(earlier: [ReaderChange], current: [ReaderChange]) {
        earlierRanges = earlier.map(\.range)
        currentRanges = current.map(\.range)
        geometry = nil
        observing = true
    }

    func stop() {
        observing = false
        earlierRanges = []
        currentRanges = []
        geometry = nil
        anchors = []
    }

    func withoutLink(_ action: () -> Void) {
        let wasUpdating = updating
        updating = true
        defer { updating = wasUpdating }
        action()
    }

    func synchronize(from reader: ReaderView) {
        guard observing, !updating, let earlier, let current else { return }
        let other = reader === earlier ? current : earlier
        guard reader === earlier || reader === current else { return }
        let sourceEnd = Self.maximumOffset(reader)
        guard sourceEnd > 0 else { return }
        withoutLink {
            rebuildIfNeeded(earlier, current)
            let y = Self.map(
                reader.contentView.bounds.minY + reader.contentInsets.top, through: anchors,
                from: Self.maximumOffset(reader), to: Self.maximumOffset(other), reversed: reader === current)
            // Avoid reflowing TextKit on every wheel event. The clip view already
            // constrains positions to its current document geometry.
            let target = CGPoint(x: other.contentView.bounds.origin.x, y: y - other.contentInsets.top)
            if abs(target.y - other.contentView.bounds.origin.y) > 0.5 {
                other.contentView.scroll(to: target)
                other.reflectScrolledClipView(other.contentView)
            }
        }
    }

    @objc private func scrolled(_ notification: Notification) {
        if let earlier, notification.object as? NSClipView === earlier.contentView {
            synchronize(from: earlier)
        } else if let current {
            synchronize(from: current)
        }
    }

    private func rebuildIfNeeded(_ left: ReaderView, _ right: ReaderView) {
        guard geometry != ComparisonLayout(left, right) else { return }
        // Sample very large diffs, but retain the first and last boundaries.
        let count = min(earlierRanges.count, currentRanges.count)
        let step = max(1, (count + 159) / 160)
        var indices = Array(stride(from: 0, to: count, by: step))
        if count > 0, indices.last != count - 1 { indices.append(count - 1) }
        func boundaries(_ ranges: [NSRange]) -> [NSRange] {
            indices.flatMap { index in
                [
                    NSRange(location: ranges[index].location, length: 0),
                    NSRange(location: ranges[index].upperBound, length: 0),
                ]
            }
        }
        var earlier = boundaries(earlierRanges)
        var current = boundaries(currentRanges)
        // Headings are additional semantic landmarks through long unchanged
        // stretches. They correct drift when paragraphs wrap differently or
        // TextKit's estimated document height changes during layout.
        let headings = left.headings
        let headingStep = max(1, (headings.count + 159) / 160)
        for index in stride(from: 0, to: headings.count, by: headingStep) {
            let id = headings[index].id
            guard let a = left.headingAnchor(for: id), let b = right.headingAnchor(for: id) else { continue }
            earlier.append(a)
            current.append(b)
        }
        // Even a warm ensureLayout walks the document. Resolve edits and
        // matched headings in a single TextKit layout pass per revision.
        let before = left.verticalSpans(for: earlier)
        let after = right.verticalSpans(for: current)
        var points: [(CGFloat, CGFloat)] = []
        for (a, b) in zip(before, after) {
            if let a, let b { points.append((a.lowerBound, b.lowerBound)) }
        }
        let endL = Self.maximumOffset(left)
        let endR = Self.maximumOffset(right)
        var monotone: [(CGFloat, CGFloat)] = [(0, 0)]
        for (x, y) in points.sorted(by: { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }) {
            let previous = monotone.last!
            guard y >= previous.1 || previous.1 == endR else { continue }
            let a = min(endL, max(previous.0, x))
            let b = min(endR, max(previous.1, y))
            if a > previous.0 || b > previous.1 { monotone.append((a, b)) }
        }
        monotone.append((endL, endR))
        anchors = monotone
        geometry = ComparisonLayout(left, right)
    }

    // Express landmarks in document coordinates, with zero at the first
    // unobscured line. The clip view itself begins at -contentInsets.top.
    static func maximumOffset(_ reader: ReaderView) -> CGFloat {
        let insets = reader.contentInsets
        return max(0, reader.textView.frame.height - reader.contentView.bounds.height + insets.top + insets.bottom)
    }

    static func fraction(_ reader: ReaderView) -> CGFloat {
        let distance = reader.contentView.bounds.minY + reader.contentInsets.top
        return min(1, max(0, distance / max(1, maximumOffset(reader))))
    }

    static func position(_ reader: ReaderView, fraction: CGFloat = 0) -> CGPoint {
        CGPoint(x: 0, y: fraction * maximumOffset(reader) - reader.contentInsets.top)
    }

    /// Piecewise interpolation preserves matching hunk locations, endpoints,
    /// and the scrollable range even when one side has an empty insertion.
    static func map(
        _ position: CGFloat, through anchors: [(CGFloat, CGFloat)],
        from end: CGFloat, to targetEnd: CGFloat, reversed: Bool = false
    ) -> CGFloat {
        guard end > 0, targetEnd > 0, position > 0 else { return 0 }
        if position >= end { return targetEnd }
        func point(_ index: Int) -> (source: CGFloat, target: CGFloat) {
            let pair = anchors[index]
            return reversed ? (pair.1, pair.0) : pair
        }
        // Both coordinates are monotone. Find the last boundary within
        // half a point so the end of an insertion wins over its start.
        var low = 0
        var high = anchors.count
        while low < high {
            let middle = low + (high - low) / 2
            if point(middle).source <= position + 0.5 {
                low = middle + 1
            } else {
                high = middle
            }
        }
        let left = low == 0 ? (source: CGFloat.zero, target: CGFloat.zero) : point(low - 1)
        if low > 0, abs(left.source - position) <= 0.5 { return left.target }
        let right = low == anchors.count ? (source: end, target: targetEnd) : point(low)
        guard right.source > left.source else { return left.target }
        let progress = (position - left.source) / (right.source - left.source)
        return left.target + progress * (right.target - left.target)
    }
}
