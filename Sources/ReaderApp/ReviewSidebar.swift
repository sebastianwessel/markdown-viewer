import AppKit
import ReaderRendering

func sidebarString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "Sidebar")
}

func notesUIString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "NotesUI")
}

func workspaceNoteString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "WorkspaceNotes")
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
    private let table = NotesTableView()
    private let scroll = NSScrollView()
    private let emptyTitle = NSTextField(wrappingLabelWithString: "")
    private let guidance = NSTextField(wrappingLabelWithString: "")
    private let empty = NSStackView()
    private let addInHeader = NSButton()
    private let changedInHeader = NSButton()
    private let headerActions = NSStackView()
    private var filesChangedSinceHandoff = false
    private var openCount = 0
    private let addInEmptyState = NSButton()
    private var contextTrailing: NSLayoutConstraint!
    private let details = NSView()
    private let detailText = NSTextView()
    private let editButton = NSButton()
    private let resolveButton = NSButton()
    private let deleteButton = NSButton()
    private let attachButton = NSButton()
    var requestDeletion: ((ReviewNote) -> Void)?
    var attachSelected: (() -> Void)? {
        didSet { if isViewLoaded { updateDetail() } }
    }
    var addDocumentComment: (() -> Void)? {
        didSet { if isViewLoaded { updateGuidance() } }
    }
    var onTabChange: ((Bool) -> Void)?
    var guidedIntent: ReviewIntent? {
        didSet { if isViewLoaded { updateGuidance() } }
    }
    let actions = ReviewActionsView()
    var resolveSelected: (() -> Void)?
    private var notesBottom: NSLayoutConstraint!
    private var actionsBottom: NSLayoutConstraint!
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
    private var revealable: Set<UUID> = []
    private var updatingNotes = false
    private var displayedNote: ReviewNote?
    var selectNote: ((ReviewNote) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(recentsCleared),
            name: WorkspaceFiles.recentsCleared, object: defaults)
        NotificationCenter.default.addObserver(
            self, selector: #selector(workspaceDidChange(_:)),
            name: WorkspaceFiles.didChange, object: defaults)
    }

    required init?(coder: NSCoder) { nil }

    var isComparisonActive = false {
        didSet {
            guard isViewLoaded, oldValue != isComparisonActive else { return }
            updateFooterVisibility()
            updateGuidance()
        }
    }

    private var tableSelection: ReviewNote? {
        guard notes.indices.contains(table.selectedRow) else { return nil }
        return notes[table.selectedRow]
    }

    var isShowingNotes: Bool { tabs?.selectedSegment == Tab.annotations.rawValue }
    var selectedNote: ReviewNote? { isShowingNotes ? tableSelection : nil }
    var selectedNoteAnchor: NSView? {
        guard selectedNote != nil, !editButton.isHiddenOrHasHiddenAncestor else { return nil }
        return editButton
    }

    private var scope: FileScope { FileScope(rawValue: fileScope.indexOfSelectedItem) ?? .all }
    var isShowingChangedFiles: Bool { scope == .changed }

    override func loadView() {
        let root = NSView()
        tabs = NSSegmentedControl(
            labels: [localized("repository.files"), sidebarString("Notes")],
            trackingMode: .selectOne, target: self, action: #selector(chooseTab))
        tabs.selectedSegment = Tab.files.rawValue
        tabs.segmentDistribution = .fillEqually
        tabs.segmentStyle = .rounded
        tabs.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
        table.doubleAction = #selector(edit)
        table.edit = { [weak self] in self?.edit() }
        table.deleteSelection = { [weak self] in self?.delete() }
        table.menuForRow = { [weak self] row in self?.noteMenu(row: row) }
        table.setAccessibilityHelp(notesUIString("Press Return to edit or Delete to remove the selected note."))
        table.allowsEmptySelection = true
        table.setAccessibilityLabel(sidebarString("Notes"))
        table.backgroundColor = .clear
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        emptyTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        emptyTitle.alignment = .center
        emptyTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        guidance.textColor = .secondaryLabelColor
        guidance.alignment = .center
        guidance.font = .systemFont(ofSize: 12)
        guidance.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        empty.orientation = .vertical
        empty.alignment = .centerX
        empty.spacing = 8
        empty.addArrangedSubview(emptyTitle)
        empty.addArrangedSubview(guidance)
        empty.addArrangedSubview(addInEmptyState)
        for button in [addInHeader, addInEmptyState] {
            button.title = reviewString("Add Document Comment…")
            button.setAccessibilityLabel(button.title)
            button.toolTip = button.title
            button.target = self
            button.action = #selector(commentOnDocument)
            button.bezelStyle = .rounded
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.cell?.lineBreakMode = .byTruncatingTail
        }
        addInHeader.isBordered = false
        addInHeader.image = NSImage(systemSymbolName: "plus.bubble", accessibilityDescription: nil)
        addInHeader.imagePosition = .imageOnly
        changedInHeader.isBordered = false
        changedInHeader.image = NSImage(systemSymbolName: "plus.forwardslash.minus", accessibilityDescription: nil)
        changedInHeader.imagePosition = .imageOnly
        changedInHeader.toolTip = workspaceNoteString("Show Changed Files")
        changedInHeader.setAccessibilityLabel(changedInHeader.toolTip)
        changedInHeader.target = self
        changedInHeader.action = #selector(returnToChanges)
        headerActions.spacing = 4
        headerActions.addArrangedSubview(changedInHeader)
        headerActions.addArrangedSubview(addInHeader)
        addInEmptyState.controlSize = .small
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
        deleteButton.bezelStyle = .rounded
        deleteButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        deleteButton.imagePosition = .imageOnly
        deleteButton.target = self
        deleteButton.action = #selector(delete)
        attachButton.bezelStyle = .rounded
        attachButton.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
        attachButton.imagePosition = .imageOnly
        attachButton.target = self
        attachButton.action = #selector(attach)
        attachButton.isEnabled = false
        attachButton.toolTip = reviewString("Attach to Selection")
        attachButton.setAccessibilityLabel(attachButton.toolTip)
        attachButton.setAccessibilityHelp(notesUIString("Select the replacement text, then click the link button."))
        resolveButton.bezelStyle = .rounded
        resolveButton.imagePosition = .imageOnly
        resolveButton.target = self
        resolveButton.action = #selector(resolve)
        let commands = NSStackView(views: [editButton, NSView(), attachButton, resolveButton, deleteButton])
        commands.spacing = 6
        commands.alignment = .centerY
        let separator = NSBox()
        separator.boxType = .separator
        for child in [detailScroll, commands, separator] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            details.addSubview(child)
        }
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: details.topAnchor),
            separator.leadingAnchor.constraint(equalTo: details.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: details.trailingAnchor),
            detailScroll.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 6),
            detailScroll.leadingAnchor.constraint(equalTo: details.leadingAnchor, constant: 8),
            detailScroll.trailingAnchor.constraint(equalTo: details.trailingAnchor, constant: -8),
            commands.topAnchor.constraint(equalTo: detailScroll.bottomAnchor, constant: 6),
            commands.leadingAnchor.constraint(equalTo: details.leadingAnchor, constant: 12),
            commands.trailingAnchor.constraint(equalTo: details.trailingAnchor, constant: -12),
            commands.bottomAnchor.constraint(equalTo: details.bottomAnchor, constant: -12),
            resolveButton.widthAnchor.constraint(equalToConstant: 30),
            deleteButton.widthAnchor.constraint(equalToConstant: 30),
            attachButton.widthAnchor.constraint(equalToConstant: 30),
        ])
        let contentEnd = NSLayoutGuide()
        root.addLayoutGuide(contentEnd)
        for child in [
            tabs!, fileScope, documents, scopeList, favoriteButton, context,
            files.view, scroll, empty, headerActions, details, actions, comparisonFooter.view,
        ] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        contextTrailing = context.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16)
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
            contextTrailing,
            headerActions.trailingAnchor.constraint(equalTo: tabs.trailingAnchor),
            headerActions.centerYAnchor.constraint(equalTo: context.centerYAnchor),
            changedInHeader.widthAnchor.constraint(equalToConstant: 26),
            changedInHeader.heightAnchor.constraint(equalToConstant: 24),
            addInHeader.widthAnchor.constraint(equalToConstant: 26),
            addInHeader.heightAnchor.constraint(equalToConstant: 24),
            emptyTitle.widthAnchor.constraint(equalTo: empty.widthAnchor),
            guidance.widthAnchor.constraint(equalTo: empty.widthAnchor),
            addInEmptyState.widthAnchor.constraint(lessThanOrEqualTo: empty.widthAnchor),
            empty.topAnchor.constraint(equalTo: context.bottomAnchor, constant: 24),
            empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            details.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            details.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            actions.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            actions.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            details.bottomAnchor.constraint(equalTo: actions.topAnchor),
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
        notesBottom = actions.topAnchor.constraint(equalTo: contentEnd.topAnchor)
        actionsBottom = actions.bottomAnchor.constraint(equalTo: contentEnd.topAnchor)
        listToBottom = scroll.bottomAnchor.constraint(equalTo: actions.topAnchor)
        listToDetail = scroll.bottomAnchor.constraint(equalTo: details.topAnchor)
        view = root
        updateFooterVisibility()
        switchTab()
    }

    override func viewWillLayout() {
        super.viewWillLayout()
        updateTabLabels()
        let showTitle = view.bounds.width >= (attachButton.isHidden || resolveButton.isHidden ? 225 : 260)
        let position: NSControl.ImagePosition = showTitle ? .imageLeading : .imageOnly
        if editButton.imagePosition != position { editButton.imagePosition = position }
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

    @objc private func returnToChanges() {
        guard isShowingNotes, !changedInHeader.isHidden, isComparisonActive, changeRoot != nil else { return }
        showChangedFiles()
        onTabChange?(false)
    }

    func showChangedFiles() {
        _ = view
        guard changeRoot != nil else { return }
        tabs.selectedSegment = Tab.files.rawValue
        fileScope.selectItem(at: FileScope.changed.rawValue)
        revealedFolder = nil
        switchTab()
        updateFiles()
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
        onTabChange?(false)
        revealedFolder = nil
        recentOrder = nil
        updateContext()
        if !updateFiles() { revealSelection() }
    }

    @objc private func selectScope(_ sender: NSButton) {
        fileScope.selectItem(at: sender.tag)
        switchScope()
    }

    static func hasRecents(defaults: UserDefaults = .standard) -> Bool {
        defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix(WorkspaceFiles.recentPrefix) }
    }

    /// File → Open Recent → Clear Menu also clears per-folder lists in all open
    /// readers, including lists cached to keep keyboard traversal stable.
    static func clearRecents(defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(WorkspaceFiles.recentPrefix) {
            defaults.removeObject(forKey: key)
        }
        NotificationCenter.default.post(name: WorkspaceFiles.recentsCleared, object: defaults)
    }

    @objc private func recentsCleared() {
        recentOrder = nil
        if isViewLoaded, scope == .recent { updateFiles(forceReload: true) }
    }

    @objc private func workspaceDidChange(_ notification: Notification) {
        guard let workspace, notification.userInfo?["root"] as? URL == workspace.root else { return }
        updateFavorites()
        if scope == .favorites { updateFiles() }
    }

    private func updateContext() {
        updateTabLabels()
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
        _ = view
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
            updateGuidance()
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

    func display(
        _ notes: [ReviewNote], ranges: [UUID: NSRange], reveal: UUID? = nil, revealable: Set<UUID> = []
    ) {
        _ = view
        let previous = tableSelection?.id
        if self.notes != notes || self.ranges != ranges || self.revealable != revealable {
            updatingNotes = true
            self.notes = notes
            openCount = notes.lazy.filter { !$0.resolved }.count
            self.ranges = ranges
            self.revealable = revealable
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
        guard notes.contains(where: { $0.id == id }) else {
            switchTab()
            return
        }
        showNotes()
        selectSilently(id)
        jump()
    }

    /// Keep a reader-initiated selection in sync without taking focus or
    /// scrolling the document back to the beginning of the passage.
    func selectSilently(_ id: UUID) {
        guard let row = notes.firstIndex(where: { $0.id == id }) else { return }
        selectRow(row)
        table.scrollRowToVisible(row)
    }

    func deselectNote() {
        guard isViewLoaded else { return }
        selectRow(nil)
    }

    private func selectRow(_ row: Int?) {
        updatingNotes = true
        if let row {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        updatingNotes = false
        updateDetail()
    }

    func indicateChanges(_ changed: Bool) {
        _ = view
        filesChangedSinceHandoff = changed
        updateTabLabels()
    }

    // One segment returns to the existing tree without rebuilding it. Keep the
    // count readable at minimum sidebar width, even with localized labels.
    private func updateTabLabels() {
        let count = openCount > 99 ? "99+" : String(openCount)
        let notesTitle = sidebarString("Notes") + (openCount == 0 ? "" : " " + count)
        let noteIndex = Tab.annotations.rawValue
        let fileIndex = Tab.files.rawValue
        let showBubble = openCount == 0 || view.bounds.width >= 248
        let bubble = filesChangedSinceHandoff ? "text.bubble.badge" : "text.bubble"
        let folder = isShowingChangedFiles ? "plus.forwardslash.minus" : "folder"
        let countHelp = String(format: workspaceNoteString("Open notes in this file: %ld"), openCount)
        let help =
            filesChangedSinceHandoff ? countHelp + "\n" + sidebarString("Files changed since handoff") : countHelp
        let fileHelp = isShowingChangedFiles ? workspaceNoteString("Show Changed Files") : localized("repository.files")
        if tabs.label(forSegment: noteIndex) != notesTitle { tabs.setLabel(notesTitle, forSegment: noteIndex) }
        if tabs.toolTip(forSegment: fileIndex) != fileHelp {
            tabs.setToolTip(fileHelp, forSegment: fileIndex)
            tabs.setImage(NSImage(systemSymbolName: folder, accessibilityDescription: nil), forSegment: fileIndex)
        }
        if tabs.toolTip(forSegment: noteIndex) != help || (tabs.image(forSegment: noteIndex) != nil) != showBubble {
            tabs.setToolTip(help, forSegment: noteIndex)
            let image = showBubble ? NSImage(systemSymbolName: bubble, accessibilityDescription: nil) : nil
            tabs.setImage(image, forSegment: noteIndex)
        }
    }

    @objc private func chooseTab() {
        switchTab()
        onTabChange?(isShowingNotes)
    }

    func showFiles() {
        _ = view
        tabs.selectedSegment = Tab.files.rawValue
        switchTab()
    }

    func showNotes() {
        _ = view
        tabs.selectedSegment = Tab.annotations.rawValue
        switchTab()
    }

    func enableEditing(_ enabled: Bool) {
        editButton.isEnabled = enabled
        resolveButton.isEnabled = enabled
        if deleteButton.isEnabled != enabled {
            table.enumerateAvailableRowViews { row, _ in
                (row.view(atColumn: 0) as? SidebarSummaryCell)?.deleteButton.isEnabled = enabled
            }
        }
        deleteButton.isEnabled = enabled
        addInHeader.isEnabled = enabled
        addInEmptyState.isEnabled = enabled
    }

    func enableAttaching(_ enabled: Bool) {
        attachButton.isEnabled = enabled
    }

    private func updateGuidance() {
        let hasDocument = activeFile != nil
        addInHeader.isHidden = !isShowingNotes || notes.isEmpty || !hasDocument || addDocumentComment == nil
        // The Files segment already goes straight back to a changed-only tree.
        changedInHeader.isHidden = !isShowingNotes || !isComparisonActive || changeRoot == nil || isShowingChangedFiles
        headerActions.isHidden = changedInHeader.isHidden && addInHeader.isHidden
        contextTrailing.constant =
            headerActions.isHidden ? -16 : (changedInHeader.isHidden || addInHeader.isHidden ? -44 : -74)
        addInEmptyState.isHidden = !hasDocument || addDocumentComment == nil
        let mode = hasDocument ? guidedIntent : nil
        emptyTitle.stringValue = mode?.modeTitle ?? sidebarString("No notes yet.")
        if !hasDocument {
            guidance.stringValue = notesUIString("Open a document in Files to start commenting.")
        } else if let mode {
            guidance.stringValue = mode.example
        } else {
            guidance.stringValue = notesUIString("Select text and choose Comment or press ⇧⌘M.")
        }
    }

    @objc private func switchTab() {
        let filesTab = tabs.selectedSegment == Tab.files.rawValue
        updateContext()
        actions.isHidden = filesTab
        notesBottom.isActive = false
        actionsBottom.isActive = false
        (filesTab ? notesBottom : actionsBottom).isActive = true
        files.view.isHidden = !filesTab
        scroll.isHidden = tabs.selectedSegment != Tab.annotations.rawValue
        empty.isHidden = scroll.isHidden || !notes.isEmpty
        updateGuidance()
        updateDetail()
    }

    private func revision(of note: ReviewNote) -> String? {
        guard let source = note.source else { return nil }
        if source.side == "previous" { return localized("changes.before") }
        guard source.path != nil || source.commit != nil else { return nil }
        return localized("changes.current")
    }

    private func canReveal(_ note: ReviewNote) -> Bool {
        ranges[note.id] != nil || revealable.contains(note.id)
    }

    private func updateDetail() {
        let note = selectedNote
        details.isHidden = note == nil
        listToBottom.isActive = false
        listToDetail.isActive = false
        (note == nil ? listToBottom : listToDetail)?.isActive = true
        let missing = note.map { !$0.isDocument && !$0.resolved && !canReveal($0) } ?? false
        let hideAttach = !missing || attachSelected == nil
        guard note != displayedNote || hideAttach != attachButton.isHidden else { return }
        attachButton.isHidden = hideAttach
        displayedNote = note
        guard let note else {
            detailText.string = ""
            return
        }
        let resolveTitle = reviewString(note.resolved ? "Reopen" : "Resolve")
        resolveButton.isHidden = note.comment.isEmpty
        let deleteTitle = deletionTitle(for: note)
        deleteButton.toolTip = deleteTitle
        deleteButton.setAccessibilityLabel(deleteTitle)
        resolveButton.toolTip = resolveTitle
        resolveButton.setAccessibilityLabel(resolveTitle)
        resolveButton.image = NSImage(
            systemSymbolName: note.resolved ? "arrow.uturn.backward" : "checkmark.circle",
            accessibilityDescription: resolveTitle)
        let text = NSMutableAttributedString()
        if !note.comment.isEmpty {
            text.append(
                NSAttributedString(
                    string: note.comment + (hideAttach ? "\n\n" : "\n"),
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
                    ]))
        }
        let passage = note.isDocument ? reviewString("Whole document") : note.anchor.quote
        let context = [revision(of: note), passage].compactMap { $0 }.joined(separator: " · ")
        let hint = !hideAttach ? "\n" + notesUIString("Select the replacement text, then click the link button.") : ""
        text.append(
            NSAttributedString(
                string: context + hint,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
                ]))
        detailText.textStorage?.setAttributedString(text)
        detailText.scrollToBeginningOfDocument(nil)
        editButton.title = notesUIString(note.comment.isEmpty ? "Comment…" : "Edit…")
        editButton.toolTip = reviewString(note.comment.isEmpty ? "Add Comment…" : "Edit Comment…")
        editButton.setAccessibilityLabel(editButton.toolTip)
    }

    @objc private func commentOnDocument() {
        guard isShowingNotes, activeFile != nil, addInHeader.isEnabled else { return }
        addDocumentComment?()
    }

    @objc private func attach() {
        guard !attachButton.isHidden, attachButton.isEnabled, selectedNote != nil else { return }
        attachSelected?()
    }

    private func deletionTitle(for note: ReviewNote) -> String {
        notesUIString(note.comment.isEmpty ? "Remove Highlight…" : "Delete Comment…")
    }

    @objc private func delete() {
        guard deleteButton.isEnabled, let selectedNote else { return }
        requestDeletion?(selectedNote)
    }

    @objc private func deleteRow(_ sender: NSButton) {
        // Never select or reveal a passage just to delete it. Check the
        // represented identity as well as the row after a reload or reuse.
        let row = table.row(for: sender)
        guard isShowingNotes, !updatingNotes, sender.isEnabled, deleteButton.isEnabled,
            notes.indices.contains(row), sender.identifier?.rawValue == notes[row].id.uuidString
        else { return }
        requestDeletion?(notes[row])
    }

    @objc private func edit() {
        guard editButton.isEnabled, selectedNote != nil else { return }
        editSelected?()
    }

    @objc private func resolve() {
        guard resolveButton.isEnabled, selectedNote?.comment.isEmpty == false else { return }
        resolveSelected?()
    }

    private enum NoteCommand: Int { case jump, edit, resolve, attach, delete }

    private func noteMenu(row: Int) -> NSMenu? {
        guard isShowingNotes, notes.indices.contains(row) else { return nil }
        let note = notes[row]
        // A secondary click targets the row under the pointer without
        // scrolling the document or overwriting its current text selection.
        selectRow(row)
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ command: NoteCommand, _ title: String, _ symbol: String, _ enabled: Bool) {
            let item = menu.addItem(withTitle: title, action: #selector(performNoteCommand(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.tag = command.rawValue
            item.representedObject = note
            item.target = self
            item.isEnabled = enabled
        }
        if canReveal(note) { item(.jump, notesUIString("Show in Document"), "text.magnifyingglass", true) }
        item(.edit, editButton.toolTip ?? editButton.title, "square.and.pencil", editButton.isEnabled)
        if !resolveButton.isHidden {
            item(
                .resolve, reviewString(note.resolved ? "Reopen" : "Resolve"),
                note.resolved ? "arrow.uturn.backward" : "checkmark.circle", resolveButton.isEnabled)
        }
        if !attachButton.isHidden {
            item(.attach, reviewString("Attach to Selection"), "link", attachButton.isEnabled)
        }
        menu.addItem(.separator())
        item(.delete, deleteButton.toolTip ?? reviewString("Delete Annotation"), "trash", deleteButton.isEnabled)
        return menu
    }

    @objc private func performNoteCommand(_ item: NSMenuItem) {
        guard item.isEnabled, let note = item.representedObject as? ReviewNote, selectedNote == note,
            let command = NoteCommand(rawValue: item.tag)
        else { return }
        switch command {
        case .jump: jump()
        case .edit: edit()
        case .resolve: resolve()
        case .attach: attach()
        case .delete: delete()
        }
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
        let available = note.isDocument || canReveal(note)
        let title = comment.isEmpty ? quote : comment
        let kind = comment.isEmpty ? sidebarString("Highlight") : note.intent.reviewTitle
        let location: String
        if note.isDocument {
            location = reviewString("Whole document")
        } else if !available && !note.resolved {
            location = reviewString("Passage unavailable")
        } else {
            location = comment.isEmpty ? note.source?.heading ?? "" : quote
        }
        let state = note.resolved ? sidebarString("Resolved") : kind
        let revision = revision(of: note)
        let detail = [revision, state, location].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let symbol: String
        if note.resolved {
            symbol = "checkmark.circle"
        } else if !available {
            symbol = "exclamationmark.triangle"
        } else if comment.isEmpty {
            symbol = "highlighter"
        } else {
            symbol = note.intent.modeSymbol
        }
        cell.configure(
            title: title, detail: detail, symbol: symbol,
            help: [revision, note.comment, quote].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"))
        let button = cell.deleteButton
        button.target = self
        button.action = #selector(deleteRow(_:))
        button.identifier = NSUserInterfaceItemIdentifier(note.id.uuidString)
        button.isEnabled = deleteButton.isEnabled
        let deletion = deletionTitle(for: note)
        button.toolTip = deletion
        button.setAccessibilityLabel(deletion + ", " + title.prefix(80))
        button.setAccessibilityHelp(detail)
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
private final class NotesTableView: NSTableView {
    var edit: (() -> Void)?
    var deleteSelection: (() -> Void)?
    var menuForRow: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        return menuForRow?(index)
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 36, 76: if !event.isARepeat { edit?() }
        case 51, 117: if !event.isARepeat { deleteSelection?() }
        default: super.keyDown(with: event)
        }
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
    let deleteButton = NSButton()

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
        deleteButton.isBordered = false
        deleteButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        deleteButton.imagePosition = .imageOnly
        deleteButton.contentTintColor = .secondaryLabelColor
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(deleteButton)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            labels.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            labels.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -4),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor),
            deleteButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            deleteButton.widthAnchor.constraint(equalToConstant: 26),
            deleteButton.heightAnchor.constraint(equalTo: deleteButton.widthAnchor),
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
    static let recentsCleared = Notification.Name("ReaderWorkspaceRecentsCleared")
    static let recentPrefix = "ReaderRecentFiles."
    let root: URL
    let defaults: UserDefaults

    private var recentKey: String { Self.recentPrefix + root.path }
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
