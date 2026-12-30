import AppKit
import ReaderRendering

/// Window-level navigation stays mounted as the document changes modes.
@MainActor
final class ReaderToolbar: NSObject, NSToolbarDelegate {
    static let sidebarID = NSToolbarItem.Identifier("filesSidebar")
    static let workspaceID = NSToolbarItem.Identifier("workspaceDestination")
    private static let pathID = NSToolbarItem.Identifier("documentPath")
    private static let historyID = NSToolbarItem.Identifier("history")
    private static let moreID = NSToolbarItem.Identifier("more")
    static let findID = NSToolbarItem.Identifier("findInDocument")

    private weak var reader: ReaderWindow?
    private let contents: NSSplitViewItem
    private let documentActions: DocumentActionToolbar
    private let find: DocumentFindToolbar
    private let navigator = ReaderNavigationToolbar()

    init(reader: ReaderWindow, files: NSSplitViewItem, find: DocumentFindToolbar) {
        self.reader = reader
        contents = files
        self.find = find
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
    private lazy var readingToolbar = makeToolbar("DocumentationReader")
    private lazy var projectToolbar = makeToolbar("DocumentationProject")
    private lazy var untitledToolbar = makeToolbar("DocumentationUntitled")
    private var browsingToolbar: NSToolbar {
        if documentURL != nil { return readingToolbar }
        return writer == nil ? projectToolbar : untitledToolbar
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
        guard window?.toolbar !== browsingToolbar else { return }
        window?.titleVisibility = documentURL == nil ? .visible : .hidden
        window?.toolbar = browsingToolbar
        if let search = browsingToolbar.items.first(where: { $0.itemIdentifier == Self.findID }) as? NSSearchToolbarItem
        {
            find.activate(search)
        }
        refreshWorkspace()
    }

    func switchMode() {
        find.leaveDocument()
        showBrowser()
        if writer == nil { navigator.setEditingStatus("", edited: false) }
    }

    func setPassageReturn(_ title: String?, canGoBack: Bool) {
        navigator.setPassageReturn(title, canGoBack: canGoBack)
    }

    func showDraftDirectory(_ folder: URL, root: URL) {
        navigator.update(documentURL: folder, rootURL: root, canGoBack: false, canGoForward: false)
    }

    func updatePath(_ current: URL, root: URL, canGoBack: Bool, canGoForward: Bool) {
        navigator.update(
            documentURL: current, rootURL: root,
            canGoBack: canGoBack, canGoForward: canGoForward)
    }

    func setHistoricalTitle(_ title: String?) { navigator.setHistoricalTitle(title) }

    func updateEditingStatus(_ status: String) {
        navigator.setEditingStatus(status, edited: writer?.hasChanges == true)
    }

    func refreshModes() {
        guard let reader, let toolbar = window?.toolbar else { return }
        let covered = reader.reviewContent != nil || reader.workspaceDestination != .work
        if covered { find.leaveDocument() }
        // History and the path describe the current tab, even under a
        // discussion or report. Only commands targeting hidden text leave.
        for item in toolbar.items {
            let hide: Bool
            switch item.itemIdentifier {
            case Self.findID: hide = covered || writer?.mode == .edit
            case Self.moreID: hide = covered
            default: continue
            }
            if item.isHidden != hide { item.isHidden = hide }
        }
        updateNavigationLayout()
    }

    private var workspaceItem: NSToolbarItemGroup? {
        window?.toolbar?.items.first { $0.itemIdentifier == Self.workspaceID } as? NSToolbarItemGroup
    }

    private var destinations: [ReaderWorkspaceDestination] {
        reader?.workspaceReviewsAvailable == true ? [.work, .comments, .reviews] : [.work, .comments]
    }

    // A conversation covers its document without unmounting the toolbar.
    func refreshWorkspace(updatingModes: Bool = true) {
        guard let reader, let item = workspaceItem else { return }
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
        if updatingModes { refreshModes() }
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

    // Resizing lays the toolbar out on every step, but titles rarely change.
    private var measuredLabels: (titles: [String], width: CGFloat) = ([], 0)

    private func width(ofLabels titles: [String]) -> CGFloat {
        if measuredLabels.titles != titles {
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            let width = titles.reduce(CGFloat.zero) {
                $0 + ($1 as NSString).size(withAttributes: [.font: font]).width + ReaderChrome.actionSize
            }
            measuredLabels = (titles, width)
        }
        return measuredLabels.width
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
        let hasFileToolbar = documentURL != nil || writer != nil
        if let item = workspaceItem {
            let labelWidth = width(ofLabels: item.subitems.map(\.label))
            // Find can keep its full width after Escape. Budget for it when
            // choosing the workspace control so neither focus nor a visit
            // to Comments moves that control into the overflow menu.
            let searchSpace = DocumentFindToolbar.additionalWidth
            let reserved: CGFloat = hasFileToolbar ? 360 + searchSpace : 180
            let representation: NSToolbarItemGroup.ControlRepresentation =
                toolbarWidth - reserved < labelWidth ? .collapsed : .expanded
            if item.controlRepresentation != representation { item.controlRepresentation = representation }
            item.useCompactSymbols(destinations.map(\.symbol), when: hasFileToolbar && available < 520)
        }
        guard hasFileToolbar else { return }
        // Move the entire history group to overflow before sacrificing
        // document controls. Keep the path and its edited indicator visible.
        let history = window.toolbar?.items.first { $0.itemIdentifier == Self.historyID }
        let priority: NSToolbarItem.VisibilityPriority = available < 640 ? .low : .init(rawValue: 1600)
        if history?.visibilityPriority != priority { history?.visibilityPriority = priority }
        let width: CGFloat
        switch available {
        case ..<520: width = 74
        case ..<740: width = 90
        case ..<920: width = 120
        default: width = 220
        }
        navigator.setPathWidth(width)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        if toolbar.identifier == "DocumentationUntitled" {
            return [
                Self.sidebarID, .flexibleSpace, Self.workspaceID, .flexibleSpace, Self.findID, Self.moreID,
                .toggleInspector,
            ]
        }
        if toolbar.identifier == "DocumentationProject" {
            return [Self.sidebarID, .flexibleSpace, Self.workspaceID, .flexibleSpace]
        }
        return [
            Self.sidebarID, Self.historyID, Self.pathID, .flexibleSpace, Self.workspaceID,
            .flexibleSpace, Self.findID, Self.moreID,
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
        case Self.pathID: return navigator.makePathItem(identifier: identifier)
        case Self.historyID: return navigator.makeHistoryItem(identifier: identifier)
        case Self.moreID: return documentActions.makeItem(identifier: identifier)
        case Self.findID: return find.makeItem(identifier: identifier)
        case Self.workspaceID: return makeWorkspacePicker()
        default: return nil
        }
    }
}
