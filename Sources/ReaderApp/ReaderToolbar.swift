import AppKit

/// AppKit synchronizes items across toolbars with the same identifier. Keep
/// the project, reader and editor toolbars separate and switch only this
/// window's active instance. Commands still target the reader or writer.
@MainActor
final class ReaderToolbar: NSObject, NSToolbarDelegate {
    static let sidebarID = NSToolbarItem.Identifier("filesSidebar")
    static let pullID = NSToolbarItem.Identifier("openPullRequest")
    private static let commentID = NSToolbarItem.Identifier("addComment")
    private static let pathID = NSToolbarItem.Identifier("documentPath")
    private static let historyID = NSToolbarItem.Identifier("history")
    private static let moreID = NSToolbarItem.Identifier("more")
    static let exploreID = NSToolbarItem.Identifier("explorePassage")
    static let assistantID = NSToolbarItem.Identifier("askAssistant")
    static let compareID = NSToolbarItem.Identifier("compareDocument")
    private static let findID = NSToolbarItem.Identifier("findInDocument")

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
        if identifier == "DocumentationReader" || identifier == "DocumentationEditing" {
            toolbar.centeredItemIdentifiers = [Self.compareID]
        }
        toolbar.displayMode = .iconOnly
        // Let AppKit group navigation separately from the active document's
        // commands, and keep the tab strip and title bar on one surface.
        return toolbar
    }

    func showBrowser() {
        if writer == nil, window?.toolbar !== browsingToolbar {
            window?.titleVisibility = documentURL == nil ? .visible : .hidden
            window?.toolbar = browsingToolbar
        }
    }

    func switchMode(canGoBack: Bool, canGoForward: Bool) {
        editingNavigator = nil
        if writer != nil, documentURL != nil {
            let editing = ReaderNavigationToolbar()
            editing.onBack = navigator.onBack
            editing.onForward = navigator.onForward
            editing.onRevealFolder = navigator.onRevealFolder
            editingNavigator = editing
        }
        window?.titleVisibility = documentURL != nil ? .hidden : .visible
        window?.toolbar = writer == nil ? browsingToolbar : makeToolbar("DocumentationEditing")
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
        guard group === changesItem, modes.indices.contains(index), group.subitems.indices.contains(index),
            group.subitems[index].isEnabled
        else { return nil }
        return modes[index]
    }

    func refreshModes(canEdit: @autoclosure () -> Bool, inRepository: @autoclosure () -> Bool, updatePull: () -> Void) {
        guard let reader else { return }
        let exploreActive = reader.exploreActive
        guard let group = changesItem else { return }
        let modes = toolbarModes
        if let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == Self.exploreID }) {
            configureExplore(item)
        }
        // A pinned question has its own conversation. Keep Find and Comment
        // available on the document, without a second chat entry or PR launcher.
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
                hint = writer != nil && documentURL == nil ? writingString("saveToRead") : choice.title
            case .edit:
                available = writer != nil || canEdit()
                hint =
                    reader.comparison.isActive && !available
                    ? writingString("snapshotHelp") : writingString("edit") + " (⇧⌘E)"
            case .compare:
                available = inRepository() || reader.comparison.isActive
                hint = available ? choice.title + " (⇧⌘D)" : localized("toolbar.noRepository")
            }
            if segment.isEnabled != available { segment.isEnabled = available }
            if segment.toolTip != hint { segment.toolTip = hint }
        }
        let selected = modes.firstIndex(of: selectedMode) ?? 0
        if group.selectedIndex != selected { group.selectedIndex = selected }
    }

    // Let the same available width choose the mode control's representation
    // in every mode. AppKit otherwise collapses it for the extra writing
    // actions before moving any of those actions into overflow.
    @objc func updateNavigationLayout() {
        guard let window, let group = changesItem else { return }
        let sidebar = contents.isCollapsed ? 0 : contents.viewController.view.frame.width
        // A full-height Files pane consumes most of a 520 pt title bar. At
        // narrow widths let AppKit place Files below the shared toolbar.
        let fullHeight = window.frame.width - sidebar >= 650
        if contents.allowsFullHeightLayout != fullHeight { contents.allowsFullHeightLayout = fullHeight }
        let windowButtons: CGFloat = 84
        let available = window.frame.width - max(windowButtons, fullHeight ? sidebar : 0)
        // Preserve one-click access between full labels and a single popup.
        let expanded = available >= 660
        let symbols = available < 520 || (expanded && available < 820)
        group.useCompactSymbols(toolbarModes.map(\.symbol), when: symbols)
        let representation: NSToolbarItemGroup.ControlRepresentation = expanded ? .expanded : .collapsed
        if group.controlRepresentation != representation { group.controlRepresentation = representation }
        writer?.updateWritingStylePicker(compact: available < 610)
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
        let item = NSToolbarItemGroup(
            itemIdentifier: Self.compareID, titles: titles, selectionMode: .selectOne,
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
            navigation += [.flexibleSpace, Self.compareID, Self.exploreID]
            return navigation + writer.toolbarDefaultItemIdentifiers(toolbar) + [.toggleInspector]
        }
        if toolbar.identifier == "DocumentationProject" {
            return ReaderDistribution.current.supportsExternalTools
                ? [Self.sidebarID, .flexibleSpace, Self.pullID] : [Self.sidebarID, .flexibleSpace]
        }
        var navigation: [NSToolbarItem.Identifier] = [
            Self.sidebarID, Self.historyID, Self.pathID, .flexibleSpace, Self.compareID, .flexibleSpace,
        ]
        if ReaderDistribution.current.supportsExternalTools { navigation.append(Self.pullID) }
        return navigation + [
            Self.commentID, Self.exploreID, Self.assistantID, Self.findID, Self.moreID,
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
        case Self.findID:
            let item = find.makeItem(identifier: identifier)
            item.visibilityPriority = .user
            return item
        case Self.pullID:
            let item = NSToolbarItem(itemIdentifier: identifier)
            let label = PullRequestWorkspace.Action.open.title
            item.image =
                NSImage(systemSymbolName: "arrow.triangle.pull", accessibilityDescription: label)
                ?? NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: label)
            item.label = label
            item.paletteLabel = label
            item.toolTip = label + " (⇧⌘P)"
            item.target = reader
            item.action = #selector(ReaderWindow.reviewPullRequest)
            return item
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
