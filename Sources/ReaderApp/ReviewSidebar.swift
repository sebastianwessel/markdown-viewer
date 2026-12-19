import AppKit
import ReaderRendering

func sidebarString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "Sidebar")
}

@MainActor
final class ReviewSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum Tab: Int { case files, annotations }
    private enum FileScope: Int { case all, changed }

    private let files = RepoFilesSidebar()
    let comparisonFooter = ComparisonFooter()
    private var repositoryRoot: URL?
    private var activeFile: URL?
    private var revealedFolder: URL?
    var onOpenFile: ((URL) -> Void)?
    private let fileScope = NSPopUpButton(frame: .zero, pullsDown: false)
    private var changeRoot: URL?
    private var changes: [String: String]?
    private var changeStatus: String?
    private let table = SidebarTableView()
    private let scroll = NSScrollView()
    private let empty = NSTextField(wrappingLabelWithString: sidebarString("No notes yet."))
    private let details = NSView()
    private let detailText = NSTextView()
    private let editButton = NSButton()
    private var filesBelowTabs: NSLayoutConstraint!
    private var filesBelowScope: NSLayoutConstraint!
    private var contentToBottom: NSLayoutConstraint!
    private var contentToFooter: NSLayoutConstraint!
    private var listToBottom: NSLayoutConstraint!
    private var listToDetail: NSLayoutConstraint!
    var editSelected: (() -> Void)?
    private var tabs: NSSegmentedControl!
    private var notes: [ReviewNote] = []
    private var ranges: [UUID: NSRange] = [:]
    private var updatingNotes = false
    private var displayedNote: ReviewNote?
    var selectNote: ((ReviewNote) -> Void)?
    var isComparisonActive = false {
        didSet {
            editButton.isEnabled = !isComparisonActive
            editButton.toolTip = isComparisonActive ? sidebarString("Return to reading to edit notes.") : nil
            editButton.setAccessibilityHelp(editButton.toolTip)
            if isViewLoaded, oldValue != isComparisonActive { updateFooterVisibility() }
        }
    }

    private var tableSelection: ReviewNote? {
        guard notes.indices.contains(table.selectedRow) else { return nil }
        return notes[table.selectedRow]
    }

    var selectedNote: ReviewNote? {
        tabs?.selectedSegment == Tab.annotations.rawValue ? tableSelection : nil
    }

    var isShowingChangedFiles: Bool {
        fileScope.indexOfSelectedItem == FileScope.changed.rawValue
    }

    override func loadView() {
        let root = NSView()
        tabs = NSSegmentedControl(labels: [localized("repository.files"), sidebarString("Notes")],
                                  trackingMode: .selectOne, target: self, action: #selector(switchTab))
        tabs.selectedSegment = Tab.files.rawValue
        tabs.segmentDistribution = .fillProportionally
        tabs.setAccessibilityLabel(sidebarString("Sidebar view"))
        addChild(files)
        addChild(comparisonFooter)
        files.onOpenFile = { [weak self] url in
            self?.revealedFolder = nil
            self?.onOpenFile?(url)
        }
        files.onSelectFolder = { [weak self] url in
            if self?.revealedFolder != url { self?.revealedFolder = nil }
        }
        fileScope.addItems(withTitles: [sidebarString("All files"), sidebarString("Changed files")])
        fileScope.target = self
        fileScope.action = #selector(switchScope)
        fileScope.controlSize = .small
        fileScope.setAccessibilityLabel(sidebarString("Show files"))
        table.addTableColumn(NSTableColumn(identifier: .init("note")))
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = .sourceList
        table.headerView = nil
        table.rowHeight = 40
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(jump)
        table.activateSelection = { [weak self] in self?.jump() }
        table.allowsEmptySelection = true
        table.setAccessibilityLabel(sidebarString("Notes"))
        table.backgroundColor = .clear
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        empty.textColor = .secondaryLabelColor
        let detailScroll = NSScrollView()
        detailScroll.drawsBackground = false
        detailScroll.hasVerticalScroller = true
        detailScroll.autohidesScrollers = true
        detailText.isEditable = false
        detailText.isSelectable = true
        detailText.drawsBackground = false
        detailText.autoresizingMask = [.width]
        detailText.isVerticallyResizable = true
        detailText.isHorizontallyResizable = false
        detailText.textContainer?.widthTracksTextView = true
        detailText.setAccessibilityLabel(reviewString("Selected annotation"))
        detailScroll.documentView = detailText
        editButton.bezelStyle = .rounded
        editButton.controlSize = .small
        editButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        editButton.cell?.lineBreakMode = .byTruncatingTail
        editButton.target = self
        editButton.action = #selector(edit)
        let separator = NSBox()
        separator.boxType = .separator
        for child in [detailScroll, editButton, separator] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            details.addSubview(child)
        }
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: details.topAnchor),
            separator.leadingAnchor.constraint(equalTo: details.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: details.trailingAnchor),
            detailScroll.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 8),
            detailScroll.leadingAnchor.constraint(equalTo: details.leadingAnchor, constant: 8),
            detailScroll.trailingAnchor.constraint(equalTo: details.trailingAnchor, constant: -8),
            editButton.topAnchor.constraint(equalTo: detailScroll.bottomAnchor, constant: 4),
            editButton.leadingAnchor.constraint(equalTo: details.leadingAnchor, constant: 12),
            editButton.trailingAnchor.constraint(lessThanOrEqualTo: details.trailingAnchor, constant: -12),
            editButton.bottomAnchor.constraint(equalTo: details.bottomAnchor, constant: -8)
        ])
        let contentEnd = NSLayoutGuide()
        root.addLayoutGuide(contentEnd)
        for child in [tabs!, fileScope, files.view, scroll, empty, details, comparisonFooter.view] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 8),
            tabs.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            tabs.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            fileScope.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8),
            fileScope.leadingAnchor.constraint(equalTo: tabs.leadingAnchor),
            fileScope.trailingAnchor.constraint(equalTo: tabs.trailingAnchor),
            empty.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 12),
            empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            details.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            details.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            details.bottomAnchor.constraint(equalTo: contentEnd.topAnchor),
            comparisonFooter.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            comparisonFooter.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            comparisonFooter.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            contentEnd.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            contentEnd.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentEnd.heightAnchor.constraint(equalToConstant: 0),
            details.heightAnchor.constraint(equalTo: root.heightAnchor, multiplier: 0.34)
        ])
        for pane in [files.view, scroll] {
            NSLayoutConstraint.activate([
                pane.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                pane.trailingAnchor.constraint(equalTo: root.trailingAnchor)
            ])
        }
        filesBelowTabs = files.view.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 6)
        filesBelowScope = files.view.topAnchor.constraint(equalTo: fileScope.bottomAnchor, constant: 6)
        filesBelowTabs.isActive = true
        scroll.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 6).isActive = true
        contentToBottom = contentEnd.topAnchor.constraint(equalTo: root.bottomAnchor)
        contentToFooter = contentEnd.topAnchor.constraint(equalTo: comparisonFooter.view.topAnchor)
        files.view.bottomAnchor.constraint(equalTo: contentEnd.topAnchor).isActive = true
        listToBottom = scroll.bottomAnchor.constraint(equalTo: contentEnd.topAnchor)
        listToDetail = scroll.bottomAnchor.constraint(equalTo: details.topAnchor)
        view = root
        updateFooterVisibility()
        switchTab()
    }

    private func updateFooterVisibility() {
        // Keep the comparison target reachable even when inspecting notes.
        contentToBottom.isActive = false
        contentToFooter.isActive = false
        comparisonFooter.view.isHidden = !isComparisonActive
        (isComparisonActive ? contentToFooter : contentToBottom)?.isActive = true
    }

    func setChangedFiles(_ files: [(url: URL, label: String)]?, root: URL? = nil,
                         showChanges: Bool = false, loading: Bool = false) {
        _ = view
        changeRoot = root
        changes = files.map { Dictionary($0.map { ($0.url.standardizedFileURL.path, $0.label) },
                                         uniquingKeysWith: { _, latest in latest }) }
        changeStatus = loading ? localized("comparison.loading")
            : files == nil && root != nil ? localized("comparison.unavailable") : nil
        if root == nil && files == nil {
            fileScope.selectItem(at: FileScope.all.rawValue)
        } else if showChanges {
            tabs.selectedSegment = Tab.files.rawValue
            fileScope.selectItem(at: FileScope.changed.rawValue)
            revealedFolder = nil
        }
        fileScope.toolTip = changeStatus
        fileScope.setAccessibilityHelp(changeStatus)
        switchTab()
        if !updateFiles(), showChanges { revealSelection() }
    }

    func setRepositoryRoot(_ root: URL) {
        _ = view
        if repositoryRoot?.path != root.path { revealedFolder = nil }
        repositoryRoot = root
        updateFiles()
    }

    @objc private func switchScope() {
        revealedFolder = nil
        if !updateFiles() { revealSelection() }
    }

    func refreshFiles() {
        updateFiles(forceReload: true)
    }

    @discardableResult
    private func updateFiles(forceReload: Bool = false) -> Bool {
        let changedOnly = isShowingChangedFiles
        guard let root = (changedOnly ? changeRoot : nil) ?? repositoryRoot else { return false }
        if files.setRoot(root, changes: changes ?? [:], changedOnly: changedOnly,
                         status: changeStatus, forceReload: forceReload) {
            revealSelection()
            return true
        }
        return false
    }

    private func revealSelection() {
        if let revealedFolder { files.reveal(revealedFolder, expandFolder: true) }
        else if let activeFile { files.reveal(activeFile) }
    }

    func revealFile(_ url: URL) {
        activeFile = url
        revealedFolder = nil
        files.reveal(url)
    }

    func revealFolder(_ url: URL) {
        _ = view
        tabs.selectedSegment = Tab.files.rawValue
        fileScope.selectItem(at: FileScope.all.rawValue)
        revealedFolder = url
        switchTab()
        if !updateFiles() { revealSelection() }
    }

    func display(_ notes: [ReviewNote], ranges: [UUID: NSRange], reveal: UUID? = nil) {
        _ = view
        let previous = tableSelection?.id
        if self.notes != notes || self.ranges != ranges {
            updatingNotes = true
            self.notes = notes
            self.ranges = ranges
            table.reloadData()
            if let previous, let row = notes.firstIndex(where: { $0.id == previous }) {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            } else {
                table.deselectAll(nil)
            }
            updatingNotes = false
        }
        if let id = reveal {
            revealNote(id)
        } else {
            switchTab()
        }
    }

    func revealNote(_ id: UUID) {
        guard let row = notes.firstIndex(where: { $0.id == id }) else { switchTab(); return }
        updatingNotes = true
        tabs.selectedSegment = Tab.annotations.rawValue
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        updatingNotes = false
        switchTab()
        jump()
    }

    @objc private func switchTab() {
        let filesTab = tabs.selectedSegment == Tab.files.rawValue
        let canFilter = filesTab && (changes != nil || changeRoot != nil)
        fileScope.isHidden = !canFilter
        if canFilter {
            filesBelowTabs.isActive = false
            filesBelowScope.isActive = true
        } else {
            filesBelowScope.isActive = false
            filesBelowTabs.isActive = true
        }
        files.view.isHidden = !filesTab
        scroll.isHidden = tabs.selectedSegment != Tab.annotations.rawValue
        empty.isHidden = scroll.isHidden || !notes.isEmpty
        updateDetail()
    }

    private func updateDetail() {
        let note = selectedNote
        details.isHidden = note == nil
        listToBottom.isActive = false
        listToDetail.isActive = false
        (note == nil ? listToBottom : listToDetail)?.isActive = true
        guard note != displayedNote else { return }
        displayedNote = note
        guard let note else {
            detailText.string = ""
            return
        }
        let text = NSMutableAttributedString()
        if !note.comment.isEmpty {
            text.append(NSAttributedString(string: note.comment + "\n\n", attributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor
            ]))
        }
        text.append(NSAttributedString(string: note.anchor.quote, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor
        ]))
        detailText.textStorage?.setAttributedString(text)
        detailText.scrollToBeginningOfDocument(nil)
        editButton.title = reviewString(note.comment.isEmpty ? "Add Comment…" : "Edit Comment…")
    }

    @objc private func edit() {
        guard !isComparisonActive, selectedNote != nil else { return }
        editSelected?()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        notes.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("sidebarSummary")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? SidebarSummaryCell ?? SidebarSummaryCell()
        cell.identifier = id
        let note = notes[row]
        let quote = singleLine(note.anchor.quote)
        let comment = singleLine(note.comment)
        let available = ranges[note.id] != nil
        let title = comment.isEmpty ? quote : comment
        let detail = available ? (comment.isEmpty ? sidebarString("Highlight") : quote)
                               : reviewString("Passage unavailable")
        cell.configure(title: title, detail: detail, help: [note.comment, quote].filter { !$0.isEmpty }.joined(separator: "\n"))
        return cell
    }

    private func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updatingNotes, notification.object as? NSTableView === table else { return }
        updateDetail()
        if NSApp.currentEvent?.type != .leftMouseDown { jump() }
    }

    @objc private func jump() {
        guard !updatingNotes else { return }
        if let note = selectedNote { selectNote?(note) }
    }
}

@MainActor
private final class SidebarSummaryCell: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: NSFont.systemFontSize)
        title.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.lineBreakMode = .byTruncatingTail
        detail.textColor = .secondaryLabelColor
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        for label in [title, detail] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor).isActive = true
        }
        labels.translatesAutoresizingMaskIntoConstraints = false
        addSubview(labels)
        textField = title
        NSLayoutConstraint.activate([
            labels.leadingAnchor.constraint(equalTo: leadingAnchor),
            labels.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(title: String, detail: String, help: String) {
        self.title.stringValue = title
        self.detail.stringValue = detail
        toolTip = help
        setAccessibilityLabel(title + ", " + detail)
        setAccessibilityHelp(help)
    }
}
