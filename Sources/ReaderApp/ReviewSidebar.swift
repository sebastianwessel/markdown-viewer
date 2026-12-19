import AppKit
import ReaderRendering

func sidebarString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "Sidebar")
}

@MainActor
final class ReviewSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum Tab: Int { case files, annotations }
    private enum FileScope: Int { case all, changed, recent, favorites }

    private let files = RepoFilesSidebar()
    let comparisonFooter = ComparisonFooter()
    private let defaults: UserDefaults
    private var repositoryRoot: URL?
    private var activeFile: URL?
    private var revealedFolder: URL?
    var onOpenFile: ((URL) -> Void)?
    private let fileScope = NSPopUpButton(frame: .zero, pullsDown: false)
    private let scopeList = NSStackView()
    private let documents = NSTextField(labelWithString: sidebarString("Documents"))
    private var scopeButtons: [NSButton] = []
    private var compact = true
    private let favoriteButton = NSButton()
    private let context = NSTextField(labelWithString: "")
    private var workspace: WorkspaceFiles?
    // Keep an arrow-key traversal stable while recording the actual open order.
    private var recentOrder: [URL]?
    private var changeRoot: URL?
    private var changes: [String: String]?
    private var changeStatus: String?
    private let table = SidebarTableView()
    private let scroll = NSScrollView()
    private let empty = NSTextField(wrappingLabelWithString: sidebarString("No notes yet."))
    private let details = NSView()
    private let detailText = NSTextView()
    private let editButton = NSButton()
    private var contextBelowTabs: NSLayoutConstraint!
    private var contextBelowScope: NSLayoutConstraint!
    private var contextBelowList: NSLayoutConstraint!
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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(workspaceDidChange(_:)),
            name: WorkspaceFiles.didChange, object: defaults)
    }

    required init?(coder: NSCoder) { nil }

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

    private var scope: FileScope { FileScope(rawValue: fileScope.indexOfSelectedItem) ?? .all }
    var isShowingChangedFiles: Bool { scope == .changed }

    override func loadView() {
        let root = NSView()
        tabs = NSSegmentedControl(
            labels: [localized("repository.files"), sidebarString("Notes")],
            trackingMode: .selectOne, target: self, action: #selector(switchTab))
        tabs.selectedSegment = Tab.files.rawValue
        tabs.segmentDistribution = .fillEqually
        tabs.segmentStyle = .rounded
        for (index, symbol) in ["folder", "text.bubble"].enumerated() {
            tabs.setImage(
                NSImage(systemSymbolName: symbol, accessibilityDescription: nil), forSegment: index)
            tabs.setToolTip(tabs.label(forSegment: index), forSegment: index)
        }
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
        files.fileMenu = { [weak self] url in self?.favoriteMenu(for: url) }
        scopeList.orientation = .vertical
        scopeList.alignment = .leading
        scopeList.spacing = 2
        scopeList.setAccessibilityLabel(sidebarString("Show files"))
        for (index, option) in [
            ("All files", "doc.on.doc"), ("Changed files", "plus.forwardslash.minus"),
            ("Recents", "clock"), ("Favorites", "star"),
        ].enumerated() {
            let (title, symbol) = option
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            fileScope.addItem(withTitle: sidebarString(title))
            fileScope.lastItem?.image = image
            let button = FileScopeButton(
                title: sidebarString(title), target: self, action: #selector(selectScope(_:)))
            button.tag = index
            button.isBordered = false
            button.setButtonType(.pushOnPushOff)
            button.image = image
            button.imagePosition = .imageLeading
            button.alignment = .left
            button.font = .systemFont(ofSize: NSFont.systemFontSize)
            button.cell?.lineBreakMode = .byTruncatingTail
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            scopeButtons.append(button)
        }
        for index in [FileScope.all, .recent, .favorites, .changed] {
            let button = scopeButtons[index.rawValue]
            scopeList.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: scopeList.widthAnchor).isActive = true
            button.heightAnchor.constraint(equalToConstant: 27).isActive = true
        }
        fileScope.item(at: FileScope.changed.rawValue)?.isHidden = true
        fileScope.target = self
        fileScope.action = #selector(switchScope)
        fileScope.isBordered = false
        fileScope.cell?.lineBreakMode = .byTruncatingTail
        fileScope.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fileScope.setAccessibilityLabel(sidebarString("Show files"))
        favoriteButton.isBordered = false
        favoriteButton.imagePosition = .imageOnly
        favoriteButton.setButtonType(.pushOnPushOff)
        favoriteButton.target = self
        favoriteButton.action = #selector(toggleFavorite(_:))
        for heading in [documents, context] {
            heading.font = .systemFont(ofSize: 12, weight: .semibold)
            heading.textColor = .secondaryLabelColor
            heading.lineBreakMode = .byTruncatingMiddle
            heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        updateFavorites()
        table.addTableColumn(NSTableColumn(identifier: .init("note")))
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = .sourceList
        table.headerView = nil
        table.rowHeight = 46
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
        empty.alignment = .center
        empty.font = .systemFont(ofSize: 12)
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
        editButton.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
        editButton.imagePosition = .imageLeading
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
            editButton.topAnchor.constraint(equalTo: detailScroll.bottomAnchor, constant: 8),
            editButton.leadingAnchor.constraint(equalTo: details.leadingAnchor, constant: 12),
            editButton.trailingAnchor.constraint(lessThanOrEqualTo: details.trailingAnchor, constant: -12),
            editButton.bottomAnchor.constraint(equalTo: details.bottomAnchor, constant: -12),
        ])
        let contentEnd = NSLayoutGuide()
        root.addLayoutGuide(contentEnd)
        for child in [
            tabs!, fileScope, documents, scopeList, favoriteButton, context,
            files.view, scroll, empty, details, comparisonFooter.view,
        ] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 12),
            tabs.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            tabs.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            fileScope.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8),
            fileScope.leadingAnchor.constraint(equalTo: tabs.leadingAnchor),
            fileScope.trailingAnchor.constraint(equalTo: favoriteButton.leadingAnchor, constant: -6),
            documents.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            documents.trailingAnchor.constraint(equalTo: fileScope.trailingAnchor),
            documents.centerYAnchor.constraint(equalTo: fileScope.centerYAnchor),
            scopeList.leadingAnchor.constraint(equalTo: tabs.leadingAnchor),
            scopeList.trailingAnchor.constraint(equalTo: tabs.trailingAnchor),
            scopeList.topAnchor.constraint(equalTo: fileScope.bottomAnchor, constant: 4),
            favoriteButton.trailingAnchor.constraint(equalTo: tabs.trailingAnchor),
            favoriteButton.centerYAnchor.constraint(equalTo: fileScope.centerYAnchor),
            favoriteButton.widthAnchor.constraint(equalToConstant: 24),
            favoriteButton.heightAnchor.constraint(equalToConstant: 24),
            context.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            context.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            empty.topAnchor.constraint(equalTo: context.bottomAnchor, constant: 24),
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
            details.heightAnchor.constraint(equalTo: root.heightAnchor, multiplier: 0.30),
        ])
        for pane in [files.view, scroll] {
            NSLayoutConstraint.activate([
                pane.topAnchor.constraint(equalTo: context.bottomAnchor, constant: 4),
                pane.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                pane.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            ])
        }
        contextBelowTabs = context.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 16)
        contextBelowScope = context.topAnchor.constraint(equalTo: fileScope.bottomAnchor, constant: 12)
        contextBelowList = context.topAnchor.constraint(equalTo: scopeList.bottomAnchor, constant: 16)
        contentToBottom = contentEnd.topAnchor.constraint(equalTo: root.bottomAnchor)
        contentToFooter = contentEnd.topAnchor.constraint(equalTo: comparisonFooter.view.topAnchor)
        files.view.bottomAnchor.constraint(equalTo: contentEnd.topAnchor).isActive = true
        listToBottom = scroll.bottomAnchor.constraint(equalTo: contentEnd.topAnchor)
        listToDetail = scroll.bottomAnchor.constraint(equalTo: details.topAnchor)
        view = root
        updateFooterVisibility()
        switchTab()
    }

    override func viewWillLayout() {
        super.viewWillLayout()
        let next = view.safeAreaRect.height < 520
        guard next != compact else { return }
        compact = next
        updateContext()
    }

    private func updateFooterVisibility() {
        // Keep the comparison target reachable even when inspecting notes.
        contentToBottom.isActive = false
        contentToFooter.isActive = false
        comparisonFooter.view.isHidden = !isComparisonActive
        (isComparisonActive ? contentToFooter : contentToBottom)?.isActive = true
    }

    func setChangedFiles(
        _ files: [(url: URL, label: String)]?, root: URL? = nil,
        showChanges: Bool = false, loading: Bool = false
    ) {
        _ = view
        changeRoot = root
        changes = files.map {
            Dictionary(
                $0.map { ($0.url.standardizedFileURL.path, $0.label) },
                uniquingKeysWith: { _, latest in latest })
        }
        changeStatus =
            loading
            ? localized("comparison.loading")
            : files == nil && root != nil ? localized("comparison.unavailable") : nil
        let canShowChanges = root != nil || files != nil
        fileScope.item(at: FileScope.changed.rawValue)?.isHidden = !canShowChanges
        if !canShowChanges && isShowingChangedFiles {
            fileScope.selectItem(at: FileScope.all.rawValue)
        } else if canShowChanges && showChanges {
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
        let directory = root.standardizedFileURL.resolvingSymlinksInPath()
        if repositoryRoot?.path != directory.path {
            revealedFolder = nil
            recentOrder = nil
            workspace = WorkspaceFiles(root: directory, defaults: defaults)
            repositoryRoot = directory
            updateFavorites()
            switchTab()
        }
        updateFiles()
    }

    @objc private func switchScope() {
        revealedFolder = nil
        recentOrder = nil
        updateContext()
        if !updateFiles() { revealSelection() }
    }

    @objc private func selectScope(_ sender: NSButton) {
        fileScope.selectItem(at: sender.tag)
        switchScope()
    }

    @objc private func workspaceDidChange(_ notification: Notification) {
        guard let workspace, notification.userInfo?["root"] as? URL == workspace.root else { return }
        updateFavorites()
        if scope == .favorites { updateFiles() }
    }

    private func updateContext() {
        let inFiles = tabs.selectedSegment == Tab.files.rawValue
        fileScope.isHidden = !inFiles || !compact
        documents.isHidden = !inFiles || compact
        scopeList.isHidden = !inFiles || compact
        favoriteButton.isHidden = !inFiles
        for button in scopeButtons {
            button.state = button.tag == scope.rawValue ? .on : .off
            button.isHidden = fileScope.item(at: button.tag)?.isHidden ?? true
            if button.tag == FileScope.changed.rawValue { button.toolTip = changeStatus }
        }
        let next: NSLayoutConstraint =
            !inFiles ? contextBelowTabs : compact ? contextBelowScope : contextBelowList
        if !next.isActive {
            NSLayoutConstraint.deactivate([contextBelowTabs, contextBelowScope, contextBelowList])
            next.isActive = true
        }
        let location =
            inFiles ? (isShowingChangedFiles ? changeRoot : nil) ?? repositoryRoot : activeFile
        context.stringValue = location?.lastPathComponent ?? ""
        context.toolTip = location?.path
        context.setAccessibilityHelp(location?.path)
    }

    private func updateFavorites() {
        let favorites = workspace?.favorites ?? []
        files.setFavorites(favorites)
        let marked = favorites.contains { $0.path == activeFile?.path }
        favoriteButton.state = marked ? .on : .off
        favoriteButton.isEnabled = activeFile.flatMap { workspace?.relativePath(for: $0) } != nil
        let title = sidebarString(marked ? "Remove from Favorites" : "Add to Favorites")
        favoriteButton.image = NSImage(
            systemSymbolName: marked ? "star.fill" : "star", accessibilityDescription: nil)
        favoriteButton.toolTip = [title, activeFile?.lastPathComponent].compactMap { $0 }.joined(
            separator: "\n")
        favoriteButton.setAccessibilityLabel(title)
        favoriteButton.setAccessibilityHelp(activeFile?.lastPathComponent)
    }

    private func favoriteMenu(for url: URL) -> NSMenu? {
        guard let workspace, workspace.relativePath(for: url) != nil else { return nil }
        let marked = workspace.favorites.contains { $0.path == url.path }
        let menu = NSMenu()
        let title = sidebarString(marked ? "Remove from Favorites" : "Add to Favorites")
        let item = menu.addItem(
            withTitle: title, action: #selector(toggleFavorite(_:)), keyEquivalent: "")
        item.image = NSImage(
            systemSymbolName: marked ? "star.slash" : "star", accessibilityDescription: nil)
        item.representedObject = url
        item.target = self
        return menu
    }

    @objc private func toggleFavorite(_ sender: Any) {
        let target = (sender as? NSMenuItem)?.representedObject as? URL ?? activeFile
        if let target { workspace?.toggleFavorite(target) }
    }

    func refreshFiles() {
        updateFiles(forceReload: true)
    }

    @discardableResult
    private func updateFiles(forceReload: Bool = false) -> Bool {
        let changedOnly = isShowingChangedFiles
        guard let root = (changedOnly ? changeRoot : nil) ?? repositoryRoot else { return false }
        if let workspace, scope == .recent || scope == .favorites {
            let recent = scope == .recent
            if recent, recentOrder == nil { recentOrder = workspace.recents }
            files.showShortcuts(
                recent ? recentOrder ?? [] : workspace.favorites, in: root,
                changes: changes ?? [:], title: sidebarString(recent ? "Recents" : "Favorites"),
                emptyText: sidebarString(recent ? "No recent files." : "Star a document to keep it here."),
                forceReload: forceReload)
            revealSelection()
            return true
        }
        if files.setRoot(
            root, changes: changes ?? [:], changedOnly: changedOnly,
            status: changeStatus, forceReload: forceReload)
        {
            revealSelection()
            return true
        }
        return false
    }

    private func revealSelection() {
        if let revealedFolder {
            files.reveal(revealedFolder, expandFolder: true)
        } else if let activeFile {
            files.reveal(activeFile)
        }
    }

    func revealFile(_ url: URL) {
        let changed = activeFile?.path != url.path
        activeFile = url
        revealedFolder = nil
        if changed {
            workspace?.record(url)
            if scope == .recent, recentOrder?.contains(where: { $0.path == url.path }) != true {
                recentOrder = nil
                updateFiles()
            }
            updateContext()
            updateFavorites()
        }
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
        guard let row = notes.firstIndex(where: { $0.id == id }) else {
            switchTab()
            return
        }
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
        updateContext()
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
            text.append(
                NSAttributedString(
                    string: note.comment + "\n\n",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
                    ]))
        }
        text.append(
            NSAttributedString(
                string: note.anchor.quote,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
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
        let detail =
            available
            ? (comment.isEmpty ? sidebarString("Highlight") : quote)
            : reviewString("Passage unavailable")
        let symbol =
            available ? (comment.isEmpty ? "highlighter" : "text.bubble") : "exclamationmark.triangle"
        cell.configure(
            title: title, detail: detail, symbol: symbol,
            help: [note.comment, quote].filter { !$0.isEmpty }.joined(separator: "\n"))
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

/// Keep AppKit's button actions, keyboard focus and accessibility while leaving
/// the strong selection color for the single active document in the outline.
@MainActor
private final class FileScopeButton: NSButton {
    override func draw(_ dirtyRect: NSRect) {
        let selected = state == .on
        let accent = NSColor.controlAccentColor
        if selected || isHighlighted {
            (selected ? accent : NSColor.labelColor).withAlphaComponent(isHighlighted ? 0.2 : 0.12)
                .setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        let foreground =
            selected ? accent.blended(withFraction: 0.32, of: .labelColor) ?? .labelColor : .labelColor
        let placement = NSRect(x: 10, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let configuration = NSImage.SymbolConfiguration(paletteColors: [foreground])
        image?.withSymbolConfiguration(configuration)?.draw(in: placement)
        let font = NSFont.systemFont(
            ofSize: NSFont.systemFontSize, weight: selected ? .medium : .regular)
        let text = NSAttributedString(
            string: title, attributes: [.font: font, .foregroundColor: foreground])
        text.draw(
            at: NSPoint(x: placement.maxX + 8, y: floor((bounds.height - text.size().height) / 2)))
    }
}

@MainActor
private final class SidebarSummaryCell: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        let icon = NSImageView()
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        imageView = icon
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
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
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            labels.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            labels.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(title: String, detail: String, symbol: String, help: String) {
        imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        self.title.stringValue = title
        self.detail.stringValue = detail
        toolTip = help
        setAccessibilityLabel(title + ", " + detail)
        setAccessibilityHelp(help)
    }
}

/// Only relative Markdown paths are saved. The browsing root is the workspace
/// boundary, even when the checkout containing it is larger.
@MainActor
private struct WorkspaceFiles {
    static let didChange = Notification.Name("ReaderWorkspaceFilesDidChange")
    let root: URL
    let defaults: UserDefaults

    private var recentKey: String { "ReaderRecentFiles." + root.path }
    private var favoriteKey: String { "ReaderFavoriteFiles." + root.path }

    var recents: [URL] { files(for: recentKey) }
    var favorites: [URL] {
        files(for: favoriteKey).sorted {
            let comparison = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
            return comparison == .orderedSame ? $0.path < $1.path : comparison == .orderedAscending
        }
    }

    private func files(for key: String) -> [URL] {
        (defaults.stringArray(forKey: key) ?? []).compactMap { path in
            let url = root.appendingPathComponent(path, isDirectory: false).standardizedFileURL
            return relativePath(for: url) == path ? url : nil
        }
    }

    func relativePath(for url: URL) -> String? {
        let path = url.standardizedFileURL.pathComponents
        let prefix = root.pathComponents
        guard path.count > prefix.count, path.starts(with: prefix), ReaderView.isMarkdownFile(url)
        else { return nil }
        return path.dropFirst(prefix.count).joined(separator: "/")
    }

    func record(_ url: URL) {
        guard let path = relativePath(for: url) else { return }
        var values = defaults.stringArray(forKey: recentKey) ?? []
        guard values.first != path else { return }
        values.removeAll { $0 == path }
        values.insert(path, at: 0)
        save(Array(values.prefix(20)), to: recentKey)
    }

    func toggleFavorite(_ url: URL) {
        guard let path = relativePath(for: url) else { return }
        var values = defaults.stringArray(forKey: favoriteKey) ?? []
        if values.contains(path) { values.removeAll { $0 == path } } else { values.append(path) }
        save(values, to: favoriteKey)
    }

    private func save(_ values: [String], to key: String) {
        defaults.set(values, forKey: key)
        if key == favoriteKey {
            NotificationCenter.default.post(
                name: Self.didChange, object: defaults, userInfo: ["root": root])
        }
    }
}
