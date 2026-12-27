import AppKit
import ReaderRendering

func sidebarString(_ key: String) -> String {
    localized(key, table: "Sidebar")
}

func notesUIString(_ key: String) -> String {
    localized(key, table: "NotesUI")
}

func workspaceNoteString(_ key: String) -> String {
    localized(key, table: "WorkspaceNotes")
}

enum ReaderOpenDestination: Int { case tab, window }

/// Measure the translated title once when the command changes. Resizing the
/// inspector can then update the same native control without moving focus.
@MainActor
private final class NoteCommandButton: NSButton {
    private(set) var iconWidth: CGFloat = 0
    private(set) var titleExtra: CGFloat = 0

    func configure(_ label: String, symbol: String, help: String? = nil) {
        guard title != label || image == nil else { return }
        title = label
        toolTip = help ?? label
        setAccessibilityLabel(toolTip)
        bezelStyle = .rounded
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        imagePosition = .imageOnly
        iconWidth = intrinsicContentSize.width
        imagePosition = .imageLeading
        titleExtra = intrinsicContentSize.width - iconWidth
    }
}

@MainActor
final class ReviewSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum FileScope: Int { case all, changed, recent, favorites }

    private let files = RepoFilesSidebar()
    var fileList: NSOutlineView { files.keyboardTarget }
    let comparisonFooter = ComparisonFooter()
    var repositoryNavigation: RepositoryNavigation { files.repositoryNavigation }
    let locations = WorkspaceLocations()
    let notesView: NSView = NSView()
    private let noteContext = NSTextField(labelWithString: "")
    var onShowNotes: (() -> Void)?
    var onNotesUpdate: ((Int, Bool) -> Void)? {
        didSet { onNotesUpdate?(openCount, filesChangedSinceHandoff) }
    }
    private(set) var isShowingNotes = false
    private let defaults: UserDefaults
    private var repositoryRoot: URL?
    private var activeFile: URL?
    private var revealedFolder: URL?
    var onOpenFile: ((URL) -> Void)?
    var onPreviewDiagram: ((URL) -> Void)?
    var onOpenSeparately: ((URL, ReaderOpenDestination) -> Void)?
    var onProposeFile: ((URL) -> Void)?
    var onRenameFile: ((URL) -> Void)?
    var onTrashFile: ((URL) -> Void)?
    var onNewDocument: ((URL) -> Void)? {
        didSet { newDocumentButton.isEnabled = onNewDocument != nil }
    }
    private let fileScope = NSPopUpButton(frame: .zero, pullsDown: false)
    private let favoriteButton = ReaderActionButton()
    private let newDocumentButton = ReaderActionButton()
    // Keep Filter and New in place when the optional document action appears.
    private lazy var folderBeforeFilter = locations.menu.trailingAnchor.constraint(
        equalTo: fileScope.leadingAnchor, constant: -8)
    private lazy var folderBeforeFavorite = locations.menu.trailingAnchor.constraint(
        equalTo: favoriteButton.leadingAnchor, constant: -8)
    private let checkButton = NSButton()
    private var integrityIndicator: IntegrityIndicator?

    func bindIntegrity(_ scope: KnowledgeIntegritySession?, owner: ReaderWindow, item: NSSplitViewItem) {
        guard integrityIndicator?.session !== scope else { return }
        integrityIndicator?.detach()
        integrityIndicator = scope.map {
            IntegrityIndicator(session: $0, owner: owner, item: item, button: checkButton)
        }
    }
    private let findButton = NSButton()
    var findFolder: (() -> Void)? {
        didSet { if isViewLoaded { updateContext() } }
    }
    @objc private func beginFolderFind() { findFolder?() }
    var checkFolder: (() -> Void)? {
        didSet { if isViewLoaded { updateContext() } }
    }

    @objc private func beginFolderReview() { checkFolder?() }
    private static let newDocumentSymbol = "doc.badge.plus"
    private var workspace: WorkspaceFiles?
    // Keep an arrow-key traversal stable while recording the actual open order.
    private var recentOrder: [URL]?
    private var changeRoot: URL?
    private var changes: [String: GitChange.Status]?
    private var allChanges: [String: GitChange.Status] = [:]
    private var changeStatus: String?
    private let table = NotesTableView()
    private let scroll = NSScrollView()
    private let emptyTitle = NSTextField(wrappingLabelWithString: "")
    private let guidance = NSTextField(wrappingLabelWithString: "")
    private let empty = NSStackView()
    private let addInHeader = ReaderActionButton()
    private var filesChangedSinceHandoff = false
    private var openCount = 0
    private let addInEmptyState = NSButton()
    private let details = NSView()
    private let detailScroll = NSScrollView()
    private lazy var collapsedDetail = detailScroll.heightAnchor.constraint(equalToConstant: 0)
    private lazy var expandedDetail = details.heightAnchor.constraint(
        greaterThanOrEqualTo: notesView.heightAnchor, multiplier: 0.30)
    private lazy var fitNoteList = scroll.heightAnchor.constraint(equalToConstant: 0)
    private let detailText = NSTextView()
    private let editButton = NoteCommandButton()
    private let resolveButton = NoteCommandButton()
    private var canEditNotes = true
    private let attachButton = NoteCommandButton()
    private lazy var noteCommands = NSStackView(views: [editButton, attachButton, resolveButton])
    var requestDeletion: ((ReviewNote) -> Void)?
    var attachSelected: (() -> Void)? {
        didSet { if isViewLoaded { updateDetail() } }
    }
    var addDocumentComment: (() -> Void)? {
        didSet { if isViewLoaded { updateGuidance() } }
    }
    var onScopeChange: (() -> Void)?
    var guidedIntent: ReviewIntent? {
        didSet { if isViewLoaded { updateGuidance() } }
    }
    let actions = ReviewActionsView()
    var resolveSelected: (() -> Void)?
    private var contentToBottom: NSLayoutConstraint!
    private var contentToFooter: NSLayoutConstraint!
    private var listToBottom: NSLayoutConstraint!
    private var listToDetail: NSLayoutConstraint!
    var editSelected: (() -> Void)?
    private var notes: [ReviewNote] = []
    private var ranges: [UUID: NSRange] = [:]
    private var revealable: Set<UUID> = []
    private var updatingNotes = false
    private var displayedNote: ReviewNote?
    var selectNote: ((ReviewNote) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(nibName: nil, bundle: nil)
        repositoryNavigation.defaults = defaults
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
            if isComparisonActive {
                // Inserting the comparison pickers shortens the file viewport.
                // Reveal the selection once after layout, never on a background refresh.
                view.layoutSubtreeIfNeeded()
                files.revealSelectedRow()
            }
            updateGuidance()
        }
    }

    private var tableSelection: ReviewNote? {
        guard notes.indices.contains(table.selectedRow) else { return nil }
        return notes[table.selectedRow]
    }

    var selectedNote: ReviewNote? { isShowingNotes ? tableSelection : nil }
    var selectedNoteAnchor: NSView? {
        guard selectedNote != nil, !editButton.isHiddenOrHasHiddenAncestor else { return nil }
        return editButton
    }

    private var scope: FileScope { FileScope(rawValue: fileScope.indexOfSelectedItem) ?? .all }
    var isShowingChangedFiles: Bool { scope == .changed }

    override func loadView() {
        let root = NSView()
        addChild(files)
        addChild(comparisonFooter)
        files.onOpenFile = { [weak self] url in self?.onOpenFile?(url) }
        files.onPreviewDiagram = { [weak self] url in self?.onPreviewDiagram?(url) }
        files.onSelectFolder = { [weak self] url in
            // A background status update must not redirect New Document to
            // the open file's parent while a different folder is selected.
            self?.revealedFolder = self?.scope == .all ? url : nil
        }
        files.onFilesExpanded = { [weak self] in self?.revealSelection(preservingCollapse: true) }
        files.fileMenu = { [weak self] url, isFolder in self?.fileMenu(for: url, isFolder: isFolder) }
        files.fileCommand = { [weak self] command, url in self?.perform(command, on: url) == true }
        for (title, symbol) in [
            ("All files", "list.bullet"), ("Changed files", "plus.forwardslash.minus"),
            ("Recents", "clock"), ("Favorites", "star"),
        ] {
            fileScope.addItem(withTitle: sidebarString(title))
            fileScope.lastItem?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        fileScope.identifier = .init("fileScope")
        fileScope.imagePosition = .imageOnly
        fileScope.item(at: FileScope.changed.rawValue)?.isHidden = true
        fileScope.target = self
        fileScope.action = #selector(switchScope)
        fileScope.isBordered = false
        fileScope.cell?.lineBreakMode = .byTruncatingTail
        fileScope.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fileScope.setAccessibilityLabel(sidebarString("Show files"))
        for button in [favoriteButton, newDocumentButton] {
            button.target = self
        }
        favoriteButton.identifier = .init("favoriteDocument")
        favoriteButton.setButtonType(.pushOnPushOff)
        favoriteButton.action = #selector(toggleFavorite(_:))
        let newTitle = writingString("newDocument")
        newDocumentButton.identifier = .init("newDocument")
        ReaderChrome.configureAction(newDocumentButton, title: newTitle, symbol: Self.newDocumentSymbol)
        newDocumentButton.toolTip = newTitle + " (⌘N)"
        newDocumentButton.isEnabled = onNewDocument != nil
        newDocumentButton.action = #selector(createDocument(_:))
        noteContext.font = .systemFont(ofSize: 12, weight: .semibold)
        noteContext.textColor = .secondaryLabelColor
        noteContext.lineBreakMode = .byTruncatingMiddle
        noteContext.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configureFileLayout(root)
        updateFavorites()
        configureNotes()
        view = root
        updateFooterVisibility()
        updateContext()
        updateGuidance()
        updateDetail()
    }

    private func configureNotes() {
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
        scroll.autohidesScrollers = true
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
        ReaderChrome.configureAction(addInHeader, title: addInHeader.title, symbol: "plus.bubble")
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
        editButton.target = self
        editButton.action = #selector(edit)
        attachButton.configure(reviewString("Attach to Selection"), symbol: "link")
        attachButton.target = self
        attachButton.action = #selector(attach)
        attachButton.isEnabled = false
        attachButton.setAccessibilityHelp(notesUIString("Select the replacement text, then click the link button."))
        resolveButton.target = self
        resolveButton.action = #selector(resolve)
        // Deletion belongs to the individual row, its menu and the Delete key.
        // Keep the detail pane for reading, editing and resolving the selection.
        let commands = noteCommands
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
            commands.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 8),
            detailScroll.topAnchor.constraint(equalTo: commands.bottomAnchor, constant: 8),
            detailScroll.leadingAnchor.constraint(equalTo: details.leadingAnchor, constant: 8),
            detailScroll.trailingAnchor.constraint(equalTo: details.trailingAnchor, constant: -8),
            commands.leadingAnchor.constraint(equalTo: details.leadingAnchor, constant: ReaderChrome.inset),
            commands.trailingAnchor.constraint(
                lessThanOrEqualTo: details.trailingAnchor, constant: -ReaderChrome.inset),
            detailScroll.bottomAnchor.constraint(equalTo: details.bottomAnchor, constant: -8),
        ])
        for child in [noteContext, addInHeader, scroll, empty, details, actions] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            notesView.addSubview(child)
        }
        // A short list puts the actions immediately below the last note. With
        // more notes, keep the actions visible and scroll the list above them.
        fitNoteList.priority = .defaultLow
        let fillDetails = details.bottomAnchor.constraint(equalTo: actions.topAnchor)
        fillDetails.priority = .fittingSizeCompression
        NSLayoutConstraint.activate([
            addInHeader.trailingAnchor.constraint(equalTo: notesView.trailingAnchor, constant: -ReaderChrome.inset),
            addInHeader.topAnchor.constraint(equalTo: notesView.topAnchor, constant: 4),
            addInHeader.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            addInHeader.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            noteContext.leadingAnchor.constraint(equalTo: notesView.leadingAnchor, constant: ReaderChrome.inset),
            noteContext.trailingAnchor.constraint(equalTo: addInHeader.leadingAnchor, constant: -4),
            noteContext.centerYAnchor.constraint(equalTo: addInHeader.centerYAnchor),
            scroll.topAnchor.constraint(equalTo: addInHeader.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: notesView.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: notesView.trailingAnchor),
            emptyTitle.widthAnchor.constraint(equalTo: empty.widthAnchor),
            guidance.widthAnchor.constraint(equalTo: empty.widthAnchor),
            addInEmptyState.widthAnchor.constraint(lessThanOrEqualTo: empty.widthAnchor),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 12),
            empty.leadingAnchor.constraint(equalTo: notesView.leadingAnchor, constant: 12),
            empty.trailingAnchor.constraint(equalTo: notesView.trailingAnchor, constant: -12),
            details.leadingAnchor.constraint(equalTo: notesView.leadingAnchor),
            details.trailingAnchor.constraint(equalTo: notesView.trailingAnchor),
            expandedDetail,
            fillDetails,
            details.bottomAnchor.constraint(lessThanOrEqualTo: actions.topAnchor),
            actions.leadingAnchor.constraint(equalTo: notesView.leadingAnchor),
            actions.trailingAnchor.constraint(equalTo: notesView.trailingAnchor),
            actions.bottomAnchor.constraint(equalTo: notesView.bottomAnchor),
        ])
        listToBottom = scroll.bottomAnchor.constraint(equalTo: actions.topAnchor)
        listToDetail = scroll.bottomAnchor.constraint(equalTo: details.topAnchor)
        notesView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateNoteButtons),
            name: NSView.frameDidChangeNotification, object: notesView)
    }

    @objc private func updateNoteButtons() {
        let buttons = [editButton, attachButton, resolveButton].filter { !$0.isHidden }
        // Reserve room for every icon before measuring complete labels.
        let padding = 2 * ReaderChrome.inset + CGFloat(max(0, buttons.count - 1)) * noteCommands.spacing
        var space = notesView.bounds.width - padding - buttons.reduce(0) { $0 + $1.iconWidth }
        for button in buttons {
            let showTitle = space >= button.titleExtra
            let position: NSControl.ImagePosition = showTitle ? .imageLeading : .imageOnly
            if button.imagePosition != position { button.imagePosition = position }
            if showTitle { space -= button.titleExtra }
        }
    }

    private func configureFileLayout(_ root: NSView) {
        let folder = locations.menu
        let places = locations.places
        let footer = comparisonFooter.view
        checkButton.identifier = .init("checkFolder")
        checkButton.title = knowledgeString("check")
        checkButton.image = NSImage(systemSymbolName: "doc.text.magnifyingglass", accessibilityDescription: nil)
        checkButton.toolTip = knowledgeString("purpose")
        checkButton.setAccessibilityHelp(checkButton.toolTip)
        checkButton.imagePosition = .imageLeading
        checkButton.bezelStyle = .rounded
        checkButton.cell?.lineBreakMode = .byTruncatingTail
        checkButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        checkButton.target = self
        checkButton.action = #selector(beginFolderReview)
        findButton.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: flowString("find"))
        findButton.title = ""
        findButton.bezelStyle = .rounded
        findButton.imagePosition = .imageOnly
        findButton.toolTip = flowString("find") + " (⇧⌘F)"
        findButton.setAccessibilityLabel(flowString("find"))
        findButton.target = self
        findButton.action = #selector(beginFolderFind)
        let actions = NSStackView(views: [checkButton, findButton])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.detachesHiddenViews = true
        for child in [actions, fileScope, favoriteButton, newDocumentButton, folder, places, files.view, footer]
            as [NSView]
        {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        let folderTop = folder.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 6)
        folderTop.priority = .defaultHigh
        NSLayoutConstraint.activate([
            folder.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            folderTop,
            folder.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            fileScope.centerYAnchor.constraint(equalTo: folder.centerYAnchor),
            // The pop-up cell extends past its alignment rect on both sides.
            fileScope.widthAnchor.constraint(equalToConstant: 32),
            fileScope.trailingAnchor.constraint(equalTo: newDocumentButton.leadingAnchor, constant: -8),
            favoriteButton.centerYAnchor.constraint(equalTo: folder.centerYAnchor),
            favoriteButton.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            favoriteButton.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            favoriteButton.trailingAnchor.constraint(equalTo: fileScope.leadingAnchor, constant: -8),
            newDocumentButton.centerYAnchor.constraint(equalTo: folder.centerYAnchor),
            newDocumentButton.widthAnchor.constraint(equalTo: favoriteButton.widthAnchor),
            newDocumentButton.heightAnchor.constraint(equalTo: favoriteButton.heightAnchor),
            newDocumentButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            places.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            places.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            places.topAnchor.constraint(equalTo: folder.topAnchor, constant: 4),
            actions.topAnchor.constraint(equalTo: folder.bottomAnchor, constant: 6),
            actions.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            actions.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            findButton.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
            files.view.topAnchor.constraint(equalTo: actions.bottomAnchor, constant: 6),
            files.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            files.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        contentToBottom = files.view.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        contentToFooter = files.view.bottomAnchor.constraint(equalTo: footer.topAnchor)
    }

    private func updateFooterVisibility() {
        // Keep the comparison target reachable even when inspecting notes.
        contentToBottom.isActive = false
        contentToFooter.isActive = false
        comparisonFooter.view.isHidden = !isComparisonActive
        (isComparisonActive ? contentToFooter : contentToBottom)?.isActive = true
    }

    func leaveChangedFiles() {
        guard isShowingChangedFiles else { return }
        fileScope.selectItem(at: FileScope.all.rawValue)
        revealedFolder = nil
        updateContext()
        updateFiles()
    }

    func showChangedFiles() {
        _ = view
        guard changeRoot != nil else { return }
        fileScope.selectItem(at: FileScope.changed.rawValue)
        revealedFolder = nil
        updateContext()
        updateFiles()
    }

    /// Overlay the visible revision without changing repository status or membership in Changed Files.
    func setHistoricalFile(_ url: URL?) {
        files.setHistoricalFile(url)
    }

    func setChangedFiles(
        _ files: [(url: URL, status: GitChange.Status)]?, root: URL? = nil, other: [String: GitChange.Status] = [:],
        showChanges: Bool = false, loading: Bool = false
    ) {
        _ = view
        changeRoot = root
        changes = files.map {
            Dictionary(
                $0.map { ($0.url.standardizedFileURL.path, $0.status) },
                uniquingKeysWith: { _, latest in latest })
        }
        allChanges = other.merging(changes ?? [:]) { _, markdown in markdown }
        changeStatus =
            loading
            ? localized("comparison.loading")
            : files == nil && root != nil ? localized("comparison.unavailable") : nil
        let canShowChanges = root != nil || files != nil
        fileScope.item(at: FileScope.changed.rawValue)?.isHidden = !canShowChanges
        if !canShowChanges && isShowingChangedFiles {
            fileScope.selectItem(at: FileScope.all.rawValue)
        } else if canShowChanges && showChanges {
            fileScope.selectItem(at: FileScope.changed.rawValue)
            revealedFolder = nil
        }
        updateContext()
        if !updateFiles(preservingCollapse: !showChanges), showChanges { revealSelection() }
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
            updateContext()
        }
        updateFiles()
    }

    @objc private func switchScope() {
        onScopeChange?()
        revealedFolder = nil
        recentOrder = nil
        updateContext()
        if !updateFiles() { revealSelection() }
    }

    @objc private func recentsCleared() {
        repositoryNavigation.clearRecentPull()
        recentOrder = nil
        if isViewLoaded, scope == .recent { updateFiles(reloadShortcuts: true) }
    }

    @objc private func workspaceDidChange(_ notification: Notification) {
        guard let workspace, notification.userInfo?["root"] as? URL == workspace.root else { return }
        updateFavorites()
        if scope == .favorites { updateFiles() }
    }

    private func updateContext() {
        let folder = (isShowingChangedFiles ? changeRoot : nil) ?? repositoryRoot
        checkButton.isHidden = folder == nil || checkFolder == nil
        findButton.isHidden = folder == nil || findFolder == nil
        files.view.isHidden = folder == nil
        fileScope.isHidden = folder == nil
        newDocumentButton.isHidden = repositoryRoot == nil
        if let folder { locations.display(folder) }
        let count = changeStatus == nil ? changes?.count : nil
        let title = sidebarString("Changed files")
        let detail = count.map { title + " (\($0))" } ?? title
        fileScope.item(at: FileScope.changed.rawValue)?.toolTip = changeStatus ?? detail
        fileScope.contentTintColor = scope == .all ? nil : .controlAccentColor
        let current = isShowingChangedFiles ? changeStatus ?? detail : fileScope.selectedItem?.title
        fileScope.toolTip = current
        fileScope.setAccessibilityHelp(current)
    }

    private func updateFavorites() {
        let favorites = workspace?.favorites ?? []
        files.setFavorites(favorites)
        let marked = favorites.contains { $0.path == activeFile?.path }
        favoriteButton.state = marked ? .on : .off
        let canFavorite = activeFile.flatMap { workspace?.relativePath(for: $0) } != nil
        favoriteButton.isEnabled = canFavorite
        favoriteButton.isHidden = !canFavorite
        let inactive = canFavorite ? folderBeforeFilter : folderBeforeFavorite
        let active = canFavorite ? folderBeforeFavorite : folderBeforeFilter
        inactive.isActive = false
        active.isActive = true
        let title = sidebarString(marked ? "Remove from Favorites" : "Add to Favorites")
        ReaderChrome.configureAction(favoriteButton, title: title, symbol: marked ? "star.fill" : "star")
        favoriteButton.toolTip = [title, activeFile?.lastPathComponent].compactMap { $0 }.joined(
            separator: "\n")
        favoriteButton.setAccessibilityLabel(title)
        favoriteButton.setAccessibilityHelp(activeFile?.lastPathComponent)
    }

    var draftDirectory: URL? {
        guard let root = repositoryRoot else { return nil }
        if let folder = files.selectedFolder ?? revealedFolder, isProjectFolder(folder) { return folder }
        if let file = activeFile, workspace?.relativePath(for: file) != nil, ReaderWindow.isReadableOriginal(file) {
            let folder = file.deletingLastPathComponent()
            if isProjectFolder(folder) { return folder }
        }
        return isProjectFolder(root) ? root : nil
    }

    // Changed files can contain virtual folders, or paths outside a nested workspace.
    private func isProjectFolder(_ url: URL) -> Bool {
        // A directory listing can retain resource values past a move.
        var url = url
        url.removeAllCachedResourceValues()
        guard let root = repositoryRoot, url.isFileURL, url.pathComponents.starts(with: root.pathComponents),
            url.resolvingSymlinksInPath().path == url.path,
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        else { return false }
        return values.isDirectory == true && values.isPackage != true
    }

    @objc private func createDocument(_ sender: Any) {
        if let item = sender as? NSMenuItem {
            guard let folder = item.representedObject as? URL, isProjectFolder(folder) else { return }
            onNewDocument?(folder)
        } else if let folder = draftDirectory {
            onNewDocument?(folder)
        }
    }

    private func hasLocalFile(_ url: URL) -> Bool {
        guard url.isFileURL, ReaderView.isMarkdownFile(url),
            workspace?.relativePath(for: url) != nil || (isShowingChangedFiles && changes?[url.path] != nil)
        else { return false }
        return ReaderWindow.isReadableOriginal(url)
    }

    private func hasProjectFile(_ url: URL) -> Bool {
        guard url.isFileURL, let root = repositoryRoot,
            url.pathComponents.starts(with: root.pathComponents)
        else { return false }
        return ReaderWindow.isReadableOriginal(url)
    }

    private func canMoveFile(_ url: URL) -> Bool {
        workspace?.relativePath(for: url) != nil
            && FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path)
    }

    private func fileMenu(for url: URL, isFolder: Bool) -> NSMenu? {
        let menu = NSMenu()
        @discardableResult
        func add(_ title: String, _ symbol: String, _ action: Selector, tag: Int = 0) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.representedObject = url
            item.target = self
            item.tag = tag
            return item
        }
        func command(
            _ action: SidebarFileCommand, _ title: String, _ symbol: String,
            key: String = "", modifiers: NSEvent.ModifierFlags = []
        ) {
            let item = add(title, symbol, #selector(performFileCommand(_:)), tag: action.rawValue)
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = modifiers
        }
        func addLocationCommands() {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            command(.reveal, localized("Show in Finder"), "folder")
            command(
                .copyPath, localized("copyPath", table: "Files"), "doc.on.doc", key: "c",
                modifiers: [.option, .command])
        }
        func addNewDocument(in folder: URL) {
            guard onNewDocument != nil else { return }
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            let item = add(writingString("newDocument"), Self.newDocumentSymbol, #selector(createDocument(_:)))
            item.representedObject = folder
            // On a file, New creates a sibling even when a different
            // folder is selected. Name that destination at the action.
            if !isFolder { item.subtitle = folder.lastPathComponent }
            item.toolTip = folder.path
        }
        if isFolder {
            guard isProjectFolder(url) else { return nil }
            addNewDocument(in: url)
            addLocationCommands()
            return menu
        }
        let local = hasLocalFile(url)
        if ReaderMedia.isMermaidFile(url), hasProjectFile(url), onPreviewDiagram != nil {
            add(sidebarString("previewDiagram"), "eye", #selector(previewDiagram(_:)))
        }
        if local, onOpenSeparately != nil {
            add(
                sidebarString("Open in New Tab"), "plus.square.on.square", #selector(openSeparately(_:)),
                tag: ReaderOpenDestination.tab.rawValue)
            add(
                sidebarString("Open in New Window"), "macwindow", #selector(openSeparately(_:)),
                tag: ReaderOpenDestination.window.rawValue)
        }
        if let workspace, workspace.relativePath(for: url) != nil {
            let marked = workspace.favorites.contains { $0.path == url.path }
            add(
                sidebarString(marked ? "Remove from Favorites" : "Add to Favorites"),
                marked ? "star.slash" : "star", #selector(toggleFavorite(_:)))
        }
        let movable = local && canMoveFile(url)
        if local || (!ReaderView.isMarkdownFile(url) && hasProjectFile(url)) {
            addLocationCommands()
            if movable, onRenameFile != nil {
                command(.rename, localized("rename", table: "Files"), "pencil", key: "\r")
            }
        }
        if local, workspace?.relativePath(for: url) != nil, ReaderDistribution.current.supportsExternalTools,
            repositoryNavigation.canPropose(url), onProposeFile != nil
        {
            menu.addItem(.separator())
            add(FileProposal.title, "arrow.triangle.pull", #selector(proposeFile(_:)))
        }
        let folder = url.deletingLastPathComponent()
        if local, onNewDocument != nil, isProjectFolder(folder) { addNewDocument(in: folder) }
        if movable, onTrashFile != nil {
            menu.addItem(.separator())
            command(.trash, localized("trash", table: "Files"), "trash", key: "\u{8}", modifiers: .command)
        }
        return menu.numberOfItems == 0 ? nil : menu
    }

    @objc private func previewDiagram(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL, ReaderMedia.isMermaidFile(url), hasProjectFile(url) else {
            return
        }
        onPreviewDiagram?(url)
    }

    @objc private func proposeFile(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL, hasLocalFile(url), repositoryNavigation.canPropose(url),
            workspace?.relativePath(for: url) != nil
        else { return }
        onProposeFile?(url)
    }

    @objc private func performFileCommand(_ item: NSMenuItem) {
        guard let command = SidebarFileCommand(rawValue: item.tag), let url = item.representedObject as? URL else {
            return
        }
        perform(command, on: url)
    }

    @discardableResult
    private func perform(_ command: SidebarFileCommand, on url: URL) -> Bool {
        guard view.window?.attachedSheet == nil else { return false }
        switch command {
        case .rename, .trash:
            guard let callback = command == .rename ? onRenameFile : onTrashFile,
                hasLocalFile(url), canMoveFile(url)
            else { return false }
            callback(url)
        case .copyPath, .reveal:
            if url.hasDirectoryPath {
                guard isProjectFolder(url) else { return false }
            } else {
                guard ReaderView.isMarkdownFile(url) ? hasLocalFile(url) : hasProjectFile(url) else { return false }
            }
            if command == .reveal {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
        }
        return true
    }

    @objc private func openSeparately(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, hasLocalFile(url),
            let destination = ReaderOpenDestination(rawValue: sender.tag)
        else { return }
        onOpenSeparately?(url, destination)
    }

    @objc private func toggleFavorite(_ sender: Any) {
        let target = (sender as? NSMenuItem)?.representedObject as? URL ?? activeFile
        if let target { workspace?.toggleFavorite(target) }
    }

    func refreshFiles() {
        updateFiles(reloadShortcuts: true, preservingCollapse: true)
        files.relist(revealing: revealedFolder == nil ? activeFile : nil, inspecting: true)
    }

    /// Folders can change while another app is in front.
    func relistFiles() {
        guard isViewLoaded else { return }
        files.relist(revealing: revealedFolder == nil ? activeFile : nil)
    }

    /// Saving over a listed file leaves the list as it is.
    func fileSaved(at url: URL) {
        if !files.isListed(url) { refreshFiles() }
    }

    func fileMoved(from source: URL, to destination: URL?) {
        guard let workspace, workspace.relativePath(for: source) != nil else { return }
        workspace.fileMoved(from: source, to: destination)
        let target = destination.flatMap { workspace.relativePath(for: $0) == nil ? nil : $0 }
        if activeFile?.path == source.path { setActiveFile(target) }
        // Preserve the sequence frozen for arrow-key navigation in Recents.
        if let order = recentOrder, order.contains(where: { $0.path == source.path }) {
            recentOrder = order.compactMap { url in
                if url.path == source.path { return target }
                return url.path == target?.path ? nil : url
            }
        }
        updateFavorites()
        refreshFiles()
    }

    @discardableResult
    private func updateFiles(reloadShortcuts: Bool = false, preservingCollapse: Bool = false) -> Bool {
        let changedOnly = isShowingChangedFiles
        guard let root = (changedOnly ? changeRoot : nil) ?? repositoryRoot else { return false }
        if let workspace, scope == .recent || scope == .favorites {
            let recent = scope == .recent
            if recent, recentOrder == nil { recentOrder = workspace.recents }
            files.showShortcuts(
                recent ? recentOrder ?? [] : workspace.favorites, in: root,
                changes: changes ?? [:], title: sidebarString(recent ? "Recents" : "Favorites"),
                emptyText: sidebarString(recent ? "No recent files." : "Star a document to keep it here."),
                forceReload: reloadShortcuts)
            revealSelection(preservingCollapse: preservingCollapse)
            return true
        }
        if files.setRoot(
            root, changes: changedOnly ? (changes ?? [:]) : allChanges, changedOnly: changedOnly,
            status: changeStatus)
        {
            revealSelection(preservingCollapse: preservingCollapse)
            return true
        }
        return false
    }

    private func revealSelection(preservingCollapse: Bool = false) {
        if let revealedFolder {
            files.reveal(
                revealedFolder, target: preservingCollapse ? .folder : .expandFolder,
                preservingCollapse: preservingCollapse)
        } else if let activeFile {
            files.reveal(activeFile, preservingCollapse: preservingCollapse)
        }
    }

    private func setActiveFile(_ url: URL?) {
        activeFile = url
        noteContext.stringValue = url?.lastPathComponent ?? ""
        noteContext.toolTip = url?.path
        noteContext.setAccessibilityHelp(url?.path)
    }

    func revealFile(_ url: URL) {
        _ = view
        let changed = activeFile?.path != url.path
        setActiveFile(url)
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
        fileScope.selectItem(at: FileScope.all.rawValue)
        revealedFolder = url
        updateContext()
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
            let count = notes.lazy.filter { !$0.resolved }.count
            if count != openCount {
                openCount = count
                onNotesUpdate?(openCount, filesChangedSinceHandoff)
            }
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
        updateGuidance()
        updateDetail()
        if let id = reveal { revealNote(id) }
    }

    func revealNote(_ id: UUID) {
        guard notes.contains(where: { $0.id == id }) else { return }
        showNotes()
        selectSilently(id)
        jump()
    }

    /// Keep a reader-initiated selection in sync without taking focus or
    /// scrolling the document back to the beginning of the passage.
    func selectSilently(_ id: UUID) {
        guard let row = notes.firstIndex(where: { $0.id == id }) else { return }
        selectRow(row)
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
        showSelection()
    }

    private func showSelection() {
        updateDetail()
        guard selectedNote != nil else { return }
        // Opening the detail pane shrinks the list. Scroll once the actual
        // viewport is known, including for a click on the last visible row.
        notesView.layoutSubtreeIfNeeded()
        table.scrollRowToVisible(table.selectedRow)
    }

    func indicateChanges(_ changed: Bool) {
        _ = view
        guard filesChangedSinceHandoff != changed else { return }
        filesChangedSinceHandoff = changed
        onNotesUpdate?(openCount, changed)
    }

    func showNotes() {
        _ = view
        if let onShowNotes { onShowNotes() } else { setNotesVisible(true) }
    }

    /// The inspector owns presentation. Preserve the row selection across tabs,
    /// but never let a menu command act on a hidden annotation.
    func setNotesVisible(_ visible: Bool) {
        _ = view
        guard isShowingNotes != visible else { return }
        isShowingNotes = visible
        updateDetail()
    }

    func enableEditing(_ enabled: Bool) {
        editButton.isEnabled = enabled
        resolveButton.isEnabled = enabled
        if canEditNotes != enabled {
            canEditNotes = enabled
            table.enumerateAvailableRowViews { row, _ in
                (row.view(atColumn: 0) as? SidebarSummaryCell)?.deleteButton.isEnabled = enabled
            }
        }
        addInHeader.isEnabled = enabled
        addInEmptyState.isEnabled = enabled
    }

    func enableAttaching(_ enabled: Bool) {
        attachButton.isEnabled = enabled
    }

    private func updateGuidance() {
        let hasDocument = activeFile != nil
        empty.isHidden = !notes.isEmpty
        addInHeader.isHidden = notes.isEmpty || !hasDocument || addDocumentComment == nil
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

    private func revision(of note: ReviewNote) -> String? {
        guard let source = note.source else { return nil }
        if source.side == "previous" { return localized("changes.before") }
        guard source.path != nil || source.commit != nil else { return nil }
        return localized("changes.current")
    }

    private func canReveal(_ note: ReviewNote) -> Bool {
        ranges[note.id] != nil || revealable.contains(note.id)
    }

    // A single, fully visible document comment needs only its actions below.
    // Keep the text pane for excerpts, revisions, whitespace or clipped rows.
    private func fitSelectedNote() {
        let compact: Bool
        if notes.count == 1, let note = selectedNote, note.isDocument, revision(of: note) == nil,
            detailText.window?.firstResponder !== detailText,
            let row = table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? SidebarSummaryCell
        {
            compact = row.showsEntireComment(note.comment)
        } else {
            compact = false
        }
        guard compact != collapsedDetail.isActive else { return }
        detailScroll.isHidden = compact
        (compact ? expandedDetail : collapsedDetail).isActive = false
        (compact ? collapsedDetail : expandedDetail).isActive = true
    }

    private func updateDetail() {
        let note = selectedNote
        details.isHidden = note == nil
        let anchor = note == nil ? listToBottom : listToDetail
        if anchor?.isActive == false {
            (note == nil ? listToDetail : listToBottom)?.isActive = false
            anchor?.isActive = true
        }
        let missing = note.map { !$0.isDocument && !$0.resolved && !canReveal($0) } ?? false
        let hideAttach = !missing || attachSelected == nil
        fitSelectedNote()
        if note != nil {
            fitNoteList.constant = table.rect(ofRow: notes.count - 1).maxY + table.rect(ofRow: 0).minY
        }
        fitNoteList.isActive = note != nil
        guard note != displayedNote || hideAttach != attachButton.isHidden else { return }
        attachButton.isHidden = hideAttach
        displayedNote = note
        guard let note else {
            detailText.string = ""
            return
        }
        resolveButton.isHidden = note.comment.isEmpty
        resolveButton.configure(
            reviewString(note.resolved ? "Reopen" : "Resolve"),
            symbol: note.resolved ? "arrow.uturn.backward" : "checkmark.circle")
        editButton.configure(
            notesUIString(note.comment.isEmpty ? "Comment…" : "Edit…"), symbol: "square.and.pencil",
            help: reviewString(note.comment.isEmpty ? "Add Comment…" : "Edit Comment…"))
        updateNoteButtons()
        let text = NSMutableAttributedString()
        if !hideAttach {
            text.append(
                NSAttributedString(
                    string: notesUIString("Select the replacement text, then click the link button.") + "\n\n",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor,
                    ]))
        }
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
        text.append(
            NSAttributedString(
                string: context,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
                ]))
        detailText.textStorage?.setAttributedString(text)
        detailText.scrollToBeginningOfDocument(nil)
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

    private func delete() {
        guard canEditNotes, let selectedNote else { return }
        requestDeletion?(selectedNote)
    }

    @objc private func deleteRow(_ sender: NSButton) {
        // Never select or reveal a passage just to delete it. Check the
        // represented identity as well as the row after a reload or reuse.
        let row = table.row(for: sender)
        guard isShowingNotes, !updatingNotes, sender.isEnabled, canEditNotes,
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

    private enum NoteCommand: Int { case jump, edit, resolve, attach, copy, delete }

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
        if !note.comment.isEmpty { item(.copy, localized("Copy"), "doc.on.doc", true) }
        menu.addItem(.separator())
        item(.delete, deletionTitle(for: note), "trash", canEditNotes)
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
        case .copy:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(note.comment, forType: .string)
        case .delete: delete()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        notes.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("sidebarSummary")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? SidebarSummaryCell ?? SidebarSummaryCell()
        cell.onLabelResize = { [weak self] in self?.fitSelectedNote() }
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
            help: [revision, note.comment, quote].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"),
            warning: !available && !note.resolved ? notesUIString("Check passage") : nil)
        let button = cell.deleteButton
        button.target = self
        button.action = #selector(deleteRow(_:))
        button.identifier = NSUserInterfaceItemIdentifier(note.id.uuidString)
        button.isEnabled = canEditNotes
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
        showSelection()
        if NSApp.currentEvent?.type != .leftMouseDown { jump() }
    }

    @objc private func jump() {
        guard !updatingNotes else { return }
        if let note = selectedNote { selectNote?(note) }
    }
}
