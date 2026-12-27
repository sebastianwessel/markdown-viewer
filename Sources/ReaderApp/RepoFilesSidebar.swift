import AppKit
import ReaderRendering

@MainActor
final class RepoFilesSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private final class Item: NSObject {
        let url: URL
        let isDirectory: Bool
        var children: [Item] = []
        var needsDirectoryListing = false
        var listedOnDisk = false
        var excludedNames = Set<String>()
        var listingFailed = false
        var status: GitChange.Status?
        var subtitle: String?
        var presence = ProjectDocumentIndex.Presence.unknown
        var changedDocument = false
        weak var parent: Item?
        var probe: Task<[URL: ProjectDocumentIndex.Presence], Never>?
        var loading: Task<[ProjectDocumentIndex.Entry]?, Never>?
        deinit {
            probe?.cancel()
            loading?.cancel()
        }
        var key: String { url.lastPathComponent + (isDirectory ? "/" : "") }

        init(url: URL, isDirectory: Bool) {
            self.url = url
            self.isDirectory = isDirectory
        }
    }

    private let outline = FileOutlineView()
    var keyboardTarget: NSOutlineView { outline }
    private var filesCollapsed = false
    private var lastRevealedPath: String?
    private(set) lazy var repositoryNavigation: RepositoryNavigation = RepositoryNavigation(outline: outline) {
        [weak self] in
        guard let self, isViewLoaded else { return }
        let selected = outline.item(atRow: outline.selectedRow) as? Item
        filesCollapsed = false
        empty.isHidden = repositoryNavigation.isPresent || !(root?.children.isEmpty ?? true)
        reloadTree()
        if let selected { select(selected, reveal: false) }
    }
    private let empty = NSTextField(wrappingLabelWithString: "")
    private let changeStatus = NSTextField(wrappingLabelWithString: "")
    private var scrollBelowStatus: NSLayoutConstraint!
    private var scrollAtTop: NSLayoutConstraint!
    private var root: Item?
    private var changes: [String: GitChange.Status] = [:]
    private var historyPaths = Set<String>()
    private var changedOnly = false
    private var expandedFolders = Set<String>()
    private var collapsedChangedFolders = Set<String>()
    private var restoringExpansion = false
    private var revealTask: Task<Void, Never>?
    private(set) var relisting: Task<Void, Never>?
    private var scrollToPendingFile = true
    private struct Shortcuts: Equatable {
        let title: String
        let urls: [URL]
        let statuses: [GitChange.Status?]
    }

    private var shortcuts: Shortcuts?
    private var shortcutSelection: URL?
    private(set) var shortcutTask: Task<Void, Never>?
    private var favorites = Set<String>()
    var onOpenFile: ((URL) -> Void)?
    var onPreviewDiagram: ((URL) -> Void)?
    var onFilesExpanded: (() -> Void)?
    var onSelectFolder: ((URL?) -> Void)?
    var fileMenu: ((URL, Bool) -> NSMenu?)?
    var fileCommand: ((SidebarFileCommand, URL) -> Bool)?
    var selectedFolder: URL? {
        guard outline.selectedRow >= 0, let item = outline.item(atRow: outline.selectedRow) as? Item,
            item.isDirectory
        else { return nil }
        return item.url.standardizedFileURL
    }

    override func loadView() {
        let sidebar = NSView()
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let column = NSTableColumn(identifier: .init("repositoryFile"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.style = .sourceList
        outline.floatsGroupRows = false
        outline.autoresizesOutlineColumn = false
        outline.indentationPerLevel = 12
        outline.headerView = nil
        outline.backgroundColor = .clear
        outline.setAccessibilityLabel(localized("repository.files"))
        outline.setAccessibilityHelp(localized("keyboardHelp", table: "Files"))
        outline.delegate = self
        outline.dataSource = self
        outline.setDraggingSourceOperationMask([.copy, .link], forLocal: true)
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.target = self
        outline.action = #selector(clickedRow)
        outline.activateSelection = { [weak self] in self?.openSelection(explicit: false) }
        outline.confirmSelection = { [weak self] in self?.confirmSelection() }
        outline.fileCommand = { [weak self] command in
            guard let self, self.outline.selectedRow >= 0,
                let item = self.outline.item(atRow: self.outline.selectedRow) as? Item,
                !item.isDirectory || command == .copyPath
            else { return false }
            return self.fileCommand?(command, item.url.standardizedFileURL) == true
        }
        outline.menuForRow = { [weak self] row in
            guard let self, let item = self.outline.item(atRow: row) as? Item else { return nil }
            // Directory listings may use /private/var while the workspace uses /var.
            return self.fileMenu?(item.url.standardizedFileURL, item.isDirectory)
        }
        scroll.documentView = outline
        empty.textColor = .secondaryLabelColor
        empty.stringValue = localized("repository.noFolder")
        changeStatus.textColor = .secondaryLabelColor
        changeStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        changeStatus.isHidden = true
        for child in [scroll, empty, changeStatus] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(child)
        }
        NSLayoutConstraint.activate([
            changeStatus.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 6),
            changeStatus.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            changeStatus.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
            scroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            empty.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            empty.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 6),
        ])
        scrollAtTop = scroll.topAnchor.constraint(equalTo: sidebar.topAnchor)
        scrollBelowStatus = scroll.topAnchor.constraint(equalTo: changeStatus.bottomAnchor, constant: 6)
        scrollAtTop.isActive = true
        view = sidebar
        if repositoryNavigation.isPresent {
            empty.isHidden = true
            reloadTree()
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        repositoryNavigation.cancelLoading()
    }

    private func reloadTree() {
        let wasRestoring = restoringExpansion
        restoringExpansion = true
        repositoryNavigation.files.title = shortcuts?.title ?? sidebarString(changedOnly ? "Changed files" : "Files")
        outline.reloadData()
        if repositoryNavigation.isPresent, !filesCollapsed {
            outline.expandItem(repositoryNavigation.files)
            if root?.children.isEmpty == true { repositoryNavigation.resizeMessages() }
        }
        restoringExpansion = wasRestoring
    }

    private func setEmpty(_ title: String, hidden: Bool = false) {
        empty.stringValue = title
        empty.isHidden = repositoryNavigation.isPresent || hidden
        let status = repositoryNavigation.fileStatus
        guard status.title != title else { return }
        status.title = title
        if repositoryNavigation.isPresent, outline.row(forItem: status) >= 0 {
            outline.reloadItem(status)
            repositoryNavigation.resizeMessages()
        }
    }

    @discardableResult
    func setRoot(
        _ url: URL, changes: [String: GitChange.Status], changedOnly: Bool,
        status: String? = nil
    ) -> Bool {
        _ = view
        let normalized = url.standardizedFileURL.resolvingSymlinksInPath()
        let showStatus = !changedOnly && status != nil
        changeStatus.stringValue = status ?? ""
        changeStatus.isHidden = !showStatus
        scrollBelowStatus.isActive = false
        scrollAtTop.isActive = false
        (showStatus ? scrollBelowStatus : scrollAtTop)?.isActive = true
        let rootChanged = root?.url.path != normalized.path
        let replacingShortcuts = shortcuts != nil
        shortcutTask?.cancel()
        shortcuts = nil
        guard
            replacingShortcuts || rootChanged || self.changes != changes
                || self.changedOnly != changedOnly
        else {
            if changedOnly {
                setEmpty(status ?? sidebarString("No changed files."), hidden: !(root?.children.isEmpty ?? true))
            }
            return false
        }
        if rootChanged || replacingShortcuts || self.changedOnly != changedOnly {
            filesCollapsed = false
            lastRevealedPath = nil
            scrollToPendingFile = true
        }
        if rootChanged && self.changedOnly == changedOnly {
            expandedFolders.removeAll()
            collapsedChangedFolders.removeAll()
        }
        revealTask?.cancel()
        self.changes = changes
        // A new Git status list does not invalidate directories that are already
        // read from disk. Keep their item identities and reconcile only Git paths.
        if !replacingShortcuts, !rootChanged, !self.changedOnly, !changedOnly, let root {
            let indexed = Item(url: root.url, isDirectory: true)
            indexChanges(in: indexed)
            reconcile(root, with: indexed)
            restoringExpansion = true
            reloadTree()
            restoreExpandedFolders(in: root)
            restoringExpansion = false
            updateOrdinaryEmptyState(root)
            return true
        }
        self.changedOnly = changedOnly
        let item = Item(url: normalized, isDirectory: true)
        root = item
        indexChanges(in: item)
        outline.setAccessibilityLabel(changedOnly ? sidebarString("Changed files") : localized("repository.files"))
        outline.deselectAll(nil)
        restoringExpansion = true
        reloadTree()
        if changedOnly {
            setEmpty(status ?? sidebarString("No changed files."), hidden: !item.children.isEmpty)
            expandChangedFolders(in: item)
        } else {
            setEmpty(localized("repository.loading"))
            Task { [weak self] in
                guard let self, self.root === item else { return }
                await loadChildren(of: item)
            }
        }
        restoringExpansion = false
        return true
    }

    func setHistoricalFile(_ url: URL?) {
        var paths = Set<String>()
        if let file = url?.standardizedFileURL, file.isFileURL {
            var path = ""
            for component in file.pathComponents.dropFirst() {
                path += "/" + component
                paths.insert(path)
            }
        }
        let affected = paths.symmetricDifference(historyPaths)
        guard !affected.isEmpty else { return }
        historyPaths = paths
        // New and collapsed rows pick up this state when configured. Refresh
        // only mounted rows so scrubbing never reloads the tree or moves focus.
        var rows = IndexSet()
        outline.enumerateAvailableRowViews { [self] _, index in
            if let item = outline.item(atRow: index) as? Item, affected.contains(item.url.path) {
                rows.insert(index)
            }
        }
        if !rows.isEmpty { outline.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0)) }
    }

    func setFavorites(_ urls: [URL]) {
        let updated = Set(urls.map(\.path))
        guard favorites != updated else { return }
        favorites = updated
        outline.reloadData(
            forRowIndexes: IndexSet(integersIn: 0..<outline.numberOfRows),
            columnIndexes: IndexSet(integer: 0))
    }

    // Recent documents and favorites are flat, ordered lists. Check only those
    // paths, off the main thread, without walking or expanding the entire tree.
    func showShortcuts(
        _ urls: [URL], in directory: URL, changes: [String: GitChange.Status], title: String,
        emptyText: String, forceReload: Bool
    ) {
        _ = view
        let listing = Shortcuts(title: title, urls: urls, statuses: urls.map { changes[$0.path] })
        guard forceReload || root?.url != directory || shortcuts != listing else { return }
        revealTask?.cancel()
        shortcutTask?.cancel()
        if shortcuts?.title != title || root?.url != directory { filesCollapsed = false }
        shortcuts = listing
        shortcutSelection = nil
        let item = Item(url: directory, isDirectory: true)
        root = item
        changeStatus.isHidden = true
        scrollBelowStatus.isActive = false
        scrollAtTop.isActive = true
        outline.setAccessibilityLabel(title)
        outline.deselectAll(nil)
        reloadTree()
        setEmpty(urls.isEmpty ? emptyText : localized("repository.loading"))
        guard !urls.isEmpty else { return }
        shortcutTask = Task { [weak self] in
            let available = await Task.detached(priority: .userInitiated) {
                let files = urls.filter { changes[$0.path] != nil || ReaderWindow.isReadableOriginal($0) }
                return Self.shortcutLabels(files, in: directory)
            }.value
            guard let self, !Task.isCancelled, self.root === item else { return }
            item.children = available.map { url, path in
                let child = Item(url: url, isDirectory: false)
                child.status = changes[url.path]
                child.subtitle = path
                return child
            }
            self.setEmpty(localized("shortcutsUnavailable", table: "Files"), hidden: !item.children.isEmpty)
            self.reloadTree()
            if let url = self.shortcutSelection { self.reveal(url, preservingCollapse: true) }
        }
    }

    // Repeated filenames often share a long prefix. Keep the distinguishing
    // folder and the immediate parent visible, even in a narrow sidebar.
    private nonisolated static func shortcutLabels(_ files: [URL], in root: URL) -> [(URL, String)] {
        let labels = WorkspaceFiles.distinguishingFolders(files)
        return files.map { file in
            if let label = labels[file] { return (file, label) }
            let folder = file.pathComponents.dropFirst(root.pathComponents.count).dropLast()
            return (file, folder.isEmpty ? root.lastPathComponent : folder.joined(separator: " / "))
        }
    }

    private func expandChangedFolders(in item: Item) {
        for child in item.children where child.isDirectory && !collapsedChangedFolders.contains(child.url.path) {
            outline.expandItem(child)
            expandChangedFolders(in: child)
        }
    }

    private func restoreExpandedFolders(in item: Item) {
        guard !item.needsDirectoryListing else { return }
        for child in item.children where child.isDirectory && expandedFolders.contains(child.url.path) {
            outline.expandItem(child)
            restoreExpandedFolders(in: child)
        }
    }

    private func reconcile(_ item: Item, with indexed: Item?) {
        let changedChildren = Dictionary(
            uniqueKeysWithValues: (indexed?.children ?? [])
                .filter { !item.excludedNames.contains($0.url.lastPathComponent) }.map { ($0.key, $0) })
        let existingChildren = Dictionary(uniqueKeysWithValues: item.children.map { ($0.key, $0) })
        let keys = Set(existingChildren.values.filter(\.listedOnDisk).map(\.key)).union(changedChildren.keys)
        item.children = keys.compactMap { key in
            let changed = changedChildren[key]
            guard let child = existingChildren[key] ?? changed else { return nil }
            child.status = changed?.status
            child.changedDocument = changed?.changedDocument ?? false
            if child.isDirectory { reconcile(child, with: changed) }
            return child
        }.sorted(by: Self.precedes)
    }

    /// The folders already read, and what the disk holds for them now. A folder
    /// is only read again when its parent still lists it as an ordinary folder.
    private struct ListedFolder: Sendable { var folders: [String: ListedFolder] = [:] }
    private struct Listing: Sendable {
        let entries: [ProjectDocumentIndex.Entry]?
        var folders: [String: Listing] = [:]
    }

    private func listedFolders(in item: Item) -> ListedFolder {
        var listed = ListedFolder()
        for child in item.children where child.isDirectory && !child.needsDirectoryListing {
            listed.folders[child.key] = listedFolders(in: child)
        }
        return listed
    }

    private nonisolated static func read(_ url: URL, _ listed: ListedFolder) -> Listing {
        var listing = Listing(entries: ProjectDocumentIndex.entries(in: url))
        for entry in listing.entries ?? [] where entry.isDirectory && !entry.excluded && !Task.isCancelled {
            let key = entry.url.lastPathComponent + "/"
            if let folder = listed.folders[key] { listing.folders[key] = read(entry.url, folder) }
        }
        return listing
    }

    /// Pick up files added, renamed or removed elsewhere without rebuilding the
    /// tree. Known rows keep their identity, expansion and selection.
    func relist(revealing file: URL? = nil, inspecting: Bool = false) {
        guard let root, shortcuts == nil, !changedOnly else { return }
        relisting?.cancel()
        relisting = Task { [weak self] in
            await self?.loadChildren(of: root)
            guard let self, !Task.isCancelled, self.root === root else { return }
            let known = file.map(self.isListed) ?? true
            let listed = listedFolders(in: root)
            let reading = Task.detached(priority: .userInitiated) { Self.read(root.url, listed) }
            let listing = await withTaskCancellationHandler(
                operation: { await reading.value }, onCancel: { reading.cancel() })
            guard !Task.isCancelled, self.root === root, !changedOnly else { return }
            relisting = nil
            let selected = outline.item(atRow: outline.selectedRow) as? Item
            guard apply(listing, to: root, inspecting: inspecting) else { return }
            restoringExpansion = true
            reloadTree()
            restoreExpandedFolders(in: root)
            restoringExpansion = false
            updateOrdinaryEmptyState(root)
            // Row numbers may now belong to other files.
            if let selected, outline.row(forItem: selected) >= 0 {
                select(selected, reveal: false)
            } else {
                outline.deselectAll(nil)
                if let file, !known { reveal(file, preservingCollapse: true) }
            }
        }
    }

    /// False only when a folder that is already on screen lacks this file.
    func isListed(_ file: URL) -> Bool {
        guard let root else { return true }
        let path = file.standardizedFileURL.path
        if let shortcuts {
            return !shortcuts.urls.contains { $0.path == path } || root.children.contains { $0.url.path == path }
        }
        let components = file.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let prefix = root.url.pathComponents
        guard !changedOnly, components.starts(with: prefix) else { return true }
        var folder = root
        let relative = components.dropFirst(prefix.count)
        for name in relative.dropLast() {
            guard !folder.needsDirectoryListing else { return true }
            guard let next = folder.children.first(where: { $0.key == name + "/" }) else { return false }
            folder = next
        }
        return folder.needsDirectoryListing
            || folder.children.contains { $0.key == relative.last && $0.listedOnDisk }
    }

    private func apply(_ listing: Listing, to item: Item, inspecting: Bool) -> Bool {
        let failed = listing.entries == nil
        var changed = item.listingFailed != failed
        item.listingFailed = failed
        var existing = Dictionary(uniqueKeysWithValues: item.children.map { ($0.key, $0) })
        var children: [Item] = []
        item.excludedNames.removeAll()
        for entry in listing.entries ?? [] {
            let name = entry.url.lastPathComponent
            if entry.excluded {
                item.excludedNames.insert(name)
                existing[name] = nil
                existing[name + "/"] = nil
                continue
            }
            let key = name + (entry.isDirectory ? "/" : "")
            let known = existing.removeValue(forKey: key)
            let child = known ?? Item(url: entry.url, isDirectory: entry.isDirectory)
            child.parent = item
            if !child.listedOnDisk {
                child.listedOnDisk = true
                child.needsDirectoryListing = entry.isDirectory && listing.folders[key] == nil
                changed = true
            }
            if let folder = listing.folders[key], apply(folder, to: child, inspecting: inspecting) { changed = true }
            children.append(child)
        }
        // Git can still list a deleted document or its missing folder.
        for child in existing.values where child.status != nil {
            if child.listedOnDisk { changed = true }
            removeFromDisk(child)
            children.append(child)
        }
        if children.count != item.children.count { changed = true }
        guard changed || inspecting else { return false }
        item.children = children.sorted(by: Self.precedes)
        inspectFolders(in: item)
        return changed
    }

    private func removeFromDisk(_ item: Item) {
        item.listedOnDisk = false
        item.needsDirectoryListing = false
        item.excludedNames.removeAll()
        item.children = item.children.filter { $0.status != nil }
        for child in item.children { removeFromDisk(child) }
    }

    private func updateOrdinaryEmptyState(_ root: Item) {
        if root.needsDirectoryListing {
            setEmpty(localized("repository.loading"))
        } else {
            let failure = ReaderDistribution.current == .appStore ? "repository.requestAccess" : "repository.unreadable"
            setEmpty(localized(root.listingFailed ? failure : "repository.empty"), hidden: !root.children.isEmpty)
        }
    }

    // Build the Git hierarchy independently of disk. A deleted document can have missing parents too.
    private func indexChanges(in root: Item) {
        var folders = [root.url.path: root]
        let prefix = root.url.pathComponents
        for (path, status) in changes where status != .clean {
            let url = URL(fileURLWithPath: path, isDirectory: false)
            let components = url.pathComponents
            guard components.count > prefix.count, components.starts(with: prefix) else { continue }
            let relative = components.dropFirst(prefix.count)
            if !changedOnly {
                if relative.contains(where: { $0.hasPrefix(".") }) { continue }
                let ignored = ProjectDocumentIndex.ignoredDirectories
                if relative.dropLast().contains(where: { ignored.contains($0.lowercased()) }) { continue }
            }
            var parent = root
            let document = ProjectDocumentIndex.isDocument(url)
            for name in relative.dropLast() {
                let folder = parent.url.appendingPathComponent(name, isDirectory: true)
                if let existing = folders[folder.path] {
                    parent = existing
                } else {
                    let child = Item(url: folder, isDirectory: true)
                    folders[folder.path] = child
                    parent.children.append(child)
                    parent = child
                }
                parent.status = .modified
                if document { parent.changedDocument = true }
            }
            let file = Item(url: url, isDirectory: false)
            file.status = status
            parent.children.append(file)
        }
        for folder in folders.values {
            folder.children.sort(by: Self.precedes)
        }
        root.needsDirectoryListing = !changedOnly
    }

    private static func precedes(_ lhs: Item, _ rhs: Item) -> Bool {
        if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
        return lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent) == .orderedAscending
    }

    enum RevealTarget { case file, folder, expandFolder }

    func reveal(_ url: URL, target: RevealTarget = .file, preservingCollapse: Bool = false) {
        revealTask?.cancel()
        if !preservingCollapse { scrollToPendingFile = true }
        guard let root else { return }
        if repositoryNavigation.isPresent, filesCollapsed {
            guard !preservingCollapse else { return }
            filesCollapsed = false
            restoringExpansion = true
            outline.expandItem(repositoryNavigation.files)
            restoringExpansion = false
        }
        let normalized = url.standardizedFileURL
        if shortcuts != nil {
            shortcutSelection = normalized
            select(root.children.first { $0.url.path == normalized.path } ?? root)
            return
        }
        // A background status update must not reopen an explicitly collapsed
        // branch just because the current document happens to be inside it.
        if preservingCollapse, changedOnly,
            collapsedChangedFolders.contains(where: { normalized.path.hasPrefix($0 + "/") })
        {
            outline.deselectAll(nil)
            return
        }
        let components =
            changes[normalized.path] == nil
            ? normalized.resolvingSymlinksInPath().pathComponents : normalized.pathComponents
        let rootComponents = root.url.pathComponents
        guard components.starts(with: rootComponents) else {
            outline.deselectAll(nil)
            return
        }
        reveal(components.dropFirst(rootComponents.count), in: root, target: target)
    }

    private func reveal(_ path: ArraySlice<String>, in item: Item, target: RevealTarget) {
        guard let component = path.first else {
            if target == .expandFolder, item.isDirectory, item !== root { outline.expandItem(item) }
            select(item)
            return
        }
        if item.needsDirectoryListing {
            revealTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                await loadChildren(of: item)
                guard !Task.isCancelled else { return }
                reveal(path, in: item, target: target)
            }
            return
        }
        let directory = path.count > 1 || target != .file
        guard
            let next = item.children.first(where: {
                $0.isDirectory == directory && $0.url.lastPathComponent == component
            })
        else {
            outline.deselectAll(nil)
            return
        }
        if item !== root { outline.expandItem(item) }
        reveal(path.dropFirst(), in: next, target: target)
    }

    func revealSelectedRow() {
        let row = outline.selectedRow
        guard row >= 0, let item = outline.item(atRow: row) as? Item else { return }
        outline.scrollRowToVisible(row)
        let visibleTop = outline.visibleRect.minY
        // The PR list and footer can arrive in either order. AppKit finishes
        // measuring expanded folders after the first scroll. Recheck the
        // actual row bounds once. A scroll or inserted branch list supersedes
        // this request even when the same file is still selected.
        DispatchQueue.main.async { [weak self, weak item] in
            guard let self, let item, let root = self.view.superview else { return }
            root.layoutSubtreeIfNeeded()
            guard outline.selectedRow == row, outline.item(atRow: row) as? Item === item,
                outline.visibleRect.minY == visibleTop
            else { return }
            let rect = outline.rect(ofRow: row)
            if !outline.visibleRect.contains(rect) {
                outline.scrollToVisible(rect.insetBy(dx: 0, dy: -4))
            }
        }
    }

    private func select(_ item: Item, reveal: Bool = true) {
        let row = item === root ? -1 : outline.row(forItem: item)
        guard row != outline.selectedRow else { return }
        if row >= 0 {
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if reveal, scrollToPendingFile, lastRevealedPath != item.url.path { revealSelectedRow() }
            lastRevealedPath = item.url.path
        } else {
            outline.deselectAll(nil)
        }
    }

    private func loadChildren(of item: Item) async {
        guard item.needsDirectoryListing else { return }
        let activeRoot = root
        let url = item.url
        let loading = item.loading ?? Task.detached(priority: .userInitiated) { ProjectDocumentIndex.entries(in: url) }
        item.loading = loading
        let entries = await loading.value
        guard root === activeRoot, item.needsDirectoryListing else { return }
        // Only directories returned by the regular browser can trigger further disk reads.
        item.needsDirectoryListing = false
        item.listingFailed = entries == nil
        var children = Dictionary(uniqueKeysWithValues: item.children.map { ($0.key, $0) })
        for entry in entries ?? [] {
            let name = entry.url.lastPathComponent
            if entry.excluded {
                item.excludedNames.insert(name)
                children.removeValue(forKey: name)
                children.removeValue(forKey: name + "/")
                continue
            }
            let key = name + (entry.isDirectory ? "/" : "")
            let child = children[key] ?? Item(url: entry.url, isDirectory: entry.isDirectory)
            child.parent = item
            child.listedOnDisk = true
            child.needsDirectoryListing = entry.isDirectory
            children[key] = child
        }
        item.children = children.values.sorted(by: Self.precedes)
        item.loading = nil
        inspectFolders(in: item)
        if item === root {
            reloadTree()
            updateOrdinaryEmptyState(item)
        } else {
            outline.reloadItem(item, reloadChildren: true)
        }
        for child in item.children where child.isDirectory && expandedFolders.contains(child.url.path) {
            outline.expandItem(child)
        }
    }

    /// Recompute both gains and losses from the loaded tree. Only an
    /// unopened directory needs a disk probe. Missing Git rows do not count.
    private func updatePresence(of folder: Item, rows: inout IndexSet) {
        guard folder !== root else { return }
        var result: ProjectDocumentIndex.Presence = folder.listingFailed ? .unknown : .absent
        for child in folder.children where child.listedOnDisk {
            if child.isDirectory ? child.presence == .present : ProjectDocumentIndex.isDocument(child.url) {
                result = .present
                break
            }
            if child.isDirectory && child.presence == .unknown { result = .unknown }
        }
        guard folder.presence != result else { return }
        folder.presence = result
        let row = outline.row(forItem: folder)
        if row >= 0 { rows.insert(row) }
        if let parent = folder.parent { updatePresence(of: parent, rows: &rows) }
    }

    private func inspectFolders(in item: Item) {
        item.probe?.cancel()
        item.probe = nil
        var rows = IndexSet()
        updatePresence(of: item, rows: &rows)
        if !rows.isEmpty { outline.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0)) }

        let folders = item.children.filter { $0.isDirectory && $0.listedOnDisk && $0.needsDirectoryListing }
        guard !folders.isEmpty else { return }
        let urls = folders.map(\.url)
        let probe = Task.detached(priority: .utility) { ProjectDocumentIndex.presence(in: urls) }
        item.probe = probe
        Task { [weak self, weak item, weak root] in
            let results = await probe.value
            guard let self, let item, let root, self.root === root, item.probe == probe, !probe.isCancelled else {
                return
            }
            item.probe = nil
            var rows = IndexSet()
            // A directory expanded while the probe ran now has better evidence.
            for folder in folders where folder.needsDirectoryListing && folder.listedOnDisk {
                let presence = results[folder.url] ?? .unknown
                guard folder.presence != presence else { continue }
                folder.presence = presence
                let row = outline.row(forItem: folder)
                if row >= 0 { rows.insert(row) }
            }
            updatePresence(of: item, rows: &rows)
            if !rows.isEmpty { outline.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0)) }
        }
    }

    private func children(of item: Any?) -> [Item] {
        let parent = (item as? Item) ?? root
        guard let parent, !parent.needsDirectoryListing else { return [] }
        return parent.children
    }

    private func navigationRows(for item: Any?) -> [RepositoryNavigation.Item]? {
        guard repositoryNavigation.isPresent else { return nil }
        if item == nil { return repositoryNavigation.sections }
        guard let row = item as? RepositoryNavigation.Item else { return nil }
        guard row === repositoryNavigation.files else { return row.children }
        return children(of: nil).isEmpty ? [repositoryNavigation.fileStatus] : nil
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        navigationRows(for: item)?.count ?? children(of: item).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let rows = navigationRows(for: item) { return rows[index] }
        return children(of: item)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        // Never substitute the checkout for a deleted or historical revision.
        guard let item = item as? Item, !item.isDirectory, item.status != .deleted,
            !historyPaths.contains(item.url.path), ReaderWindow.isReadableOriginal(item.url)
        else { return nil }
        return item.url as NSURL
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is Item
    }

    // Use regular disclosure rows. AppKit hides the disclosure control on
    // source-list group rows, leaving a collapsed section looking like a label.
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        if let row = item as? RepositoryNavigation.Item { return row.isSection || !row.children.isEmpty }
        guard let item = item as? Item, item.isDirectory else { return false }
        return item.needsDirectoryListing || !item.children.isEmpty
    }

    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        if let row = item as? RepositoryNavigation.Item {
            return row === repositoryNavigation.files || repositoryNavigation.isEnabled
        }
        guard let item = item as? Item else { return false }
        if item.needsDirectoryListing {
            Task { [weak self, root] in
                guard let self, self.root === root else { return }
                await loadChildren(of: item)
            }
        }
        return true
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !restoringExpansion else { return }
        if let row = notification.userInfo?["NSObject"] as? RepositoryNavigation.Item {
            if row === repositoryNavigation.files {
                filesCollapsed = false
                repositoryNavigation.resizeMessages()
                onFilesExpanded?()
            } else {
                // Opening Branches or Pull Requests takes precedence over an
                // earlier file lookup. Finish selecting it without moving the filter.
                if row.isSection { scrollToPendingFile = false }
                repositoryNavigation.disclosureChanged(row, expanded: true)
            }
            return
        }
        guard let item = notification.userInfo?["NSObject"] as? Item else { return }
        if changedOnly { collapsedChangedFolders.remove(item.url.path) } else { expandedFolders.insert(item.url.path) }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !restoringExpansion else { return }
        if let row = notification.userInfo?["NSObject"] as? RepositoryNavigation.Item {
            if row === repositoryNavigation.files {
                filesCollapsed = true
            } else {
                repositoryNavigation.disclosureChanged(row, expanded: false)
            }
            return
        }
        guard let item = notification.userInfo?["NSObject"] as? Item else { return }
        if changedOnly { collapsedChangedFolders.insert(item.url.path) } else { expandedFolders.remove(item.url.path) }
    }

    func outlineViewColumnDidResize(_ notification: Notification) {
        repositoryNavigation.resizeMessages()
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        if let row = item as? RepositoryNavigation.Item {
            if row.isSection { return 32 }
            if case .pull = row.kind { return 42 }
            return row.messageHeight ?? ReaderChrome.actionSize
        }
        return (item as? Item)?.subtitle == nil ? ReaderChrome.actionSize : 42
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let row = item as? RepositoryNavigation.Item { return repositoryNavigation.rowView(row) }
        guard let item = item as? Item else { return nil }
        let id = NSUserInterfaceItemIdentifier("repositoryFileRow")
        let cell: FileCell
        if let reused = outlineView.makeView(withIdentifier: id, owner: self) as? FileCell {
            cell = reused
        } else {
            cell = FileCell()
            cell.identifier = id
        }
        let document =
            item.isDirectory
            ? item.changedDocument || item.presence == .present
            : ProjectDocumentIndex.isDocument(item.url)
        cell.configure(
            url: item.url, folder: item.isDirectory, document: document,
            subdued: !document && (!item.isDirectory || item.presence == .absent),
            favorite: !item.isDirectory && favorites.contains(item.url.path),
            status: item.status, subtitle: item.subtitle, historical: historyPaths.contains(item.url.path))
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any)
        -> String?
    {
        (item as? Item)?.url.lastPathComponent
    }

    @objc private func clickedRow() {
        // Git buttons and disclosure triangles own their clicks. A second
        // outline action must not reopen the file still selected underneath.
        guard outline.clickedRow < 0 || outline.item(atRow: outline.clickedRow) is Item else { return }
        openSelection(explicit: true)
    }

    private func confirmSelection() {
        guard outline.selectedRow >= 0 else { return }
        guard let item = outline.item(atRow: outline.selectedRow) as? Item, item.isDirectory else {
            openSelection(explicit: true)
            return
        }
        revealTask?.cancel()
        if outline.isItemExpanded(item) { outline.collapseItem(item) } else { outline.expandItem(item) }
    }

    private func openSelection(explicit: Bool) {
        let row = outline.selectedRow
        guard row >= 0, let item = outline.item(atRow: row) as? Item else { return }
        revealTask?.cancel()
        onSelectFolder?(item.isDirectory ? item.url.standardizedFileURL : nil)
        guard !item.isDirectory else { return }
        if ReaderView.isMarkdownFile(item.url) {
            onOpenFile?(item.url)
        } else if explicit, item.listedOnDisk, ReaderMedia.isMermaidFile(item.url) {
            onPreviewDiagram?(item.url.standardizedFileURL)
        }
    }
}

