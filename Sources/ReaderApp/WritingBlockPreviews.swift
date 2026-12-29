import AppKit
import ReaderRendering

/// Live decorations belong to the editing view. The document and its undo
/// manager always see the original Markdown, including when a diagram is visible.
@MainActor
final class WritingBlockPreviews: NSObject {
    private final class Block: NSButton {
        var range = NSRange()
        let fence: EditableFence
        let kind: MarkdownInsertController.Kind
        var artwork: NSImage?
        var attempted = false
        var original: NSAttributedString?
        var height: CGFloat = 0

        init(_ fence: EditableFence) {
            self.fence = fence
            kind = CodeHighlighter.normalizedHint(fence.info) == "mermaid" ? .mermaid : .codeBlock
            super.init(frame: .zero)
            let action = insertString(kind == .mermaid ? "Edit Diagram…" : "Edit Code Block…")
            ReaderChrome.configureAction(self, title: action, symbol: "pencil")
            font = .preferredFont(forTextStyle: .callout)
            contentTintColor = .secondaryLabelColor
            imageScaling = .scaleProportionallyDown
            imagePosition = .imageLeading
            title = fence.info.isEmpty ? insertString("Code") : fence.info
            lineBreakMode = .byTruncatingTail
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }

        func updateDiagram(in editor: MarkdownWritingTextView, active: Bool, recolor: Bool) {
            guard kind == .mermaid, let storage = editor.textStorage, let container = editor.textContainer,
                range.upperBound <= storage.length
            else { return }
            if recolor { attempted = false }
            if !active && !attempted {
                let result = MarkdownInsertPreview.diagram(fence.body, appearance: editor.effectiveAppearance)
                artwork = result.diagnostic == nil ? result.image : nil
                attempted = true
            }
            let width = container.size.width - 2 * container.lineFragmentPadding
            guard !active, let artwork, width > 0, artwork.size.width > 0 else {
                if let original {
                    original.enumerateAttributes(in: NSRange(0..<original.length)) { attributes, span, _ in
                        storage.setAttributes(
                            attributes, range: NSRange(location: range.location + span.location, length: span.length))
                    }
                    editor.style.restoreVisibleSyntax(in: storage, within: range)
                    self.original = nil
                    height = 0
                    isBordered = true
                    imageScaling = .scaleProportionallyDown
                    imagePosition = .imageLeading
                    image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
                }
                return
            }
            if image !== artwork {
                isBordered = false
                image = artwork
                imageScaling = .scaleProportionallyUpOrDown
                imagePosition = .imageOnly
            }
            let fitted = ReaderMedia.illustrationHeight(for: artwork.size, width: width)
            guard height != fitted else { return }
            height = fitted
            if original == nil {
                original = storage.attributedSubstring(from: range)
                let hidden = NSMutableParagraphStyle()
                hidden.maximumLineHeight = 0.1
                storage.removeAttribute(.backgroundColor, range: range)
                storage.addAttributes(
                    [
                        .paragraphStyle: hidden, .foregroundColor: NSColor.clear,
                        .font: NSFont.systemFont(ofSize: 0.1),
                    ], range: range)
            }
            let first = storage.mutableString.lineRange(for: NSRange(location: range.location, length: 0))
            let space = NSMutableParagraphStyle()
            space.minimumLineHeight = fitted
            space.maximumLineHeight = fitted
            storage.addAttribute(.paragraphStyle, value: space, range: NSIntersectionRange(first, range))
        }
    }

    private var blocks = [ObjectIdentifier: Block]()
    var count: Int { blocks.count }
    private var width: CGFloat = 0

    func clear() {
        for block in blocks.values { block.removeFromSuperview() }
        blocks.removeAll()
    }

