import AppKit

@MainActor
final class RelatedPassageList: NSViewController, NSTableViewDelegate, NSTableViewDataSource {
    var open: ((RelatedPassage) -> Void)?
    var include: (([RelatedPassage]) -> Void)?
    var reload: (() -> Void)?
    private let titleField = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let table = SidebarTableView()
    private let scroll = NSScrollView()
    private let excerpt = NSTextView.scrollableTextView()
    private lazy var refresh = NSButton(
        image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)!,
        target: self, action: #selector(refreshList))
    private lazy var attach = NSButton(title: passageString("attach"), target: self, action: #selector(add))
    private lazy var show = NSButton(title: passageString("open"), target: self, action: #selector(openSource))
    private var folder: URL?
    private var selected = Set<Int>()
    private var statusHint = ""
    private(set) var rows = [RelatedPassage]()

    func configure(root: URL, impact: Bool, canAttach: Bool) {
        folder = root
        _ = view
        titleField.stringValue = passageString(impact ? "impact" : "related") + " · ⁨" + root.lastPathComponent + "⁩"
        table.setAccessibilityLabel(titleField.stringValue)
        attach.isHidden = !canAttach
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 456, height: 510))
        view = root
        titleField.font = .preferredFont(forTextStyle: .headline)
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        refresh.isBordered = false
        refresh.toolTip = passageString("refresh")
        refresh.setAccessibilityLabel(refresh.toolTip)
        status.font = .preferredFont(forTextStyle: .caption1)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 3
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = table
        table.style = .fullWidth
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 64
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: .init("passage"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(openSource)
        table.activateSelection = { [weak self] in self?.openSource() }
        table.toggleSelection = { [weak self] in
            guard let self, table.isEnabled, !attach.isHidden, rows.indices.contains(table.selectedRow) else { return }
            let row = table.selectedRow
            setIncluded(!selected.contains(row), row: row)
            table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        }
        excerpt.drawsBackground = false
        excerpt.hasVerticalScroller = true
        excerpt.borderType = .noBorder
        if let text = excerpt.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = true
            text.drawsBackground = false
            text.font = .preferredFont(forTextStyle: .body)
            text.textContainerInset = NSSize(width: 0, height: 4)
            text.setAccessibilityLabel(passageString("excerpt"))
        }
        let actions = NSStackView(views: [attach, NSView(), show])
        let heading = NSStackView(views: [titleField, NSView(), refresh])
        let divider = NSBox()
        divider.boxType = .separator
        for item in [heading, status, scroll, divider, excerpt, actions] {
            item.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(item)
            NSLayoutConstraint.activate([
                item.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
                item.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            ])
        }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            refresh.widthAnchor.constraint(equalToConstant: 24),
            refresh.heightAnchor.constraint(equalToConstant: 24),
            status.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 2),
            scroll.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 6),
            divider.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            excerpt.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 5),
            excerpt.heightAnchor.constraint(equalToConstant: 84),
            actions.topAnchor.constraint(equalTo: excerpt.bottomAnchor, constant: 8),
            actions.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
    }

    func wait() {
        status.stringValue = relatedString("searching")
        table.isEnabled = false
        refresh.isEnabled = false
        attach.isEnabled = false
        show.isEnabled = false
    }

    func fail(_ message: String) {
        selected.removeAll()
        rows = []
        table.reloadData()
        refresh.isEnabled = true
        status.stringValue = message
        (excerpt.documentView as? NSTextView)?.string = ""
        updateActions()
    }

    func display(_ index: RelatedPassageIndex, selection: RelatedPassage?) {
        guard !index.matches.isEmpty else {
            fail(index.partial ? relatedString("partial") : passageString("empty"))
            return
        }
        rows = [selection].compactMap { $0 } + index.matches
        selected = []
        table.isEnabled = true
        refresh.isEnabled = true
        statusHint = index.partial ? relatedString("partial") : passageString(attach.isHidden ? "localImpact" : "local")
        status.stringValue = statusHint
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: selection == nil ? 0 : 1), byExtendingSelection: false)
        updateActions()
        view.window?.makeFirstResponder(table)
        NSAccessibility.post(element: table, notification: .layoutChanged)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = rows[row]
        let path = item.url.pathComponents.dropFirst(folder?.pathComponents.count ?? 0).joined(separator: "/")
        let reason = passageString(item.reason.rawValue)
        let label = [reason, item.metadata, item.heading ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        let name = NSTextField(labelWithString: "⁨" + path + "⁩")
        name.font = .preferredFont(forTextStyle: .headline)
        name.lineBreakMode = .byTruncatingMiddle
        let detail = NSTextField(labelWithString: label)
        detail.font = .preferredFont(forTextStyle: .caption1)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        let snippet = NSTextField(labelWithString: String(item.quote.prefix(160)))
        snippet.font = .preferredFont(forTextStyle: .body)
        snippet.lineBreakMode = .byTruncatingTail
        snippet.maximumNumberOfLines = 1
        let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
        box.tag = row
        box.state = selected.contains(row) ? .on : .off
        box.isHidden = attach.isHidden
        box.setAccessibilityLabel(passageString("attach") + " · " + path)
        let cell = NSTableCellView()
        cell.textField = name
        for item in [name, detail, snippet, box] {
            item.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(item)
        }
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            box.widthAnchor.constraint(equalToConstant: box.isHidden ? 0 : 20),
            box.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            detail.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            name.bottomAnchor.constraint(equalTo: detail.topAnchor, constant: -2),
            snippet.topAnchor.constraint(equalTo: detail.bottomAnchor, constant: 2),
        ])
        for field in [name, detail, snippet] {
            field.setContentCompressionResistancePriority(.init(200), for: .horizontal)
            field.leadingAnchor.constraint(equalTo: box.trailingAnchor, constant: box.isHidden ? 0 : 8).isActive = true
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4).isActive = true
        }
        cell.toolTip = path + "\n" + label
        cell.setAccessibilityLabel(path + " · " + label + " · " + snippet.stringValue)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateActions() }

    private func updateActions() {
        let row = table.selectedRow
        show.isEnabled = rows.indices.contains(row) && table.isEnabled
        attach.isEnabled =
            !selected.isEmpty && selected.count <= 12 && table.isEnabled
            && selected.reduce(0) { $0 + rows[$1].bytes.count } <= 512 * 1024
        if let text = excerpt.documentView as? NSTextView {
            text.string = rows.indices.contains(row) ? rows[row].quote : ""
            text.scrollToBeginningOfDocument(nil)
        }
    }

    @objc private func toggle(_ button: NSButton) {
        guard table.isEnabled, rows.indices.contains(button.tag) else { return }
        setIncluded(button.state == .on, row: button.tag)
    }

    private func setIncluded(_ include: Bool, row: Int) {
        if include { selected.insert(row) } else { selected.remove(row) }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let size = selected.reduce(0) { $0 + rows[$1].bytes.count }
        let limit = selected.count > 12 || size > 512 * 1024
        status.stringValue =
            limit
            ? passageString("capacity")
            : selected.isEmpty ? statusHint : relatedString("limit", selected.count) + " · " + statusHint
        updateActions()
    }

    @objc private func add() {
        guard attach.isEnabled else { return }
        include?(selected.sorted().map { rows[$0] })
    }

    @objc private func refreshList() { reload?() }

    @objc private func openSource() {
        guard show.isEnabled, rows.indices.contains(table.selectedRow) else { return }
        open?(rows[table.selectedRow])
    }
}
