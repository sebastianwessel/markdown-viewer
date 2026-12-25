import AppKit
import ReaderRendering

/// AppKit synchronizes items across toolbars with the same identifier. Keep
/// the project, reader and editor toolbars separate and switch only this
/// window's active instance. Commands still target the reader or writer.
@MainActor
final class ReaderToolbar: NSObject, NSToolbarDelegate {
    static let sidebarID = NSToolbarItem.Identifier("filesSidebar")
    static let workspaceID = NSToolbarItem.Identifier("workspaceDestination")
    private static let commentID = NSToolbarItem.Identifier("addComment")
    private static let pathID = NSToolbarItem.Identifier("documentPath")
    private static let historyID = NSToolbarItem.Identifier("history")
    private static let moreID = NSToolbarItem.Identifier("more")
    static let exploreID = NSToolbarItem.Identifier("explorePassage")
    static let assistantID = NSToolbarItem.Identifier("askAssistant")
    static let compareID = NSToolbarItem.Identifier("compareDocument")
    static let findID = NSToolbarItem.Identifier("findInDocument")

    private weak var reader: ReaderWindow?
    private let contents: NSSplitViewItem
    private let documentActions: DocumentActionToolbar
    private let find: DocumentFindToolbar
    private let ask: Selector
    private let comment: (NSToolbarItem.Identifier) -> NSToolbarItem?
    private let navigator = ReaderNavigationToolbar()
    // Each AppKit toolbar owns its view. Sharing the path view would detach
    // it from the reader the first time this tab enters editing.
    private var editingNavigator: ReaderNavigationToolbar?

