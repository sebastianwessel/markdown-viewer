import AppKit

/// A comment resolved against the selectable text of the currently displayed document.
public struct ReaderCommentMarker: Equatable {
    public let id: UUID
    public let range: NSRange
    public let comment: String

    public init(id: UUID, range: NSRange, comment: String) {
        self.id = id
        self.range = range
        self.comment = comment
    }
}

@MainActor
final class CommentMarkerButton: ReaderActionButton {
    static let size = CGSize(width: 26, height: 22)
    private(set) var markers: [ReaderCommentMarker] = []
    private weak var reader: ReaderView?

    init(reader: ReaderView) {
        self.reader = reader
        super.init(frame: .zero)
        controlSize = .small
        bezelStyle = .accessoryBarAction
        imagePosition = .imageOnly
        contentTintColor = .controlAccentColor
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        target = self
        action = #selector(activate)
        setAccessibilityParent(reader)
    }

    required init?(coder: NSCoder) { nil }

    func display(_ group: [ReaderCommentMarker]) -> Bool {
        guard markers != group, let first = group.first else { return false }
        markers = group
        let single = group.count == 1
        let name =
            single
            ? String(format: NSLocalizedString("Show comment: %@", comment: "Anchored comment button"), first.comment)
            : String(
                format: NSLocalizedString("Show %ld comments", comment: "Several comments share a margin marker"),
                group.count)
        image = NSImage(
            systemSymbolName: single ? "text.bubble" : "bubble.left.and.bubble.right", accessibilityDescription: nil)
        toolTip = single ? first.comment : name
        setAccessibilityLabel(name)
        setAccessibilityCustomActions(single ? nil : group.map(accessibilityAction))
        return true
    }

    private func accessibilityAction(for marker: ReaderCommentMarker) -> NSAccessibilityCustomAction {
        NSAccessibilityCustomAction(name: marker.comment) { [weak self] in
            guard let self, superview != nil, markers.contains(marker),
                let open = reader?.onCommentMarker
            else { return false }
            open(marker.id)
            return true
        }
    }

    @objc private func activate() {
        guard superview != nil else { return }
        if markers.count == 1, let marker = markers.first {
            reader?.onCommentMarker?(marker.id)
        } else {
            let menu = NSMenu()
            for marker in markers {
                let singleLine = marker.comment.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let title = singleLine.count > 85 ? String(singleLine.prefix(84)) + "…" : singleLine
                let item = menu.addItem(withTitle: title, action: #selector(selectComment(_:)), keyEquivalent: "")
                item.target = self
                item.toolTip = marker.comment
                item.representedObject = marker.id
            }
            menu.popUp(positioning: nil, at: NSPoint(x: bounds.minX, y: bounds.maxY), in: self)
        }
    }

    @objc private func selectComment(_ sender: NSMenuItem) {
        guard superview != nil, let id = sender.representedObject as? UUID,
            markers.contains(where: { $0.id == id })
        else { return }
        reader?.onCommentMarker?(id)
    }
}

/// Uses TextKit's visible lines and their UTF-16 ranges. The comment controls
/// live in the text view margin, outside both the text storage and reading column.
@MainActor
final class CommentMargin {
    private var markers: [ReaderCommentMarker] = []
    private(set) var highlights: [NSRange] = []
    private var comparison = false
    // A discussion can point at multiple passages. A button belongs to its
    // visible line group, even when another line refers to the same comment.
    private var buttons: [Int: CommentMarkerButton] = [:]
    var isEmpty: Bool { markers.isEmpty }

