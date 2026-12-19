import AppKit
import ReaderRendering

@MainActor
final class ContentsSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let table = SidebarTableView()
    private let empty = NSTextField(wrappingLabelWithString: localized("This document has no headings."))
    private var headings: [ReaderHeading] = []
    private var selecting = false
    var navigate: ((String) -> Void)?

    override func loadView() {
        let sidebar = NSView()
        let title = NSTextField(labelWithString: sidebarString("Outline"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let separator = NSBox()
        separator.boxType = .separator
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("heading"))
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = .sourceList
        table.headerView = nil
        table.backgroundColor = .clear
        table.setAccessibilityLabel(sidebarString("Outline"))
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(jumpToSelection)
        table.activateSelection = { [weak self] in self?.jumpToSelection() }
        scroll.documentView = table
        empty.textColor = .secondaryLabelColor
        for child in [title, separator, scroll, empty] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(child)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            title.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
            title.centerYAnchor.constraint(equalTo: sidebar.safeAreaLayoutGuide.topAnchor, constant: 18),
            separator.topAnchor.constraint(equalTo: sidebar.safeAreaLayoutGuide.topAnchor, constant: 35),
            separator.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            empty.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            empty.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 6)
        ])
        view = sidebar
    }

    func update(_ values: [ReaderHeading], selected: String? = nil, status: String? = nil) {
        _ = view
        selecting = true
        if headings != values {
            headings = values
            table.reloadData()
        }
        empty.stringValue = status ?? localized("This document has no headings.")
        empty.isHidden = !values.isEmpty
        selecting = false
        selectHeading(selected)
    }

    func selectHeading(_ id: String?) {
        selecting = true
        if let id, let row = headings.firstIndex(where: { $0.id == id }) {
            if table.selectedRow != row {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                table.scrollRowToVisible(row)
            }
        } else {
            table.deselectAll(nil)
        }
        selecting = false
    }

    func numberOfRows(in tableView: NSTableView) -> Int { headings.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let heading = headings[row]
        let id = NSUserInterfaceItemIdentifier("contentsRow")
        let cell: HeadingCell
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? HeadingCell {
            cell = reused
        } else {
            cell = HeadingCell()
            cell.identifier = id
            let field = NSTextField(labelWithString: "")
            field.lineBreakMode = .byTruncatingTail
            cell.addSubview(field)
            cell.textField = field
        }
        cell.indent = CGFloat(max(0, heading.level - 1)) * 9
        cell.textField?.font = .systemFont(ofSize: NSFont.systemFontSize,
                                           weight: heading.level == 1 ? .semibold : .regular)
        cell.textField?.stringValue = heading.title
        cell.toolTip = heading.title
        cell.setAccessibilityLabel(heading.title)
        cell.setAccessibilityHelp(String(format: sidebarString("Heading level %d"), heading.level))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // Mouse clicks also send an action when the selected row is clicked again.
        if NSApp.currentEvent?.type != .leftMouseDown { jumpToSelection() }
    }

    @objc private func jumpToSelection() {
        guard !selecting else { return }
        let row = table.selectedRow
        if headings.indices.contains(row) { navigate?(headings[row].id) }
    }
}

@MainActor
final class SidebarTableView: NSTableView {
    var activateSelection: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { activateSelection?() }
        else { super.keyDown(with: event) }
    }
}

@MainActor
private final class HeadingCell: NSTableCellView {
    var indent: CGFloat = 0 { didSet { needsLayout = true } }

    override func layout() {
        super.layout()
        guard let field = textField else { return }
        let height = field.intrinsicContentSize.height
        let leading = min(indent, bounds.width * 0.3)
        field.frame = NSRect(x: leading, y: (bounds.height - height) / 2,
                             width: max(0, bounds.width - leading - 4), height: height)
    }
}
