import AppKit
import ReaderRendering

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
    private let refresh = NSButton()
    private let switchView = NSButton()
    private let origin = NSView()
    private lazy var originHeight = origin.heightAnchor.constraint(equalToConstant: 0)
    private var document: URL?
    private var showsMap = false
    private lazy var attach = NSButton(title: passageString("attach"), target: self, action: #selector(add))
    private lazy var show = NSButton(title: passageString("open"), target: self, action: #selector(openSource))
    private var folder: URL?
    private var selected = Set<Int>()
    private var statusHint = ""
    private(set) var rows = [RelatedPassage]()

    func configure(root: URL, impact: Bool, canAttach: Bool, document: URL? = nil) {
        self.document = document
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
        ReaderChrome.configureAction(refresh, title: passageString("refresh"), symbol: "arrow.clockwise")
        refresh.target = self
        refresh.action = #selector(refreshList)
        switchView.isHidden = true
        switchView.target = self
        switchView.action = #selector(toggleMap)
        switchView.identifier = .init("RelatedPassageMapToggle")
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
        let heading = NSStackView(views: [titleField, NSView(), switchView, refresh])
        heading.spacing = 4
        let divider = NSBox()
        divider.boxType = .separator
        for item in [heading, status, origin, scroll, divider, excerpt, actions] {
            item.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(item)
            NSLayoutConstraint.activate([
                item.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
                item.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            ])
        }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            switchView.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            switchView.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            refresh.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            refresh.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            status.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 2),
            origin.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 6),
            originHeight,
            scroll.topAnchor.constraint(equalTo: origin.bottomAnchor),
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
        table.reloadData()
        refresh.isEnabled = false
        switchView.isEnabled = false
        attach.isEnabled = false
        show.isEnabled = false
    }

    func fail(_ message: String) {
        selected.removeAll()
        rows = []
        updatePresentation()
        table.reloadData()
        refresh.isEnabled = true
        status.stringValue = message
        (excerpt.documentView as? NSTextView)?.string = ""
        updateActions()
    }

    func display(_ index: RelatedPassageIndex, selection: RelatedPassage?) {
        guard !index.matches.isEmpty else {
            fail((index.partial || index.sampled) ? relatedString("partial") : passageString("empty"))
            return
        }
        rows = [selection].compactMap { $0 } + index.matches
        selected = []
        table.isEnabled = true
        updatePresentation()
        refresh.isEnabled = true
        statusHint =
            (index.partial || index.sampled)
            ? relatedString("partial") : passageString(attach.isHidden ? "localImpact" : "local")
        status.stringValue = statusHint
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: selection == nil ? 0 : 1), byExtendingSelection: false)
        updateActions()
        view.window?.makeFirstResponder(table)
        NSAccessibility.post(element: table, notification: .layoutChanged)
    }

    private func relativePath(_ url: URL) -> String {
        url.pathComponents.dropFirst(folder?.pathComponents.count ?? 0).joined(separator: "/")
    }

    private func updatePresentation() {
        let hasSelection = rows.first?.reason == .selection
        let available = rows.count - (hasSelection ? 1 : 0) >= 2 && (hasSelection || document != nil)
        switchView.isHidden = !available
        switchView.isEnabled = available
        if !available { showsMap = false }
        ReaderChrome.configureAction(
            switchView, title: passageString(showsMap ? "showList" : "showMap"),
            symbol: showsMap ? "list.bullet" : "point.3.connected.trianglepath.dotted")
        table.setAccessibilityLabel(showsMap ? passageString("map") : titleField.stringValue)
        table.intercellSpacing = NSSize(width: 0, height: 0)
        for item in origin.subviews { item.removeFromSuperview() }
        originHeight.constant = 0
        if showsMap, !hasSelection, let document {
            let source = RelatedPassageMap(
                path: relativePath(document), edge: "", reason: .selection, last: false, checkbox: nil)
            originHeight.constant = 38
            source.frame = NSRect(x: 0, y: 0, width: origin.bounds.width, height: 38)
            source.autoresizingMask = [.width, .height]
            origin.addSubview(source)
        }
    }

    @objc private func toggleMap() {
        guard switchView.isEnabled, !switchView.isHidden else { return }
        let row = table.selectedRow
        let first = scroll.contentView.bounds.origin
        let quotePosition = excerpt.contentView.bounds.origin
        let wasVisible = rows.indices.contains(row) && table.visibleRect.intersects(table.rect(ofRow: row))
        showsMap.toggle()
        updatePresentation()
        table.reloadData()
        view.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: first)
        if rows.indices.contains(row) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if wasVisible { table.scrollRowToVisible(row) }
        }
        updateActions()
        excerpt.contentView.scroll(to: quotePosition)
        view.window?.makeFirstResponder(table)
        NSAccessibility.post(element: table, notification: .layoutChanged)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = rows[row]
        let path = relativePath(item.url)
        let reason = passageString(item.reason.rawValue)
        let label = [reason, item.metadata, item.heading ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
        box.tag = row
        box.state = selected.contains(row) ? .on : .off
        box.isEnabled = table.isEnabled
        box.isHidden = attach.isHidden
        box.setAccessibilityLabel(passageString("attach") + " · " + path)
        if showsMap {
            let evidence = item.reason == .selection ? String(item.quote.prefix(100)) : item.evidence
            let edge = [reason, evidence.map { "⁨" + $0 + "⁩" }, item.metadata, item.heading]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return RelatedPassageMap(
                path: path, edge: edge, reason: item.reason, last: row == rows.count - 1, checkbox: box)
        }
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
            !attach.isHidden && !selected.isEmpty && selected.count <= 12 && table.isEnabled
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
