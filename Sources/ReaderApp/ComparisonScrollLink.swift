import AppKit
import ReaderRendering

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
    private var geometry: [CGFloat] = []
    private var anchors: [(CGFloat, CGFloat)] = []

    init(earlier: ReaderView, current: ReaderView) {
        self.earlier = earlier
        self.current = current
        super.init()
        for reader in [earlier, current] {
            reader.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)),
                name: NSView.boundsDidChangeNotification, object: reader.contentView)
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    func start(earlier: [ReaderChange], current: [ReaderChange]) {
        earlierRanges = earlier.map(\.range)
        currentRanges = current.map(\.range)
        geometry = []
        observing = true
    }

    func stop() { observing = false; geometry = []; anchors = [] }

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
            let pairs = reader === earlier ? anchors : anchors.map { ($0.1, $0.0) }
            let y = Self.map(
                reader.contentView.bounds.minY + reader.contentInsets.top, through: pairs,
                from: Self.maximumOffset(reader), to: Self.maximumOffset(other))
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
        } else if let current { synchronize(from: current) }
    }

    private func rebuildIfNeeded(_ left: ReaderView, _ right: ReaderView) {
        func metrics() -> [CGFloat] {
            [left, right].flatMap { reader in
                [reader.contentView.bounds.width, reader.contentView.bounds.height,
                    reader.textView.frame.width, reader.textView.frame.height, reader.contentInsets.top,
                    reader.contentInsets.bottom, CGFloat(reader.textSize.rawValue),
                ]
            }
        }
        guard geometry != metrics() else { return }
        // Sample very large diffs, but retain the first and last boundaries.
        let count = min(earlierRanges.count, currentRanges.count)
        let step = max(1, (count + 159) / 160)
        let indices = (0..<count).filter { $0 % step == 0 || $0 == count - 1 }
        func boundaries(_ ranges: [NSRange]) -> [NSRange] {
            indices.flatMap { index in
                [NSRange(location: ranges[index].location, length: 0),
                 NSRange(location: ranges[index].upperBound, length: 0)]
            }
        }
        // Resolve all edit boundaries in one TextKit layout pass per revision.
        let before = left.verticalSpans(for: boundaries(earlierRanges))
        let after = right.verticalSpans(for: boundaries(currentRanges))
        var points: [(CGFloat, CGFloat)] = []
        for (a, b) in zip(before, after) {
            if let a, let b { points.append((a.lowerBound, b.lowerBound)) }
        }
        // Headings are additional semantic landmarks through long unchanged
        // stretches. They correct drift when paragraphs wrap differently or
        // TextKit's estimated document height changes during layout.
        let headings = left.headings
        let rightIDs = Set(right.headings.map(\.id))
        let headingStep = max(1, (headings.count + 159) / 160)
        for (index, heading) in headings.enumerated() where index % headingStep == 0 && rightIDs.contains(heading.id) {
            if let p = left.verticalPosition(forHeading: heading.id), let q = right.verticalPosition(forHeading: heading.id) {
                points.append((p, q))
            }
        }
        let endL = Self.maximumOffset(left), endR = Self.maximumOffset(right)
        var monotone: [(CGFloat, CGFloat)] = [(0, 0)]
        for (x, y) in points.sorted(by: { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }) {
            let previous = monotone.last!
            guard y >= previous.1 || previous.1 == endR else { continue }
            let a = min(endL, max(previous.0, x)), b = min(endR, max(previous.1, y))
            if a > previous.0 || b > previous.1 { monotone.append((a, b)) }
        }
        monotone.append((endL, endR))
        anchors = monotone
        geometry = metrics()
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
    static func map(_ position: CGFloat, through anchors: [(CGFloat, CGFloat)], from end: CGFloat, to targetEnd: CGFloat) -> CGFloat {
        guard end > 0, targetEnd > 0, position > 0 else { return 0 }
        if position >= end { return targetEnd }
        // The start and end of an insertion share the same source position.
        // At that point align the following unchanged line, accounting for the
        // clip view rounding the requested position to the nearest pixel.
        if let match = anchors.last(where: { abs($0.0 - position) <= 0.5 }) {
            return min(targetEnd, max(0, match.1))
        }
        var last: (CGFloat, CGFloat) = (0, 0)
        for next in anchors + [(end, targetEnd)] {
            if next.0 <= last.0 { last = (last.0, max(last.1, next.1)); continue }
            if position <= next.0 {
                let fraction = (position - last.0) / (next.0 - last.0)
                return min(targetEnd, max(0, last.1 + fraction * (next.1 - last.1)))
            }
            last = next
        }
        return targetEnd
    }
}
