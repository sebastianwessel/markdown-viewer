import AppKit

/// TextKit 1 keeps the original characters and provides the true wrapped
/// line fragments for rails, labels and separators in the writing view.
@MainActor
package enum MarkdownWritingBlocks {
    static let title = NSAttributedString.Key("WritingAlertTitle")
    static let rail = NSAttributedString.Key("WritingQuoteRail")
    static let divider = NSAttributedString.Key("WritingDivider")

    struct Quote {
        var extent: NSRange
        let kind: GitHubAlert?
        let marker: NSRange
    }

    package static func draw(in view: NSTextView, dirty: NSRect) {
        guard let storage = view.textStorage, storage.length > 0, let layout = view.layoutManager,
            let container = view.textContainer
        else { return }
        let origin = view.textContainerOrigin
        let glyphs = layout.glyphRange(forBoundingRect: dirty.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let left = origin.x + container.lineFragmentPadding
        let width = container.size.width - 2 * container.lineFragmentPadding
        layout.enumerateLineFragments(forGlyphRange: glyphs) { frame, _, _, glyphs, _ in
            guard glyphs.length > 0 else { return }
            let start = layout.characterIndexForGlyph(at: glyphs.location)
            guard start < storage.length else { return }
            let attrs = storage.attributes(at: start, effectiveRange: nil)
            let y = frame.minY + origin.y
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
