import AppKit
import ReaderRendering
import SwiftUI

@MainActor
final class ContentsSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let table = SidebarTableView()
    private let empty = NSTextField(wrappingLabelWithString: localized("This document has no headings."))
    private var headings: [ReaderHeading] = []
    private var selecting = false
    private weak var followedReader: ReaderView?
    private var lastBounds: NSRect?
    private var followScheduled = false
    private var headingRows: [String: Int] = [:]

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
        if !showsSummary { scheduleFollow() }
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
            headingRows = Dictionary(values.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            table.reloadData()
        }
        empty.stringValue = status ?? localized("This document has no headings.")
        empty.isHidden = showsSummary || !values.isEmpty
        selecting = false
        selectHeading(selected)
    }

    /// Follow the current revision, including the surviving pane of a deletion.
    /// Passive scrolling changes only the outline selection, never navigation history.
    func follow(_ reader: ReaderView) {
        if followedReader !== reader {
            let center = NotificationCenter.default
            if let previous = followedReader?.contentView {
                center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: previous)
            }
            followedReader = reader
            reader.contentView.postsBoundsChangedNotifications = true
            center.addObserver(
                self, selector: #selector(scheduleFollow),
                name: NSView.boundsDidChangeNotification, object: reader.contentView)
        }
        // Keep explicit jumps to headings near the lower edge selected until
        // another scroll. A heading need not be the first visible line.
        lastBounds = table.selectedRow == -1 ? nil : reader.contentView.bounds
        scheduleFollow()
    }

    @objc private func scheduleFollow() {
        guard !followScheduled, !headings.isEmpty, !showsSummary else { return }
        followScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            followScheduled = false
            followVisibleHeading()
        }
    }

    private func followVisibleHeading() {
        guard let reader = followedReader, !showsSummary, !headings.isEmpty,
            !reader.isHiddenOrHasHiddenAncestor, !view.isHiddenOrHasHiddenAncestor
        else { return }
        let bounds = reader.contentView.bounds
        guard bounds != lastBounds, bounds.height > 0 else { return }
        lastBounds = bounds
        let text = reader.textView
        let visible = text.visibleRect
        guard !visible.isEmpty else { return }
        let index: Int
        if visible.minY > 0, visible.maxY >= text.bounds.maxY - 1 {
            index = text.textStorage?.length ?? 0
        } else {
            // Hit-test near the top of the viewport. This uses the visible
            // layout only, even in a document with hundreds of headings.
            let origin = text.textContainerOrigin
            let point = NSPoint(x: origin.x + 1, y: visible.minY + min(visible.height / 4, origin.y + 10))
            index = text.characterIndexForInsertion(at: point)
        }
        if index != NSNotFound { selectHeading(reader.headingID(at: index)) }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        scheduleFollow()
    }

    func selectHeading(_ id: String?) {
        selecting = true
        if let id, let row = headingRows[id] {
            if table.selectedRow != row {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                table.scrollRowToVisible(row)
            }
        } else {
            table.deselectAll(nil)
        }
        selecting = false
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        headings.indices.contains(row) ? headings[row].title : nil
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
        if headings.indices.contains(row) {
            navigate?(headings[row].id)
            lastBounds = followedReader?.contentView.bounds
        }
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
