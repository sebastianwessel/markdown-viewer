import AppKit
import ReaderRendering

@MainActor
final class ReaderWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, NSToolbarItemValidation {
    private static let sidebarID = NSToolbarItem.Identifier("filesSidebar")
    private static let pullID = NSToolbarItem.Identifier("openPullRequest")
    private static let commentID = NSToolbarItem.Identifier("addComment")
    private static let historyID = NSToolbarItem.Identifier("history")
    private static let moreID = NSToolbarItem.Identifier("more")
    private static let assistantID = NSToolbarItem.Identifier("askAssistant")
    private static let compareID = NSToolbarItem.Identifier("compareDocument")
    private static let findID = NSToolbarItem.Identifier("findInDocument")
    private let split = ReaderSplitViewController()
    private let sidebar = ContentsSidebar()
    let reader: ReaderView
    private let comparison: DocumentReviewSession
    private lazy var documentActions = DocumentActionToolbar(reader: self)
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
    private var chat: (assistant: ReviewAssistant, revision: UUID?, selection: String?)?
    var activeAssistant: ReviewAssistant? { chat?.assistant }
    private weak var chatSelectionReader: ReaderView?
    private var chatSelectionRange = NSRange()
    private var inspectorWasCollapsed: Bool?
    private var navigationWidth: CGFloat?
    private var chatWidth: CGFloat?
    private var inspectorObservation: NSKeyValueObservation?
    private let navigator: ReaderNavigationToolbar
    private weak var welcome: NSView?
    private let reviewSidebar: ReviewSidebar
    private let contents: NSSplitViewItem
    private let outline: NSSplitViewItem
    private var review: ReviewController?
    private let reviewFlow = ReaderReviewFlow()
    private var prefersReading = false
    private enum InspectorTab { case outline, notes, summary, chat }
    private struct InspectorState {
        let collapsed: Bool
        let tab: InspectorTab
    }
    private var previousInspector: InspectorState?
    private var agentReturn: (intent: ReviewIntent?, inspector: InspectorState)?
    private var reviewingFiles = false
    private var pullContext: (root: URL, baseline: GitComparisonBaseline, pull: GitHubReviewClient.Pull)?
    private var activePull: GitHubReviewClient.Pull? {
        guard let context = pullContext, context.root == repositoryRoot, comparison.isActive,
            comparison.baseline == context.baseline,
            let snapshot = comparison.summaryInput?.snapshot,
            snapshot.currentCommit == context.pull.head.sha, snapshot.targetCommit == context.pull.base.sha
        else { return nil }
        return context.pull
    }
    private var pendingComment: PullRequestComment.Anchor?
    private var pendingFileReview: URL? {
        didSet { if pendingFileReview == nil { pendingComment = nil } }
    }
    private var statusUnavailable = false
    private var history = ReaderHistory()
    private var treeRoot: URL?
    let root: URL?
    var isWelcome: Bool { root == nil }
    var onOpenDocument: (() -> Void)?
    var onOpenFolder: (() -> Void)?
    var onBrowseFolder: ((URL) -> Void)?
    var canReplaceEmptyWindow: Bool {
        documentURL == nil && window?.attachedSheet == nil && !reviewFlow.isWaiting
            && review?.isComposing != true && !loadingStatuses && pendingFileReview == nil
    }
    var onChoosePullRepository: (() -> Void)?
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

    init(root: URL? = nil, document: URL? = nil, fragment: String? = nil, textSize: ReaderTextSize = .standard) throws {
        self.root = (root ?? document.map(Self.inferredRoot(for:)))?.standardizedFileURL.resolvingSymlinksInPath()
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
        outline.maximumThickness = 600
        outline.automaticMaximumThickness = 340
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
        sidebar.summary.onShow = { [weak comparison] id, item, comment in
            comparison?.revealSummary(id, item: item, comment: comment) == true
        }
        sidebar.onEndChat = { [weak self] in self?.activeAssistant?.close() }
        sidebar.onChatVisibility = { [weak self] visible in
            guard let self else { return }
            resizeInspector(forChat: visible)
            activeAssistant?.setChatVisible(visible)
        }
        sidebar.summary.onAsk = { [weak self] id in self?.summarizeChanges(id) }
        sidebar.summary.onOpenChange = { [weak self] id, url in
            guard let self, comparison.summaryInput?.id == id, changedFiles[url.path]?.url == url,
                canReviewRepository
            else { return }
            openSidebarFile(url)
        }
        reviewFlow.branchScope = { [weak comparison] in comparison?.branchReviewScope }
        reviewFlow.preferredPull = { [weak self] in self?.activePull }
        reviewFlow.onHandoffStatusChange = { [weak self] in self?.updateGuidance() }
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
            self.review?.comparisonContexts = comparison.reviewContexts
            history.setReview(comparison.isActive ? comparison.baseline : nil,
                              readingViewport: reader.contentView.bounds.origin)
            updateDocumentPresentation()
            activeAssistant?.refreshHighlights()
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
            self?.pendingFileReview = nil
        }
        let review = ReviewController(reader: reader, window: window)
        self.review = review
        review.sidebar = reviewSidebar
        review.canRevealRevision = { [weak comparison] in comparison?.canRevealRevision($0) == true }
        review.revealRevision = { [weak comparison] in comparison?.revealRevision($0) }
        review.onRevealPassage = { [weak comparison, weak window] surface, range in
            window?.rememberRevealedSelection(in: surface, range: range)
            comparison?.followPassage(surface, range: range)
        }
        comparison.canLeaveRevision = { [weak review] in review?.canLeaveDocument() != false }
        comparison.canStartComment = { [weak review] in review?.canEditNotes == true }
        review.isSidebarVisible = { [weak outline] in outline?.isCollapsed == false }
        review.showAnnotations = { [weak self] in self?.showNotes() }
        review.load()
        reviewFlow.bind(window: window, sidebar: reviewSidebar, controller: review)
        configureCommentModes(review)
        reviewFlow.onRefresh = { [weak self] in
            // Restore the current viewport and baseline, including when a
            // working copy changed while the review sheet was open.
            DispatchQueue.main.async { [weak self] in self?.refreshAfterReview() }
        }
        setTextSize(textSize)

