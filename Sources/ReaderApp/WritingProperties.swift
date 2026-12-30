import AppKit
import ReaderRendering

extension MarkdownWritingTextView {
    // Use the document's top inset, so the disclosure doesn't displace the
    // first heading. Other Markdown fields don't own document properties.
    func configureProperties() {
        let button = DocumentHeaderButton(
            title: localized("Document properties"), target: self, action: #selector(toggleProperties(_:)))
        addSubview(button)
        propertiesButton = button
    }

    func updateProperties() {
        guard let button = propertiesButton else { return }
        let hidden = largeDocument || !style.canFoldHeader || !live
        if button.isHidden != hidden { button.isHidden = hidden }
        guard !hidden else { return }
        positionProperties()
    }

    func positionProperties() {
        guard let button = propertiesButton, !button.isHidden else { return }
        button.position(origin: textContainerOrigin, width: bounds.width, expanded: style.headerVisible)
    }

    @objc func toggleProperties(_ sender: Any?) {
        guard !hasMarkedText(), style.header.length > 0, let storage = textStorage else { return }
        window?.makeFirstResponder(self)
        let opening = !live || !style.canFoldHeader || !style.headerVisible
        style.expandHeader = opening && live
        let start = storage.mutableString.lineRange(for: NSRange()).upperBound
        let selection = NSRange(location: opening ? start : style.bodyStart, length: 0)
        if selectedRange() == selection {
            applyWritingStyle(style.size)
        } else {
            setSelectedRange(selection)
        }
        scrollToBeginningOfDocument(nil)
    }

    func drawProperties(in dirty: NSRect) {
        guard propertiesButton != nil, style.headerVisible, style.header.length > 0,
            let layout = layoutManager, let container = textContainer,
            style.header.upperBound <= (textStorage?.length ?? 0)
        else { return }
        let glyphs = layout.glyphRange(forCharacterRange: style.header, actualCharacterRange: nil)
        let content = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let origin = textContainerOrigin
        let rect = NSRect(x: origin.x, y: origin.y + content.minY, width: container.size.width, height: content.height)
            .insetBy(dx: -ReaderChrome.gap, dy: 0)
        guard rect.intersects(dirty) else { return }
        DocumentHeaderButton.drawPanel(rect)
    }
}
