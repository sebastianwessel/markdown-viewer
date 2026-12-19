import AppKit
import ReaderRendering
import SwiftUI

@MainActor
final class ContentsSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let table = SidebarTableView()
    private let empty = NSTextField(wrappingLabelWithString: localized("This document has no headings."))
    private var headings: [ReaderHeading] = []
    private var selecting = false
    let summary = ReviewSummaryModel()
    private let outlineTitle = NSTextField(labelWithString: sidebarString("Outline"))
    private let scroll = NSScrollView()
    private let tabs = NSSegmentedControl()
    private lazy var highlights = SummaryHost(rootView: ReviewSummaryPane(model: summary))
    private var prefersSummary = false
    var showsSummary: Bool { summary.input != nil && prefersSummary }

    func updateSummary(_ input: SummaryInput?) {
        _ = view
        summary.update(input)
        refreshTab()
    }

    func showSummary() {
        prefersSummary = true
        _ = view
        refreshTab()
    }

    @objc private func changeTab() {
        prefersSummary = tabs.selectedSegment == 1
        refreshTab()
    }

    private func refreshTab() {
        outlineTitle.isHidden = summary.input != nil
        tabs.isHidden = summary.input == nil
        tabs.selectedSegment = showsSummary ? 1 : 0
        scroll.isHidden = showsSummary
        empty.isHidden = showsSummary || !headings.isEmpty
        if showsSummary {
            if highlights.superview == nil {
                highlights.translatesAutoresizingMaskIntoConstraints = false
                highlights.sizingOptions = []
                view.addSubview(highlights)
                NSLayoutConstraint.activate([
                    highlights.topAnchor.constraint(equalTo: scroll.topAnchor),
                    highlights.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
                    highlights.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
                    highlights.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
                ])
            }
            highlights.isHidden = false
            summary.load()
        } else if view.subviews.contains(where: { $0 is SummaryHost }) {
            highlights.isHidden = true
        }
    }

    var navigate: ((String) -> Void)?

    override func loadView() {
        let sidebar = NSView()
        tabs.segmentCount = 2
        tabs.setLabel(sidebarString("Outline"), forSegment: 0)
        tabs.setLabel(summaryString("summary"), forSegment: 1)
        tabs.setAccessibilityLabel(summaryString("menu"))
        tabs.segmentDistribution = .fillEqually
        tabs.controlSize = .small
        tabs.target = self
        tabs.action = #selector(changeTab)
        tabs.isHidden = true
        outlineTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        let separator = NSBox()
        separator.boxType = .separator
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
        for child in [outlineTitle, separator, scroll, empty, tabs] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(child)
        }
        NSLayoutConstraint.activate([
            tabs.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 8),
            tabs.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -8),
            tabs.centerYAnchor.constraint(equalTo: outlineTitle.centerYAnchor),
            outlineTitle.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            outlineTitle.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
            outlineTitle.centerYAnchor.constraint(equalTo: sidebar.safeAreaLayoutGuide.topAnchor, constant: 18),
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
        empty.isHidden = showsSummary || !values.isEmpty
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
