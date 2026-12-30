import AppKit

/// The Insert sheet, keyboard navigation and Live geometry must agree about
/// escaped pipes, optional edge pipes and empty cells. Keep UTF-16 offsets.
package enum MarkdownTableSource {
    package static func cells(in text: NSString, row: NSRange) -> [NSRange] {
        func trimmed(_ range: NSRange) -> NSRange {
            var start = range.location
            var end = range.upperBound
            while start < end, [9, 32].contains(text.character(at: start)) { start += 1 }
            while start < end, [9, 32].contains(text.character(at: end - 1)) { end -= 1 }
            return NSRange(start..<end)
        }
        let body = trimmed(row)
        var start = body.location
        if start < body.upperBound, text.character(at: start) == 124 { start += 1 }
        var result: [NSRange] = []
        for i in start..<body.upperBound where text.character(at: i) == 124 {
            if i > start, text.character(at: i - 1) == 92 { continue }
            result.append(trimmed(NSRange(start..<i)))
            start = i + 1
        }
        if start < body.upperBound { result.append(trimmed(NSRange(start..<body.upperBound))) }
        return result
    }
}

@MainActor
package final class MarkdownWritingTable: NSObject {
    static let key = NSAttributedString.Key("WritingTable")
    private static let grid = NSAttributedString.Key("WritingGrid")
    private static let emptyHeader = try! NSRegularExpression(
        pattern: #"(?m)^( {0,3})\|(?=[ \t|]*\|[ \t]*(?:\r\n?|\n)[ \t]*(?:\|[ \t]*)?:?-)"#)
    private let columns: [PresentationIntent.TableColumn]
    private let rows: [NSRange]
    private let cells: [[NSRange]]
    // Only a style pass changes the text or fonts of a cell, and it measures
    // the table again. A new view width can reuse the previous sizes.
    var hasImage = false
    private var sizes: [[CGFloat]]?

    // Foundation emits no runs for a completely blank table. Replace the
    // optional leading pipe in the parse copy with a one-byte cell so the
    // parser can still determine table boundaries, alignment and code fences.
    static func markingEmptyHeaders(in source: String) -> String {
        guard source.contains("|") else { return source }
        let all = NSRange(0..<source.utf16.count)
        guard emptyHeader.firstMatch(in: source, range: all) != nil else { return source }
        return emptyHeader.stringByReplacingMatches(in: source, range: all, withTemplate: "$1x")
    }

    // Ranges relative to the table keep working when text above it changes.
    init(columns: [PresentationIntent.TableColumn], source: NSString) {
        self.columns = columns
        var rows: [NSRange] = []
        var start = 0
        while start < source.length {
            let previous = start
            var end = 0
            source.getLineStart(nil, end: &start, contentsEnd: &end, for: NSRange(location: start, length: 0))
            rows.append(NSRange(previous..<end))
        }
        self.rows = rows
        cells = rows.map { MarkdownTableSource.cells(in: source, row: $0) }
    }

    private static func at(_ index: Int, in text: NSTextStorage) -> (MarkdownWritingTable, NSRange)? {
        let all = NSRange(0..<text.length)
        var span = NSRange()
        guard all.contains(index),
            let table = text.attribute(key, at: index, longestEffectiveRange: &span, in: all) as? MarkdownWritingTable,
            table.rows.last?.upperBound == span.length
        else { return nil }
        return (table, span)
    }

    package static func focusEmptyTable(in view: NSTextView, at start: Int) {
        guard let text = view.textStorage, let (table, span) = at(start, in: text), span.location == start,
            let first = table.cells.first?.first,
            table.cells.enumerated().allSatisfy({ row, cells in row == 1 || cells.allSatisfy { $0.length == 0 } })
        else { return }
        view.setSelectedRange(NSRange(location: start + first.location, length: 0))
        view.scrollRangeToVisible(view.selectedRange())
    }

    package static func move(in view: NSTextView, backwards: Bool) -> Bool {
        let selection = view.selectedRange()
        guard view.isEditable, !view.hasMarkedText(), view.selectedRanges.count == 1, let text = view.textStorage,
            let (table, span) = at(selection.location, in: text) ?? at(selection.location - 1, in: text),
            selection.upperBound <= span.upperBound
        else { return false }
        let offset = selection.location - span.location
        // Skip the delimiter row without copying every cell on each keystroke.
        let positions = table.cells.indices.lazy.filter { $0 != 1 }.map { table.cells[$0] }.joined()
        guard let first = positions.first, let last = positions.last else { return false }
        let target =
            backwards
            ? positions.last(where: { $0.upperBound < offset }) ?? last
            : positions.first(where: { $0.location > offset }) ?? first
        view.setSelectedRange(NSRange(location: span.location + target.location, length: target.length))
        view.scrollRangeToVisible(view.selectedRange())
        return true
    }

    static func layout(
        in text: NSTextStorage, changed: NSRange, width: CGFloat, scale: CGFloat, resizing: Bool = false
    ) {
        text.enumerateAttribute(key, in: changed) { value, range, _ in
            guard value != nil, let (table, span) = at(range.location, in: text) else { return }
            if !resizing || table.hasImage { table.sizes = nil }
            table.align(in: text, span: span, width: width, scale: scale)
        }
    }

    /// The backing string has pipes, not tab characters. Stretch each pipe's
    /// advance to the next measured cell. TextKit still owns caret placement,
    /// wrapping and hit testing, including while inline syntax is revealed.
    private func align(in text: NSTextStorage, span: NSRange, width: CGFloat, scale: CGFloat) {
        func absolute(_ range: NSRange) -> NSRange {
            NSRange(location: span.location + range.location, length: range.length)
        }
        guard !columns.isEmpty, rows.count >= 2 else { return }
        let pad = 12 * scale
        var widths = columns.map { _ in CGFloat.zero }
        var fits = true
        let marker = absolute(cells[1].first ?? rows[1])
        let markerFont = text.attribute(.font, at: marker.location, effectiveRange: nil) as? NSFont
        let showAlignment = (markerFont?.pointSize ?? 0) > 1
        let measured =
            sizes ?? cells.map { $0.map { text.attributedSubstring(from: absolute($0)).size().width } }
        sizes = measured
        for (row, values) in measured.enumerated() {
            if values.count > widths.count { fits = false }
            guard row != 1 || showAlignment else { continue }
            for (index, size) in values.enumerated() where widths.indices.contains(index) {
                widths[index] = max(widths[index], ceil(size))
            }
        }
        // Share spare room so empty cells remain easy to click as the table fills.
        let spare = floor((width - widths.reduce(0, +)) / CGFloat(widths.count)) - 2 * pad
        if spare.isFinite, spare > 0 {
            for index in widths.indices { widths[index] += spare }
        }
        var left: CGFloat = 0
        let dividers = widths.map { value in
            defer { left += value + 2 * pad }
            return left
        }
        let last = dividers.last ?? 0
        fits = fits && (left <= width || width - last >= min(120 * scale, width * 0.5))
        for (row, line) in rows.enumerated() {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = 24 * scale
            paragraph.paragraphSpacingBefore = 3 * scale
            paragraph.paragraphSpacing = 6 * scale
            paragraph.headIndent = fits ? last + pad : pad
            paragraph.firstLineHeadIndent = pad
            paragraph.tailIndent = -pad
            let range = absolute(line)
            if row == 1 && !showAlignment {
                text.removeAttribute(.kern, range: range)
                paragraph.minimumLineHeight = 1
                paragraph.maximumLineHeight = 1
                paragraph.paragraphSpacingBefore = 0
                paragraph.paragraphSpacing = 0
                paragraph.headIndent = pad
            } else {
                var cursor = line.location
                var x: CGFloat = 0
                for index in 0...cells[row].count {
                    let cell = index < cells[row].count ? cells[row][index] : nil
                    let gap = absolute(NSRange(cursor..<(cell?.location ?? line.upperBound)))
                    if gap.length > 0 {
                        text.removeAttribute(.kern, range: gap)
                        text.addAttributes(
                            [
                                .foregroundColor: fits ? NSColor.clear : NSColor.secondaryLabelColor,
                                .font: NSFont.systemFont(ofSize: fits ? 0.1 : 16 * scale),
                            ], range: gap)
                    }
                    guard let cell else { break }
                    cursor = cell.upperBound
                    guard fits else { continue }
                    let size = measured[row][index]
                    let slack = max(0, min(widths[index], width - dividers[index] - 2 * pad) - size)
                    let alignment = columns[index].alignment
                    let start =
                        dividers[index] + pad + (alignment == .right ? slack : alignment == .center ? slack / 2 : 0)
                    if index == 0 {
                        paragraph.firstLineHeadIndent = start
                    } else if gap.length > 0 {
                        let pipe = text.mutableString.range(of: "|", range: gap)
                        if pipe.location != NSNotFound {
                            text.addAttribute(
                                .kern, value: start - x - text.attributedSubstring(from: gap).size().width, range: pipe)
                        }
                    }
                    x = start + size
                }
            }
            text.addAttributes(
                [.paragraphStyle: paragraph, Self.grid: Grid(row: row, dividers: fits ? dividers : [])], range: range)
        }
    }

    private final class Grid: NSObject {
        let row: Int
        let dividers: [CGFloat]

        init(row: Int, dividers: [CGFloat]) {
            self.row = row
            self.dividers = dividers
        }
    }

    package static func draw(in view: NSTextView, dirty: NSRect) {
        guard let text = view.textStorage, text.length > 0, let layout = view.layoutManager,
            let container = view.textContainer
        else { return }
        let origin = view.textContainerOrigin
        let glyphs = layout.glyphRange(forBoundingRect: dirty.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        text.enumerateAttribute(grid, in: visible) { value, range, _ in
            guard let grid = value as? Grid else { return }
            let line = text.mutableString.lineRange(for: range)
            let glyphs = layout.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            let top = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
            let bottom = layout.lineFragmentRect(forGlyphAt: glyphs.upperBound - 1, effectiveRange: nil).maxY
            let rect = NSRect(
                x: origin.x + container.lineFragmentPadding, y: top + origin.y,
                width: container.size.width - 2 * container.lineFragmentPadding, height: bottom - top)
            if grid.row == 0 || grid.row == 1 {
                ReaderTextStyle.tableHeaderBackground.setFill()
                rect.fill()
            } else if !grid.row.isMultiple(of: 2) {
                NSColor.labelColor.withAlphaComponent(0.026).setFill()
                rect.fill()
            }
            NSColor.separatorColor.setFill()
            if grid.row != 1 || rect.height > 1 {
                NSRect(x: rect.minX, y: rect.maxY - 0.5, width: rect.width, height: 0.5).fill()
            }
            for x in grid.dividers.dropFirst() {
                NSRect(x: rect.minX + x, y: rect.minY, width: 0.5, height: rect.height).fill()
            }
        }
    }
}