enum SidebarFileCommand: Int { case rename, trash, copyPath, reveal }

@MainActor
private final class FileOutlineView: NSOutlineView {
    var activateSelection: (() -> Void)?
    var confirmSelection: (() -> Void)?
    var menuForRow: ((Int) -> NSMenu?)?
    var fileCommand: ((SidebarFileCommand) -> Bool)?

    // AppKit's automatic source-list layout can pin a disclosure to the top
    // of a tall button. Use the full row height to center the native control.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        var frame = super.frameOfOutlineCell(atRow: row)
        guard !frame.isEmpty, row >= 0, row < numberOfRows else { return frame }
        let bounds = rect(ofRow: row)
        frame.origin.y = bounds.minY
        frame.size.height = bounds.height
        return frame
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let targetRow = event.type == .keyDown ? selectedRow : row(at: convert(event.locationInWindow, from: nil))
        guard targetRow >= 0 else { return nil }
        return menuForRow?(targetRow)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, handleShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if modifiers == .command, event.keyCode == 51 {
            return event.isARepeat || fileCommand?(.trash) == true
        }
        if modifiers == [.option, .command], event.charactersIgnoringModifiers == "c" {
            return fileCommand?(.copyPath) == true
        }
        return false
    }

    override func keyDown(with event: NSEvent) {
        if handleShortcut(event) { return }
        if event.keyCode == 36 || event.keyCode == 76 {
            guard !event.isARepeat else { return }
            if event.keyCode == 36, event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty,
                fileCommand?(.rename) == true
            {
                return
            }
            confirmSelection?()
            return
        }
        let previous = selectedRow
        super.keyDown(with: event)
        if selectedRow != previous { activateSelection?() }
    }
}
