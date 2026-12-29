import AppKit

/// TextKit 2 keeps the native text of a table selectable. Tabs delimit the
/// actual cells; each row retains its column geometry and source coordinates.
@MainActor
final class TableLayout {
    let id: Int
    let columns: [PresentationIntent.TableColumn]
    private(set) var widths: [CGFloat]
    private(set) var headings: [String]
    private var measuredHeading: (font: NSFont, width: CGFloat)?
    private var separators: [[Int]] = []
    private var lastSourceLine: Int?
    fileprivate var hasMultilineColumns = false

    init(id: Int, columns: [PresentationIntent.TableColumn]) {
        self.id = id
        self.columns = columns
        widths = Array(repeating: 0, count: columns.count)
        headings = Array(repeating: "", count: columns.count)
    }

    func beginCell(column: Int, row: Int, sourceLine: Int?, in text: NSMutableAttributedString) {
        if let sourceLine { lastSourceLine = sourceLine }
        while separators.count <= row {
            if !separators.isEmpty { endRow(in: text) }
            separators.append([])
        }
        appendTabs(through: column, in: text)
    }

    private func appendTabs(through column: Int, in text: NSMutableAttributedString) {
        let index = separators.count - 1
        while separators[index].count <= column {
            separators[index].append(text.length)
            text.append(NSAttributedString(string: "\t"))
        }
    }

    private func endRow(in text: NSMutableAttributedString) {
        appendTabs(through: columns.count - 1, in: text)
        text.append(NSAttributedString(string: "\n"))
    }

    func measure(in text: NSMutableAttributedString, range: NSRange, column: Int) {
        guard widths.indices.contains(column) else { return }
        // Keep explicit cell line breaks inside a single TextKit paragraph.
        text.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", range: range)
        let cell = text.attributedSubstring(from: range)
        if column < widths.count - 1 && cell.string.contains("\u{2028}") { hasMultilineColumns = true }
        widths[column] = max(widths[column], ceil(cell.size().width))
        if separators.count == 1 {
            headings[column] = cell.string.replacingOccurrences(of: "\u{2028}", with: " ")
            measuredHeading = nil
        }
    }

    fileprivate func widestHeading(in font: NSFont) -> CGFloat {
        if let measuredHeading, measuredHeading.font == font { return measuredHeading.width }
        let width = headings.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        measuredHeading = (font, ceil(width))
        return ceil(width)
    }

    func finish(in text: NSMutableAttributedString, sourceLines: [Substring]) -> NSRange? {
        guard let first = separators.first?.first else { return nil }
        // Foundation skips completely empty rows. Its row indices recover
        // interior gaps; source lines also preserve trailing empty rows.
        if let lastSourceLine {
            var next = lastSourceLine + (separators.count == 1 ? 1 : 0)
            while sourceLines.indices.contains(next) {
                let line = sourceLines[next]
                guard line.contains("|"), line.allSatisfy({ $0.isWhitespace || $0 == "|" }) else { break }
                beginCell(column: 0, row: separators.count, sourceLine: nil, in: text)
                next += 1
            }
        }
        endRow(in: text)
        for index in separators.indices {
            let start = separators[index][0]
            let end = index + 1 < separators.count ? separators[index + 1][0] : text.length
            let row = ReaderTableRow(
                table: self, number: index, last: index + 1 == separators.count,
                separators: separators[index].map { $0 - start })
            let range = NSRange(location: start, length: end - start)
            text.addAttributes(
                [
                    ReaderTextStyle.tableRow: row,
                    .paragraphStyle: row.geometry(width: .greatestFiniteMagnitude, scale: 1).style,
                ], range: range)
        }
        separators.removeAll()
        return NSRange(location: first, length: text.length - first)
    }
}

@MainActor
final class ReaderTableRow: NSObject {
    let table: TableLayout
    let number: Int
    let last: Bool
    let separators: [Int]

    init(table: TableLayout, number: Int, last: Bool, separators: [Int]) {
        self.table = table
        self.number = number
        self.last = last
        self.separators = separators
    }

    struct LabelColumn {
        let font: NSFont
        let inset: CGFloat
        let width: CGFloat
        var valueStart: CGFloat { inset + width + inset / 2 }
    }

    struct Geometry {
        let style: NSParagraphStyle
        let width: CGFloat
        let dividers: [CGFloat]
        let labels: LabelColumn?
    }