    init(
        reader: ReaderWindow, files: NSSplitViewItem, find: DocumentFindToolbar, ask: Selector,
        comment: @escaping (NSToolbarItem.Identifier) -> NSToolbarItem?
    ) {
        self.reader = reader
        contents = files
        self.find = find
        self.ask = ask
        self.comment = comment
        documentActions = DocumentActionToolbar(reader: reader)
        super.init()
        (window as? ReaderHostWindow)?.documentFind = find
        find.onFocusChange = { [weak self] in
            guard let self else { return }
            updateNavigationLayout()
            // The native toolbar button starts expanding before its field
            // editor takes focus. Commit the shorter path and compact pickers
            // in the same pass so the field never straddles the window edge.
            window?.contentView?.superview?.layoutSubtreeIfNeeded()
        }
        // When Files reopens, AppKit can assign its final width after the
        // split resize notification. Observe the actual column as well.
        let sidebar = files.viewController.view
        sidebar.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateNavigationLayout), name: NSView.frameDidChangeNotification, object: sidebar)
        navigator.onBack = { [weak reader] in reader?.goBack(nil) }
        navigator.onForward = { [weak reader] in reader?.goForward(nil) }
    }

    var onRevealFolder: ((URL) -> Void)? {
        get { navigator.onRevealFolder }
        set { navigator.onRevealFolder = newValue }
    }

    private var window: NSWindow? { reader?.window }
    private var writer: WritingWindow? { reader?.writer }
    private var documentURL: URL? { reader?.documentURL }
    private var selectedMode: ReaderDocumentMode {
        reader?.mode ?? .read
    }
    private var toolbarModes: [ReaderDocumentMode] {
        var modes: [ReaderDocumentMode] = [.read, .edit]
        if ReaderDistribution.current.supportsExternalTools { modes.append(.compare) }
        return modes
    }
    private lazy var readingToolbar = makeToolbar("DocumentationReader")
    private lazy var projectToolbar = makeToolbar("DocumentationProject")
    private var browsingToolbar: NSToolbar { documentURL == nil ? projectToolbar : readingToolbar }
    private var changesItem: NSToolbarItemGroup? {
        window?.toolbar?.items.first { $0.itemIdentifier == Self.compareID } as? NSToolbarItemGroup
    }

    var sidebarTitle: String {
        localized(contents.isCollapsed ? "Show Sidebar" : "Hide Sidebar")
    }

    private func makeToolbar(_ identifier: NSToolbar.Identifier) -> NSToolbar {
        let toolbar = NSToolbar(identifier: identifier)
        toolbar.delegate = self
        toolbar.centeredItemIdentifiers = [Self.workspaceID]
        toolbar.displayMode = .iconOnly
        // Let AppKit group navigation separately from the active document's
        // commands, and keep the tab strip and title bar on one surface.
        return toolbar
    }

    func showBrowser() {
        if writer == nil, window?.toolbar !== browsingToolbar {
            window?.titleVisibility = documentURL == nil ? .visible : .hidden
            window?.toolbar = browsingToolbar
            refreshWorkspace()
        }
    }

    func switchMode(canGoBack: Bool, canGoForward: Bool) {
        find.leaveDocument()
        editingNavigator = nil
        if writer != nil, documentURL != nil {
            let editing = ReaderNavigationToolbar()
            editing.onBack = navigator.onBack
            editing.onForward = navigator.onForward
            editing.onRevealFolder = navigator.onRevealFolder
            editingNavigator = editing
        }
        window?.titleVisibility = documentURL != nil ? .hidden : .visible
        let toolbar = writer == nil ? browsingToolbar : makeToolbar("DocumentationEditing")
        if let search = toolbar.items.first(where: { $0.itemIdentifier == Self.findID }) as? NSSearchToolbarItem {
            find.activate(search)
        }
        window?.toolbar = toolbar
        refreshWorkspace()
        if let documentURL, let treeRoot = reader?.treeRoot {
            editingNavigator?.update(
                documentURL: documentURL, rootURL: treeRoot,
                canGoBack: canGoBack, canGoForward: canGoForward)
        }
    }

    func setPassageReturn(_ title: String?, canGoBack: Bool) {
        navigator.setPassageReturn(title, canGoBack: canGoBack)
        editingNavigator?.setPassageReturn(title, canGoBack: canGoBack)
    }

    func showDraftDirectory(_ folder: URL, root: URL) {
        navigator.update(documentURL: folder, rootURL: root, canGoBack: false, canGoForward: false)
    }

    func updatePath(_ current: URL, root: URL, canGoBack: Bool, canGoForward: Bool, savedUntitled: () -> Void) {
        navigator.update(
            documentURL: current, rootURL: root,
            canGoBack: canGoBack, canGoForward: canGoForward)
        if writer != nil, documentURL != nil, editingNavigator == nil {
            // Saving an untitled draft gives it a real path for the first time.
            savedUntitled()
        }
        editingNavigator?.update(
            documentURL: current, rootURL: root,
            canGoBack: canGoBack, canGoForward: canGoForward)
    }

    func setHistoricalTitle(_ title: String?) { navigator.setHistoricalTitle(title) }

    func updateEditingStatus(_ status: String) {
        editingNavigator?.setEditingStatus(status, edited: writer?.hasChanges == true)
    }

    func choice(in group: NSToolbarItemGroup) -> ReaderDocumentMode? {
        let modes = toolbarModes
        let index = group.selectedIndex
        guard reader?.workspaceDestination == .work, group === changesItem,
            modes.indices.contains(index), group.subitems.indices.contains(index),
            group.subitems[index].isEnabled
        else { return nil }
        return modes[index]
    }

    func refreshModes(canEdit: @autoclosure () -> Bool, updatePull: () -> Void) {
        guard let reader else { return }
        guard reader.workspaceDestination == .work else {
            if let coveredToolbar { hideDocumentControls(in: coveredToolbar) }
            return
        }
        guard let group = changesItem else { return }
        let exploreActive = reader.exploreActive
        let modes = toolbarModes
        if let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == Self.exploreID }) {
            configureExplore(item)
        }
        // A pinned question has its own conversation. Keep Find and Comment
        // available on the document without a second chat entry.
        if let assistant = window?.toolbar?.items.first(where: { $0.itemIdentifier == Self.assistantID }),
            assistant.isHidden != exploreActive
        {
            assistant.isHidden = exploreActive
            updatePull()
        }
        updateNavigationLayout()
        let enabled = documentURL != nil || writer != nil
        if group.isEnabled != enabled { group.isEnabled = enabled }
        for (choice, segment) in zip(modes, group.subitems) {
            let available: Bool
            let hint: String
            switch choice {
            case .read:
                available = true
                hint = choice.title
            case .edit:
                available = writer != nil || canEdit()
                hint =
                    reader.comparison.isActive && !available
                    ? writingString("snapshotHelp") : writingString("edit") + " (⇧⌘E)"
            case .compare:
                available = reader.canCompareDocument
                hint = available ? choice.title + " (⇧⌘D)" : flowString("compareHint")
            }
            if segment.isEnabled != available { segment.isEnabled = available }
            if segment.toolTip != hint { segment.toolTip = hint }
        }
        let selected = modes.firstIndex(of: selectedMode) ?? 0
        if group.selectedIndex != selected { group.selectedIndex = selected }
    }

    private var workspaceItem: NSToolbarItemGroup? {
        window?.toolbar?.items.first { $0.itemIdentifier == Self.workspaceID } as? NSToolbarItemGroup
    }

    private var destinations: [ReaderWorkspaceDestination] {
        reader?.workspaceReviewsAvailable == true ? [.work, .comments, .reviews] : [.work, .comments]
    }

    private var coveredToolbar: NSToolbar?
    private var coveredControls: [NSToolbarItem] = []

    // The global switch stays mounted. A conversation covers its document
    // temporarily and must never format or save the editor underneath it.
    func refreshWorkspace() {
        guard let reader, let toolbar = window?.toolbar, let item = workspaceItem else { return }
        let choices = destinations
        let destination = reader.workspaceDestination
        if item.subitems.count != choices.count {
            // The repository origin may arrive asynchronously. Reconfigure
            // this group's segments only, leaving other windows untouched.
            item.selectedIndex = 0
            item.subitems = makeWorkspacePicker().subitems
        }
        let selected = choices.firstIndex(of: destination) ?? 0
        if item.selectedIndex != selected { item.selectedIndex = selected }
        let coveringDocument = destination != .work
        if coveredToolbar != nil && (coveredToolbar !== toolbar || !coveringDocument) {
            coveredToolbar = nil
            for control in coveredControls { control.isHidden = false }
            coveredControls.removeAll()
            if !coveringDocument {
                reader.refreshModePicker()
                writer?.updateWritingToolbar()
            }
        }
        if coveringDocument {
            if coveredToolbar !== toolbar {
                coveredToolbar = toolbar
                find.leaveDocument()
            }
            hideDocumentControls(in: toolbar)
        }
        updateNavigationLayout()
    }

    private func hideDocumentControls(in toolbar: NSToolbar) {
        let shared: Set<NSToolbarItem.Identifier> = [
            Self.workspaceID, Self.sidebarID, .flexibleSpace, .space, .toggleInspector,
        ]
        for item in toolbar.items where !item.isHidden && !shared.contains(item.itemIdentifier) {
            if !coveredControls.contains(item) { coveredControls.append(item) }
            item.isHidden = true
        }
    }

    private func makeWorkspacePicker() -> NSToolbarItemGroup {
        let choices = destinations
        let titles = choices.map(\.title)
        let item = NSToolbarItemGroup(
            itemIdentifier: Self.workspaceID, titles: titles, selectionMode: .selectOne, labels: titles,
            target: self, action: #selector(selectWorkspace(_:)))
        #if compiler(>=6.4)
            if #available(macOS 27, *) { item.role = .tabs }
        #endif
        item.label = localized("workspace", table: "WorkspaceNavigation")
        item.paletteLabel = item.label
        item.autovalidates = false
        item.visibilityPriority = .user
        for (index, button) in item.subitems.enumerated() {
            button.autovalidates = false
            button.toolTip = choices[index].help + " (⌃⌘\(index + 1))"
        }
        item.selectedIndex = choices.firstIndex(of: reader?.workspaceDestination ?? .work) ?? 0
        return item
    }

    @objc private func selectWorkspace(_ sender: NSToolbarItemGroup) {
        guard let reader, sender === workspaceItem else { return }
        // A cancelled or blocked transition leaves the previous tab active.
        defer { refreshWorkspace() }
        let index = sender.selectedIndex
        let choices = destinations
        guard window?.attachedSheet == nil, choices.indices.contains(index), sender.subitems.indices.contains(index),
            choices[index] != reader.workspaceDestination
        else { return }
        reader.showWorkspace(choices[index])
    }

    @objc func updateNavigationLayout() {
        guard let window else { return }
        let sidebar = contents.isCollapsed ? 0 : contents.viewController.view.frame.width
        // A full-height Files pane consumes most of a 520 pt title bar. At
        // narrow widths let AppKit place Files below the shared toolbar.
        let fullHeight = window.frame.width - sidebar >= 650
        if contents.allowsFullHeightLayout != fullHeight { contents.allowsFullHeightLayout = fullHeight }
        let windowButtons: CGFloat = 84
        // The native search item expands even when a translated toolbar is
        // already full. Give it space before its clear button reaches overflow.
        let toolbarWidth = window.frame.width - max(windowButtons, fullHeight ? sidebar : 0)
        let available = toolbarWidth - find.expansionWidth
        // Keep the destination labels when they fit. In narrow windows
        // collapse the secondary file picker before the main navigation.
        let hasFileToolbar = changesItem != nil
        if let item = workspaceItem {
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            let labelWidth = item.subitems.reduce(CGFloat.zero) {
                $0 + ($1.label as NSString).size(withAttributes: [.font: font]).width + ReaderChrome.actionSize
            }
            // Find can keep its full width after Escape. Budget for it when
            // choosing the workspace control so neither focus nor a visit
            // to Comments moves that control into the overflow menu.
            let searchSpace = writer?.mode == .edit ? 0 : DocumentFindToolbar.additionalWidth
            let reserved: CGFloat = hasFileToolbar ? 610 + searchSpace : 180
            let representation: NSToolbarItemGroup.ControlRepresentation =
                toolbarWidth - reserved < labelWidth ? .collapsed : .expanded
            if item.controlRepresentation != representation { item.controlRepresentation = representation }
            // In the smallest title bar even a collapsed, translated Work
            // label can push Save into overflow. Keep the menu labels.
            item.useCompactSymbols(destinations.map(\.symbol), when: hasFileToolbar && available < 520)
        }
        guard let group = changesItem, !group.isHidden else { return }
        let representation: NSToolbarItemGroup.ControlRepresentation = available >= 660 ? .expanded : .collapsed
        if group.controlRepresentation != representation { group.controlRepresentation = representation }
        writer?.updateWritingToolbarLayout(compact: available < 610)
        // Move the entire history group to overflow before sacrificing
        // document controls. Keep the path and its edited indicator visible.
        let history = window.toolbar?.items.first { $0.itemIdentifier == Self.historyID }
        let priority: NSToolbarItem.VisibilityPriority = available < 640 ? .low : .init(rawValue: 1600)
        if history?.visibilityPriority != priority { history?.visibilityPriority = priority }
        // Reserve room for both Live and Source, including longer localized
        // labels. Use the same path width when returning to Read or Compare.
        let width: CGFloat
        switch available {
        case ..<520: width = 74
        case ..<740: width = 90
        case ..<920: width = 120
        default: width = 220
        }
        (editingNavigator ?? navigator).setPathWidth(width)
    }

    private func configureExplore(_ item: NSToolbarItem) {
        guard let reader else { return }
        let visible = reader.exploreInspectorVisible
        let available = reader.exploreActive || reader.exploreAvailable
        if item.isHidden == available { item.isHidden = !available }
        if item.isEnabled != available { item.isEnabled = available }
        let resume = reader.relatedPassages.hasWorkspace && !reader.exploreActive
        let label = passageString(visible ? "close" : resume ? "resume" : "related")
        guard item.label != label || item.image == nil else { return }
        item.label = label
        item.paletteLabel = label
        item.toolTip = resume ? label + " (⌥⌘E)" : label
        item.image = NSImage(systemSymbolName: visible ? "safari.fill" : "safari", accessibilityDescription: label)
    }

    private func makeModePicker() -> NSToolbarItemGroup {
        let modes = toolbarModes
        let titles = modes.map(\.title)
        let images = modes.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.title) ?? NSImage() }
        let item = NSToolbarItemGroup(
            itemIdentifier: Self.compareID, images: images, selectionMode: .selectOne,
            labels: titles, target: reader, action: #selector(ReaderWindow.toggleChanges(_:)))
        #if compiler(>=6.4)
            if #available(macOS 27, *) { item.role = .valueSelection }
        #endif
        item.label = guidanceString("Document view")
        item.paletteLabel = item.label
        item.autovalidates = false
        item.visibilityPriority = .user
        for (index, segment) in item.subitems.enumerated() {
            segment.autovalidates = false
            segment.toolTip = titles[index]
        }
        item.selectedIndex = modes.firstIndex(of: selectedMode) ?? 0
        return item
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        if let writer, toolbar.identifier == "DocumentationEditing" {
            var navigation = [Self.sidebarID]
            if editingNavigator != nil { navigation += [Self.historyID, Self.pathID] }
            navigation += [Self.compareID, .flexibleSpace, Self.workspaceID, .flexibleSpace, Self.exploreID]
            return navigation + [Self.findID] + writer.toolbarDefaultItemIdentifiers(toolbar) + [.toggleInspector]
        }
        if toolbar.identifier == "DocumentationProject" {
            return [Self.sidebarID, .flexibleSpace, Self.workspaceID, .flexibleSpace]
        }
        return [
            Self.sidebarID, Self.historyID, Self.pathID, Self.compareID, .flexibleSpace, Self.workspaceID,
            .flexibleSpace,
            // These actions appear independently. Sharing one glass group
            // can leave its hit area over the file picker after overflow.
            Self.commentID, .space, Self.exploreID, .space, Self.assistantID, Self.findID, Self.moreID,
            .toggleInspector,
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch identifier {
        case Self.sidebarID:
            // The standard item otherwise moves to the trailing command group
            // when the system places navigational items before the title.
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.isNavigational = true
            item.visibilityPriority = .init(rawValue: 1700)
            item.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: sidebarTitle)
            item.label = sidebarTitle
            item.paletteLabel = sidebarTitle
            item.toolTip = sidebarTitle
            item.target = reader
            item.action = #selector(ReaderWindow.toggleSidebar(_:))
            return item
        case Self.pathID: return (editingNavigator ?? navigator).makePathItem(identifier: identifier)
        case Self.historyID: return (editingNavigator ?? navigator).makeHistoryItem(identifier: identifier)
        case Self.moreID: return documentActions.makeItem(identifier: identifier)
        case Self.findID: return find.makeItem(identifier: identifier)
        case Self.workspaceID: return makeWorkspacePicker()
        case Self.commentID: return comment(identifier)
        case Self.exploreID:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.target = reader
            item.action = #selector(ReaderWindow.toggleExploreInspector(_:))
            item.autovalidates = false
            item.visibilityPriority = .init(rawValue: 1800)
            configureExplore(item)
            return item
        case Self.assistantID:
            let label = assistantString("Ask Assistant")
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: label)
            item.label = label
            item.paletteLabel = label
            item.toolTip = label
            item.target = reader
            item.action = ask
            item.visibilityPriority = .init(rawValue: 1800)
            return item
        case Self.compareID: return makeModePicker()
        default: return writer?.toolbar(toolbar, itemForItemIdentifier: identifier, willBeInsertedIntoToolbar: flag)
        }
    }
}
