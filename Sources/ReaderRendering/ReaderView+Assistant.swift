import AppKit

extension ReaderView {
    /// Ranges are UTF-16 offsets in the installed Markdown, or absolute TextKit
    /// offsets for a quotation from a visible selection. Keep the answer order
    /// even when some citations have no visible representation.
    @discardableResult
    public func showAssistantHighlights(
        _ ranges: [NSRange], selected: Int? = 0, source: Bool = true, scroll: Bool = true
    ) -> Bool {
        let text = textView.string as NSString
        let length = text.length
        var visible: [NSRange] = []
        var focus: NSRange?
        for (index, range) in ranges.enumerated() {
            guard let display = source ? assistantDisplayRange(forSourceRange: range) : range,
                display.location >= 0, display.length > 0, display.location <= length,
                display.length <= length - display.location,
                text.rangeOfComposedCharacterSequences(for: display) == display
            else { continue }
            if selected == index { focus = display }
            if !visible.contains(display) { visible.append(display) }
        }
        assistantHighlights = visible
        focusedAssistantHighlight = focus
        textView.needsDisplay = true
        if scroll, let focus { revealRange(focus) }
        return selected == nil ? !visible.isEmpty : focus != nil
    }

    public func clearAssistantHighlights() {
        guard !assistantHighlights.isEmpty else { return }
        assistantHighlights.removeAll()
        focusedAssistantHighlight = nil
        textView.needsDisplay = true
    }

    /// Draw under glyphs without editing text storage, the user's selection,
    /// review annotations or the Find panel's temporary attributes. TextKit
    /// recomputes the visible line segments on reflow, resize and zoom.
    func drawAssistantHighlights(in dirty: NSRect) {
        guard !assistantHighlights.isEmpty else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        for range in assistantHighlights {
            let focused = range == focusedAssistantHighlight
            let opacity: CGFloat = dark ? (focused ? 0.34 : 0.19) : (focused ? 0.58 : 0.3)
            for frame in selectionRects(for: range) where frame.intersects(dirty) {
                let box = frame.insetBy(dx: -1, dy: min(1, frame.height / 4))
                NSColor.systemYellow.withAlphaComponent(opacity).setFill()
                NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
                if focused {
                    // Shape as well as color distinguishes the active citation.
                    NSColor.systemOrange.setFill()
                    NSRect(x: box.minX, y: box.maxY - 2, width: box.width, height: 2).fill()
                }
            }
        }
    }
}
