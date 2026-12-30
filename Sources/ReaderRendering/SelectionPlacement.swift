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

    /// Full-size scroll views also draw text beneath the window and comparison
    /// controls. Keep the selection actions inside the unobstructed viewport.
    package static func visibleArea(in text: NSTextView) -> NSRect {
        guard let scroll = text.enclosingScrollView else { return text.visibleRect }
        let clip = scroll.contentView
        let insets = scroll.contentInsets
        var viewport = text.convert(clip.bounds, from: clip)
        viewport.origin.y += insets.top
        viewport.size.height -= insets.top + insets.bottom
        guard viewport.size.height > 0 else { return .zero }
        return viewport.intersection(text.visibleRect)
    }

    package init(text: NSTextView, area: NSRect, anchor: NSRect, selection: [NSRect], pointer: NSPoint? = nil) {
        self.area = area
        self.anchor = anchor
        self.selection = selection
        center = min(max(pointer?.x ?? anchor.midX, anchor.minX), anchor.maxX)
        occupied = Self.visibleLines(in: text, area: area)
    }

    package enum Fit: Int {
        case coversOtherText
        case besideOtherText
        case anchored
    }

    package func frame(for size: NSSize) -> (frame: NSRect, fit: Fit)? {
        guard size.width <= area.width, size.height <= area.height else { return nil }
        let left = min(max(area.minX, center - size.width / 2), area.maxX - size.width)
        let above = selection.reduce(anchor.minY) { min($0, $1.minY) }
        let below = selection.reduce(anchor.maxY) { max($0, $1.maxY) }
        let beside = min(max(area.minY, anchor.midY - size.height / 2), area.maxY - size.height)
        // In a narrow column the selection can run right to the edge.
        // Prefer a gap below it to the trailing space of a preceding title.
        var positions = [
            (left, anchor.maxY + 6), (left, anchor.minY - size.height - 6),
            (left, below + 6), (left, above - size.height - 6),
            (anchor.maxX + 8, beside), (anchor.minX - size.width - 8, beside),
        ]
        // A wrapped selection can leave room on its last line, even when
        // the mouse went up on the first line. Keep the whole label if it fits.
        if selection.count > 1, let last = selection.last {
            // Leave room for trailing punctuation. Reduce vertical padding
            // before dropping a label when the next line is close.
            for y in [ceil(last.minY + ReaderChrome.gap / 2), ceil(last.minY)] {
                positions.append((last.maxX + ReaderChrome.inset, y))
                positions.append((last.minX - size.width - ReaderChrome.inset, y))
            }
        }
        // A short selection across consecutive list rows often has an open
        // margin beside the group, even when both adjoining lines are full.
        if selection.count > 1 {
            let y = min(max(area.minY, (above + below - size.height) / 2), area.maxY - size.height)
            let band = occupied.filter { $0.minY < y + size.height && $0.maxY > y }
            if let edge = (band + selection).map(\.maxX).max() {
                positions.append((edge + ReaderChrome.inset, y))
            }
        }
        var besideOtherText: NSRect?
        var fallback: NSRect?
        for (x, y) in positions {
            let frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
            guard area.contains(frame), !selection.contains(where: frame.intersects) else { continue }
            if fallback == nil { fallback = frame }
            let blockers = occupied.filter { $0.minY < frame.maxY && $0.maxY > frame.minY }
            if blockers.isEmpty { return (frame, .anchored) }
            let onSelectionLine = selection.contains { $0.minY < frame.maxY && $0.maxY > frame.minY }
            if !blockers.contains(where: frame.intersects) {
                if onSelectionLine { return (frame, .anchored) }
                if besideOtherText == nil { besideOtherText = frame }
                continue
            }
            // A bar beside a heading looks like an action on that heading.
            // Reserve that space only if the selected lines have no clear anchor.
            guard besideOtherText == nil else { continue }
            let span = blockers.reduce(NSRect.null) { $0.union($1) }
            for edge in [span.maxX + 6, span.minX - 6 - size.width] {
                let shifted = frame.offsetBy(dx: edge.rounded() - frame.minX, dy: 0)
                guard area.contains(shifted), shifted.maxX >= anchor.minX, shifted.minX <= anchor.maxX,
                    !selection.contains(where: shifted.intersects)
                else { continue }
                besideOtherText = shifted
                break
            }
        }
        if let besideOtherText { return (besideOtherText, .besideOtherText) }
        return fallback.map { ($0, .coversOtherText) }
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
