import AppKit

extension NSColor {
    static func readerColor(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(rgb >> 16) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }
}

public enum ReaderTextSize: Int, CaseIterable {
    case compact = 14
    case standard = 16
    case large = 20
    case extraLarge = 24

    public func columnInsets(for width: CGFloat, minimumMargin: CGFloat = 0) -> NSSize {
        let gutter = min(44, max(14, floor(width * 0.045)))
        let measure = CGFloat(rawValue) * 42
        return NSSize(width: max(gutter, minimumMargin, floor((width - measure) / 2)), height: max(24, gutter))
    }
}

@MainActor
enum ReaderTextStyle {
    nonisolated static let codeBlock = NSAttributedString.Key("ReaderCodeBlock")
    static let quotePath = NSAttributedString.Key("ReaderQuotePath")
    static let quoteTint = NSAttributedString.Key("ReaderQuoteTint")
    static let rule = NSAttributedString.Key("ReaderThematicBreak")
    static let displayMath = NSAttributedString.Key("ReaderDisplayMath")
    static let tableRow = NSAttributedString.Key("ReaderTableRow")
    static let headingSizes: [CGFloat] = [32, 24, 20, 18, 16, 15]
    static func headingSize(_ level: Int) -> CGFloat { headingSizes[min(max(level - 1, 0), 5)] }
    static let bodySize: CGFloat = 16
    static let tableHeaderBackground = NSColor.readerColor(light: 0xe9edf1, dark: 0x303339)
    static let codeBackground = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark
            ? NSColor(srgbRed: 0.16, green: 0.17, blue: 0.18, alpha: 1)
            : NSColor(srgbRed: 0.94, green: 0.95, blue: 0.96, alpha: 1)
    }

    private static let blockGap: CGFloat = 16
    fileprivate static let codePadding: CGFloat = 8
    fileprivate static let codeHeaderHeight: CGFloat = 28

    static func styleCodeBlock(
        in text: NSMutableAttributedString, range: NSRange,
        style: NSParagraphStyle, showHeader: Bool
    ) {
        text.addAttribute(codeBlock, value: range.location, range: range)
        let first = text.mutableString.paragraphRange(for: NSRange(location: range.location, length: 1))
        let last = text.mutableString.paragraphRange(for: NSRange(location: NSMaxRange(range) - 1, length: 1))
        let base = style.mutableCopy() as! NSMutableParagraphStyle
        base.paragraphSpacingBefore = 0
        base.paragraphSpacing = 0
        base.lineSpacing = 0
        base.minimumLineHeight = 20
        base.tailIndent = -12
        text.addAttribute(.paragraphStyle, value: base, range: range)
        let leading = base.mutableCopy() as! NSMutableParagraphStyle
        // The preceding paragraph already contributes its bottom margin.
        // Reserve only the rest outside the panel, then its header and padding.
        var topGap: CGFloat = 0
        if range.location > 0 {
            let previous =
                text.attribute(.paragraphStyle, at: range.location - 1, effectiveRange: nil) as? NSParagraphStyle
            topGap = max(0, blockGap - (previous?.paragraphSpacing ?? 0))
        }
        leading.paragraphSpacingBefore = topGap + (showHeader ? codeHeaderHeight : 0) + codePadding
        if first == last { leading.paragraphSpacing = codePadding + blockGap }
        text.addAttribute(.paragraphStyle, value: leading, range: NSIntersectionRange(first, range))
        if last != first {
            let trailing = base.mutableCopy() as! NSMutableParagraphStyle
            trailing.paragraphSpacing = codePadding + blockGap
            text.addAttribute(.paragraphStyle, value: trailing, range: NSIntersectionRange(last, range))
        }
    }

    /// Adjust metrics from the original typesetting on every change. Updating only
    /// attributes preserves annotation ranges, selections and live media views.
    static func apply(_ size: ReaderTextSize, original: NSAttributedString, to storage: NSTextStorage) {
        let scale = CGFloat(size.rawValue) / CGFloat(ReaderTextSize.standard.rawValue)
        let full = NSRange(location: 0, length: original.length)
        storage.beginEditing()
        defer { storage.endEditing() }
        original.enumerateAttribute(.baselineOffset, in: full) { value, range, _ in
            if let offset = value as? NSNumber {
                storage.addAttribute(.baselineOffset, value: offset.doubleValue * scale, range: range)
            }
        }
        original.enumerateAttribute(.font, in: full) { value, range, _ in
            guard let font = value as? NSFont else { return }
            storage.addAttribute(
                .font, value: NSFontManager.shared.convert(font, toSize: font.pointSize * scale), range: range)
        }
        original.enumerateAttribute(.paragraphStyle, in: full) { value, range, _ in
            guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
            scaleParagraph(style, by: scale)
            storage.addAttribute(.paragraphStyle, value: style, range: range)
        }
    }

    static func scaleParagraph(_ style: NSMutableParagraphStyle, by scale: CGFloat) {
        guard scale != 1 else { return }
        style.paragraphSpacing *= scale
        style.paragraphSpacingBefore *= scale
        style.lineSpacing *= scale
        style.minimumLineHeight *= scale
        style.tailIndent *= scale
        style.firstLineHeadIndent *= scale
        style.headIndent *= scale
        style.tabStops = style.tabStops.map {
            NSTextTab(textAlignment: $0.alignment, location: $0.location * scale, options: $0.options)
        }
    }
}

