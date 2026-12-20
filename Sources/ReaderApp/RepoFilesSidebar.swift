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
        var status: String?
        var loading: Task<[Entry]?, Never>?
        var key: String { url.lastPathComponent + (isDirectory ? "/" : "") }

        init(url: URL, isDirectory: Bool) {
            self.url = url
            self.isDirectory = isDirectory
        }
    }

    private struct Entry: Sendable {
        let url: URL
        let isDirectory: Bool
        let excluded: Bool
    }

    private nonisolated static let ignoredDirectories: Set<String> = [
        "node_modules", "vendor", "bower_components", "build", "dist", "deriveddata", "__pycache__", "venv"
    ]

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
    private var changes: [String: String] = [:]
    private var changedOnly = false
    private var expandedFolders = Set<String>()
    private var collapsedChangedFolders = Set<String>()
    private var restoringExpansion = false
    private var revealTask: Task<Void, Never>?
    private struct Shortcuts: Equatable {
        let title: String
        let urls: [URL]
        let statuses: [String?]
    }

    private var shortcuts: Shortcuts?
    private var shortcutSelection: URL?
    private var shortcutTask: Task<Void, Never>?
    private var favorites = Set<String>()
    var onOpenFile: ((URL) -> Void)?
    var onFilesExpanded: (() -> Void)?
    var onSelectFolder: ((URL) -> Void)?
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
        outline.target = self
        outline.action = #selector(clickedRow)
        outline.activateSelection = { [weak self] in self?.openSelection() }
        outline.confirmSelection = { [weak self] in self?.confirmSelection() }
        outline.fileCommand = { [weak self] command in
            guard let self, self.outline.selectedRow >= 0,
                let item = self.outline.item(atRow: self.outline.selectedRow) as? Item, !item.isDirectory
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
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 6)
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
        }
    }

    @discardableResult
    func setRoot(_ url: URL, changes: [String: String], changedOnly: Bool,
                 status: String? = nil, forceReload: Bool = false) -> Bool {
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
                || self.changedOnly != changedOnly || (forceReload && !changedOnly)
        else {
            if changedOnly {
                setEmpty(status ?? sidebarString("No changed files."), hidden: !(root?.children.isEmpty ?? true))
            }
            return false
        }
        if rootChanged || replacingShortcuts || self.changedOnly != changedOnly {
            filesCollapsed = false
            lastRevealedPath = nil
        }
        if rootChanged && self.changedOnly == changedOnly {
            expandedFolders.removeAll()
            collapsedChangedFolders.removeAll()
        }
        revealTask?.cancel()
        self.changes = changes
        // A new Git status list does not invalidate directories that are already
        // read from disk. Keep their item identities and reconcile only Git paths.
        if !replacingShortcuts, !rootChanged, !forceReload, !self.changedOnly, !changedOnly, let root {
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
        _ urls: [URL], in directory: URL, changes: [String: String], title: String,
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
                urls.filter { changes[$0.path] != nil || ReaderWindow.isReadableOriginal($0) }
            }.value
            guard let self, !Task.isCancelled, self.root === item else { return }
            item.children = available.map { url in
                let child = Item(url: url, isDirectory: false)
                let folder = url.deletingLastPathComponent().pathComponents.dropFirst(
                    directory.pathComponents.count)
                let path = folder.isEmpty ? directory.lastPathComponent : folder.joined(separator: " / ")
                child.status = [changes[url.path], path].compactMap { $0 }.joined(separator: " · ")
                return child
            }
            self.setEmpty(emptyText, hidden: !item.children.isEmpty)
            self.reloadTree()
            if let url = self.shortcutSelection { self.reveal(url, preservingCollapse: true) }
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
        let changedChildren = Dictionary(uniqueKeysWithValues: (indexed?.children ?? [])
            .filter { !item.excludedNames.contains($0.url.lastPathComponent) }.map { ($0.key, $0) })
        let existingChildren = Dictionary(uniqueKeysWithValues: item.children.map { ($0.key, $0) })
        let keys = Set(existingChildren.values.filter(\.listedOnDisk).map(\.key)).union(changedChildren.keys)
        item.children = keys.compactMap { key in
            let changed = changedChildren[key]
            guard let child = existingChildren[key] ?? changed else { return nil }
            child.status = changed?.status
            if child.isDirectory { reconcile(child, with: changed) }
            return child
        }.sorted(by: Self.precedes)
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
        for (path, status) in changes {
            let url = URL(fileURLWithPath: path, isDirectory: false)
            let components = url.pathComponents
            guard components.count > prefix.count, components.starts(with: prefix) else { continue }
            let relative = components.dropFirst(prefix.count)
            if !changedOnly && (relative.contains { $0.hasPrefix(".") } ||
                relative.dropLast().contains { Self.ignoredDirectories.contains($0.lowercased()) }) { continue }
            var parent = root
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

    func reveal(_ url: URL, expandFolder: Bool = false, preservingCollapse: Bool = false) {
        revealTask?.cancel()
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
        let components = changes[normalized.path] == nil
            ? normalized.resolvingSymlinksInPath().pathComponents : normalized.pathComponents
        let rootComponents = root.url.pathComponents
        guard components.starts(with: rootComponents) else {
            outline.deselectAll(nil)
            return
        }
        reveal(components.dropFirst(rootComponents.count), in: root, expandFolder: expandFolder)
    }

    private func reveal(_ path: ArraySlice<String>, in item: Item, expandFolder: Bool) {
        guard let component = path.first else {
            if expandFolder, item.isDirectory, item !== root { outline.expandItem(item) }
            select(item)
            return
        }
        if item.needsDirectoryListing {
            revealTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                await loadChildren(of: item)
                guard !Task.isCancelled else { return }
                reveal(path, in: item, expandFolder: expandFolder)
            }
            return
        }
        let directory = path.count > 1 || expandFolder
        guard let next = item.children.first(where: {
            $0.isDirectory == directory && $0.url.lastPathComponent == component
        }) else {
            outline.deselectAll(nil)
            return
        }
        if item !== root { outline.expandItem(item) }
        reveal(path.dropFirst(), in: next, expandFolder: expandFolder)
    }

    func revealSelectedRow() {
        let row = outline.selectedRow
        guard row >= 0, let item = outline.item(atRow: row) as? Item else { return }
        outline.scrollRowToVisible(row)
        // The PR list and footer can arrive in either order. AppKit finishes
        // measuring expanded folders after the first scroll. Recheck the
        // actual row bounds once, ignoring a replaced list or a newer selection.
        DispatchQueue.main.async { [weak self, weak item] in
            guard let self, let item, let root = self.view.superview else { return }
            root.layoutSubtreeIfNeeded()
            let row = outline.selectedRow
            guard row >= 0, outline.item(atRow: row) as? Item === item else { return }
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
            if reveal, lastRevealedPath != item.url.path { revealSelectedRow() }
            lastRevealedPath = item.url.path
        } else {
            outline.deselectAll(nil)
        }
    }

    private func loadChildren(of item: Item) async {
        guard item.needsDirectoryListing else { return }
        let activeRoot = root
        let url = item.url
        let loading = item.loading ?? Task.detached(priority: .userInitiated) { Self.entries(in: url) }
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
            child.listedOnDisk = true
            child.needsDirectoryListing = entry.isDirectory
            children[key] = child
        }
        item.children = children.values.sorted(by: Self.precedes)
        item.loading = nil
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

    private nonisolated static func entries(in url: URL) -> [Entry]? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return nil }

        return urls.compactMap { url -> Entry? in
            guard !url.lastPathComponent.hasPrefix("."),
                  let values = try? url.resourceValues(forKeys: keys) else { return nil }
            if values.isSymbolicLink == true || values.isPackage == true {
                return Entry(url: url, isDirectory: false, excluded: true)
            }
            if values.isDirectory == true {
                guard !ignoredDirectories.contains(url.lastPathComponent.lowercased()) else { return nil }
                return Entry(url: url, isDirectory: true, excluded: false)
            }
            guard values.isRegularFile == true, ReaderView.isMarkdownFile(url) else { return nil }
            return Entry(url: url, isDirectory: false, excluded: false)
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
                onFilesExpanded?()
            } else {
                repositoryNavigation.disclosureChanged(row, expanded: true)
            }
            return
        }
        guard let item = notification.userInfo?["NSObject"] as? Item else { return }
        if changedOnly { collapsedChangedFolders.remove(item.url.path) }
        else { expandedFolders.insert(item.url.path) }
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
        if changedOnly { collapsedChangedFolders.insert(item.url.path) }
        else { expandedFolders.remove(item.url.path) }
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        if let row = item as? RepositoryNavigation.Item {
            if row.isSection { return 32 }
            if case .pull = row.kind { return 42 }
            return 25
        }
        return (item as? Item)?.status == nil ? 28 : 42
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
        let name = item.url.lastPathComponent
        let favorite = !item.isDirectory && favorites.contains(item.url.path)
        cell.textField?.stringValue = name
        cell.textField?.font = .systemFont(
            ofSize: NSFont.systemFontSize, weight: item.isDirectory ? .medium : .regular)
        let symbol = item.isDirectory ? "folder" : favorite ? "star.fill" : "doc.text"
        cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        cell.imageView?.contentTintColor =
            item.isDirectory ? .controlAccentColor : favorite ? .systemOrange : .secondaryLabelColor
        cell.status.stringValue = item.status ?? ""
        cell.status.isHidden = item.status == nil
        let favoriteLabel = favorite ? sidebarString("Favorite") : nil
        let context = [item.url.path, item.status, favoriteLabel].compactMap { $0 }.joined(
            separator: "\n")
        cell.toolTip = context
        cell.setAccessibilityLabel(
            [name, item.status, favoriteLabel].compactMap { $0 }.joined(separator: ", "))
        cell.setAccessibilityHelp(context)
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
        openSelection()
    }

    private func confirmSelection() {
        guard outline.selectedRow >= 0 else { return }
        guard let item = outline.item(atRow: outline.selectedRow) as? Item, item.isDirectory else {
            openSelection()
            return
        }
        revealTask?.cancel()
        if outline.isItemExpanded(item) { outline.collapseItem(item) } else { outline.expandItem(item) }
    }

    @objc private func openSelection() {
        let row = outline.selectedRow
        guard row >= 0, let item = outline.item(atRow: row) as? Item else { return }
        revealTask?.cancel()
        if item.isDirectory { onSelectFolder?(item.url) }
        else { onOpenFile?(item.url) }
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

@MainActor
private final class FileCell: NSTableCellView {
    let status = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        let icon = NSImageView()
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingMiddle
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        let labels = NSStackView(views: [label, status])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        for field in [label, status] {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor).isActive = true
        }
        for child in [icon, labels] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        imageView = icon
        textField = label
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            labels.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            labels.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }
}
