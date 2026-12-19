import AppKit
import ReaderRendering

@MainActor
final class ReaderWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, NSToolbarItemValidation {
    private static let sidebarID = NSToolbarItem.Identifier("filesSidebar")
    private static let commentID = NSToolbarItem.Identifier("addComment")
    private static let historyID = NSToolbarItem.Identifier("history")
    private static let editID = NSToolbarItem.Identifier("editDocument")
    private static let shareID = NSToolbarItem.Identifier("shareDocument")
    private static let propertiesID = NSToolbarItem.Identifier("properties")
    private static let compareID = NSToolbarItem.Identifier("compareDocument")
    private static let appearanceID = NSToolbarItem.Identifier("readingAppearance")
    private static let findID = NSToolbarItem.Identifier("findInDocument")
    private let split = NSSplitViewController()
    private let sidebar = ContentsSidebar()
    let reader: ReaderView
    private let comparison: DocumentReviewSession
    private lazy var documentActions = DocumentActionToolbar(documentURL: { [weak self] in self?.availableOriginalURL },
                                                             editor: { [weak self] in self?.editor })
    private let properties = DocumentPropertiesToolbar()
    private lazy var find = DocumentFindToolbar { [weak self] in self?.findTarget }
    private weak var changesItem: NSToolbarItemGroup?
    private var changedFiles: [String: GitChange] = [:]
    private var statusRequest: Task<Void, Never>?
    private var statusRoot: URL?
    private var statusBaseline: GitComparisonBaseline = .workingTree
    private var loadingStatuses = false
    private var pendingSidebarSelection: URL?
    private var readingSource: String?
    private let navigator: ReaderNavigationToolbar
    private weak var welcome: NSView?
    private let reviewSidebar: ReviewSidebar
    private let contents: NSSplitViewItem
    private let outline: NSSplitViewItem
    private var review: ReviewController?
    private var history = ReaderHistory()
    private var treeRoot: URL?
    let root: URL
    private(set) var editor: EditorMenu?
    private(set) var sharingPicker: NSSharingServicePicker?
    private var mediaWindows: [ObjectIdentifier: MediaWindow] = [:]
    var documentChanged: ((URL) -> Void)?
    var didClose: (() -> Void)?

    var documentURL: URL? { history.current?.url }

    var availableOriginalURL: URL? {
        guard readingSource != nil, let documentURL, Self.isReadableOriginal(documentURL) else { return nil }
        return documentURL
    }