struct CodePanelGeometry {
    let id: Int
    var frame: CGRect
    let header: CGRect?
    var changedLines: [(frame: CGRect, color: NSColor)] = []
}

extension MediaTextView {
    /// Headers and panel backgrounds share the same TextKit geometry. Their
    /// coordinates follow the reading column, wrapped lines and nested lists.
    func codePanels(in rect: CGRect) -> [CodePanelGeometry] {
        guard !codeBlocks.isEmpty, let layout = textLayoutManager, let content = layout.textContentManager,
            let container = textContainer
        else { return [] }
        let origin = textContainerOrigin
        let scale = readingScale
        let start = printTextSize == nil ? layout.textViewportLayoutController.viewportRange?.location : nil
        let right = origin.x + container.size.width - container.lineFragmentPadding
        var panels = [CodePanelGeometry]()
        layout.enumerateTextLayoutFragments(from: start, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            if frame.minY > rect.maxY { return false }
            guard frame.maxY >= rect.minY, let paragraph = fragment.textElement as? NSTextParagraph else { return true }
            let text = paragraph.attributedString
            guard text.length > 0,
                let id = text.attribute(ReaderTextStyle.codeBlock, at: 0, effectiveRange: nil) as? Int,
                let first = fragment.textLineFragments.first,
                let last = fragment.textLineFragments.last(where: { $0.characterRange.length > 0 })
            else { return true }
            let left = max(origin.x + container.lineFragmentPadding, frame.minX - 12 * scale)
            let location = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            // The print layout can prepend detached document properties.
            // The block ID stays stable even when its character offset moves.
            let isFirst =
                location == 0
                || self.textStorage?.attribute(
                    ReaderTextStyle.codeBlock, at: location - 1,
                    effectiveRange: nil) as? Int != id
            let hasHeader = isFirst && (allowsCodeCopy || codeBlocks[id]?.label != nil)
            let headerHeight = hasHeader ? ReaderTextStyle.codeHeaderHeight * scale : 0
            let padding = ReaderTextStyle.codePadding * scale
            let top = isFirst ? frame.minY + first.typographicBounds.minY - headerHeight - padding : frame.minY
            let paragraphSpacing =
                (text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing
                ?? 0
            let bottom = frame.minY + last.typographicBounds.maxY + min(padding, paragraphSpacing)
            let piece = CGRect(x: left, y: top, width: max(0, right - left), height: max(0, bottom - top))
            if panels.last?.id == id {
                panels[panels.count - 1].frame = panels[panels.count - 1].frame.union(piece)
            } else {
                let header = hasHeader ? CGRect(x: left, y: top, width: piece.width, height: headerHeight) : nil
                panels.append(CodePanelGeometry(id: id, frame: piece, header: header))
            }
            if let tint = text.attribute(ReaderChangeMark.codeTint, at: 0, effectiveRange: nil) as? NSColor {
                let area = CGRect(
                    x: left, y: frame.minY + first.typographicBounds.minY, width: piece.width,
                    height: last.typographicBounds.maxY - first.typographicBounds.minY)
                panels[panels.count - 1].changedLines.append((area, tint))
            }
            return true
        }
        return panels
    }

    func drawCodePanels(in dirtyRect: NSRect) {
        for panel in codePanels(in: dirtyRect) {
            let path = NSBezierPath(roundedRect: panel.frame, xRadius: 6, yRadius: 6)
            ReaderTextStyle.codeBackground.setFill()
            path.fill()
            for row in panel.changedLines {
                row.color.setFill()
                row.frame.fill()
            }
            guard let header = panel.header else { continue }
            let line = NSBezierPath()
            line.move(to: NSPoint(x: header.minX + 1, y: header.maxY))
            line.line(to: NSPoint(x: header.maxX - 1, y: header.maxY))
            NSColor.separatorColor.setStroke()
            line.lineWidth = 0.5
            line.stroke()
            if let name = codeBlocks[panel.id]?.label {
                let label = name as NSString
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = .byTruncatingTail
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
                ]
                let height = label.size(withAttributes: attrs).height
                let width = max(0, header.width - (allowsCodeCopy ? 100 : 24))
                label.draw(
                    in: CGRect(
                        x: header.minX + 12, y: floor(header.midY - height / 2),
                        width: width, height: ceil(height)), withAttributes: attrs)
            }
        }
    }
}