    func geometry(width: CGFloat, scale: CGFloat) -> Geometry {
        let pad = 12 * scale
        var left: CGFloat = 0
        let dividers = table.widths.map { width in
            defer { left += width * scale + 2 * pad }
            return left
        }
        let extent = min(width, left)
        let style = NSMutableParagraphStyle()
        // Tab stops and grid dividers follow Markdown source order. Natural
        // paragraph direction otherwise reverses just the rows starting in RTL.
        // Each cell still uses the Unicode bidirectional algorithm for its text.
        style.baseWritingDirection = .leftToRight
        style.minimumLineHeight = 24 * scale
        let verticalPadding: CGFloat = number == 0 ? 6 : 5
        style.paragraphSpacingBefore = verticalPadding * scale
        style.paragraphSpacing = (verticalPadding + (last ? 14 : 0)) * scale
        let lastStart = dividers.last ?? 0
        // Most Markdown tables put explanatory prose in the last column. Wrap
        // it under that column. If the preceding columns leave too little room,
        // present each value alongside its own column heading.
        let needsStack = left > width && width - lastStart < min(110 * scale, width * 0.4)
        if dividers.count > 1 && (needsStack || table.hasMultilineColumns) {
            let font = NSFont.systemFont(ofSize: 13 * scale, weight: .semibold)
            // Share the usable width between headings and values. Give any
            // space saved by shorter headings back to the selectable values.
            let available = max(0, width - 2 * pad - pad / 2)
            let labels = LabelColumn(font: font, inset: pad, width: min(table.widestHeading(in: font), available / 2))
            style.firstLineHeadIndent = number == 0 ? pad : labels.valueStart
            style.headIndent = style.firstLineHeadIndent
            style.tailIndent = -pad
            return Geometry(style: style, width: width, dividers: [], labels: labels)
        }
        style.headIndent = lastStart + pad
        style.tailIndent = -pad
        style.tabStops = table.columns.enumerated().map { index, column in
            let start = dividers[index] + pad
            let end = min(dividers[index] + table.widths[index] * scale + pad, extent - pad)
            switch column.alignment {
            case .right: return NSTextTab(textAlignment: .right, location: end)
            case .center: return NSTextTab(textAlignment: .center, location: (start + end) / 2)
            default: return NSTextTab(textAlignment: .left, location: start)
            }
        }
        return Geometry(style: style, width: extent, dividers: dividers, labels: nil)
    }

    func paragraph(_ original: NSAttributedString, geometry: Geometry) -> NSTextParagraph {
        let displayed = NSMutableAttributedString(attributedString: original)
        if geometry.labels != nil {
            for (index, position) in separators.enumerated() {
                let separator = index == 0 ? "\u{200B}" : number == 0 ? "\u{2003}" : "\u{2028}"
                let range = NSRange(location: position, length: 1)
                displayed.replaceCharacters(in: range, with: separator)
                if number == 0, index > 0 {
                    // The original tab has no font. Give its replacement the
                    // same em width as the adjacent scaled heading.
                    let font = NSFont.systemFont(ofSize: geometry.style.minimumLineHeight * 2 / 3)
                    displayed.addAttribute(.font, value: font, range: range)
                }
            }
        }
        displayed.addAttribute(
            .paragraphStyle, value: geometry.style, range: NSRange(location: 0, length: displayed.length))
        return NSTextParagraph(attributedString: displayed)
    }
}

/// Presentation paragraphs can reflow on window resize while text storage,
/// copy, source offsets and saved passage anchors keep the original cell tabs.
@MainActor
final class ReaderParagraphPresentation: NSObject, @MainActor NSTextContentStorageDelegate {
    private weak var view: ReaderView?
    private let disclosures: ReaderDisclosures?

    init(view: ReaderView, disclosures: ReaderDisclosures?) {
        self.view = view
        self.disclosures = disclosures
    }

    func textContentManager(
        _ manager: NSTextContentManager, shouldEnumerate element: NSTextElement,
        options: NSTextContentManager.EnumerationOptions = []
    ) -> Bool {
        disclosures?.textContentManager(manager, shouldEnumerate: element, options: options) ?? true
    }

    func textContentStorage(_ manager: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        guard let view, let storage = manager.textStorage, range.length > 0, range.location < storage.length,
            let row = storage.attribute(ReaderTextStyle.tableRow, at: range.location, effectiveRange: nil)
                as? ReaderTableRow
        else { return nil }
        let width = max(1, view.contentSize.width - 2 * view.textView.textContainerInset.width)
        let geometry = row.geometry(width: width, scale: CGFloat(view.textSize.rawValue) / ReaderTextStyle.bodySize)
        return row.paragraph(storage.attributedSubstring(from: range), geometry: geometry)
    }
}
