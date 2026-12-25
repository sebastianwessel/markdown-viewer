import AppKit

/// Position the reader and editor controls beside the selection, using
/// already visible lines only. Never cover the selected words.
@MainActor
package struct SelectionPlacement {
    private let area: NSRect
    private let anchor: NSRect
    private let selection: [NSRect]
    private let occupied: [NSRect]
    private let center: CGFloat

    package init(text: NSTextView, area: NSRect, anchor: NSRect, selection: [NSRect], pointer: NSPoint? = nil) {
        self.area = area
        self.anchor = anchor
        self.selection = selection
        center = min(max(pointer?.x ?? anchor.midX, anchor.minX), anchor.maxX)
        occupied = Self.visibleLines(in: text, area: area)
    }

    package func frame(for size: NSSize) -> (frame: NSRect, clear: Bool)? {
        guard size.width <= area.width, size.height <= area.height else { return nil }
        let left = min(max(area.minX, center - size.width / 2), area.maxX - size.width)
        let above = selection.reduce(anchor.minY) { min($0, $1.minY) }
        let below = selection.reduce(anchor.maxY) { max($0, $1.maxY) }
        let beside = min(max(area.minY, anchor.midY - size.height / 2), area.maxY - size.height)
        let positions = [
            (left, anchor.minY - size.height - 6), (left, anchor.maxY + 6),
            (left, above - size.height - 6), (left, below + 6),
            (anchor.maxX + 8, beside), (anchor.minX - size.width - 8, beside),
        ]
        var fallback: NSRect?
        for (x, y) in positions {
            let frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
            guard area.contains(frame), !selection.contains(where: frame.intersects) else { continue }
            // Dense text can leave no unobstructed space. In that case keep
            // the first usable position and the full set of action labels.
            if fallback == nil { fallback = frame }
            let blockers = occupied.filter { $0.minY < frame.maxY && $0.maxY > frame.minY }
            if !blockers.contains(where: frame.intersects) { return (frame, true) }
            // A short heading or link can leave room on the same line.
            let span = blockers.reduce(NSRect.null) { $0.union($1) }
            let edges = [span.maxX + 6, span.minX - 6 - size.width]
            for edge in edges {
                let shifted = frame.offsetBy(dx: edge.rounded() - frame.minX, dy: 0)
                guard area.contains(shifted), shifted.maxX >= anchor.minX, shifted.minX <= anchor.maxX,
                    !selection.contains(where: shifted.intersects)
                else { continue }
                return (shifted, true)
            }
        }
        return fallback.map { ($0, false) }
    }

    private static func visibleLines(in text: NSTextView, area: NSRect) -> [NSRect] {
        let origin = text.textContainerOrigin
        var lines = text.subviews.compactMap { view in
            view is NSControl && !view.isHidden ? view.frame : nil
        }
        if let layout = text.textLayoutManager {
            guard let viewport = layout.textViewportLayoutController.viewportRange else { return lines }
            layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
                let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
                if frame.minY > area.maxY { return false }
                for line in fragment.textLineFragments {
                    let bounds = line.typographicBounds.offsetBy(dx: frame.minX, dy: frame.minY)
                    if bounds.minY > area.maxY { return false }
                    if !bounds.isEmpty && area.intersects(bounds) { lines.append(bounds) }
                }
                return true
            }
        } else if let manager = text.layoutManager, let container = text.textContainer {
            // The Markdown editor uses TextKit 1 for its temporary attributes.
            let visible = area.offsetBy(dx: -origin.x, dy: -origin.y)
            let range = manager.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: container)
            manager.enumerateLineFragments(forGlyphRange: range) { _, used, _, _, _ in
                lines.append(used.offsetBy(dx: origin.x, dy: origin.y))
            }
        }
        return lines
    }
}
