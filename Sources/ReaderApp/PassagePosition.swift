import AppKit
import ReaderRendering

/// A selection can be well outside the viewport. Keep it independent of the
/// line the reader is looking at. Positions are UTF-16 ranges
/// in the exact source revision, never offsets into another pane's layout.
@MainActor
struct PassagePosition: Equatable {
    var selection: NSRange?
    private(set) var anchor: NSRange?
    private let distance: CGFloat
    private let windowY: CGFloat?
    private let atStart: Bool

    func map(_ transform: (NSRange) -> NSRange?) -> Self {
        Self(
            selection: selection.flatMap(transform), anchor: anchor.flatMap(transform),
            distance: distance, windowY: windowY, atStart: atStart)
    }

    /// The renderer maps spans, so locate a caret by the grapheme beside it.
    private static func project(_ range: NSRange, in string: String, using transform: (NSRange) -> NSRange?) -> NSRange?
    {
        let text = string as NSString
        let cursor = range.location
        guard cursor >= 0, cursor <= text.length, range.length <= text.length - cursor else { return nil }
        if range.length > 0 { return transform(range) }
        if cursor < text.length, let next = transform(text.rangeOfComposedCharacterSequence(at: cursor)) {
            return NSRange(location: next.location, length: 0)
        }
        if cursor > 0, let previous = transform(text.rangeOfComposedCharacterSequence(at: cursor - 1)) {
            return NSRange(location: previous.upperBound, length: 0)
        }
        return nil
    }

    static func capture(_ reader: ReaderView) -> Self {
        let text = reader.textView
        return capture(text, in: reader, line: reader.verticalPosition(for:)) {
            project($0, in: text.string, using: reader.sourceRange(for:))
        }
    }

    static func captureEditor(_ editor: NSTextView) -> Self? {
        guard let scroll = editor.enclosingScrollView else { return nil }
        return capture(editor, in: scroll, line: { editorLine($0, in: editor) }, project: { $0 })
    }

    private static func capture(
        _ text: NSTextView, in scroll: NSScrollView, line: (NSRange) -> CGFloat?, project: (NSRange) -> NSRange?
    ) -> Self {
        let visible = scroll.contentView.bounds
        let top = visible.minY + scroll.contentInsets.top
        let bottom = visible.maxY - scroll.contentInsets.bottom
        let range = text.selectedRange()
        let selection = project(range)
        let string = text.string as NSString
        // Preserve the selected line's actual height in the viewport when it
        // is on screen. Otherwise sample visible text below the safe top edge.
        var candidates = [range.location]
        // At the end of a short viewport the upper edge can fall inside an
        // illustration or its hidden Markdown. Anchor the last visible text
        // before sampling that edge, while still preferring a visible caret.
        if top > 0.5, bottom >= text.bounds.maxY - 0.5 {
            let last = string.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: .backwards)
            if last.location != NSNotFound { candidates.append(last.location) }
        }
        for offset in [12, 32, 60, 110, 180] where top + CGFloat(offset) < bottom {
            candidates.append(
                text.characterIndexForInsertion(
                    at: CGPoint(x: text.textContainerOrigin.x + 2, y: top + CGFloat(offset))))
        }
        for index in candidates where index >= 0 && index < string.length {
            let glyph = string.rangeOfComposedCharacterSequence(at: index)
            guard let source = project(glyph), let y = line(glyph), y >= top - 8, y < bottom else { continue }
            // The first page may fit more lines in Source than in Live.
            // Keep a visible selection in view even when starting at the top.
            let pinTop = top <= 0.5 && (range.length == 0 || index != range.location)
            return Self(
                selection: selection, anchor: source, distance: y - top,
                windowY: text.window == nil ? nil : text.convert(NSPoint(x: 0, y: y), to: nil).y, atStart: pinTop)
        }
        return Self(selection: selection, anchor: nil, distance: 0, windowY: nil, atStart: top <= 0.5)
    }

    enum Alignment {
        case viewport
        case window
    }

    // Only a direct mode switch in the same window shares screen coordinates.
    // Compare adds its own header and needs to preserve the viewport offset.
    private func offset(in reader: ReaderView, alignment: Alignment) -> CGFloat {
        guard alignment == .window, let windowY, reader.window != nil else { return distance }
        let clip = reader.contentView
        let top = clip.bounds.minY + reader.contentInsets.top
        let projected = clip.convert(NSPoint(x: 0, y: windowY), from: nil).y
        guard projected >= top, projected < clip.bounds.maxY - reader.contentInsets.bottom else { return distance }
        return projected - top
    }

    func restore(in reader: ReaderView, alignment: Alignment = .viewport) {
        guard let source = reader.rawMarkdown else { return }
        reader.window?.contentView?.layoutSubtreeIfNeeded()
        let selected = selection.flatMap {
            Self.project($0, in: source, using: reader.assistantDisplayRange(forSourceRange:))
        }
        if let selected {
            if reader.textView.selectedRange() != selected { reader.textView.setSelectedRange(selected) }
        } else if reader.textView.selectedRange().length > 0 {
            reader.textView.setSelectedRange(NSRange())
        }
        var target = anchor.flatMap(reader.assistantDisplayRange(forSourceRange:))
        if target == nil, let anchor, anchor.location < source.utf16.count {
            // A Markdown prefix, blank line or link destination can disappear
            // in Read. Seek a visible neighbour only for scrolling.
            let body = source as NSString
            let end = min(body.length, anchor.location + 512)
            target = reader.assistantDisplayRange(forSourceRange: NSRange(anchor.location..<end))
        }
        if atStart || target != nil {
            let y = target.flatMap(reader.verticalPosition(for:)) ?? 0
            let distance = offset(in: reader, alignment: alignment)
            reader.restoreScrollPosition(CGPoint(x: 0, y: (atStart ? 0 : y - distance) - reader.contentInsets.top))
        } else if let selected {
            reader.textView.scrollRangeToVisible(selected)
        }
    }

    private static func editorLine(_ range: NSRange, in editor: NSTextView) -> CGFloat? {
        guard let layout = editor.layoutManager, range.location < (editor.textStorage?.length ?? 0) else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: range.location)
        layout.ensureLayout(forGlyphRange: NSRange(location: glyph, length: 1))
        return editor.textContainerOrigin.y + layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
    }

    func restoreEditor(_ editor: NSTextView) {
        guard let scroll = editor.enclosingScrollView else { return }
        editor.window?.contentView?.layoutSubtreeIfNeeded()
        if let selection, editor.selectedRange() != selection { editor.setSelectedRange(selection) }
        if let container = editor.textContainer, (editor.textStorage?.length ?? 0) <= 262_144 {
            editor.layoutManager?.ensureLayout(for: container)
        }
        let y = anchor.flatMap { Self.editorLine($0, in: editor) }
        guard atStart || y != nil else { return }
        let point = CGPoint(x: 0, y: (atStart ? 0 : (y ?? 0) - distance) - scroll.contentInsets.top)
        scroll.contentView.scroll(to: point)
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}