        if let document {
            let entry = ReaderHistory.Entry(url: document.resolvingSymlinksInPath(), fragment: fragment)
            try display(entry)
            history.navigate(to: entry, leaving: nil) { _ in true }
            restore(entry, in: reader)
        } else {
            window.title = self.root.map { FileManager.default.displayName(atPath: $0.path) } ?? "Markdown Viewer"
            if isWelcome {
                contents.isCollapsed = false
                outline.isCollapsed = true
            }
            showWelcome()
        }

        properties.hostWindow = window
        guard !isWelcome else { return }
        let toolbar = NSToolbar(identifier: "DocumentationReader")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.titleVisibility = .visible
        window.initialFirstResponder = reader.textView
        // At launch AppKit can leave both side panes at their minimums even on a wide display.
        let panes = split.splitView
        window.contentView?.layoutSubtreeIfNeeded()
        if panes.bounds.width >= 960, !contents.isCollapsed, !outline.isCollapsed {
            panes.setPosition(min(255, panes.bounds.width * 0.22), ofDividerAt: 0)
            panes.setPosition(panes.bounds.maxX - min(260, panes.bounds.width * 0.20), ofDividerAt: 1)
        }
        updateNavigation()
        updateDocumentPresentation()
        refreshFileStatuses()
    }

    private func showWelcome() {
        let icon = NSImageView()
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        let title = NSTextField(labelWithString: isWelcome ? "Markdown Viewer" : localized("toolbar.chooseDocument"))
        title.font = .systemFont(ofSize: 21, weight: .semibold)
        title.alignment = .center
        title.lineBreakMode = .byTruncatingTail
        let supportsGit = ReaderDistribution.current.supportsExternalTools
        let detailKey =
            isWelcome
            ? (supportsGit ? "welcome.start" : "welcome.read")
            : (repositoryRoot == nil ? "toolbar.chooseDocumentDetail" : "welcome.repository")
        let detail = NSTextField(wrappingLabelWithString: localized(detailKey))
        detail.alignment = .center
        detail.textColor = .secondaryLabelColor
        detail.preferredMaxLayoutWidth = 340
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [icon, title, detail])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(14, after: detail)
        func addAction(_ title: String, symbol: String, action: Selector) {
            let button = NSButton(title: title, target: self, action: action)
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.widthAnchor.constraint(equalToConstant: 236).isActive = true
            stack.addArrangedSubview(button)
        }
        addAction(localized("welcome.open"), symbol: "folder", action: #selector(openFromWelcome))
        if supportsGit {
            addAction(
                PullRequestWorkspace.Action.open.title, symbol: "arrow.triangle.pull",
                action: #selector(reviewPullRequest))
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        // The scroll view manages its own clip view. Keep the welcome actions above it.
        comparison.view.addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 64),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            stack.centerXAnchor.constraint(equalTo: reader.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: reader.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: reader.widthAnchor, constant: -36),
        ])
        welcome = stack
    }

    @objc private func openFromWelcome() { onOpenDocument?() }

    required init?(coder: NSCoder) { nil }

    static func inferredRoot(for file: URL) -> URL {
        let directory = file.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent()
        guard ReaderDistribution.current.supportsExternalTools else { return directory }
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
        guard ReaderDistribution.current.supportsExternalTools else { return nil }
        let candidate = inferredRoot(for: file)
        return FileManager.default.fileExists(atPath: candidate.appendingPathComponent(".git").path) ? candidate : nil
    }

    private var repositoryRoot: URL? {
        guard ReaderDistribution.current.supportsExternalTools, let root else { return nil }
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
        statusUnavailable = !loadingStatuses && files == nil && root != nil
        changedFiles = Dictionary((files ?? []).map { ($0.url.path, $0) }, uniquingKeysWith: { _, latest in latest })
        reviewSidebar.setChangedFiles(files?.map { ($0.url, Self.label(for: $0.status)) }, root: root, loading: loadingStatuses)

        updateGuidance()
        if !loadingStatuses, let original = pendingFileReview {
            let comment = pendingComment
            pendingFileReview = nil
            if original == documentURL, reviewingFiles, !reviewFlow.isWaiting,
                review?.isComposing != true, window?.attachedSheet == nil
            {
                if let comment { followPullComment(comment) } else { startAtChangedFile(original) }
            }
            return
        }
        // The disk tree can finish before Git. Only complete a still-current
        // sidebar click, never an ordinary link, Back, or an explicit toggle.
        guard !loadingStatuses, let pending = pendingSidebarSelection else { return }
        pendingSidebarSelection = nil
        guard review?.isComposing != true, files != nil, documentURL == pending, window?.attachedSheet == nil else {
            return
        }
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
        guard canLeaveDocument() else {
            if let documentURL { reviewSidebar.revealFile(documentURL) }
            return
        }
        // An explicit Read choice survives navigation through normal files.
        // The Changed Files list and deleted snapshots always request comparison.
        if prefersReading && !comparison.isActive && !reviewSidebar.isShowingChangedFiles
            && Self.isReadableOriginal(item) && changedFiles[item.path]?.status != .deleted
        {
            pendingSidebarSelection = nil
            navigate(to: item)
            return
        }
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
        if let chat, chat.revision != comparison.summaryInput?.id || !canAskAboutSnapshot {
            chat.assistant.close()
        }
        find.update(document: documentURL)
        properties.update(comparison.displayedProperties, baseline: comparison.propertyBaseline,
                          comparesVersions: comparison.hasPropertyChanges, showsBefore: comparison.showsBefore)
        sidebar.summary.pullNumber = activePull?.number
        reviewSidebar.repositoryNavigation.update(
            root: repositoryRoot, baseline: comparison.isActive ? comparison.baseline : .workingTree,
            pullNumber: activePull?.number)
        sidebar.updateSummary(comparison.summaryInput)
        if pullContext?.root != repositoryRoot { pullContext = nil }
        sidebar.update(comparison.focusedReader.headings, selected: history.current?.fragment,
                       status: documentURL == nil ? localized("toolbar.chooseDocument") : nil)
        sidebar.follow(comparison.focusedReader)
    }

    private func updateReviewActions() {
        let enabled = isInRepository || comparison.isActive
        changesItem?.selectedIndex = comparison.isActive ? 1 : 0
        changesItem?.visibilityPriority = enabled ? .high : .low
        changesItem?.isEnabled = enabled
        for segment in changesItem?.subitems ?? [] { segment.isEnabled = enabled }
        changesItem?.toolTip = enabled ? guidanceString("Document view") : localized("toolbar.noRepository")
        review?.isComparisonActive = comparison.isActive
        updateGuidance()
    }

    @objc func toggleChanges(_ sender: Any?) {
        defer { changesItem?.selectedIndex = comparison.isActive ? 1 : 0 }
        if sender is NSToolbarItem || sender is NSSegmentedControl {
            guard changesItem?.selectedIndex == (comparison.isActive ? 0 : 1) else { return }
        }
        guard window?.attachedSheet == nil, let documentURL, isInRepository || comparison.isActive, canLeaveDocument()
        else { return }
        guard refreshReadingCopy() else { return }
        cancelStatusRequest()
        pendingSidebarSelection = nil
        pendingFileReview = nil
        prefersReading = comparison.isActive
        if !reviewFlow.isWaiting {
            previousInspector = nil
            review?.guidedIntent = nil
        }
        if prefersReading {
            reviewingFiles = false
            reviewSidebar.leaveChangedFiles()
        } else if !contents.isCollapsed {
            reviewSidebar.showChangedFiles()
        }
        comparison.toggle(for: documentURL, root: repositoryRoot)
    }

    func refreshAfterReview() {
        guard review?.isComposing != true else { return }
        guard window?.attachedSheet == nil, let documentURL else { return }
        let previous = readingSource
        guard refreshReadingCopy() else { return }
        reviewSidebar.refreshFiles()
        guard comparison.isActive else {
            refreshFileStatuses()
            return
        }
        // Keep the text selection and pinned commits intact if only the
        // review decisions changed. Only the working tree tracks disk edits.
        guard comparison.baseline == .workingTree, !Self.sameSource(previous, readingSource) else { return }
        reloadComparison(documentURL)
    }

    private func reloadComparison(_ url: URL) {
        var entry = history.current
        entry?.viewport = currentViewport
        comparison.refresh(for: url, restore: entry, root: repositoryRoot)
    }

    @objc func refreshChanges(_ sender: Any?) {
        guard window?.attachedSheet == nil, canLeaveDocument(), refreshReadingCopy() else { return }
        reviewSidebar.refreshFiles()
        if comparison.isActive, let documentURL {
            reloadComparison(documentURL)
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
        guard window?.attachedSheet == nil, canLeaveDocument() else { return }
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
        guard window?.attachedSheet == nil, canLeaveDocument() else { return }
        var result = history
        if result.goBack(leaving: currentViewport, load: load) { finishNavigation(result) }
    }

    @objc func goForward(_ sender: Any?) {
        guard window?.attachedSheet == nil, canLeaveDocument() else { return }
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

    private static func sameSource(_ left: String?, _ right: String?) -> Bool {
        guard let left, let right else { return left == nil && right == nil }
        return left.utf8.elementsEqual(right.utf8)
    }

    private func display(_ entry: ReaderHistory.Entry, reloading: Bool = false, reloadResources: Bool = false) throws {
        guard entry.url != documentURL || reloading else { return }
        let original: String?
        if Self.isReadableOriginal(entry.url) {
            // A branch snapshot can be readable even if the working file is not UTF-8.
            if reloading || (entry.snapshotRoot != nil && entry.review != nil) {
                original = try? ReaderFileData.text(entry.url)
            } else {
                original = try ReaderFileData.text(entry.url)
            }
        } else if entry.snapshotRoot != nil || reloading {
            original = nil
        } else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: entry.url])
        }
        if reloading, Self.sameSource(readingSource, original) {
            if reloadResources, let original {
                try reader.showDocument(original, at: entry.url)
                activeAssistant?.refreshHighlights()
            }
            review?.reload()
            return
        }
        try reader.showDocument(original ?? localized("comparison.deletedDocument"), at: entry.url)
        chat?.assistant.close()
        readingSource = original
        welcome?.removeFromSuperview()
        window?.title = FileManager.default.displayName(atPath: entry.url.path)
        window?.representedURL = original == nil ? nil : entry.url
        review?.readingCopyAvailable = original != nil
        review?.openDocument(at: entry.url)
        if original != nil {
            let editor = EditorMenu(file: entry.url)
            editor.window = window
            self.editor = editor
            sharingPicker = NSSharingServicePicker(items: [entry.url])
        } else {
            editor = nil
            sharingPicker = nil
        }
    }

    @discardableResult
    private func refreshReadingCopy(reloadResources: Bool = false) -> Bool {
        guard let entry = history.current else { return true }
        let viewport = reader.contentView.bounds.origin
        do {
            try display(entry, reloading: true, reloadResources: reloadResources)
            reader.restoreScrollPosition(viewport)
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
        pendingFileReview = nil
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
        guard let root else { return }
        let current = documentURL ?? root
        if statusRoot != repositoryRoot {
            cancelStatusRequest()
            setStatuses(nil, root: repositoryRoot, loading: repositoryRoot != nil)
        }
        let visibleRoot = current.pathComponents.starts(with: root.pathComponents)
            ? root : repositoryRoot ?? Self.inferredRoot(for: current)
        reviewFlow.navigate(root: repositoryRoot ?? visibleRoot, document: documentURL)
        if visibleRoot != treeRoot {
            reviewSidebar.setRepositoryRoot(visibleRoot)
            treeRoot = visibleRoot
        }
        if let documentURL { reviewSidebar.revealFile(documentURL) }
        navigator.update(documentURL: current, rootURL: visibleRoot,
                         canGoBack: history.canGoBack, canGoForward: history.canGoForward)
        updateReviewActions()
    }

    func populateReviewMenu(_ menu: NSMenu) {
        if isWelcome {
            addGitActions(to: menu)
            return
        }
        review?.populateMenu(menu)
        if comparison.isActive {
            let item = menu.insertItem(
                withTitle: reviewControlsString("reviewControls.comment"),
                action: #selector(commentOnChange), keyEquivalent: "m", at: min(menu.numberOfItems, 2))
            item.keyEquivalentModifierMask = [.command, .option, .shift]
            item.target = self
        }
        let modes = menu.insertItem(withTitle: guidanceString("Commenting Mode"), action: nil, keyEquivalent: "", at: 0)
        modes.submenu = makeCommentMenu()
        modes.isEnabled = review?.canEditNotes == true
        menu.insertItem(withTitle: guidanceString("Show Notes"), action: #selector(showNotes), keyEquivalent: "", at: 1)
            .target = self
        menu.insertItem(.separator(), at: 2)
        menu.addItem(
            withTitle: decisionRecordString("Create Decision Record…"),
            action: #selector(createDecisionRecord), keyEquivalent: ""
        ).target = self
        addGitActions(to: menu)
    }

    @objc private func commentOnChange() { comparison.commentOnChange() }

    private func addGitActions(to menu: NSMenu) {
        guard !reviewFlow.isWaiting else { return }
        if repositoryRoot != nil || canChoosePullRepository {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            if documentURL != nil, repositoryRoot != nil {
                menu.addItem(
                    withTitle: guidanceString("Review Changed Files"), action: #selector(reviewChangedFiles),
                    keyEquivalent: ""
                ).target = self
            }
            let open = menu.addItem(
                withTitle: PullRequestWorkspace.Action.open.title,
                action: #selector(reviewPullRequest), keyEquivalent: "p")
            open.keyEquivalentModifierMask = [.command, .shift]
            open.target = self
        }
        if repositoryRoot != nil {
            menu.addItem(
                withTitle: PullRequestWorkspace.Action.comments.title,
                action: #selector(pullComments), keyEquivalent: ""
            ).target = self
            menu.addItem(
                withTitle: PullRequestWorkspace.Action.create.title,
                action: #selector(createPull), keyEquivalent: ""
            ).target = self
        }
        if documentURL != nil {
            menu.addItem(.separator())
            if comparison.isActive {
                menu.addItem(withTitle: summaryString("menu"), action: #selector(showSummary), keyEquivalent: "")
                    .target = self
                menu.addItem(withTitle: summaryString("summarize"), action: #selector(summarizeFile), keyEquivalent: "")
                    .target = self
            }
            menu.addItem(
                withTitle: assistantString("Ask Assistant…"), action: #selector(askAssistant), keyEquivalent: ""
            ).target = self
        }
    }

    @objc private func showSummary() {
        guard comparison.isReady, window?.attachedSheet == nil, review?.isComposing != true else { return }
        outline.isCollapsed = false
        sidebar.showSummary()
    }

    @objc private func summarizeFile() {
        if let id = comparison.summaryInput?.id { summarizeChanges(id) }
    }

    private func summarizeChanges(_ id: UUID) {
        guard canAsk, let window, let input = comparison.summaryInput, input.id == id,
            input.hasPatch, activeAssistant?.panel.attachedSheet == nil
        else { return }
        if let assistant = activeAssistant, !assistant.canReplaceDraft {
            revealChat(assistant, in: window)
            return
        }
        askAssistant()
        activeAssistant?.prepareChangeSummary()
    }

    private var canAskAboutSnapshot: Bool {
        guard documentURL != nil else { return false }
        if comparison.isActive { return comparison.summaryInput != nil }
        return readingSource?.unicodeScalars.contains { !$0.properties.isWhitespace } == true
    }

    private var canAsk: Bool {
        canAskAboutSnapshot && !reviewFlow.isWaiting && review?.isComposing != true && window?.attachedSheet == nil
    }

    func performShortcut(_ action: ReaderShortcutAction) -> Bool {
        guard let window, documentURL != nil, window.attachedSheet == nil,
            activeAssistant?.panel.attachedSheet == nil, review?.isComposing != true
        else { return false }
        let draft: String
        switch action {
        case .outline:
            if let assistant = activeAssistant, !assistant.isDocked {
                // A compact chat can cover the outline. Keep its draft and thread.
                assistant.setChatVisible(false)
                assistant.panel.orderOut(nil)
                window.makeKeyAndOrderFront(nil)
            }
            sidebar.showOutline()
            outline.isCollapsed = false
            return true
        case .ask(let question):
            draft = question
        case .summarize:
            draft = assistantString("Summarize the main points, decisions and open questions.")
        }
        guard canAsk else { return false }
        if let chat, chat.revision != comparison.summaryInput?.id { return false }
        if let chat, !chat.assistant.canReplaceDraft {
            // Reopening via a shortcut must not replace the context of an unsent draft.
            revealChat(chat.assistant, in: window)
        } else {
            // Refresh a changed or cleared selection just like the toolbar does.
            askAssistant()
        }
        return activeAssistant?.prepareDraft(draft) == true
    }

    private func revealChat(_ assistant: ReviewAssistant, in window: NSWindow) {
        if assistant.isDocked {
            outline.isCollapsed = false
            sidebar.showChat()
        } else {
            assistant.present(in: window)
            assistant.setChatVisible(true)
        }
    }

    @objc private func askAssistant() {
        guard canAsk, let window, let documentURL else { return }
        let input = comparison.summaryInput
        let snapshot = input?.snapshot
        let target = findTarget
        let surface = target?.enclosingScrollView as? ReaderView
        let range = target?.selectedRange() ?? NSRange()
        let selected = target.flatMap { view -> String? in
            let range = view.selectedRange()
            guard range.length > 0, let slice = Range(range, in: view.string) else { return nil }
            return String(view.string[slice])
        }
        if let chat, chat.revision == input?.id {
            let moved = selected != nil && (chatSelectionReader !== surface || range != chatSelectionRange)
            if moved || !Self.sameSource(chat.selection, selected), chat.assistant.replaceSelection(selected) {
                chatSelectionReader = surface
                chatSelectionRange = range
                self.chat?.selection = selected
            } else if selected != nil {
                chat.assistant.preferSelection()
            }
            revealChat(chat.assistant, in: window)
            return
        }
        guard
            let assistant = ReviewAssistant(
                document: documentURL, markdown: comparison.isActive ? nil : readingSource,
                diff: snapshot?.diff, selection: selected,
                current: snapshot?.new.flatMap { String(data: $0, encoding: .utf8) },
                previous: snapshot?.old.flatMap { String(data: $0, encoding: .utf8) })
        else { return }
        chat?.assistant.close()
        chat = (assistant, input?.id, selected)
        chatSelectionReader = surface
        chatSelectionRange = range
        assistant.onClearHighlights = { [weak comparison] in comparison?.clearAssistantHighlights() }
        assistant.onEvidence = { [weak self] scope, items, selected, scroll in
            self?.showEvidence(scope, items: items, selected: selected, scroll: scroll) ?? false
        }
        assistant.onClose = { [weak self] in self?.endChat() }
        let size = window.contentLayoutRect.size
        guard size.width >= (contents.isCollapsed ? 790 : 960), size.height >= 480 else {
            assistant.present(in: window)
            return
        }
        inspectorWasCollapsed = outline.isCollapsed
        outline.isCollapsed = false
        assistant.dock(in: sidebar)
    }

    private func resizeInspector(forChat visible: Bool) {
        let panes = split.splitView
        let current = sidebar.view.frame.width
        let target: CGFloat
        if visible {
            // Reopening an existing chat must not overwrite the Outline width.
            guard navigationWidth == nil else { return }
            navigationWidth = current > 0 ? current : panes.bounds.width * 0.20
            outline.automaticMaximumThickness = 580
            outline.minimumThickness = 400
            outline.preferredThicknessFraction = 0.37
            target = chatWidth ?? max(410, min(480, panes.bounds.width * 0.37))
        } else {
            guard let navigationWidth else { return }
            self.navigationWidth = nil
            if current >= 400 { chatWidth = current }
            outline.minimumThickness = 180
            outline.automaticMaximumThickness = 340
            outline.preferredThicknessFraction = 0.20
            target = navigationWidth
        }
        split.view.layoutSubtreeIfNeeded()
        guard !outline.isCollapsed else { return }
        // AppKit accounts for the divider. Subtracting its thickness again
        // grows the inspector by one point on every tab switch.
        let position = panes.bounds.maxX - max(outline.minimumThickness, target)
        panes.setPosition(position, ofDividerAt: 1)
    }

    private func endChat() {
        chat = nil
        chatSelectionReader = nil
        guard let inspectorWasCollapsed else { return }
        sidebar.detachChat()
        resizeInspector(forChat: false)
        self.inspectorWasCollapsed = nil
        if inspectorWasCollapsed && !sidebar.showsNotes { outline.isCollapsed = true }
    }

    private func showEvidence(
        _ scope: ReviewAssistant.Scope, items: [AssistantEvidence], selected: Int, scroll: Bool
    ) -> Bool {
        guard let chat, chat.revision == comparison.summaryInput?.id, items.indices.contains(selected),
            !chat.assistant.isDocked || (sidebar.showsChat && !outline.isCollapsed)
        else { return false }
        let ranges = items.map(\.sourceRange)
        switch scope {
        case .document:
            guard !comparison.isActive else { return false }
            return reader.showAssistantHighlights(ranges, selected: selected, scroll: scroll)
        case .selection:
            guard let surface = chatSelectionReader, !surface.isHiddenOrHasHiddenAncestor,
                let selection = chat.selection, let span = Range(chatSelectionRange, in: surface.textView.string),
                surface.textView.string[span].utf8.elementsEqual(selection.utf8)
            else { return false }
            let absolute = ranges.map {
                NSRange(location: $0.location + chatSelectionRange.location, length: $0.length)
            }
            let found = surface.showAssistantHighlights(absolute, selected: selected, source: false, scroll: scroll)
            if found && scroll { comparison.followPassage(surface, range: absolute[selected]) }
            return found
        case .diff, .diffExcerpts, .current, .previous:
            guard let revision = chat.revision else { return false }
            var passages = [(range: NSRange, previous: Bool)]()
            var focus: Int?
            for (index, range) in ranges.enumerated() {
                let passage =
                    scope == .diff || scope == .diffExcerpts
                    ? comparison.assistantDiffPassage(range, revision: revision)
                    : (range: range, previous: scope == .previous)
                guard let passage else { continue }
                if index == selected { focus = passages.count }
                passages.append(passage)
            }
            guard let focus else { return false }
            return comparison.showAssistantHighlights(passages, revision: revision, selected: focus, scroll: scroll)
        }
    }

    private var decisionCandidate: ReviewNote? {
        guard let note = reviewSidebar.selectedNote, note.resolved, note.intent != .note,
            !note.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            review?.reviewRoot != nil
        else { return nil }
        return note
    }

    @objc private func createDecisionRecord() {
        guard let window, window.attachedSheet == nil, let documentURL, let note = decisionCandidate,
            let root = review?.reviewRoot
        else { return }
        ReviewDecisionRecord.present(note: note, document: documentURL, root: root, on: window)
    }

    private var canChoosePullRepository: Bool {
        ReaderDistribution.current.supportsExternalTools && repositoryRoot == nil && onChoosePullRepository != nil
            && !reviewFlow.isWaiting && review?.isComposing != true && window?.attachedSheet == nil
    }

    @objc func reviewPullRequest() {
        if canChoosePullRepository { onChoosePullRepository?() } else { openPullRequest(.open) }
    }

    @objc private func pullComments() { openPullRequest(.comments) }
    @objc private func createPull() { openPullRequest(.create) }

    private var canReviewRepository: Bool {
        !reviewFlow.isWaiting && repositoryRoot != nil && review?.isComposing != true && window?.attachedSheet == nil
    }

    private func openPullRequest(_ action: PullRequestWorkspace.Action, selected: GitHubReviewClient.Pull? = nil) {
        guard canReviewRepository, let window, let root = repositoryRoot, canLeaveDocument() else { return }
        let documentURL = self.documentURL
        let begin: (GitComparisonBranch, GitHubReviewClient.Pull, PullRequestComment.Anchor?) -> Void = {
            [weak self] branch, pull, anchor in
            guard let self, self.documentURL == documentURL, repositoryRoot == root else { return }
            beginPullReview(in: root, target: branch, pull: pull, anchor: anchor)
        }
        PullRequestWorkspace.present(
            action, on: window, root: root, preferredPull: activePull, selectedPull: selected,
            showComment: { branch, pull, path, line, previous in
                begin(branch, pull, .init(path: path, line: line, previous: previous))
            }, compare: { branch, pull in begin(branch, pull, nil) })
    }

    /// Keep a PR on the verified pair across file navigation, even if HEAD
    /// points elsewhere or the tracking branches move while the reader is open.
    func beginPullReview(
        in root: URL, target: GitComparisonBranch, pull: GitHubReviewClient.Pull,
        anchor: PullRequestComment.Anchor? = nil
    ) {
        guard repositoryRoot == root, target.pinnedCommit == pull.base.sha else { return }
        let source = GitComparisonBranch(
            ref: "refs/pull/\(pull.number)/head", name: pull.head.ref, isRemote: true, pinnedCommit: pull.head.sha)
        startComparison(in: root, baseline: .pair(source: source, target: target), pull: pull, anchor: anchor)
    }

    private func startComparison(
        in root: URL, baseline: GitComparisonBaseline, pull: GitHubReviewClient.Pull? = nil,
        anchor: PullRequestComment.Anchor? = nil
    ) {
        cancelStatusRequest()
        pendingSidebarSelection = nil
        pendingFileReview = nil
        if let documentURL {
            pullContext = pull.map { (root, baseline, $0) }
            if comparison.isActive {
                comparison.refresh(for: documentURL, baseline: baseline, root: root)
            } else {
                comparison.toggle(for: documentURL, baseline: baseline, root: root)
            }
            beginFileReview()
            pendingFileReview = documentURL
            pendingComment = anchor
            return
        }

        // Folder windows can open a PR at a changed file even when it was deleted.
        setStatuses(nil, root: root, loading: true)
        statusRequest = Task { [weak self] in
            let files: [GitChange]?
            if let pull {
                files = try? await GitInspection().pullRequestFiles(in: root, base: pull.base.sha, head: pull.head.sha)
            } else if case .branch(let ref) = baseline {
                files = try? await GitInspection().changes(in: root, against: ref)
            } else {
                return
            }
            guard !Task.isCancelled, let self else { return }
            statusRequest = nil
            guard documentURL == nil, repositoryRoot == root, let window else { return }
            guard window.attachedSheet == nil else {
                refreshFileStatuses()
                return
            }
            guard let file = files?.first(where: { $0.path == anchor?.path }) ?? files?.first else {
                refreshFileStatuses()
                let alert = NSAlert()
                alert.messageText =
                    files == nil ? localized("comparison.unavailable") : guidanceString("No Markdown changes")
                alert.beginSheetModal(for: window, completionHandler: nil)
                return
            }
            let entry = ReaderHistory.Entry(
                url: file.url, review: .init(baseline: baseline), snapshotRoot: root)
            var next = history
            guard next.navigate(to: entry, leaving: nil, load: load) else {
                refreshFileStatuses()
                return
            }
            pullContext = pull.map { (root, baseline, $0) }
            finishNavigation(next)
            beginFileReview()
            pendingFileReview = file.url
            pendingComment = anchor
        }
    }

    private func followPullComment(_ anchor: PullRequestComment.Anchor) {
        // Only navigate to paths present in the pinned local changed-file tree.
        if let pull = activePull,
            let file = changedFiles.values.first(where: { $0.path.utf8.elementsEqual(anchor.path.utf8) })
        {
            if documentURL?.path != file.url.path {
                openSidebarFile(file.url)
                if documentURL?.path == file.url.path && comparison.isLoading {
                    pendingFileReview = documentURL
                    pendingComment = anchor
                    return
                }
            }
            if comparison.revealPullComment(
                path: anchor.path, line: anchor.line,
                previous: anchor.previous, head: pull.head.sha)
            {
                return
            }
        }
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = summaryString("missing")
        alert.informativeText = summaryString("fallback")
        alert.beginSheetModal(for: window)
    }

    func receiveReviewRequest(_ request: ReviewBridge) {
        guard !reviewFlow.isWaiting, activeAssistant == nil, review?.isComposing != true,
            request.documentURL == documentURL,
            window?.attachedSheet == nil,
            refreshReadingCopy(), availableOriginalURL != nil
        else {
            request.cancel()
            return
        }
        if comparison.isActive, let documentURL { comparison.toggle(for: documentURL) }
        reviewFlow.receive(request)
    }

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
        case #selector(commentOnChange): return comparison.commentTitle() != nil
        case #selector(createDecisionRecord): return decisionCandidate != nil
        case #selector(showSummary): return comparison.summaryInput != nil && review?.isComposing != true
        case #selector(summarizeFile): return canAsk && comparison.summaryInput?.hasPatch == true
        case #selector(askAssistant): return canAsk
        case #selector(reviewChangedFiles): return documentURL != nil && canReviewRepository
        case #selector(reviewPullRequest): return canReviewRepository || canChoosePullRepository
        case #selector(createPull), #selector(pullComments):
            return canReviewRepository
        case #selector(showNotes): return documentURL != nil && review?.isComposing != true
        case #selector(findInDocument(_:)):
            guard let findTarget else { return false }
            return item.tag != NSTextFinder.Action.setSearchString.rawValue || findTarget.selectedRange().length > 0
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
            item.title = localized(outline.isCollapsed ? "Show Inspector" : "Hide Inspector")
            item.state = outline.isCollapsed ? .off : .on
            return !isWelcome
        case #selector(showDocumentProperties(_:)): return properties.hasProperties
        default: return true
        }
    }

    @objc func showDocumentProperties(_ sender: Any?) { properties.toggle() }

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
        if item.itemIdentifier == Self.assistantID { return canAsk }
        if item.itemIdentifier == Self.pullID { return canReviewRepository || canChoosePullRepository }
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
        pendingFileReview = nil
        window?.toolbar?.validateVisibleItems()
    }
    @objc func toggleOutline(_ sender: Any?) { split.toggleInspector(sender) }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var navigation = [Self.sidebarID, Self.historyID]
        if ReaderDistribution.current.supportsExternalTools {
            navigation += [Self.compareID, Self.pullID]
        }
        return navigation + [
            .flexibleSpace, Self.commentID, Self.assistantID, .space, Self.findID, Self.moreID, .toggleInspector,
        ]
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
            item.visibilityPriority = .high
            item.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: sidebarTitle)
            item.label = sidebarTitle
            item.paletteLabel = sidebarTitle
            item.toolTip = sidebarTitle
            item.target = self
            item.action = #selector(toggleSidebar(_:))
            return item
        case Self.historyID: return navigator.makeHistoryItem(identifier: identifier)
        case Self.moreID: return documentActions.makeItem(identifier: identifier)
        case Self.findID: return find.makeItem(identifier: identifier)
        case Self.pullID:
            let item = NSToolbarItem(itemIdentifier: identifier)
            let label = PullRequestWorkspace.Action.open.title
            item.image =
                NSImage(systemSymbolName: "arrow.triangle.pull", accessibilityDescription: label)
                ?? NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: label)
            item.label = label
            item.paletteLabel = label
            item.toolTip = label + " (⇧⌘P)"
            item.target = self
            item.action = #selector(reviewPullRequest)
            item.isNavigational = true
            return item
        case Self.commentID: return review?.makeCommentItem(identifier: identifier)
        case Self.assistantID:
            let label = assistantString("Ask Assistant")
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: label)
            item.label = label
            item.paletteLabel = label
            item.toolTip = label
            item.target = self
            item.action = #selector(askAssistant)
            item.visibilityPriority = .high
            return item
        case Self.compareID:
            let titles = [guidanceString("Read"), guidanceString("Compare")]
            let item = NSToolbarItemGroup(
                itemIdentifier: identifier, titles: titles, selectionMode: .selectOne,
                labels: titles, target: self, action: #selector(toggleChanges(_:)))
            item.label = guidanceString("Document view")
            item.paletteLabel = item.label
            item.autovalidates = false
            item.isNavigational = true
            for (index, segment) in item.subitems.enumerated() {
                segment.autovalidates = false
                segment.toolTip = titles[index] + " (⇧⌘D)"
            }
            item.selectedIndex = comparison.isActive ? 1 : 0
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

    func canLeaveDocument() -> Bool { review?.canLeaveDocument() != false }

    func windowShouldClose(_ sender: NSWindow) -> Bool { canLeaveDocument() }

    func windowWillClose(_ notification: Notification) {
        sidebar.summary.overview.reset()
        review?.dismissComposer()
        chat?.assistant.close()
        reviewFlow.close()
        cancelStatusRequest()
        for controller in Array(mediaWindows.values) { controller.close() }
        didClose?()
    }

    func folderAccessChanged() {
        reviewSidebar.refreshFiles()
        if ReaderDistribution.current == .appStore && review?.isComposing != true && window?.attachedSheet == nil {
            // A folder selected after a single file can unlock adjacent images and links.
            if documentURL != nil { _ = refreshReadingCopy(reloadResources: true) }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard review?.isComposing != true else { return }
        if window?.attachedSheet == nil { reviewFlow.inspect(returning: true) }
        if window?.attachedSheet == nil, let documentURL, Self.isReadableOriginal(documentURL) != (readingSource != nil) {
            refreshReadingCopy()
        }
        updateReviewActions()
        // Dismissing a PR sheet makes this window key while its first file is still loading.
        // An automatic working-copy refresh would cancel the user's comparison request.
        if !comparison.isActive, statusRequest == nil { refreshFileStatuses() }
    }
}

extension ReaderWindow {
    var activeCommentIntent: ReviewIntent? { review?.guidedIntent }

    private func configureCommentModes(_ controller: ReviewController) {
        controller.onStateChange = { [weak self] in self?.updateGuidance() }
        reviewSidebar.locations.openDocument = { [weak self] in self?.onOpenDocument?() }
        reviewSidebar.locations.openFolder = { [weak self] in self?.onOpenFolder?() }
        reviewSidebar.locations.browse = { [weak self] url in self?.onBrowseFolder?(url) }
        reviewSidebar.onScopeChange = { [weak self] in
            self?.pendingFileReview = nil
            self?.updateGuidance()
        }
        reviewSidebar.onNotesUpdate = { [weak sidebar] count, changed in
            sidebar?.updateNotes(count: count, changed: changed)
        }
        reviewSidebar.onShowNotes = { [weak self] in self?.revealNotes() }
        sidebar.onNotesVisibility = { [weak self] visible in
            guard let self else { return }
            reviewSidebar.setNotesVisible(visible && !outline.isCollapsed)
            updateGuidance()
        }
        sidebar.onNavigationChange = { [weak self] in self?.inspectorChanged() }
        sidebar.attachNotes(reviewSidebar.notesView)
        inspectorObservation = outline.observe(\.isCollapsed, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let visible = !self.outline.isCollapsed
                self.reviewSidebar.setNotesVisible(visible && self.sidebar.showsNotes)
                if self.sidebar.showsChat { self.activeAssistant?.setChatVisible(visible) }
                self.updateGuidance()
            }
        }
        reviewSidebar.repositoryNavigation.onOpenPull = { [weak self] pull in
            self?.openPullRequest(.open, selected: pull)
        }
        reviewSidebar.repositoryNavigation.onCompare = { [weak self] branch in
            guard let self, canReviewRepository, let root = repositoryRoot, canLeaveDocument() else { return }
            startComparison(in: root, baseline: .branch(branch.ref))
        }
        comparison.guidance.onFinish = { [weak self] in self?.chooseCommentMode(nil) }
        comparison.guidance.onNext = { [weak self] in
            guard let self else { return }
            if activeCommentIntent == .note && !reviewFlow.isWaiting {
                showNotes()
            } else {
                reviewSidebar.actions.performPrimary()
            }
        }
        reviewFlow.onAgentChange = { [weak self] waiting in self?.agentChanged(waiting) }
    }

    private var inspectorState: InspectorState {
        let tab: InspectorTab
        if sidebar.showsChat {
            tab = .chat
        } else if sidebar.showsNotes {
            tab = .notes
        } else if sidebar.showsSummary {
            tab = .summary
        } else {
            tab = .outline
        }
        return InspectorState(collapsed: outline.isCollapsed, tab: tab)
    }

    private func inspectorChanged() {
        previousInspector = nil
        if agentReturn != nil { agentReturn?.inspector = inspectorState }
        if inspectorWasCollapsed != nil { inspectorWasCollapsed = false }
        updateGuidance()
    }

    @objc private func showNotes() {
        guard review?.isComposing != true else { return }
        revealNotes()
        inspectorChanged()
    }

    private func revealNotes() {
        outline.isCollapsed = false
        sidebar.showNotes()
    }

    private func restoreInspector(_ state: InspectorState) {
        switch state.tab {
        case .chat where activeAssistant?.isDocked == true: sidebar.showChat()
        case .notes: sidebar.showNotes()
        case .summary: sidebar.showSummary()
        default: sidebar.showOutline()
        }
        outline.isCollapsed = state.collapsed
    }

    func chooseCommentMode(_ intent: ReviewIntent?) {
        guard let review, canLeaveDocument(), intent == nil || review.canEditNotes else { return }
        let start = activeCommentIntent == nil && intent != nil ? review.pendingSelectionComment : nil
        agentReturn = nil
        if intent != nil {
            if activeCommentIntent == nil { previousInspector = inspectorState }
            revealNotes()
        } else {
            if let previousInspector { restoreInspector(previousInspector) }
            previousInspector = nil
        }
        review.guidedIntent = intent
        if let start {
            window?.contentView?.layoutSubtreeIfNeeded()
            start()
        }
    }

    private func agentChanged(_ waiting: Bool) {
        if waiting {
            pendingSidebarSelection = nil
            pendingFileReview = nil
            agentReturn = (activeCommentIntent, inspectorState)
            revealNotes()
            review?.guidedIntent = .change
        } else if let saved = agentReturn {
            agentReturn = nil
            restoreInspector(saved.inspector)
            review?.guidedIntent = saved.intent
        }
        updateGuidance()
    }

    @objc private func reviewChangedFiles() {
        guard !reviewFlow.isWaiting, let documentURL, isInRepository, canLeaveDocument() else { return }
        beginFileReview()
        if comparison.isLoading || loadingStatuses || statusRequest != nil {
            pendingFileReview = documentURL
        } else {
            startAtChangedFile(documentURL)
        }
    }

    private func startAtChangedFile(_ current: URL) {
        if changedFiles[current.path] != nil {
            if !comparison.isActive { openSidebarFile(current) }
        } else if let first = changedFiles.values.min(by: { $0.path < $1.path }) {
            openSidebarFile(first.url)
        }
    }

    private func beginFileReview() {
        previousInspector = nil
        reviewingFiles = true
        pendingSidebarSelection = nil
        contents.isCollapsed = false
        reviewSidebar.showChangedFiles()
        outline.isCollapsed = false
        sidebar.showSummary()
        prefersReading = false
        review?.guidedIntent = nil
    }

    private func updateGuidance() {
        guard let review else { return }
        reviewSidebar.repositoryNavigation.isEnabled = !review.isComposing && !reviewFlow.isWaiting
        let intent = review.guidedIntent
        let enabled = !review.isComposing && window?.attachedSheet == nil
        if sidebar.summary.available != enabled { sidebar.summary.available = enabled }
        if sidebar.summary.canAsk == reviewFlow.isWaiting { sidebar.summary.canAsk = !reviewFlow.isWaiting }
        reviewSidebar.actions.setBranch(comparison.isActive && comparison.baseline != .workingTree)
        let showNext = outline.isCollapsed || !sidebar.showsNotes
        guard intent != nil else {
            let waiting = showNext && reviewFlow.isWaiting
            comparison.guidance.update(
                nil, message: waiting ? sidebarString("Agent waiting") : nil,
                action: waiting ? sidebarString("Preview feedback…") : nil)
            return
        }
        let next =
            intent == .note && !reviewFlow.isWaiting ? guidanceString("Show Notes") : reviewSidebar.actions.primaryTitle
        var hint: String?
        let unmappable = review.hasUnmappableSelection
        if comparison.displayMode == .inline && unmappable {
            hint = guidanceString("Use Side by Side to comment on removed text.")
        } else if unmappable {
            hint = guidanceString("Select a shorter passage or switch to Markdown.")
        } else if reviewingFiles && !reviewFlow.isWaiting && reviewSidebar.isShowingChangedFiles {
            if loadingStatuses || comparison.isLoading {
                hint = localized("comparison.loading")
            } else if statusUnavailable {
                hint = localized("comparison.unavailable")
            } else if changedFiles.isEmpty {
                hint = sidebarString("No changed files.")
            } else if let documentURL, changedFiles[documentURL.path] == nil {
                hint = guidanceString("Select a changed file to review.")
            }
        }
        if hint == nil && intent == .change && comparison.isReady && comparison.displayMode == .sideBySide
            && !comparison.reviewContexts.isEmpty
        {
            hint = reviewControlsString("reviewControls.guidance")
        }
        comparison.guidance.update(intent, message: hint, action: showNext ? next : nil)
    }
}