    private static func isReadableOriginal(_ url: URL) -> Bool {
        guard url.resolvingSymlinksInPath().path == url.path,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return false }
        return FileManager.default.isReadableFile(atPath: url.path)
    }

    convenience init(url: URL, textSize: ReaderTextSize = .standard) throws {
        try self.init(root: Self.inferredRoot(for: url), document: url, textSize: textSize)
    }

    init(root: URL, document: URL? = nil, fragment: String? = nil, textSize: ReaderTextSize = .standard) throws {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        let reader = ReaderView()
        self.reader = reader
        let navigator = ReaderNavigationToolbar()
        self.navigator = navigator
        reviewSidebar = ReviewSidebar()
        comparison = DocumentReviewSession(reader: reader, headerView: navigator.makePathHeader(),
                                           footer: reviewSidebar.comparisonFooter)
        contents = NSSplitViewItem(sidebarWithViewController: reviewSidebar)
        contents.minimumThickness = 205
        contents.maximumThickness = 360
        contents.preferredThicknessFraction = 0.22
        contents.canCollapse = true
        contents.canCollapseFromWindowResize = true
        contents.holdingPriority = .init(260)
        outline = NSSplitViewItem(inspectorWithViewController: sidebar)
        outline.minimumThickness = 180
        outline.maximumThickness = 340
        outline.preferredThicknessFraction = 0.20
        outline.canCollapse = true
        outline.canCollapseFromWindowResize = true
        outline.holdingPriority = .init(255)
        reader.showsInlineDocumentProperties = false
        split.addSplitViewItem(contents)
        let documentPane = NSSplitViewItem(viewController: comparison)
        documentPane.minimumThickness = 310
        documentPane.holdingPriority = .defaultLow
        split.addSplitViewItem(documentPane)
        split.addSplitViewItem(outline)
        let window = ReaderHostWindow(contentViewController: split)
        super.init(window: window)
        let visibleFrame = NSScreen.main?.visibleFrame
        let initialWidth = min(1200, visibleFrame?.width ?? 1200)
        let initialHeight = max(340, min(760, (visibleFrame?.height ?? 820) - 60))
        window.setContentSize(NSSize(width: initialWidth, height: initialHeight))
        window.contentMinSize = NSSize(width: 520, height: 340)
        window.setFrameAutosaveName("Reader")
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.delegate = self
        sidebar.navigate = { [weak self] id in self?.openHeading(id) }
        reviewSidebar.onOpenFile = { [weak self] url in self?.openSidebarFile(url) }
        comparison.onLoadingFiles = { [weak self] in
            guard let self else { return }
            // Opening an already marked file uses the same range as its badge.
            // Don't drop the visible selection while the snapshots load.
            guard statusRoot != repositoryRoot || statusBaseline != comparison.baseline else { return }
            pendingSidebarSelection = nil
            setStatuses(nil, root: repositoryRoot, loading: true)
        }
        comparison.onChangedFiles = { [weak self] files in
            guard let self else { return }
            if comparison.isActive {
                setStatuses(files, root: repositoryRoot)
            } else {
                // Branch badges must never activate working-copy comparisons.
                if statusBaseline != .workingTree { setStatuses(nil, root: repositoryRoot, loading: true) }
                refreshFileStatuses()
            }
        }
        comparison.onShowProperties = { [weak self] in self?.properties.show() }
        comparison.onModeChanged = { [weak self] in
            guard let self else { return }
            history.setReview(comparison.isActive ? comparison.baseline : nil,
                              readingViewport: reader.contentView.bounds.origin)
            updateDocumentPresentation()
            updateReviewActions()
        }
        reader.onMedia = { [weak self] media in self?.present(media) }
        reader.onFullScreenMedia = { [weak self] media in self?.present(media, fullScreen: true) }
        reader.onOpenDocument = { [weak self] url, fragment in self?.navigate(to: url, fragment: fragment) }
        reader.onHeadingLink = { [weak self] id in self?.openHeading(id) }
        reader.onExternalLink = { url in NSWorkspace.shared.open(url) }
        navigator.onBack = { [weak self] in self?.goBack(nil) }
        navigator.onForward = { [weak self] in self?.goForward(nil) }
        navigator.onRevealFolder = { [weak self] folder in
            self?.contents.isCollapsed = false
            self?.reviewSidebar.revealFolder(folder)
        }
        let review = ReviewController(reader: reader, window: window)
        self.review = review
        review.sidebar = reviewSidebar
        review.showAnnotations = { [weak contents] in contents?.isCollapsed = false }
        review.load()
        setTextSize(textSize)

        if let document {
            let entry = ReaderHistory.Entry(url: document.resolvingSymlinksInPath(), fragment: fragment)
            try display(entry)
            history.navigate(to: entry, leaving: nil) { _ in true }
            restore(entry, in: reader)
        } else {
            window.title = FileManager.default.displayName(atPath: self.root.path)
            showWelcome()
        }

        properties.hostWindow = window
        let toolbar = NSToolbar(identifier: "DocumentationReader")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.titleVisibility = .visible
        window.initialFirstResponder = reader.textView
        updateNavigation()
        updateDocumentPresentation()
        refreshFileStatuses()
    }

    private func showWelcome() {
        let icon = NSImageView(image: NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 32, weight: .light)
        icon.contentTintColor = .tertiaryLabelColor
        icon.setAccessibilityElement(false)
        let title = NSTextField(labelWithString: localized("toolbar.chooseDocument"))
        title.font = .systemFont(ofSize: 19, weight: .semibold)
        let detail = NSTextField(wrappingLabelWithString: localized("toolbar.chooseDocumentDetail"))
        detail.alignment = .center
        detail.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [icon, title, detail])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(12, after: icon)
        stack.translatesAutoresizingMaskIntoConstraints = false
        reader.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: reader.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: reader.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: reader.widthAnchor, constant: -36)
        ])
        welcome = stack
    }

    required init?(coder: NSCoder) { nil }

    static func inferredRoot(for file: URL) -> URL {
        let directory = file.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent()
        var candidate = directory
        while candidate.path != "/" {
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent(".git").path) { return candidate }
            candidate = candidate.deletingLastPathComponent()
        }
        return directory
    }

    private func openHeading(_ fragment: String) {
        if let documentURL { navigate(to: documentURL, fragment: fragment) }
    }

    private static func label(for status: GitChange.Status) -> String {
        switch status {
        case .added, .untracked: return localized("comparison.added")
        case .deleted: return localized("comparison.removed")
        case .renamed: return localized("comparison.renamed")
        default: return localized("comparison.modified")
        }
    }

    private static func repository(containing file: URL) -> URL? {
        let candidate = inferredRoot(for: file)
        return FileManager.default.fileExists(atPath: candidate.appendingPathComponent(".git").path) ? candidate : nil
    }

    private var repositoryRoot: URL? {
        if let root = history.current?.snapshotRoot {
            return FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path) ? root : nil
        }
        return Self.repository(containing: documentURL ?? root.appendingPathComponent("README.md"))
    }

    private var isInRepository: Bool { documentURL != nil && repositoryRoot != nil }

    private func setStatuses(_ files: [GitChange]?, root: URL?, loading: Bool = false) {
        statusRoot = root
        statusBaseline = comparison.isActive ? comparison.baseline : .workingTree
        loadingStatuses = loading && root != nil
        changedFiles = Dictionary((files ?? []).map { ($0.url.path, $0) }, uniquingKeysWith: { _, latest in latest })
        reviewSidebar.setChangedFiles(files?.map { ($0.url, Self.label(for: $0.status)) }, root: root, loading: loadingStatuses)

        // The disk tree can finish before Git. Only complete a still-current
        // sidebar click, never an ordinary link, Back, or an explicit toggle.
        guard !loadingStatuses, let pending = pendingSidebarSelection else { return }
        pendingSidebarSelection = nil
        guard files != nil, documentURL == pending, window?.attachedSheet == nil else { return }
        let marked = changedFiles[pending.path] != nil
        if marked != comparison.isActive {
            comparison.toggle(for: pending, baseline: .workingTree, root: root)
        }
    }

    private func cancelStatusRequest() {
        statusRequest?.cancel()
        statusRequest = nil
    }

    private func refreshFileStatuses() {
        cancelStatusRequest()
        guard !comparison.isActive else { return }
        let repo = repositoryRoot
        if statusRoot != repo { setStatuses(nil, root: repo, loading: repo != nil) }
        guard let repo else { return }
        statusRequest = Task { [weak self] in
            let files = try? await GitInspection().changes(in: repo)
            guard !Task.isCancelled, let self, !comparison.isActive, repositoryRoot == repo else { return }
            statusRequest = nil
            setStatuses(files, root: repo)
        }
    }

    private func openSidebarFile(_ item: URL) {
        guard window?.attachedSheet == nil else { return }
        // Directory enumeration can return a different alias for the same
        // volume (e.g. /private/var vs /var). Preserve lexical Git paths when
        // present, including missing files and replaced parent directories.
        let url = changedFiles[item.path]?.url ?? item.resolvingSymlinksInPath()
        let marked = changedFiles[url.path] != nil
        let pending = (loadingStatuses || statusRequest != nil) && !marked
        if documentURL?.path != url.path {
            navigate(to: url, fromSidebar: true)
        }
        guard documentURL?.path == url.path else { return }
        if pending && (loadingStatuses || statusRequest != nil) {
            pendingSidebarSelection = documentURL
        } else if marked != comparison.isActive {
            pendingSidebarSelection = nil
            guard refreshReadingCopy() else { return }
            cancelStatusRequest()
            comparison.toggle(for: url, baseline: .workingTree, root: repositoryRoot)
        }
    }

    private func updateDocumentPresentation() {
        find.update(document: documentURL)
        properties.update(comparison.displayedProperties, baseline: comparison.propertyBaseline,
                          comparesVersions: comparison.hasPropertyChanges, showsBefore: comparison.showsBefore)
        sidebar.update(comparison.focusedReader.headings, selected: history.current?.fragment,
                       status: documentURL == nil ? localized("toolbar.chooseDocument") : nil)
    }

    private func updateReviewActions() {
        let enabled = isInRepository || comparison.isActive
        let title = localized(comparison.isActive ? "toolbar.hideChanges" : "toolbar.compare")
        changesItem?.setSelected(comparison.isActive, at: 0)
        changesItem?.isEnabled = enabled
        changesItem?.subitems.first?.isEnabled = enabled
        changesItem?.label = title
        changesItem?.subitems.first?.label = title
        changesItem?.subitems.first?.image?.accessibilityDescription = title
        changesItem?.toolTip = enabled ? title : localized("toolbar.noRepository")
        changesItem?.subitems.first?.toolTip = changesItem?.toolTip
        review?.isComparisonActive = comparison.isActive
    }

    @objc func toggleChanges(_ sender: Any?) {
        defer { changesItem?.setSelected(comparison.isActive, at: 0) }
        guard window?.attachedSheet == nil, let documentURL, isInRepository || comparison.isActive else { return }
        guard refreshReadingCopy() else { return }
        cancelStatusRequest()
        pendingSidebarSelection = nil
        comparison.toggle(for: documentURL, root: repositoryRoot)
    }

    @objc func refreshChanges(_ sender: Any?) {
        guard window?.attachedSheet == nil, refreshReadingCopy() else { return }
        reviewSidebar.refreshFiles()
        if comparison.isActive, let documentURL {
            var entry = history.current
            entry?.viewport = currentViewport
            comparison.refresh(for: documentURL, restore: entry, root: repositoryRoot)
        } else {
            refreshFileStatuses()
        }
    }

    func comparisonBaselineMenu() -> NSMenu? {
        comparison.isActive ? reviewSidebar.comparisonFooter.makeBaselineMenu() : nil
    }

    @objc func showRenderedComparison(_ sender: Any?) { comparison.setRenderMode(.rendered) }
    @objc func showRawComparison(_ sender: Any?) { comparison.setRenderMode(.raw) }
    @objc func showInlineComparison(_ sender: Any?) { comparison.setDisplayMode(.inline) }
    @objc func showSideBySideComparison(_ sender: Any?) { comparison.setDisplayMode(.sideBySide) }

    private var currentViewport: CGPoint? {
        comparison.isLoading ? history.current?.viewport : comparison.focusedReader.contentView.bounds.origin
    }

    func navigate(to url: URL, fragment: String? = nil, fromSidebar: Bool = false) {
        guard window?.attachedSheet == nil else { return }
        // An earlier snapshot may still link to a file by its pre-rename path.
        let change = fromSidebar || comparison.isActive ? changedFiles[url.path] ?? changedFiles.values.first {
            guard let old = $0.oldPath else { return false }
            return $0.root.appendingPathComponent(old).path == url.path
        } : nil
        let target = change?.url ?? url
        let sameFile = documentURL?.path == target.path
        let snapshotRoot = change?.root ?? (sameFile ? history.current?.snapshotRoot : nil)
        let path = snapshotRoot == nil ? target.resolvingSymlinksInPath() : target.standardizedFileURL
        let destinationRoot = snapshotRoot ?? Self.repository(containing: path)
        let review: ReaderHistory.Review?
        if sameFile {
            review = history.current?.review
        } else if fromSidebar && !loadingStatuses && change == nil {
            review = nil
        } else if comparison.isActive, let destinationRoot {
            review = .init(baseline: destinationRoot == repositoryRoot ? comparison.baseline : .workingTree)
        } else if fromSidebar, change != nil {
            review = .init(baseline: .workingTree)
        } else {
            review = nil
        }
        let entry = ReaderHistory.Entry(url: path, fragment: fragment, review: review, snapshotRoot: snapshotRoot)
        if history.current?.url == entry.url && history.current?.fragment == fragment {
            if let fragment {
                if comparison.isLoading { comparison.updatePendingDestination(entry) }
                else { comparison.focusedReader.scrollToHeading(id: fragment) }
            }
            return
        }
        var result = history
        if result.navigate(to: entry, leaving: currentViewport, load: load) { finishNavigation(result) }
    }

    @objc func goBack(_ sender: Any?) {
        guard window?.attachedSheet == nil else { return }
        var result = history
        if result.goBack(leaving: currentViewport, load: load) { finishNavigation(result) }
    }

    @objc func goForward(_ sender: Any?) {
        guard window?.attachedSheet == nil else { return }
        var result = history
        if result.goForward(leaving: currentViewport, load: load) { finishNavigation(result) }
    }

    private func load(_ entry: ReaderHistory.Entry) -> Bool {
        do {
            try display(entry)
            return true
        } catch {
            if let documentURL { reviewSidebar.revealFile(documentURL) }
            if let window {
                ProblemReporter.shared.present(error, during: .opening, in: window)
            }
            return false
        }
    }

    private func display(_ entry: ReaderHistory.Entry, reloading: Bool = false) throws {
        guard entry.url != documentURL || reloading else { return }
        let original: String?
        if Self.isReadableOriginal(entry.url) {
            // A branch snapshot can be readable even if the working file is not UTF-8.
            if reloading || (entry.snapshotRoot != nil && entry.review != nil) {
                original = try? String(contentsOf: entry.url, encoding: .utf8)
            } else {
                original = try String(contentsOf: entry.url, encoding: .utf8)
            }
        } else if entry.snapshotRoot != nil || reloading {
            original = nil
        } else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: entry.url])
        }
        if reloading, readingSource == original { return }
        try reader.showDocument(original ?? localized("comparison.deletedDocument"), at: entry.url)
        readingSource = original
        welcome?.removeFromSuperview()
        window?.title = FileManager.default.displayName(atPath: entry.url.path)
        window?.representedURL = original == nil ? nil : entry.url
        if original != nil {
            let editor = EditorMenu(file: entry.url)
            editor.window = window
            self.editor = editor
            sharingPicker = NSSharingServicePicker(items: [entry.url])
            review?.openDocument(at: entry.url)
        } else {
            editor = nil
            sharingPicker = nil
            review?.closeDocument()
        }
    }

    @discardableResult
    private func refreshReadingCopy() -> Bool {
        guard let entry = history.current else { return true }
        let viewport = reader.contentView.bounds.origin
        do {
            try display(entry, reloading: true)
            reader.restoreScrollPosition(viewport)
            documentActions.refresh()
            updateDocumentPresentation()
            updateReviewActions()
            return true
        } catch {
            if let window {
                ProblemReporter.shared.present(error, during: .opening, in: window)
            }
            return false
        }
    }

    private func restore(_ entry: ReaderHistory.Entry, in target: ReaderView) {
        if let viewport = entry.viewport {
            target.restoreScrollPosition(viewport)
        } else if let fragment = entry.fragment {
            target.scrollToHeading(id: fragment)
        } else {
            target.textView.scrollToBeginningOfDocument(nil)
        }
    }

    private func finishNavigation(_ next: ReaderHistory) {
        guard let entry = next.current else { return }
        let changed = entry.url != documentURL
        pendingSidebarSelection = nil
        history = next
        updateNavigation()
        if let review = entry.review {
            cancelStatusRequest()
            if let position = review.readingViewport { reader.restoreScrollPosition(position) }
            if !comparison.isActive {
                comparison.toggle(for: entry.url, baseline: review.baseline, restore: entry, root: repositoryRoot)
            } else if changed || comparison.baseline != review.baseline {
                comparison.refresh(for: entry.url, restore: entry, baseline: review.baseline, root: repositoryRoot)
            } else if comparison.isLoading {
                comparison.updatePendingDestination(entry)
            } else {
                restore(entry, in: comparison.focusedReader)
            }
        } else {
            if comparison.isActive { comparison.toggle(for: entry.url) }
            else if changed { refreshFileStatuses() }
            restore(entry, in: reader)
        }
        updateDocumentPresentation()
        if changed { documentChanged?(entry.url) }
    }

    private func updateNavigation() {
        let current = documentURL ?? root
        if statusRoot != repositoryRoot {
            cancelStatusRequest()
            setStatuses(nil, root: repositoryRoot, loading: repositoryRoot != nil)
        }
        let visibleRoot = current.pathComponents.starts(with: root.pathComponents)
            ? root : repositoryRoot ?? Self.inferredRoot(for: current)
        if visibleRoot != treeRoot {
            reviewSidebar.setRepositoryRoot(visibleRoot)
            treeRoot = visibleRoot
        }
        if let documentURL { reviewSidebar.revealFile(documentURL) }
        navigator.update(documentURL: current, rootURL: visibleRoot,
                         canGoBack: history.canGoBack, canGoForward: history.canGoForward)
        documentActions.refresh()
        updateReviewActions()
    }

    func populateReviewMenu(_ menu: NSMenu) { review?.populateMenu(menu) }

    private var findTarget: NSTextView? {
        guard let window = window as? ReaderHostWindow,
            comparison.isReady || (!comparison.isLoading && readingSource != nil)
        else { return nil }
        if let active = window.lastFocusedReader, active.window === window,
            !active.isHiddenOrHasHiddenAncestor, !active.textView.string.isEmpty
        {
            return active.textView
        }
        return comparison.focusedReader.textView
    }

    @objc func findInDocument(_ sender: NSMenuItem) {
        guard let action = NSTextFinder.Action(rawValue: sender.tag) else { return }
        find.perform(action)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard window?.attachedSheet == nil, NSApp.keyWindow == nil || NSApp.keyWindow === window else { return false }
        switch item.action {
        case #selector(findInDocument(_:)): return findTarget != nil
        case #selector(goBack(_:)): return history.canGoBack
        case #selector(goForward(_:)): return history.canGoForward
        case #selector(printMarkdown(_:)): return canPrint
        case #selector(showInFinder(_:)): return availableOriginalURL != nil
        case #selector(toggleChanges(_:)):
            item.title = localized(comparison.isActive ? "toolbar.hideChanges" : "toolbar.compare")
            item.state = comparison.isActive ? .on : .off
            return isInRepository || comparison.isActive
        case #selector(refreshChanges(_:)): return repositoryRoot != nil
        case #selector(showRenderedComparison(_:)), #selector(showRawComparison(_:)):
            guard comparison.isReady else {
                item.state = .off
                return false
            }
            let mode: DocumentChangesView.RenderMode =
                item.action == #selector(showRawComparison(_:)) ? .raw : .rendered
            item.state =
                comparison.hasMixedRendering ? .mixed : (comparison.renderMode == mode ? .on : .off)
            return true
        case #selector(showInlineComparison(_:)):
            item.state = comparison.isReady && comparison.displayMode == .inline ? .on : .off
            return comparison.isReady
        case #selector(showSideBySideComparison(_:)):
            item.state = comparison.isReady && comparison.displayMode == .sideBySide ? .on : .off
            return comparison.isReady
        case #selector(toggleSidebar(_:)):
            item.title = sidebarTitle
            item.state = contents.isCollapsed ? .off : .on
            return true
        case #selector(toggleOutline(_:)):
            item.title = localized(outline.isCollapsed ? "Show Outline" : "Hide Outline")
            item.state = outline.isCollapsed ? .off : .on
            return true
        case #selector(showDocumentProperties(_:)): return properties.hasProperties
        default: return true
        }
    }

    @objc func showDocumentProperties(_ sender: Any?) { properties.toggle(sender) }

    @objc func showInFinder(_ sender: Any?) {
        guard window?.attachedSheet == nil, let url = availableOriginalURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private var canPrint: Bool {
        comparison.isActive ? comparison.canPrint : readingSource != nil
    }

    @objc func printMarkdown(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, canPrint,
              let operation = comparison.isReady ? comparison.printOperation() : reader.printOperation() else { return }
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    func setTextSize(_ size: ReaderTextSize) {
        reader.textSize = size
        comparison.setTextSize(size)
    }

    private var sidebarTitle: String {
        localized(contents.isCollapsed ? "Show Sidebar" : "Hide Sidebar")
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.itemIdentifier == Self.compareID { return window?.attachedSheet == nil && (isInRepository || comparison.isActive) }
        if item.itemIdentifier == Self.sidebarID, item.label != sidebarTitle {
            item.label = sidebarTitle
            item.toolTip = sidebarTitle
            item.image?.accessibilityDescription = sidebarTitle
        }
        return window?.attachedSheet == nil
    }

    @objc func toggleSidebar(_ sender: Any?) {
        guard window?.attachedSheet == nil else { return }
        split.toggleSidebar(sender)
        window?.toolbar?.validateVisibleItems()
    }
    @objc func toggleOutline(_ sender: Any?) { split.toggleInspector(sender) }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let navigation: [NSToolbarItem.Identifier] = [Self.sidebarID, Self.historyID, .flexibleSpace]
        let review: [NSToolbarItem.Identifier] = [Self.compareID, Self.commentID]
        let actions: [NSToolbarItem.Identifier] = [Self.editID, Self.shareID]
        let reading: [NSToolbarItem.Identifier] = [
            Self.appearanceID, Self.propertiesID, Self.findID, .toggleInspector,
        ]
        return navigation + review + [.space] + actions + [.space] + reading
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch identifier {
        case Self.sidebarID:
            // The standard item otherwise moves to the trailing command group
            // when the system places navigational items before the title.
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.isNavigational = true
            item.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: sidebarTitle)
            item.label = sidebarTitle
            item.paletteLabel = sidebarTitle
            item.toolTip = sidebarTitle
            item.target = self
            item.action = #selector(toggleSidebar(_:))
            return item
        case Self.historyID: return navigator.makeHistoryItem(identifier: identifier)
        case Self.appearanceID:
            return ReadingPreferences.shared.makeAppearanceItem(identifier: identifier)
        case Self.findID: return find.makeItem(identifier: identifier)
        case Self.commentID: return review?.makeCommentItem(identifier: identifier)
        case Self.editID: return documentActions.makeEditorItem(identifier: identifier)
        case Self.shareID: return documentActions.makeShareItem(identifier: identifier)
        case Self.propertiesID: return properties.makeItem(identifier: identifier)
        case Self.compareID:
            let label = localized("toolbar.compare")
            let image =
                NSImage(systemSymbolName: "plus.forwardslash.minus", accessibilityDescription: label)
                ?? NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: label)
            guard let image else { return nil }
            let item = NSToolbarItemGroup(
                itemIdentifier: identifier, images: [image], selectionMode: .selectAny,
                labels: nil, target: self, action: #selector(toggleChanges(_:)))
            item.label = label
            item.paletteLabel = label
            item.toolTip = label
            item.autovalidates = false
            item.subitems.first?.autovalidates = false
            item.visibilityPriority = .high
            changesItem = item
            return item
        default: return nil
        }
    }

    private func present(_ media: ReaderMedia, fullScreen: Bool = false) {
        let controller = MediaWindow(media, closeAfterFullScreen: fullScreen)
        let key = ObjectIdentifier(controller)
        controller.didClose = { [weak self] in self?.mediaWindows.removeValue(forKey: key) }
        mediaWindows[key] = controller
        controller.showWindow(nil)
        if fullScreen { controller.window?.toggleFullScreen(nil) }
    }

    func windowWillClose(_ notification: Notification) {
        cancelStatusRequest()
        for controller in Array(mediaWindows.values) { controller.close() }
        didClose?()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if window?.attachedSheet == nil, let documentURL, Self.isReadableOriginal(documentURL) != (readingSource != nil) {
            refreshReadingCopy()
        }
        documentActions.refresh()
        updateReviewActions()
        if !comparison.isActive { refreshFileStatuses() }
    }
}
