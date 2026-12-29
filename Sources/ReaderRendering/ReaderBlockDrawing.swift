import AppKit

extension MediaTextView {
    func drawMarkdownBlocks(in dirty: CGRect) {
        guard let layout = textLayoutManager, let container = textContainer else { return }
        let origin = textContainerOrigin
        let scale = readingScale
        let x = origin.x + container.lineFragmentPadding
        let width = container.size.width - 2 * container.lineFragmentPadding
        layout.enumerateTextLayoutFragments(
            from: printTextSize == nil ? layout.textViewportLayoutController.viewportRange?.location : nil, options: []
        ) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            if frame.minY > dirty.maxY { return false }
            guard frame.maxY >= dirty.minY, let text = (fragment.textElement as? NSTextParagraph)?.attributedString,
                text.length > 0
            else { return true }
            let attrs = text.attributes(at: 0, effectiveRange: nil)
            let rowRect = CGRect(x: x, y: frame.minY, width: width, height: frame.height)
            if let row = attrs[ReaderTextStyle.tableRow] as? ReaderTableRow {
                self.drawTableRow(row, rect: rowRect, fragment: fragment, scale: scale)
            }
            if let path = attrs[ReaderTextStyle.quotePath] as? [Int], let content = layout.textContentManager {
                let style = attrs[.paragraphStyle] as? NSParagraphStyle
                let color = attrs[ReaderTextStyle.quoteTint] as? NSColor ?? NSColor.tertiaryLabelColor
                color.setFill()
                let spacing = style?.paragraphSpacing ?? 0
                let end = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.endLocation)
                var nextPath: [Int] = []
                if let storage = self.textStorage, end >= 0, end < storage.length {
                    nextPath =
                        storage.attribute(ReaderTextStyle.quotePath, at: end, effectiveRange: nil) as? [Int] ?? []
                }
                for (level, id) in path.enumerated() {
                    let continues = nextPath.indices.contains(level) && nextPath[level] == id
                    let height = continues ? frame.height + 0.5 : max(0, frame.height - spacing)
                    CGRect(x: x + CGFloat(level) * 20 * scale, y: frame.minY, width: 3 * scale, height: height).fill()
                }
            }
            if attrs[ReaderTextStyle.rule] != nil {
                NSColor.separatorColor.setFill()
                CGRect(x: x, y: frame.minY + 9 * scale, width: width, height: max(1, scale)).fill()
            }
            return true
        }
    }

    private func drawTableRow(_ row: ReaderTableRow, rect: CGRect, fragment: NSTextLayoutFragment, scale: CGFloat) {
        let geometry = row.geometry(width: rect.width, scale: scale)
        var bounds = CGRect(
            x: rect.minX, y: rect.minY, width: geometry.width,
            height: max(0, rect.height - (row.last ? 14 * scale : 0)))
        if let lastLine = fragment.textLineFragments.last, lastLine.characterRange.length == 0,
            let lastContent = fragment.textLineFragments.dropLast().last
        {
            bounds.size.height = min(bounds.height, lastContent.typographicBounds.maxY + 6 * scale)
        }
        if row.number == 0 {
            ReaderTextStyle.tableHeaderBackground.setFill()
            bounds.fill()
        } else if row.number.isMultiple(of: 2) {
            NSColor.labelColor.withAlphaComponent(0.026).setFill()
            bounds.fill()
        }
        NSColor.separatorColor.setStroke()
        let grid = NSBezierPath()
        grid.lineWidth = 0.6
        if row.number == 0 {
            grid.move(to: CGPoint(x: bounds.minX, y: bounds.minY))
            grid.line(to: CGPoint(x: bounds.maxX, y: bounds.minY))
        }
        grid.move(to: CGPoint(x: bounds.minX, y: bounds.maxY))
        grid.line(to: CGPoint(x: bounds.maxX, y: bounds.maxY))
        for x in geometry.dividers + [geometry.width] {
            grid.move(to: CGPoint(x: bounds.minX + x, y: bounds.minY))
            grid.line(to: CGPoint(x: bounds.minX + x, y: bounds.maxY))
        }
        grid.stroke()
        guard row.number != 0, let labels = geometry.labels, labels.width > 0 else { return }
        let font = labels.font
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let labelInk: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        let lines = fragment.textLineFragments
        for (index, separator) in row.separators.enumerated() where row.table.headings.indices.contains(index) {
            guard let first = lines.firstIndex(where: { NSLocationInRange(separator + 1, $0.characterRange) }) else {
                continue
            }
            // A wrapped value leaves room for its heading to wrap as well.
            // Never paint a repeated heading over the next field.
            let end = index + 1 < row.separators.count ? row.separators[index + 1] : Int.max
            let last = lines[first...].prefix { $0.characterRange.location <= end && $0.characterRange.length > 0 }.last
            let top = lines[first].typographicBounds
            let bottom = last?.typographicBounds ?? top
            let baseline = rect.minY + top.minY + lines[first].glyphOrigin.y
            let area = CGRect(
                x: bounds.minX + labels.inset, y: baseline - font.ascender,
                width: labels.width, height: bottom.midY - top.midY + lineHeight)
            (row.table.headings[index] as NSString).draw(
                with: area,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: labelInk)
        }
    }
}