    func update(in editor: MarkdownWritingTextView, reparse: Bool = false, recolor: Bool = false) {
        guard editor.live, let text = editor.textStorage else { return clear() }
        guard !editor.hasMarkedText() else { return }
        if reparse {
            var images = [String: NSImage]()
            for block in blocks.values where block.artwork != nil { images[block.fence.body] = block.artwork }
            var next = [ObjectIdentifier: Block]()
            let whole = NSRange(0..<text.length)
            let scan = blocks.isEmpty ? editor.style.restyled ?? whole : whole
            text.enumerateAttribute(MarkdownWritingStyle.closedFence, in: scan) { value, span, _ in
                guard let value else { return }
                let key = ObjectIdentifier(value as AnyObject)
                var range = span
                while range.length > 0, [10, 13].contains(text.mutableString.character(at: range.upperBound - 1)) {
                    range.length -= 1
                }
                let block: Block
                if let existing = blocks.removeValue(forKey: key) {
                    block = existing
                } else {
                    guard let fence = EditableFence(text.mutableString.substring(with: range)) else { return }
                    block = Block(fence)
                    if block.kind == .mermaid, let cached = images[fence.body] {
                        block.attempted = true
                        block.artwork = cached
                    }
                    block.target = self
                    block.action = #selector(edit(_:))
                    editor.addSubview(block)
                }
                block.range = range
                next[key] = block
            }
            clear()
            blocks = next
        }
        guard !blocks.isEmpty else { return }
        let currentWidth = editor.textContainer?.size.width ?? 0
        let changed = reparse || recolor || width != currentWidth
        width = currentWidth
        var needsPosition = changed
        let ranges = editor.selectedRanges
        for block in blocks.values {
            let active = ranges.contains {
                let selection = $0.rangeValue
                return (block.range.contains(selection.location) && selection.location > block.range.location)
                    || NSIntersectionRange(block.range, selection).length > 0
            }
            guard changed || active != block.isHidden else { continue }
            needsPosition = true
            block.isHidden = active
            if block.kind == .mermaid {
                text.beginEditing()
                block.updateDiagram(in: editor, active: active, recolor: recolor)
                text.endEditing()
            }
        }
        if needsPosition { editor.needsLayout = true }
    }

    func position(in editor: MarkdownWritingTextView) {
        guard !blocks.isEmpty, let layout = editor.layoutManager, let storage = editor.textStorage else { return }
        let origin = editor.textContainerOrigin
        for block in blocks.values where !block.isHidden && block.range.upperBound <= storage.length {
            let glyph = layout.glyphIndexForCharacter(at: block.range.location)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            var rect = line.offsetBy(dx: origin.x, dy: origin.y)
            if block.height == 0 { rect.size.width = min(rect.width, block.fittingSize.width + 12) }
            if block.frame != rect { block.frame = rect }
        }
    }

    private func block(at selection: NSRange) -> Block? {
        blocks.values.first { $0.range.contains(selection.location) && selection.upperBound <= $0.range.upperBound }
    }

    func target(at selection: NSRange) -> (kind: MarkdownInsertController.Kind, range: NSRange)? {
        guard let block = block(at: selection) else { return nil }
        return (block.kind, block.range)
    }

    func editBlock(at selection: NSRange, in editor: MarkdownWritingTextView) -> Bool {
        guard let block = block(at: selection), let onInsert = editor.onInsert,
            editor.live, editor.isEditable, !editor.hasMarkedText(),
            block.range.upperBound <= (editor.textStorage?.length ?? 0)
        else { return false }
        onInsert(block.kind, block.range)
        return true
    }

    @objc private func edit(_ sender: Block) {
        guard let editor = sender.superview as? MarkdownWritingTextView else { return }
        _ = editBlock(at: sender.range, in: editor)
    }

    func menuItem(at point: NSPoint, in editor: MarkdownWritingTextView) -> NSMenuItem? {
        guard !blocks.isEmpty, editor.isEditable, editor.onInsert != nil,
            let block = block(at: NSRange(location: editor.characterIndexForInsertion(at: point), length: 0))
        else { return nil }
        let item = NSMenuItem(title: block.toolTip ?? "", action: #selector(editFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = block
        return item
    }

    @objc private func editFromMenu(_ item: NSMenuItem) {
        if let block = item.representedObject as? Block { edit(block) }
    }
}
