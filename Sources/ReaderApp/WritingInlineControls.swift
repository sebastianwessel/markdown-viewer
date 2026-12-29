import AppKit
import ReaderRendering

/// Mount native controls only over visible, folded syntax. Their frames come
/// from the editor's actual glyphs, including after scrolling and rewrapping.
@MainActor
final class WritingInlineControls: NSObject {
    private final class Control: NSButton {
        var range = NSRange()
        var illustration: WritingIllustration?
        var checked = false

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    private var controls = [Int: Control]()
    private var positioning = false

    func position(in editor: MarkdownWritingTextView) {
        guard !positioning else { return }
        positioning = true
        var next = [Int: Control]()
        defer {
            for button in controls.values { button.removeFromSuperview() }
            controls = next
            positioning = false
        }
        guard editor.live, editor.isEditable, !editor.hasMarkedText(),
            let text = editor.textStorage, text.length > 0, let layout = editor.layoutManager,
            let container = editor.textContainer, !editor.visibleRect.isEmpty
        else { return }
        let origin = editor.textContainerOrigin
        let visible = editor.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard range.length > 0, range.upperBound <= text.length else { return }

        func mount(_ span: NSRange, frame: NSRect, image: WritingIllustration? = nil) -> Control {
            let button: Control
            if let existing = controls[span.location], existing.illustration === image {
                button = existing
                controls.removeValue(forKey: span.location)
            } else {
                button = Control(frame: frame)
                button.title = ""
                button.isBordered = false
                button.imagePosition = .imageOnly
                button.imageScaling = .scaleProportionallyUpOrDown
                button.target = self
                button.action = #selector(activate(_:))
                button.illustration = image
                editor.addSubview(button)
            }
            button.range = span
            if button.frame != frame { button.frame = frame }
            next[span.location] = button
            return button
        }
        text.enumerateAttribute(MarkdownWritingStyle.taskState, in: range) { value, span, _ in
            guard let checked = value as? Bool,
                let frame = MarkdownWritingBlocks.taskFrame(in: editor, at: span.location)
            else { return }
            let button = mount(span, frame: frame)
            let line = text.mutableString.lineRange(for: span)
            let label = text.mutableString.substring(
                with: NSRange(min(span.upperBound + 1, line.upperBound)..<line.upperBound))
            button.setAccessibilityRole(.checkBox)
            button.setAccessibilityLabel(label.trimmingCharacters(in: .whitespacesAndNewlines))
            button.checked = checked
            button.state = checked ? .on : .off
        }
        text.enumerateAttribute(WritingIllustration.key, in: range) { value, span, _ in
            guard let image = value as? WritingIllustration, image.size.width > 0, image.size.height > 0,
                text.attribute(.kern, at: span.location, effectiveRange: nil) != nil
            else { return }
            let first = NSRange(location: span.location, length: 1)
            let rect = layout.boundingRect(
                forGlyphRange: layout.glyphRange(forCharacterRange: first, actualCharacterRange: nil), in: container)
            let frame = NSRect(
                x: origin.x + rect.minX, y: origin.y + rect.minY,
                width: image.size.width, height: image.size.height)
            let button = mount(
                NSRange(location: span.location, length: image.source.utf16.count), frame: frame, image: image)
            if button.image !== image.image { button.image = image.image }
            button.setAccessibilityLabel(image.title)
            button.toolTip = image.title
        }
    }

    @objc private func activate(_ sender: Control) {
        guard let editor = sender.superview as? MarkdownWritingTextView, editor.live, editor.isEditable,
            !editor.hasMarkedText(), let storage = editor.textStorage, sender.range.upperBound <= storage.length
        else { return }
        let span = sender.range
        guard let image = sender.illustration else {
            editor.toggleTask(at: span, checked: sender.checked)
            return
        }
        guard
            storage.attribute(WritingIllustration.key, at: span.location, effectiveRange: nil) as? WritingIllustration
                === image,
            storage.mutableString.substring(with: span).utf8.elementsEqual(image.source.utf8)
        else { return }
        if image.editable, let insert = editor.onInsert {
            insert(.image, span)
        } else {
            editor.window?.makeFirstResponder(editor)
            editor.setSelectedRange(span)
            editor.scrollRangeToVisible(span)
        }
    }
}