    func set(_ next: [ReaderCommentMarker], highlights ranges: [NSRange], comparison: Bool, in host: NSTextView) {
        let length = host.textStorage?.length ?? 0
        func valid(_ range: NSRange) -> Bool {
            range.location >= 0 && range.length > 0 && range.location < length
                && range.length <= length - range.location
        }
        let visibleMarkers = next.filter {
            valid($0.range) && !$0.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.sorted { $0.range.location < $1.range.location }
        // Paint overlapping notes once, independently of their separate actions.
        var merged: [NSRange] = []
        for range in ranges.filter(valid).sorted(by: { $0.location < $1.location }) {
            if let last = merged.last, last.upperBound >= range.location {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        // A refresh in another file shouldn't redraw this document. Changing
        // highlight paint alone doesn't require another TextKit layout pass.
        if highlights != merged || (!merged.isEmpty && self.comparison != comparison) {
            host.needsDisplay = true
        }
        highlights = merged
        self.comparison = comparison
        guard markers != visibleMarkers else { return }
        markers = visibleMarkers
        if markers.isEmpty, !buttons.isEmpty {
            for button in buttons.values { button.removeFromSuperview() }
            buttons.removeAll()
            if let reader = host.enclosingScrollView {
                NSAccessibility.post(element: reader, notification: .layoutChanged)
            }
        }
        host.needsLayout = true
    }

    /// Draw under the glyphs and independently of TextKit's own change
    /// attributes. A fine amber outline keeps the passage distinct on a
    /// tinted diff, including underlined code and inline additions.
    func drawHighlights(in host: NSTextView, dirty: NSRect) {
        guard !highlights.isEmpty, let reader = host.enclosingScrollView as? ReaderView,
            let layout = host.textLayoutManager, let content = layout.textContentManager,
            let viewport = layout.textViewportLayoutController.viewportRange
        else { return }
        let start = content.offset(from: content.documentRange.location, to: viewport.location)
        let end = content.offset(from: content.documentRange.location, to: viewport.endLocation)
        NSColor.systemYellow.withAlphaComponent(comparison ? 0.18 : 0.42).setFill()
        NSColor.systemOrange.withAlphaComponent(0.85).setStroke()
        for range in highlights {
            if range.location >= end { break }
            guard range.upperBound > start else { continue }
            for frame in reader.selectionRects(for: range) where frame.intersects(dirty) {
                let box = frame.insetBy(dx: -1, dy: min(1, frame.height / 4))
                let path = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
                path.fill()
                if comparison {
                    path.lineWidth = 1
                    path.stroke()
                }
            }
        }
    }

    func update(in host: NSTextView) {
        guard !markers.isEmpty, let reader = host.enclosingScrollView as? ReaderView,
            let layout = host.textLayoutManager, let content = layout.textContentManager,
            let container = host.textContainer
        else { return }
        let visible = host.visibleRect
        let origin = host.textContainerOrigin
        let first = layout.textViewportLayoutController.viewportRange?.location ?? content.documentRange.location
        let firstOffset = content.offset(from: content.documentRange.location, to: first)
        var index = markers.firstIndex(where: { $0.range.location >= firstOffset }) ?? markers.endIndex
        var groups: [(y: CGFloat, markers: [ReaderCommentMarker])] = []
        let size = CommentMarkerButton.size
        layout.enumerateTextLayoutFragments(from: first, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            guard index < self.markers.count, frame.minY <= visible.maxY else { return false }
            guard frame.maxY >= visible.minY, let elementRange = fragment.textElement?.elementRange else { return true }
            let start = content.offset(from: content.documentRange.location, to: elementRange.location)
            let end = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.endLocation)
            while index < self.markers.count, self.markers[index].range.location < end {
                let marker = self.markers[index]
                index += 1
                let offset = marker.range.location - start
                guard offset >= 0,
                    let line = fragment.textLineFragments.first(where: { NSLocationInRange(offset, $0.characterRange) })
                else { continue }
                let y = frame.minY + line.typographicBounds.midY
                guard y >= visible.minY, y <= visible.maxY else { continue }
                if let last = groups.last, y - last.y < size.height {
                    groups[groups.count - 1].markers.append(marker)
                } else {
                    groups.append((y, [marker]))
                }
            }
            return true
        }
        let x = min(host.bounds.maxX - size.width - 2, origin.x + container.size.width + 3)
        var next: [Int: CommentMarkerButton] = [:]
        var changed = false
        for group in groups {
            let position = group.markers[0].range.location
            let button = buttons[position] ?? CommentMarkerButton(reader: reader)
            if button.display(group.markers) { changed = true }
            if button.superview == nil { host.addSubview(button) }
            let frame = CGRect(x: x, y: round(group.y - size.height / 2), width: size.width, height: size.height)
            if button.frame != frame { button.frame = frame }
            next[position] = button
        }
        for (position, button) in buttons where next[position] == nil {
            button.removeFromSuperview()
            changed = true
        }
        buttons = next
        if changed { NSAccessibility.post(element: reader, notification: .layoutChanged) }
    }
}
