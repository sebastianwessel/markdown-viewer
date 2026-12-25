import AppKit
import ReaderRendering

@MainActor
final class InsertTableGrid: NSObject, NSTextFieldDelegate {
    private final class GridView: NSView {
        override var isFlipped: Bool { true }
    }

    let controls = NSStackView()
    let scroll = ReviewScrollView()
    var onDimensionsChanged: (() -> Void)?
    private let canvas = GridView()
    private let rows = NSStepper()
    private let columns = NSStepper()
    private let rowCount = NSTextField(labelWithString: "")
    private let columnCount = NSTextField(labelWithString: "")
    private var fields: [[NSTextField]] = []
    private var alignment: [NSPopUpButton] = []

    var firstField: NSTextField? { fields.first?.first }
    var removesContent: Bool {
        fields.contains { row in
            row.contains { $0.isHidden && !$0.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }
    private let rowHeight = ReaderChrome.actionSize + 4
    var preferredHeight: CGFloat {
        let visibleRows = min(6, max(4, rows.integerValue + 2))
        return CGFloat(visibleRows) * rowHeight + ReaderChrome.gap
    }

    var source: MarkdownInsertTable {
        let count = columns.integerValue
        let cells = fields.prefix(rows.integerValue + 1).map { $0.prefix(count).map(\.stringValue) }
        return MarkdownInsertTable(cells: cells, alignment: alignment.prefix(count).map(\.indexOfSelectedItem))
    }

    init(table: MarkdownInsertTable?, selection: String) {
        super.init()
        var values = table?.cells ?? []
        if table == nil, !selection.isEmpty {
            let lines = selection.split(whereSeparator: \.isNewline)
            let data = lines.map { $0.components(separatedBy: "\t") }
            if data.count <= MarkdownInsertTable.maxRows + 1,
                data.allSatisfy({ $0.count <= MarkdownInsertTable.maxColumns })
            {
                values = data
            } else {
                values = [[lines.joined(separator: " ")]]
            }
        }
        let width = table?.alignment.count ?? max(3, values.map(\.count).max() ?? 0)
        let height = table == nil ? max(2, values.count - 1) : values.count - 1
        for (name, value, limit, stepper, count) in [
            ("Columns", width, MarkdownInsertTable.maxColumns, columns, columnCount),
            ("Rows", height, MarkdownInsertTable.maxRows, rows, rowCount),
        ] {
            let title = insertString(name)
            stepper.minValue = stepper === columns ? 1 : 0
            stepper.maxValue = Double(limit)
            stepper.integerValue = value
            stepper.valueWraps = false
            stepper.setAccessibilityLabel(title)
            stepper.target = self
            stepper.action = #selector(changeDimensions(_:))
            count.alignment = .right
            count.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            count.widthAnchor.constraint(equalToConstant: 20).isActive = true
            controls.addArrangedSubview(NSTextField(labelWithString: title))
            controls.addArrangedSubview(count)
            controls.addArrangedSubview(stepper)
            controls.setCustomSpacing(20, after: stepper)
        }
        controls.spacing = ReaderChrome.gap
        scroll.hasHorizontalScroller = true
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(resize), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        scroll.documentView = canvas
        resize()
        for (row, cells) in values.enumerated() {
            for (column, value) in cells.enumerated() {
                fields[row][column].stringValue = value
            }
        }
        for (column, value) in (table?.alignment ?? []).enumerated() {
            alignment[column].selectItem(at: value)
            align(alignment[column])
        }
    }

    @objc private func align(_ menu: NSPopUpButton) {
        guard let column = alignment.firstIndex(of: menu) else { return }
        let styles: [NSTextAlignment] = [.natural, .left, .center, .right]
        guard styles.indices.contains(menu.indexOfSelectedItem) else { return }
        for row in fields where row.indices.contains(column) {
            row[column].alignment = styles[menu.indexOfSelectedItem]
        }
    }

    // Scroll views form a separate key loop. Move in row order, including
    // offscreen cells, and let AppKit handle leaving the grid at its ends.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        let step: Int
        switch command {
        case #selector(NSResponder.insertTab(_:)): step = 1
        case #selector(NSResponder.insertBacktab(_:)): step = -1
        default: return false
        }
        let visible = fields.flatMap { $0.filter { !$0.isHidden } }
        guard let index = visible.firstIndex(where: { $0 === control }),
            visible.indices.contains(index + step), let window = control.window
        else { return false }
        let destination = visible[index + step]
        destination.scrollToVisible(destination.bounds)
        guard window.makeFirstResponder(destination) else { return false }
        destination.selectText(nil)
        return true
    }

    @objc private func changeDimensions(_ sender: NSStepper) {
        // Commit the active field editor before its cell can disappear.
        if let window = canvas.window, window.firstResponder is NSTextView {
            window.makeFirstResponder(nil)
        }
        let previous = canvas.bounds.size
        let origin = scroll.documentVisibleRect.origin
        resize()
        // The clip view can also shift horizontally during a vertical resize
        // in right-to-left layouts. Preserve the user's original position on
        // the other axis and reveal the new edge in the final viewport.
        let viewport = scroll.contentSize
        if sender === columns, canvas.bounds.width > previous.width {
            canvas.scroll(NSPoint(x: canvas.bounds.maxX - viewport.width, y: origin.y))
        } else if sender === rows, canvas.bounds.height > previous.height {
            canvas.scroll(NSPoint(x: origin.x, y: canvas.bounds.maxY - viewport.height))
        }
        onDimensionsChanged?()
    }

    /// Keep hidden fields so a step back restores their contents and alignment.
    @objc private func resize() {
        let width = columns.integerValue
        let height = rows.integerValue + 1
        columnCount.integerValue = width
        rowCount.integerValue = height - 1
        let inset = ReaderChrome.gap
        // Fit complete columns so an edge never starts with just the arrows
        // from the previous column's alignment menu.
        let minimumWidth: CGFloat = 136
        let available = scroll.contentSize.width - inset
        let capacity = max(1, floor(available / minimumWidth))
        let cellWidth =
            CGFloat(width) > capacity
            ? max(minimumWidth, ceil(available / capacity))
            : max(minimumWidth, floor(available / CGFloat(width)))
        let size = NSSize(
            width: cellWidth * CGFloat(width) + inset, height: CGFloat(height + 1) * rowHeight + inset)
        while alignment.count < width {
            let choice = NSPopUpButton()
            choice.target = self
            choice.action = #selector(align)
            choice.addItems(withTitles: ["Default", "Left", "Center", "Right"].map(insertString))
            choice.setAccessibilityLabel(String(format: insertString("Column %ld alignment"), alignment.count + 1))
            canvas.addSubview(choice)
            alignment.append(choice)
        }
        for (index, menu) in alignment.enumerated() {
            menu.isHidden = index >= width
            menu.frame = NSRect(
                x: CGFloat(index) * cellWidth + inset, y: inset,
                width: cellWidth - inset, height: menu.intrinsicContentSize.height)
        }
        while fields.count < height { fields.append([]) }
        for row in fields.indices {
            while fields[row].count < width {
                let field = NSTextField()
                field.delegate = self
                field.usesSingleLineMode = true
                let column = fields[row].count + 1
                field.alignment = fields[0].indices.contains(column - 1) ? fields[0][column - 1].alignment : .natural
                let title = String(format: insertString("Header %ld"), column)
                if row == 0 {
                    field.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
                    field.placeholderString = title
                }
                field.setAccessibilityLabel(
                    row == 0 ? title : String(format: insertString("Row %ld, column %ld"), row, column))
                canvas.addSubview(field)
                fields[row].append(field)
            }
            for (index, field) in fields[row].enumerated() {
                field.isHidden = index >= width || row >= height
                field.frame = NSRect(
                    x: CGFloat(index) * cellWidth + inset, y: CGFloat(row + 1) * rowHeight + inset,
                    width: cellWidth - inset, height: field.intrinsicContentSize.height)
            }
        }
        // Adding a conventional scrollbar can change the clip width and
        // synchronously trigger another resize. Publish the canvas size last
        // so that pass lays out the cells using the final visible width.
        if canvas.frame.size != size { canvas.setFrameSize(size) }
        canvas.window?.recalculateKeyViewLoop()
    }
}
