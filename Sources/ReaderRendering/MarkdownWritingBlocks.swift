import AppKit

/// TextKit 1 keeps the original characters and provides the true wrapped
/// line fragments for rails, labels and separators in the writing view.
@MainActor
package enum MarkdownWritingBlocks {
    package static var panelColor: NSColor { ReaderTextStyle.codeBackground }
    static let substitution = NSAttributedString.Key("WritingInlineSubstitution")
    static let marker = NSAttributedString.Key("WritingListMarker")
    static let title = NSAttributedString.Key("WritingAlertTitle")
    static let rail = NSAttributedString.Key("WritingQuoteRail")
    static let divider = NSAttributedString.Key("WritingDivider")

    struct Quote {
        var extent: NSRange
        let kind: GitHubAlert?
        let marker: NSRange
    }

    package static func taskFrame(in view: NSTextView, at index: Int) -> NSRect? {
        guard let storage = view.textStorage, let layout = view.layoutManager, let container = view.textContainer,
            let marker = storage.attribute(marker, at: index, effectiveRange: nil) as? String,
            let font = storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont, font.pointSize < 1,
            let paragraph = storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
        else { return nil }
        let row = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil)
        let scale = paragraph.minimumLineHeight / MarkdownWritingStyle.liveLineHeight
        let indent = markerOffset(marker, paragraph: paragraph, scale: scale)
        let prefix = String(marker.dropLast()) as NSString
        let fontSize = ReaderTextStyle.bodySize * scale
        let before = prefix.size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)]).width
        let origin = view.textContainerOrigin
        let x = origin.x + container.lineFragmentPadding + indent + before
        let end = origin.x + container.lineFragmentPadding + paragraph.firstLineHeadIndent
        let height = min(row.height, MarkdownWritingStyle.liveLineHeight * scale)
        return NSRect(x: x, y: row.midY + origin.y - height / 2, width: end - x, height: height)
    }

    private static func markerOffset(_ symbol: String, paragraph: NSParagraphStyle, scale: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: ReaderTextStyle.bodySize)
        return paragraph.firstLineHeadIndent - ReaderTextStyle.markerWidth(symbol, font: font) * scale
    }

    package static func draw(in view: NSTextView, dirty: NSRect) {
        guard let storage = view.textStorage, storage.length > 0, let layout = view.layoutManager,
            let container = view.textContainer
        else { return }
        let origin = view.textContainerOrigin
        let glyphs = layout.glyphRange(forBoundingRect: dirty.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let left = origin.x + container.lineFragmentPadding
        let width = container.size.width - 2 * container.lineFragmentPadding
        let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(substitution, in: visible) { value, span, _ in
            guard let label = value as? NSAttributedString,
                storage.attribute(.kern, at: span.location, effectiveRange: nil) != nil
            else { return }
            let index = layout.glyphIndexForCharacter(at: span.location)
            let row = layout.lineFragmentRect(forGlyphAt: index, effectiveRange: nil)
            let x = layout.location(forGlyphAt: index).x
            let offset = storage.attribute(.baselineOffset, at: span.location, effectiveRange: nil) as? CGFloat ?? 0
            label.draw(
                at: NSPoint(x: origin.x + row.minX + x, y: origin.y + row.midY - label.size().height / 2 - offset))
        }
        layout.enumerateLineFragments(forGlyphRange: glyphs) { frame, _, _, glyphs, _ in
            guard glyphs.length > 0 else { return }
            let start = layout.characterIndexForGlyph(at: glyphs.location)
            guard start < storage.length else { return }
            let attrs = storage.attributes(at: start, effectiveRange: nil)
            let y = frame.minY + origin.y
            if let symbol = attrs[marker] as? String, let font = attrs[.font] as? NSFont, font.pointSize < 1,
                let paragraph = attrs[.paragraphStyle] as? NSParagraphStyle
            {
                let scale = paragraph.minimumLineHeight / MarkdownWritingStyle.liveLineHeight
                let indent = markerOffset(symbol, paragraph: paragraph, scale: scale)
                let style: [NSAttributedString.Key: Any] = [
                    .foregroundColor: NSColor.labelColor,
                    .font: NSFont.systemFont(ofSize: ReaderTextStyle.bodySize * scale),
                ]
                let label = symbol as NSString
                label.draw(
                    at: CGPoint(x: left + indent, y: y + (frame.height - label.size(withAttributes: style).height) / 2),
                    withAttributes: style)
            }
            if let scale = attrs[rail] as? CGFloat {
                let ink = attrs[ReaderTextStyle.quoteTint] as? NSColor ?? NSColor.tertiaryLabelColor
                ink.setFill()
                NSRect(x: left + 2 * scale, y: y, width: 3 * scale, height: frame.height).fill()
                guard let name = attrs[title] as? String, let kind = GitHubAlert(rawValue: name),
                    let font = attrs[.font] as? NSFont, font.pointSize < 1
                else { return }
                let size = 16 * scale
                let symbol = NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(hierarchicalColor: ink))
                let x = left + 20 * scale
                let center = y + frame.height / 2
                symbol?.draw(
                    in: NSRect(x: x, y: center - size / 2, width: size, height: size),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                let label = NSLocalizedString(kind.title, comment: "Markdown alert kind") as NSString
                let style: [NSAttributedString.Key: Any] = [
                    .foregroundColor: ink, .font: NSFont.systemFont(ofSize: size, weight: .semibold),
                ]
                label.draw(
                    at: CGPoint(x: x + size + 5 * scale, y: center - label.size(withAttributes: style).height / 2),
                    withAttributes: style)
            } else if attrs[divider] != nil, let font = attrs[.font] as? NSFont, font.pointSize < 1 {
                NSColor.separatorColor.setFill()
                NSRect(x: left, y: floor(y + frame.height / 2), width: width, height: 2).fill()
            }
        }
    }
}
