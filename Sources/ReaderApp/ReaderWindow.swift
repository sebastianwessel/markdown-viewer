import AppKit
import CryptoKit
import ReaderRendering
import SwiftUI

@MainActor
final class ReaderWindow: NSWindowController, NSWindowDelegate, NSMenuItemValidation,
    NSToolbarItemValidation
{
    private let split = ReaderSplitViewController()
    private let inspector: ReaderInspector
    private var sidebar: ContentsSidebar { inspector.sidebar }
    private var outline: NSSplitViewItem { inspector.item }
    let reader: ReaderView
    let comparison: DocumentReviewSession
    var reviewSurface: ReviewContentSurface? {
        didSet {
            writer?.guidance?.updateVisibility()
            if workspaceDestination == .work { toolbarController.refreshModes() }
        }
    }
    var workspaceDestination: ReaderWorkspaceDestination = .work
    var suspendedBrief: ReviewContentSurface?
    private var workspaceCollapsedInspector = false

    func coverDocumentInspector(_ covered: Bool) {
        if covered, !outline.isCollapsed {
            workspaceCollapsedInspector = true
            outline.isCollapsed = true
        } else if !covered, workspaceCollapsedInspector {
            workspaceCollapsedInspector = false
            outline.isCollapsed = false
        }
    }
    lazy var commentsWorkspace = CommentWorkspace()
    func refreshWorkspaceToolbar() {
        toolbarController.refreshWorkspace()
        writingChanged?()
    }
    let fileBar = DocumentFileBar()
    private lazy var toolbarController = ReaderToolbar(reader: self, files: contents, find: find)
    private let properties = DocumentPropertiesToolbar()
    private lazy var find = DocumentFindToolbar { [weak self] in self?.findTarget }
    // Explore keeps its underlying reader, draft or comparison alive.
    var mode: ReaderDocumentMode { writer?.mode ?? (comparison.isActive ? .compare : .read) }
    private(set) var writer: WritingWindow?
    private var compareInspector: ReaderInspector.State?
    private var followComparison = false
    private var inRequestedSplit = false
    private var hiddenForSplit: NSSplitViewItem?
    private var readingInspector: ReaderInspector.State?
    private var readingChat: ReaderAssistantSession.ReadingScope?
    var writingChanged: (() -> Void)?
    let repositoryStatus = ReaderRepositoryStatus()
    var changedFiles: [String: GitChange] { repositoryStatus.files }
    var assistantServices = ReviewAssistant.Services()
    let activity = ReaderActivity()
    private(set) var readingSource: String?
    lazy var relatedPassages = RelatedPassageController(owner: self)
    var isReadingPassage: Bool {
        writer == nil && !comparison.isActive && !comparison.isPreviewingHistory && !comparison.isLoading
    }
    private var readingVersion: FileVersion?

    private typealias FileVersion = WorkspaceFile.Version

    private lazy var assistantSession = ReaderAssistantSession(inspector: inspector)
    var activeAssistant: ReviewAssistant? { assistantSession.active }
    private var inspectorObservation: NSKeyValueObservation?
    private weak var welcome: NSView?
    private let reviewSidebar: ReviewSidebar
    private let contents: NSSplitViewItem
    private(set) var review: ReviewController?
    private let reviewFlow = ReaderReviewFlow()
    private var documentCommandsSuspended = false
    private let gitHub = GitHubAvailability()
    var gitHubOrigin: String? { gitHub.repository(in: repositoryRoot) }
    var canReviewGitHub: Bool { gitHubOrigin != nil }
    private var prefersReading = true
    private var previousInspector: ReaderInspector.State?
    private var agentReturn: (intent: ReviewIntent?, inspector: ReaderInspector.State)?
    private var reviewingFiles = false
    private var pullContext: (root: URL, baseline: GitComparisonBaseline, pull: GitHubReviewClient.Pull)?
    private let feedbackSession = PullFeedbackSession()
    var pullCommentsCache: PullRequestComments? { feedbackSession.feedback }
    private var toolbarPullNumber: Int?
    private var initialPullReport: GitHubReviewClient.Pull?
    private let pullReplies = PullReplySession()
    weak var pullReport: PullReviewReport?
    #if !APP_STORE
        var mergeReview: MergeReview?
        var mergeSourceWindow: ReaderWindow? { sourceReturn?.explorer }
    #endif
    private(set) var decisionReview: PullDecisionReview?
    var activePull: GitHubReviewClient.Pull? {
        guard let context = pullContext, context.root == repositoryRoot, comparison.isActive,
            comparison.baseline == context.baseline,
            let snapshot = comparison.summaryInput?.snapshot,
            snapshot.currentCommit == context.pull.head.sha, snapshot.targetCommit == context.pull.base.sha
        else { return nil }
        return context.pull
    }
    private var history = ReaderHistory()
    private var sourceVisit: (id: UUID, point: PassageReturn)?
    private var sourceReturn: PassageReturn? {
        guard let sourceVisit, history.current?.exploreVisit == sourceVisit.id, sourceVisit.point.valid() else {
            return nil
        }
        return sourceVisit.point
    }
    private var passageReturn: PassageReturn? {
        didSet {
            updateReturnTitle()
        }
    }
    var activeFolderFinding: FolderReview? {
        guard evidenceContent == nil, let report = reviewContent as? InspectorHost<FolderReviewPane>,
            report.rootView.model.selection != nil
        else { return nil }
        return report.rootView.model
    }

    func updateReturnTitle() {
        let discovery = relatedPassages.hasReturn(history.current?.discoveryReturn)
        let title =
            evidenceContent?.rootView.backTitle
            ?? (activeFolderFinding == nil ? nil : workspaceString("Overview"))
            ?? (workspaceDestination == .work ? nil : ReaderWorkspaceDestination.work.title)
            ?? passageReturn?.title ?? sourceReturn?.title
            ?? (discovery ? localized("Back") + " · " + passageString("related") : nil)
        toolbarController.setPassageReturn(title, canGoBack: hasEarlierDestination)
        refreshTabHistory()
    }

    private(set) var treeRoot: URL?
    private(set) var root: URL?
    var isWelcome: Bool { root == nil && writer == nil }
    var draftDirectory: URL? { reviewSidebar.draftDirectory }
    var onFileAction: ((WorkspaceFileActions.Action, URL) -> Void)? {
        didSet {
            reviewSidebar.onRenameFile = { [weak self] in self?.onFileAction?(.rename, $0) }
            reviewSidebar.onTrashFile = { [weak self] in self?.onFileAction?(.trash, $0) }
            reviewSidebar.onProposeFile = { [weak self] in self?.onFileAction?(.propose, $0) }
        }
    }
    var onNewMarkdown: ((URL?) -> Void)?
    var onEditMarkdown: ((URL, NSRange?, String?) -> Void)?
    private var pendingSaveRefresh: URL?
    private var pendingBranchRefresh: URL?
    var onKeepSourceTab: ((URL) -> ReaderWindow?)?
    weak var findingsTab: ReaderWindow?
    weak var findingsSource: ReaderWindow?
    var onOpenSourceTab: ((URL) -> ReaderWindow?)?
    var onOpenEmptyTab: (() -> ReaderWindow?)?
    var onOpenReviewTab: ((URL) -> ReaderWindow?)?
    var onOpenDocument: (() -> Void)?
    var onSetup: (() -> Void)? {
        didSet { reviewSidebar.repositoryNavigation.onSetup = onSetup }
    }
    var onOpenFile: ((URL, ReaderOpenDestination) -> Void)? {
        didSet { reviewSidebar.onOpenSeparately = onOpenFile }
    }
    var folderFind: FolderFind?
    var onFolderReviewTab: (() -> ReaderWindow?)?
    var tabTitles: ReaderTabTitles?
    private var tabVisits = ReaderTabVisits()
    var historyPosition: Int { history.position }

    var onOpenFolder: (() -> Void)?
    var onBrowseFolder: ((URL) -> Void)?
    var canReplaceEmptyWindow: Bool {
        writer == nil && documentURL == nil && reviewContent == nil && window?.attachedSheet == nil
            && !reviewFlow.isWaiting
            && review?.isComposing != true && !repositoryStatus.isLoading && !repositoryStatus.awaitingReview
    }
    var onChoosePullRepository: (() -> Void)?
    var onEditPullComment: ((PullRequestEdit) -> Void)?
    weak var writingSessions: WritingSessions?
    private(set) var editor: EditorMenu?
    private(set) var sharingPicker: NSSharingServicePicker?
    private var mediaWindows: [ObjectIdentifier: MediaWindow] = [:]
    private var diagramPreview: Task<Void, Never>?
    var documentChanged: ((URL) -> Void)?
    var didClose: (() -> Void)?

    var documentURL: URL? { history.current?.url }

    var availableOriginalURL: URL? {
        guard !comparison.isPreviewingHistory, readingSource != nil, let documentURL,
            Self.isReadableOriginal(documentURL)
        else { return nil }
        return documentURL
    }

    nonisolated static func isReadableOriginal(_ url: URL) -> Bool {
        guard url.resolvingSymlinksInPath().path == url.path,
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { return false }
        return FileManager.default.isReadableFile(atPath: url.path)
    }

    var knowledgeSession = KnowledgeSession()
    private(set) var projectIdentity: ProjectFolderIdentity?
    var projectAccessCurrent: Bool {
        projectIdentity != nil && openedProjectRoot.flatMap(ProjectFolderIdentity.init) == projectIdentity
    }

    func inheritProjectAccess(from origin: ReaderWindow?) {
        guard let origin, origin.projectAccessCurrent, let grant = origin.openedProjectRoot,
            let treeRoot, treeRoot.isWithin(grant)
        else {
            openedProjectRoot = nil
            return
        }
        openedProjectRoot = grant
        guard projectIdentity == origin.projectIdentity else {
            openedProjectRoot = nil
            return
        }
        knowledgeSession = origin.knowledgeSession
        updateFolderReviewAction()
    }

    var openedProjectRoot: URL? {
        didSet {
            let identity = openedProjectRoot.flatMap(ProjectFolderIdentity.init)
            if oldValue != openedProjectRoot || identity != projectIdentity {
                if workspaceDestination != .work { closeReviewBrief() }
                knowledgeSession = KnowledgeSession()
                projectIdentity = identity
                reviewFlow.projectGrant = identity == nil ? nil : openedProjectRoot
                updateFolderReviewAction()
                if sourceVisit != nil {
                    sourceVisit = nil
                    updateReturnTitle()
                }
                relatedPassages.discardWorkspace()
                refreshModePicker()
            }
        }
    }

    convenience init(url: URL, textSize: ReaderTextSize = .standard) throws {
        // The designated initializer infers a browsing root without granting
        // folder access while the document toolbar is being created.
        try self.init(document: url, textSize: textSize)
    }

    enum ProjectOpening {
        case explicit
        case restored(ProjectFolderIdentity?)
    }

    init(
        root: URL? = nil, document: URL? = nil, fragment: String? = nil, textSize: ReaderTextSize = .standard,
        firstSteps: Bool = false, opening: ProjectOpening = .explicit
    ) throws {
        self.root = (root ?? document.map(Self.inferredRoot(for:)))?.standardizedFileURL.resolvingSymlinksInPath()
        let reader = ReaderView()
        self.reader = reader
        reviewSidebar = ReviewSidebar()
        comparison = DocumentReviewSession(
            reader: reader,
            footer: reviewSidebar.comparisonFooter)
        contents = NSSplitViewItem(sidebarWithViewController: reviewSidebar)
        contents.allowsFullHeightLayout = true
        contents.minimumThickness = 205
        contents.maximumThickness = 360
        contents.preferredThicknessFraction = 0.22
        contents.canCollapse = true
        // When Explore fills the remaining width, let its column contract
        // as Files returns instead of adding a sidebar to the window frame.
        contents.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        contents.canCollapseFromWindowResize = true
        contents.holdingPriority = .init(260)
        reader.enablePropertiesHeader(title: localized("Document properties"))
        split.addSplitViewItem(contents)
        let documentPane = NSSplitViewItem(viewController: comparison)
        comparison.installAccessories(on: documentPane, fileBar: fileBar)
        inspector = ReaderInspector(split: split, document: documentPane, files: contents)
        documentPane.minimumThickness = 310
        documentPane.holdingPriority = .defaultLow
        split.addSplitViewItem(documentPane)
        split.addSplitViewItem(inspector.item)
        let window = ReaderHostWindow(contentViewController: split)
        window.styleMask.insert(.fullSizeContentView)
        let folder = root?.standardizedFileURL.resolvingSymlinksInPath()
        let current = folder.flatMap(ProjectFolderIdentity.init)
        switch opening {
        case .explicit:
            openedProjectRoot = folder
            projectIdentity = current
        case .restored(let expected):
            guard let root, root.path == folder?.path else { throw CocoaError(.fileReadNoPermission) }
            if let expected, current == expected {
                openedProjectRoot = folder
                projectIdentity = expected
            }
        }
        super.init(window: window)
        split.onToggleInspector = { [weak self] in
            guard let self else { return }
            if hiddenForSplit === outline { hiddenForSplit = nil }
            workspaceCollapsedInspector = false
        }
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
        sidebar.onLeaveDiscovery = { [weak self] in
            self?.relatedPassages.cancel(restoreCollapse: false)
        }
        sidebar.onDiscoveryVisibility = { [weak self] visible in
            guard let self else { return }
            defer { refreshModePicker() }
            if relatedPassages.isPinned {
                if !visible { relatedPassages.cancelSelectionExplanation() }
                let chat = relatedPassages.chat
                chat?.assistant.setChatVisible(visible && chat?.view.window != nil, focus: false)
            } else {
                activeAssistant?.setChatVisible(visible && sidebar.documentChatVisible, focus: false)
            }
        }
        sidebar.onChatVisibility = { [weak self] visible in
            guard let self else { return }
            inspector.resizeInspector(forChat: visible)
            activeAssistant?.setChatVisible(visible)
        }
        sidebar.onOpenHighlights = { [weak self] in
            if self?.pullReport != nil { self?.closeReviewBrief() }
            self?.askAssistant()
            self?.activeAssistant?.showLocal()
        }
        sidebar.onOpenAssistant = { [weak self] in self?.askAssistant() }
        sidebar.summary.onOpenChange = { [weak self] id, url in
            guard let self, comparison.summaryInput?.id == id, changedFiles[url.path]?.url == url,
                canReviewRepository
            else { return }
            openSidebarFile(url)
        }
        gitHub.onChange = { [weak self] in
            guard let self else { return }
            if let pull = pullContext?.pull, !pull.belongs(to: gitHubOrigin ?? "") {
                pullContext = nil
                initialPullReport = nil
                if pullReport != nil { closeReviewBrief() }
                feedbackSession.reset()
                toolbarPullNumber = nil
                sidebar.summary.pullNumber = nil
                updateTabTitle()
            }
            if !workspaceReviewsAvailable && workspaceDestination == .reviews { closeReviewBrief() }
            updatePullToolbar()
            if workspaceDestination == .comments { configureCommentSharing() }
            writingChanged?()
            updateRepositoryNavigation()
        }
        reviewFlow.hasGitHubOrigin = { [weak self] root in self?.gitHub.repository(in: root) != nil }
        reviewFlow.branchScope = { [weak comparison] in comparison?.branchReviewScope }
        #if !APP_STORE
            comparison.parallelPull = { [weak self] in self?.activePull }
        #endif
        reviewFlow.preferredPull = { [weak self] in self?.activePull }
        reviewFlow.onHandoffStatusChange = { [weak self] in self?.updateGuidance() }
        sidebar.navigate = { [weak self] id in
            if let surface = self?.writer?.draftSurface {
                surface.scrollToHeading(id: id)
            } else if let writer = self?.writer {
                writer.draftOutline.jump(to: id)
            } else {
                self?.openHeading(id)
            }
        }
        reviewSidebar.onNewDocument = { [weak self] folder in self?.onNewMarkdown?(folder) }
        NotificationCenter.default.addObserver(
            self, selector: #selector(refreshWelcome), name: WorkspaceFiles.recentsCleared, object: nil)
        reviewSidebar.onOpenFile = { [weak self] url in self?.openSidebarFile(url) }
        if let drop = comparison.view as? DocumentDropView {
            drop.canOpen = { [weak self] in
                guard let self else { return false }
                return writer == nil && self.window?.attachedSheet == nil && onOpenSourceTab != nil
            }
            drop.openTab = { [weak self] file in self?.onOpenSourceTab?(file) != nil }
        }
        reviewSidebar.onPreviewDiagram = { [weak self] url in self?.previewDiagram(url) }
        comparison.onLoadingFiles = { [weak self] in
            guard let self else { return }
            // Opening an already marked file uses the same range as its badge.
            // Don't drop the visible selection while the snapshots load.
            guard repositoryStatus.root != repositoryRoot || repositoryStatus.baseline != comparison.baseline else {
                return
            }
            repositoryStatus.clearSelection()
            setStatuses(nil, root: repositoryRoot, loading: true)
        }
        comparison.onChangedFiles = { [weak self] files in
            guard let self else { return }
            if comparison.isActive {
                setStatuses(files, root: repositoryRoot)
                if comparison.isHistorical && files?.markdown.isEmpty == true && !reviewingFiles {
                    reviewSidebar.leaveChangedFiles()
                }
            } else {
                // Branch badges must never activate working-copy comparisons.
                if repositoryStatus.baseline != .workingTree { setStatuses(nil, root: repositoryRoot, loading: true) }
                refreshFileStatuses()
            }
        }
        comparison.onShowProperties = { [weak self] in self?.properties.show() }
        comparison.onModeChanged = { [weak self] in
            guard let self else { return }
            // Reflowing a comparison (including a narrow window) keeps its existing discussion.
            if !isReadingPassage && !relatedPassages.isPinned && !relatedPassages.showsCurrentComparisonIntroduction {
                relatedPassages.cancel()
            }
            if comparison.isActive && compareInspector == nil {
                compareInspector = inspector.state
                followComparison = true
            }
            self.review?.comparisonContexts = comparison.reviewContexts
            history.setReview(
                comparison.isActive ? comparison.baseline : nil,
                readingViewport: reader.contentView.bounds.origin)
            updateDocumentPresentation()
            updateTabTitle()
            syncCompareInspector()
            activeAssistant?.refreshHighlights()
            updateReviewActions()
        }
        comparison.canAdaptLayout = { [weak self] in
            self?.review?.isComposing != true && self?.window?.attachedSheet == nil
        }
        comparison.timeline.canChange = { [weak self] in
            guard let self else { return false }
            return canReviewRepository && activeAssistant?.canReplaceDraft != false && activeCommentIntent == nil
        }
        comparison.timeline.onAvailability = { [weak self] in
            self?.activeAssistant?.timeline = self?.comparison.timeline
            self?.readSelectionChanged()
        }
        comparison.timeline.onPreview = { [weak self] entry, range in
            guard let self, writer == nil, !comparison.isActive, let url = documentURL else { return }
            do {
                try comparison.preview(entry, range: range, url: comparison.timeline.previewURL ?? url)
                updateDocumentPresentation()
                updateReviewActions()
                self.window?.toolbar?.validateVisibleItems()
            } catch {
                refreshChanges(nil)
                if let window = self.window { ProblemReporter.shared.present(error, during: .opening, in: window) }
            }
        }
        comparison.timeline.onStale = { [weak self] in self?.refreshChanges(nil) }
        NotificationCenter.default.addObserver(
            self, selector: #selector(readSelectionChanged),
            name: NSTextView.didChangeSelectionNotification, object: reader.textView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(panesDidResize),
            name: NSSplitView.didResizeSubviewsNotification, object: split.splitView)
        comparison.installExploreActions(owner: self)
        reader.selectionRelated = { [weak self] in self?.relatedPassages.selectionAction() }
        sidebar.relatedForHeading = { [weak self] id in self?.relatedPassages.headingAction(id: id) }
        reader.selectionHistory = { [weak self] in
            guard let self, let focus = trackedParagraph else { return nil }
            let url = documentURL
            return (
                timelineString("passageHistory"),
                { [weak self] in
                    guard let self, url == documentURL, !comparison.isActive else { return }
                    openTimeline(focus)
                }
            )
        }
        reader.onMedia = { [weak self] media in self?.present(media) }
        reader.onFullScreenMedia = { [weak self] media in self?.present(media, fullScreen: true) }
        reader.onOpenDocument = { [weak self] url, fragment in self?.navigate(to: url, fragment: fragment) }
        reader.onHeadingLink = { [weak self] id in self?.openHeading(id) }
        reader.onExternalLink = { url in NSWorkspace.shared.open(url) }
        toolbarController.onRevealFolder = { [weak self] folder in
            self?.contents.isCollapsed = false
            self?.reviewSidebar.revealFolder(folder)
            self?.repositoryStatus.clearReview()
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
        review.askAboutSelection = { [weak self] surface in
            guard let self, canAsk, writer == nil || writer?.draftSurface === surface,
                activeAssistant?.canReplaceDraft != false
            else { return nil }
            return { [weak self, weak surface] in
                guard let self, let surface, let window = self.window, surface.window === window,
                    !surface.isHiddenOrHasHiddenAncestor, surface.selectedPassageRange != nil,
                    window.makeFirstResponder(surface.textView), findTarget === surface.textView
                else { return }
                openAssistant(automatic: false)
            }
        }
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
            contents.isCollapsed = false
            outline.isCollapsed = true
            showWelcome(firstSteps: firstSteps)
        }

        properties.hostWindow = window
        window.toolbarStyle = .unified
        window.titleVisibility = documentURL == nil ? .visible : .hidden
        guard !isWelcome else { return }
        toolbarController.showBrowser()
        window.initialFirstResponder = documentURL == nil ? reviewSidebar.fileList : reader.textView
        // At launch AppKit can leave both side panes at their minimums even on a wide display.
        let panes = split.splitView
        window.contentView?.layoutSubtreeIfNeeded()
        if panes.bounds.width >= 960, !contents.isCollapsed, !outline.isCollapsed {
            panes.setPosition(min(235, panes.bounds.width * 0.20), ofDividerAt: 0)
            panes.setPosition(panes.bounds.maxX - min(260, panes.bounds.width * 0.20), ofDividerAt: 1)
        }
        updateNavigation()
        updateDocumentPresentation()
        refreshFileStatuses()
    }

    func displayFolderReview(_ view: NSView, folder: FolderReview) {
        displayFolderContent(view, title: knowledgeString("check"), root: folder.root) { [weak self] in
            self?.relatedPassages.cancel()
        }
    }

    func displayFolderContent(_ view: NSView, title: String, root: URL, onClose: @escaping () -> Void) {
        if documentURL == nil {
            // AppKit can copy the source tab's open inspector into this tab.
            // There is no document outline or chat to show in a folder report.
            outline.isCollapsed = true
            welcome?.isHidden = true
            window?.title = title + " · " + root.lastPathComponent
            window?.tab.toolTip = root.path
        }
        presentReviewBrief(view, title: title, onClose: onClose)
    }

    func hideFolderReview(_ view: NSView) {
        dismissReviewBrief(view)
        guard documentURL == nil, writer == nil else { return }
        welcome?.isHidden = false
        if let root { window?.title = FileManager.default.displayName(atPath: root.path) }
    }

    private var resumeFile: URL? {
        guard let treeRoot, projectAccessCurrent, treeRoot == openedProjectRoot else { return nil }
        return WorkspaceFiles(root: treeRoot, defaults: .standard).recents.first {
            ReaderView.isMarkdownFile($0) && FileManager.default.isReadableFile(atPath: $0.path)
                && $0.resolvingSymlinksInPath() == $0
        }
    }

    @objc private func refreshWelcome() {
        guard welcome != nil, documentURL == nil, !isWelcome else { return }
        showWelcome()
    }

    /// Keep the native window, its tab group and geometry. Load a landing
    /// page before replacing the old location so a failed read is recoverable.
    func openInEmptyReader(root folder: URL, document: URL?, explicitFolder: Bool) throws -> Bool {
        guard canReplaceEmptyWindow else { return false }
        var next = ReaderHistory()
        if let document {
            var entry = ReaderHistory.Entry(url: document)
            entry.browsingRoot = folder
            try display(entry)
            next.navigate(to: entry, leaving: nil) { _ in true }
        }
        repositoryStatus.cancel()
        repositoryStatus.clearDestination()
        forgetRepository()
        if treeRoot != folder { treeRoot = nil }
        root = folder
        openedProjectRoot = explicitFolder ? folder : nil
        window?.initialFirstResponder = document == nil ? reviewSidebar.fileList : reader.textView
        if document != nil {
            finishNavigation(next)
            window?.makeFirstResponder(reader.textView)
        } else {
            history = next
            window?.title = FileManager.default.displayName(atPath: folder.path)
            window?.tab.toolTip = folder.path
            contents.isCollapsed = false
            outline.isCollapsed = true
            updateNavigation()
            updateDocumentPresentation()
            showWelcome()
            refreshFileStatuses()
            window?.makeFirstResponder(reviewSidebar.fileList)
            writingChanged?()
        }
        return true
    }

    func showWelcome(firstSteps: Bool = false) {
        guard writer == nil, documentURL == nil else { return }
        welcome?.removeFromSuperview()
        let content = ReaderWelcome(
            folder: !isWelcome, repository: repositoryRoot != nil, firstSteps: firstSteps,
            open: { [weak self] in self?.onOpenDocument?() },
            new: { [weak self] in self?.onNewMarkdown?(self?.draftDirectory) },
            pullRequest: { [weak self] in self?.reviewPullRequest() },
            setup: { [weak self] in self?.onSetup?() },
            resume: resumeFile.map { file in
                (
                    flowString("resume", file.lastPathComponent),
                    { [weak self] in
                        guard let self, self.resumeFile == file else {
                            self?.refreshWelcome()
                            return
                        }
                        self.navigate(to: file)
                    }
                )
            })
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        comparison.view.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: comparison.view.safeAreaLayoutGuide.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: comparison.view.safeAreaLayoutGuide.trailingAnchor),
            host.topAnchor.constraint(equalTo: comparison.view.safeAreaLayoutGuide.topAnchor),
            host.bottomAnchor.constraint(equalTo: comparison.view.safeAreaLayoutGuide.bottomAnchor),
        ])
        welcome = host
    }

    var canEditMarkdown: Bool {
        guard writer == nil, !reviewFlow.isWaiting, review?.isComposing != true,
            window?.attachedSheet == nil, availableOriginalURL != nil
        else { return false }
        guard comparison.isActive else { return true }
        guard comparison.baseline == .workingTree, let snapshot = comparison.summaryInput?.snapshot,
            snapshot.new != nil
        else { return false }
        return snapshot.currentCommit == nil || comparison.timeline.showsLatestLocalVersion(snapshot)
    }

    func canBeginEditing(_ url: URL) -> Bool {
        onEditMarkdown != nil && canEditMarkdown && !comparison.isActive && documentURL == url
    }

    @objc func editMarkdown(_ sender: Any?) {
        if let writer {
            showDraftMode(writer.mode == .edit ? .read : .edit)
            return
        }
        guard canEditMarkdown, let url = availableOriginalURL else { return }
        let source = readingSource
        let position =
            comparison.isActive
            ? source.flatMap { comparison.capturePassage(source: $0) }
            : PassagePosition.capture(reader)
        if comparison.isActive {
            toggleChanges(nil)
            guard Self.sameSource(source, readingSource) else {
                // A concurrent save invalidates both source offsets.
                if canBeginEditing(url) { onEditMarkdown?(url, nil, readingSource) }
                return
            }
        }
        guard canBeginEditing(url) else { return }
        repositoryStatus.clearDestination()
        pendingEditorPosition = position.map { (url, source, $0) }
        onEditMarkdown?(url, position?.selection, source)
    }

    var pendingEditorPosition: (url: URL, source: String?, position: PassagePosition)?

    func didBeginEditing(_ editor: WritingWindow) {
        closeReviewBrief()
        passageReturn = nil
        let exploring = relatedPassages.isPinned
        defer { if exploring { relatedPassages.resumeWorkspace() } }
        relatedPassages.cancel()
        readingChat = assistantSession.leaveReading(at: documentURL)
        comparison.stopReadingHistory()
        writer = editor
        showDocumentTabs()
        repositoryStatus.clearDestination()
        review?.guidedIntent = nil
        properties.update(nil)
        welcome?.removeFromSuperview()
        readingInspector = documentURL == nil ? nil : inspector.state
        if let directory = editor.directory, let treeRoot, documentURL == nil {
            window?.tab.toolTip = directory.path
            toolbarController.showDraftDirectory(directory, root: treeRoot)
        }
        sidebar.isEditingDocument = true
        refreshWritingNotes()
        if editor.writingNotes != nil, readingInspector?.tab == .notes { sidebar.showNotes() }
        editor.draftOutline.connect(to: editor.editor, in: sidebar)
        if documentURL == nil, let window, window.contentLayoutRect.width >= 780 {
            outline.isCollapsed = false
        }
        if let assistant = activeAssistant, !assistant.isDocked {
            assistant.setChatVisible(false)
            assistant.panel.orderOut(nil)
        }
        updateModeToolbar()
        window?.makeFirstResponder(editor.editor)
        defer { pendingEditorPosition = nil }
        if let pending = pendingEditorPosition, pending.url == editor.draft.fileURL,
            let source = pending.source, MarkdownDraft.matches(editor.draft.savedBytes, source: source)
        {
            let position = pending.position.map { editor.draft.selection($0, in: source) }
            position.restoreEditor(editor.editor)
        } else {
            editor.editor.scrollRangeToVisible(editor.editor.selectedRange())
        }
    }

    func refreshWritingNotes() {
        guard let writer, let file = writer.draft.fileURL, file == documentURL,
            let saved = writer.draft.savedBytes, let review
        else { return }
        let tracked = review.notesForEditing(saved: saved, tracking: writer.writingNotes?.trackedNoteIDs ?? [])
        if let notes = writer.writingNotes {
            let wasEmpty = notes.entries.isEmpty
            notes.refresh(notes: tracked, saved: saved)
            if tracked.isEmpty {
                writer.detachNotes()
            } else if notes.entries.isEmpty {
                detachWritingNotes()
            } else if wasEmpty {
                sidebar.attachNotes(notes.makeView(), editing: true)
            }
        } else if !tracked.isEmpty {
            let notes = WritingNotes(writer: writer, notes: tracked, saved: saved)
            writer.writingNotes = notes
            sidebar.attachNotes(notes.makeView(), editing: true)
        }
    }

    func detachWritingNotes() {
        sidebar.attachNotes(reviewSidebar.notesView)
    }

    func prepareForSavedDraft(_ editor: WritingWindow) {
        guard editor === writer else { return }
        editor.retireProjection(in: sidebar)
    }

    func writerDidSave(_ url: URL) {
        guard writer != nil, documentURL != url else { return }
        if root == nil { root = Self.inferredRoot(for: url) }
        // Save As follows the copy. Back still leads to the original file.
        var next = history
        if next.navigate(to: .init(url: url), leaving: currentViewport, load: load) {
            finishNavigation(next)
            reader.isHidden = true
            window?.makeFirstResponder(writer?.visibleText)
        }
    }

    var canCompareDocument: Bool {
        mode == .compare || writer?.hasChanges == true || isInRepository
    }

    /// The tab owns the editor until the user finishes with the draft.
    /// Only actual document replacement may ask to save or discard.
    func showDraftMode(_ destination: ReaderDocumentMode) {
        defer { refreshModePicker() }
        guard let writer, writer.mode != destination, writer.canPerformCommands, workspaceDestination == .work,
            destination != .compare || canCompareDocument
        else { return }
        if destination != .edit && !writer.needsDraftView {
            finishEditing(writer) { [weak self] in if destination == .compare { self?.toggleChanges(nil) } }
            return
        }
        do {
            find.leaveDocument()
            try writer.present(destination, in: sidebar)
            find.update(document: documentURL)
            writingChanged?()
        } catch {
            ProblemReporter.shared.present(error, during: .opening, in: window)
        }
    }

    private func leaveEditing(_ then: @escaping () -> Void) {
        guard let writer, writer.canPerformCommands else { return }
        writer.confirmClose { [weak self, weak writer] confirmed in
            guard let self, let writer, self.writer === writer else { return }
            guard confirmed else {
                if let documentURL { reviewSidebar.revealFile(documentURL) }
                window?.makeFirstResponder(writer.visibleText)
                return
            }
            finishEditing(writer, then: then)
        }
    }

    private func finishEditing(_ writer: WritingWindow, then: () -> Void) {
        let alignment: PassagePosition.Alignment = writer.presentation == nil ? .window : .viewport
        let position =
            !writer.hasChanges && writer.draft.fileURL == documentURL
            ? writer.capturePosition() : nil
        let exploring = relatedPassages.isPinned
        if exploring { relatedPassages.cancel() }
        closeReviewBrief()
        let savedChat = readingChat
        let sourceBeforeRefresh = readingSource
        readingChat = nil
        assistantSession.retire()
        self.writer = nil
        writer.detach()
        updateTabTitle()
        sidebar.isEditingDocument = false
        if let readingInspector { inspector.restore(readingInspector) }
        readingInspector = nil
        updateModeToolbar()
        window?.makeFirstResponder(reader.textView)
        pendingSaveRefresh = nil
        refreshAfterReview()
        if writer.draft.fileURL == documentURL, reader.documentProperties != nil {
            reader.propertiesExpanded = writer.propertiesExpanded
        }
        if let position, let source = readingSource, MarkdownDraft.matches(writer.draft.savedBytes, source: source) {
            position.map { writer.draft.sourceSelection($0, in: source) }
                .restore(in: reader, alignment: alignment)
        }
        then()
        if exploring { return relatedPassages.resumeWorkspace() }
        guard let savedChat, let sourceBeforeRefresh, writer.draft.fileURL == documentURL,
            self.writer == nil, activeAssistant == nil, isReadingPassage, canDockAssistant,
            Self.sameSource(sourceBeforeRefresh, assistantSource(.document)),
            savedChat.matches(url: documentURL, version: readingVersion, text: reader.textView, focused: findTarget)
        else { return }
        openAssistant(automatic: savedChat.automatic)
        window?.makeFirstResponder(reader.textView)
    }

    private func updateModeToolbar() {
        toolbarController.switchMode()
        updateReturnTitle()
        writer?.updateWritingToolbar()
        updatePullToolbar(updatingModes: false)
        updateReviewActions()
        writingChanged?()
    }

    func updateEditingStatus(_ status: String) {
        toolbarController.updateEditingStatus(status)
    }

    func markdownSaved(at url: URL) {
        activeAssistant?.savedProjectFile(url)
        relatedPassages.chat?.savedProjectFile(url)
        relatedPassages.folder?.refresh(delayed: true)
        if documentURL?.path == url.path {
            let saved = FileVersion(url)
            assistantSession.didSave(url, replacing: readingVersion, with: saved)
            pendingSaveRefresh = url
            refreshSavedDocument()
        } else if [treeRoot, repositoryRoot].compactMap({ $0 }).contains(where: {
            url.isWithin($0)
        }) {
            // A tab in the background reads its folders again when selected.
            let group = window?.tabGroup
            let hidden = (group?.windows.count ?? 1) > 1 && group?.selectedWindow !== window
            if !hidden { reviewSidebar.fileSaved(at: url) }
            if !comparison.isActive { refreshFileStatuses() }
        }
    }

    func branchChanged(in root: URL) {
        forgetRepository()
        guard root == repositoryRoot else { return }
        integritySession.reset()
        reviewSidebar.repositoryNavigation.refreshAfterGitChange(branchesChanged: true)
        reviewSidebar.refreshFiles()
        // The count still describes the pinned revisions. Recheck the branch
        // before offering editing actions in the next comments sheet.
        feedbackSession.invalidateCheckout()
        window?.toolbar?.validateVisibleItems()
        pendingBranchRefresh = root
        refreshSavedDocument()
    }

    private func refreshSavedDocument() {
        if let root = pendingBranchRefresh, writer == nil, review?.isComposing != true,
            window?.attachedSheet == nil, !reviewFlow.isWaiting
        {
            pendingBranchRefresh = nil
            if root == repositoryRoot {
                if comparison.isActive {
                    if comparison.baseline == .workingTree, let documentURL { reloadComparison(documentURL) }
                } else {
                    if let documentURL, !FileManager.default.fileExists(atPath: documentURL.path) {
                        fileMoved(from: documentURL, to: nil)
                    } else {
                        comparison.stopReadingHistory()
                        if documentURL != nil { _ = refreshReadingCopy(reloadResources: true) }
                        refreshFileStatuses()
                    }
                }
            }
        }
        guard writer == nil, let url = pendingSaveRefresh, review?.isComposing != true,
            window?.attachedSheet == nil, !reviewFlow.isWaiting
        else { return }
        pendingSaveRefresh = nil
        if documentURL?.path == url.path { refreshAfterReview() }
    }

    required init?(coder: NSCoder) { nil }

    static func inferredRoot(for file: URL) -> URL {
        let target = file.standardizedFileURL.resolvingSymlinksInPath()
        return ReaderRepositoryStatus.repository(containing: target) ?? target.deletingLastPathComponent()
    }

    // Keep an explicitly browsed folder, including when it is narrower or
    // wider than the active Git checkout. Never infer scope from a string prefix.
    static func browsingRoot(for file: URL, within folder: URL?, project: URL? = nil, snapshotRoot: URL? = nil) -> URL {
        let components = file.pathComponents
        if let folder, components.starts(with: folder.pathComponents) { return folder }
        if let project, components.starts(with: project.pathComponents) { return project }
        return snapshotRoot ?? inferredRoot(for: file)
    }

    private func openHeading(_ fragment: String) {
        if comparison.isPreviewingHistory { return comparison.focusedReader.scrollToHeading(id: fragment) }
        if let documentURL { navigate(to: documentURL, fragment: fragment) }
    }

    private struct RepositoryLookup {
        let document: URL?
        let folder: URL
        let snapshot: URL?
        let result: URL?
    }
    private var repositoryLookup: RepositoryLookup?

    /// Finding the checkout reads every parent folder. Look again whenever a
    /// checkout may have appeared or gone, not on each read of this property.
    private func forgetRepository() { repositoryLookup = nil }

    var repositoryRoot: URL? {
        guard let root else { return nil }
        let document = documentURL
        let snapshot = history.current?.snapshotRoot
        if let known = repositoryLookup, known.document == document, known.folder == root, known.snapshot == snapshot {
            return known.result
        }
        let result = ReaderRepositoryStatus.repository(containing: document, folder: root, snapshot: snapshot)
        repositoryLookup = .init(document: document, folder: root, snapshot: snapshot, result: result)
        return result
    }

    private var isInRepository: Bool { documentURL != nil && repositoryRoot != nil }

    // Searching from a file in a nested checkout must neither skip that
    // checkout nor offer documents from its parent or neighboring projects.
    var allowsProjectSuggestions: Bool {
        guard openedProjectRoot == nil || projectAccessCurrent, let treeRoot else { return false }
        return openedProjectRoot?.path == treeRoot.path || repositoryRoot != nil
    }

    var relatedDocumentRoot: URL? {
        guard openedProjectRoot == nil || projectAccessCurrent, let treeRoot else { return nil }
        if let repositoryRoot, repositoryRoot.isWithin(treeRoot) {
            return repositoryRoot
        }
        return treeRoot
    }

    private func setStatuses(_ project: ProjectChanges?, root: URL?, loading: Bool = false) {
        repositoryStatus.display(
            project, in: root, baseline: comparison.isActive ? comparison.baseline : .workingTree, loading: loading)
        relatedPassages.folder?.updateChanges(Set(changedFiles.keys))
        reviewSidebar.setChangedFiles(
            project?.markdown.map { ($0.url, $0.status) }, root: root, other: project?.other ?? [:],
            loading: repositoryStatus.isLoading)

        updateGuidance()
        guard let destination = repositoryStatus.takeDestination(for: documentURL),
            review?.isComposing != true, window?.attachedSheet == nil
        else { return }
        switch destination {
        case .review(let original, let comment):
            guard reviewingFiles, !reviewFlow.isWaiting else { return }
            if let comment { followPullComment(comment) } else { startAtChangedFile(original) }
        case .sidebar(let pending):
            if (changedFiles[pending.path] != nil) != comparison.isActive {
                comparison.toggle(for: pending, baseline: .workingTree, root: root)
            }
        }
    }

    func beginSharedPullStatusRefresh(in root: URL, branchesChanged: Bool) -> Int? {
        forgetRepository()
        guard repositoryRoot == root else { return nil }
        reviewSidebar.repositoryNavigation.refreshAfterGitChange(branchesChanged: branchesChanged)
        feedbackSession.invalidateCheckout()
        if comparison.isActive {
            if comparison.baseline == .workingTree {
                pendingBranchRefresh = root
                refreshSavedDocument()
            }
            return nil
        }
        comparison.stopReadingHistory()
        updateDocumentPresentation()
        updateReviewActions()
        guard !reviewingFiles, !repositoryStatus.awaitingReview else { return nil }
        return repositoryStatus.beginSharedRefresh(in: root)
    }

    func applySharedPullStatus(_ files: ProjectChanges?, in root: URL, revision: Int) {
        guard repositoryRoot == root, !comparison.isActive, !reviewingFiles,
            repositoryStatus.acceptsSharedRefresh(in: root, revision: revision)
        else { return }
        setStatuses(files, root: root)
    }

    private func refreshFileStatuses() {
        forgetRepository()
        repositoryStatus.cancel()
        guard !comparison.isActive else { return }
        let repo = repositoryRoot
        let shouldDiscover = writer == nil && documentURL != nil && readingSource != nil && repo != nil
        if shouldDiscover != (comparison.timeline.readingURL != nil) {
            updateDocumentPresentation()
            updateReviewActions()
        }
        if repositoryStatus.root != repo {
            // A checkout can appear or disappear while another app has focus,
            // even in a folder-only window that has no document timeline.
            updateNavigation()
            updateRepositoryNavigation()
        }
        guard let repo else { return }
        repositoryStatus.refresh(in: repo) { [weak self] files in
            guard let self, !comparison.isActive else { return }
            forgetRepository()
            guard repositoryRoot == repo else { return refreshFileStatuses() }
            setStatuses(files, root: repo)
        }
    }

    func checkMove(_ file: WorkspaceFile) throws {
        guard documentURL?.path == file.url.path else { return }
        guard allowsMoving(file.url) else { throw WorkspaceFile.Failure.busy }
        guard readingVersion == file.version else { throw WorkspaceFile.Failure.unavailable }
    }

    private func allowsMoving(_ url: URL) -> Bool {
        guard documentURL?.path == url.path else { return true }
        return writer == nil && !comparison.isActive && !comparison.isPreviewingHistory && !reviewFlow.isWaiting
            && review?.isComposing != true && activeAssistant?.canReplaceDraft != false
            && window?.attachedSheet == nil
    }

    private var movableDocument: URL? {
        guard let url = availableOriginalURL, let treeRoot, url.isWithin(treeRoot),
            allowsMoving(url), FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path)
        else { return nil }
        return url
    }

    @objc func renameDocument(_ sender: Any?) {
        if let url = movableDocument { onFileAction?(.rename, url) }
    }

    @objc func trashDocument(_ sender: Any?) {
        if let url = movableDocument { onFileAction?(.trash, url) }
    }

    private var proposalDocument: URL? {
        guard !comparison.isActive, !reviewFlow.isWaiting, review?.isComposing != true,
            window?.attachedSheet == nil, let url = availableOriginalURL, canReviewGitHub
        else { return nil }
        if let writer, writer.hasChanges || !writer.canPerformCommands || writer.draft.fileURL != url { return nil }
        return url
    }

    @objc func proposeDocument(_ sender: Any?) {
        if let url = proposalDocument { onFileAction?(.propose, url) }
    }

    func fileMoved(from source: URL, to destination: URL?) {
        assistantSession.move(source, to: destination)
        reviewSidebar.fileMoved(from: source, to: destination)
        let wasCurrent = documentURL?.path == source.path
        var next = history
        next.fileMoved(from: source, to: destination)
        if wasCurrent, let entry = next.current {
            let viewport = currentViewport
            let selection = reader.textView.selectedRange()
            do {
                try display(entry, reloading: true)
                finishNavigation(next)
                if destination != nil {
                    if NSMaxRange(selection) <= reader.textView.string.utf16.count {
                        reader.textView.setSelectedRange(selection)
                    }
                    if let viewport { reader.restoreScrollPosition(viewport) }
                }
                return
            } catch {
                if let window { ProblemReporter.shared.present(error, during: .opening, in: window) }
                next = ReaderHistory()
            }
        }
        history = next
        if wasCurrent {
            // Return to the project without leaving a stale page behind.
            activeAssistant?.close()
            review?.closeDocument()
            comparison.stopReadingHistory()
            readingSource = nil
            readingVersion = nil
            editor = nil
            sharingPicker = nil
            pendingSaveRefresh = nil
            window?.representedURL = nil
            window?.tab.toolTip = treeRoot?.path
            window?.title = treeRoot?.lastPathComponent ?? localized("Markdown Viewer")
            refreshTabTitles()
            _ = try? reader.showDocument("", at: source)
            outline.isCollapsed = true
            contents.isCollapsed = false
            showWelcome()
            window?.makeFirstResponder(reviewSidebar.fileList)
            writingChanged?()
        }
        if wasCurrent || (treeRoot.map { source.isWithin($0) } ?? false) {
            updateNavigation()
            updateDocumentPresentation()
            if !comparison.isActive { refreshFileStatuses() }
        }
    }

    /// Once the result occupies the tab, opening a file is a visit. Never
    /// fall through to replacing the result if a requested tab fails to open.
    private func visitFromReview(
        _ item: URL, fragment: String? = nil, fromSidebar: Bool, comment: PullRequestComment.Anchor? = nil
    ) -> Bool {
        guard reviewContent != nil || exploreActive else { return false }
        let change = repositoryStatus.change(at: item)
        let comparing = comparison.isActive || (fromSidebar && reviewSidebar.isShowingChangedFiles)
        let compare = change != nil && (comparing || change?.status == .deleted)
        guard compare ? onOpenEmptyTab != nil : onOpenSourceTab != nil else { return false }
        guard window?.attachedSheet == nil else { return true }
        if fromSidebar, let documentURL { reviewSidebar.revealFile(documentURL) }
        let target: ReaderWindow?
        if compare, let change {
            target = comparisonTab(for: change, comment: comment)
        } else {
            let url = item.resolvingSymlinksInPath()
            guard Self.isReadableOriginal(url) else {
                ProblemReporter.shared.present(CocoaError(.fileReadNoSuchFile), during: .opening, in: window)
                return true
            }
            if exploreActive, let root = exploreRoot, url.isWithin(root) {
                target = openExploreFile(url)
            } else {
                target = openReadingTab(for: url) { $0.readingVersion == FileVersion(url) }
            }
        }
        if let target {
            if let fragment { target.navigate(to: target.documentURL ?? item, fragment: fragment) }
            target.rememberPassageReturn(to: self) {}
        } else {
            relatedPassages.list?.notice(passageString("unavailable"))
        }
        return true
    }

    /// A folder can contain several checkouts. Start a review at the one
    /// that owns the file, keeping a narrower browsing folder if present.
    private func openReviewTab(in checkout: URL) -> ReaderWindow? {
        guard repositoryRoot == checkout, let treeRoot, openedProjectRoot == nil || projectAccessCurrent else {
            return nil
        }
        let sibling: ReaderWindow?
        if let onOpenReviewTab {
            let folder = treeRoot.isWithin(checkout) ? treeRoot : checkout
            sibling = onOpenReviewTab(folder)
        } else {
            sibling = onOpenEmptyTab?()
        }
        guard let sibling, sibling !== self, sibling.documentURL == nil, sibling.writer == nil,
            sibling.reviewContent == nil, sibling.window?.attachedSheet == nil, sibling.repositoryRoot == checkout
        else { return nil }
        return sibling
    }

    /// Preserve the original baseline, including removed paths with no working
    /// file. Only a pinned snapshot of the same pair can be reused.
    private func comparisonTab(for change: GitChange, comment: PullRequestComment.Anchor?) -> ReaderWindow? {
        let baseline = comparison.isActive ? comparison.baseline : .workingTree
        let pull = activePull
        if let snapshot = comparison.summaryInput?.snapshot, let head = snapshot.currentCommit,
            let existing = reusableSourceTab(
                for: change.url,
                matching: { candidate in
                    guard candidate.comparison.baseline == baseline,
                        let other = candidate.comparison.summaryInput?.snapshot,
                        other.currentCommit == head, other.baseCommit == snapshot.baseCommit,
                        other.targetCommit == snapshot.targetCommit, candidate.activePull?.number == pull?.number
                    else { return false }
                    return true
                })
        {
            if let comment { existing.followPullComment(comment) }
            return existing
        }
        guard let target = openReviewTab(in: change.root) else { return nil }
        let entry = ReaderHistory.Entry(
            url: change.url, review: .init(baseline: baseline), snapshotRoot: change.root)
        var next = target.history
        guard next.navigate(to: entry, leaving: nil, load: target.load) else { return nil }
        target.pullContext = pull.map { (change.root, baseline, $0) }
        if let pull, change.root == repositoryRoot {
            // Carry the pinned conversation, never another tab's drafts or an in-flight request.
            target.feedbackSession.bind(root: change.root, pull: pull)
            if let feedback = pullCommentsCache, feedback.matchesDestination(pull) {
                target.acceptPullComments(feedback, for: pull)
            }
        }
        // Inspecting a source shouldn't start a second chat. A user who
        // later opens Assistant here has an independent, non-reusable tab.
        target.compareInspector = target.inspector.state
        target.finishNavigation(next)
        if let comment {
            target.reviewingFiles = true
            target.repositoryStatus.deferReview(at: change.url, comment: comment)
        }
        return target
    }

    /// Route ordinary visits through the same tab group. A comparison can be
    /// pinned to a different commit, so keep its stricter reuse rules.
    private func visitFileTab(_ item: URL, fragment: String? = nil, fromSidebar: Bool) -> Bool {
        guard onOpenEmptyTab != nil else { return false }
        let change = (fromSidebar || comparison.isActive) ? repositoryStatus.change(at: item) : nil
        let url = change?.url ?? item.resolvingSymlinksInPath()
        guard url != documentURL else { return false }
        if let documentURL, fromSidebar { reviewSidebar.revealFile(documentURL) }
        let wantsComparison =
            writer == nil
            && (comparison.isActive
                || (fromSidebar
                    && (!prefersReading || reviewSidebar.isShowingChangedFiles || change?.status == .deleted)))
        let local = fileTab(for: url, requiresReading: fragment != nil)
        let explicitComparison = comparison.isActive || reviewSidebar.isShowingChangedFiles
        if let local, !explicitComparison {
            local.showWindow(nil)
            if let fragment { local.navigate(to: url, fragment: fragment) }
            if hasDocumentTab { local.recordFileVisit(from: self) }
            return true
        }
        guard hasDocumentTab else { return false }
        let target: ReaderWindow?
        if let change, wantsComparison {
            target = comparisonTab(for: change, comment: nil)
        } else if comparison.isActive, !fromSidebar, let root = repositoryRoot,
            root == ReaderRepositoryStatus.repository(containing: url)
        {
            guard let sibling = openLocalTab(url) else { return true }
            sibling.startLinkedComparison(baseline: comparison.baseline, pull: activePull, root: root)
            target = sibling
        } else if let local {
            local.showWindow(nil)
            target = local
        } else {
            target = openLocalTab(url)
            target?.prefersReading = prefersReading
            if wantsComparison, repositoryStatus.isBusy, let target {
                target.repositoryStatus.deferSelection(at: url)
            }
        }
        guard let target, target !== self else { return true }
        if let fragment { target.navigate(to: url, fragment: fragment) }
        target.recordFileVisit(from: self)
        return true
    }

    private func openLocalTab(_ url: URL) -> ReaderWindow? {
        guard Self.isReadableOriginal(url) else {
            ProblemReporter.shared.present(CocoaError(.fileReadNoSuchFile), during: .opening, in: window)
            return nil
        }
        return onOpenSourceTab?(url)
    }

    private func startLinkedComparison(
        baseline: GitComparisonBaseline, pull: GitHubReviewClient.Pull?, root: URL
    ) {
        guard let documentURL, repositoryRoot == root else { return }
        pullContext = pull.map { (root, baseline, $0) }
        repositoryStatus.cancel()
        comparison.toggle(for: documentURL, baseline: baseline, root: root)
    }

    func openSidebarFile(_ item: URL) {
        if workspaceDestination != .work && !canVisitWorkspaceSource { return }
        if workspaceDestination != .work && item == documentURL {
            showWorkspace(.work)
            return
        }
        guard window?.attachedSheet == nil else { return }
        if visitFromReview(item, fromSidebar: true) || visitFileTab(item, fromSidebar: true) { return }
        if writer != nil {
            if let documentURL { reviewSidebar.revealFile(documentURL) }
            let destination = changedFiles[item.path]?.url ?? item.resolvingSymlinksInPath()
            if destination != documentURL { onOpenFile?(destination, .tab) }
            return
        }
        guard canLeaveDocument() else {
            if let documentURL { reviewSidebar.revealFile(documentURL) }
            return
        }
        // An explicit Read choice survives navigation through normal files.
        // The Changed Files list and deleted snapshots always request comparison.
        if prefersReading && !comparison.isActive && !reviewSidebar.isShowingChangedFiles
            && Self.isReadableOriginal(item) && changedFiles[item.path]?.status != .deleted
        {
            repositoryStatus.clearSelection()
            navigate(to: item)
            return
        }
        // Directory enumeration can return a different alias for the same
        // volume (e.g. /private/var vs /var). Preserve lexical Git paths when
        // present, including missing files and replaced parent directories.
        let url = changedFiles[item.path]?.url ?? item.resolvingSymlinksInPath()
        let marked = changedFiles[url.path] != nil
        let pending = repositoryStatus.isBusy && !marked
        if documentURL?.path != url.path {
            navigate(to: url, fromSidebar: true)
        }
        guard documentURL?.path == url.path else { return }
        // Opening a file can itself enter a checkout and start status discovery.
        if repositoryStatus.isLoading || (pending && repositoryStatus.scanning) {
            repositoryStatus.deferSelection(at: url)
        } else if marked != comparison.isActive {
            repositoryStatus.clearSelection()
            guard refreshReadingCopy() else { return }
            repositoryStatus.cancel()
            comparison.toggle(for: url, baseline: .workingTree, root: repositoryRoot)
        }
    }

    private var showingEarlierTitle = false

    private func updateReadHistory() {
        let timeline = comparison.timeline
        if writer == nil, !comparison.isActive, let url = documentURL, let readingSource, isInRepository {
            if timeline.readingURL != url { timeline.read(url, source: readingSource) }
        } else {
            comparison.stopReadingHistory()
        }
        let preview = comparison.isPreviewingHistory
        review?.isHistoryPreview = preview
        reviewSidebar.setHistoricalFile(preview || comparison.isHistorical ? documentURL : nil)
        activeAssistant?.timeline = timeline.readingURL != nil && timeline.available ? timeline : nil
        if preview || showingEarlierTitle, let url = documentURL {
            let name = FileManager.default.displayName(atPath: url.path)
            window?.title = preview ? name + " — " + timelineString("earlier") : name
            updateTabTitle()
            toolbarController.setHistoricalTitle(preview ? window?.title : nil)
            window?.representedURL = preview || readingSource == nil ? nil : url
        }
        showingEarlierTitle = preview
    }

    private func updateRepositoryNavigation() {
        reviewSidebar.repositoryNavigation.update(
            root: repositoryRoot, gitHubOrigin: gitHubOrigin,
            baseline: comparison.isActive ? comparison.baseline : .workingTree, pullNumber: activePull?.number)
    }

    func refreshSummaryButton() {
        let eligible =
            mode == .read && writer == nil && activePull == nil && !exploreActive
            && !comparison.isPreviewingHistory && canAskAboutSnapshot
            && documentURL.map { ProjectDocumentIndex.isDocument($0) && !ReaderMedia.isMermaidFile($0) } == true
        fileBar.showsSummary = eligible && (activeAssistant?.offersDocumentReview ?? true)
        if fileBar.showsSummary {
            fileBar.updateSummary(
                ready: activeAssistant?.hasSummary == true || findingsDestination != nil,
                files: activeAssistant?.summarizesFiles == true)
        }
    }

    @objc func showDocumentSummary() {
        refreshSummaryButton()
        guard fileBar.showsSummary, canAsk else { return }
        if findingsDestination != nil {
            _ = revealPairedFindings()
            return
        }
        if let activeAssistant {
            activeAssistant.onRevealChat?()
        } else {
            openAssistant(automatic: true)
        }
        activeAssistant?.summarizeDocument()
    }

    private func updateDocumentPresentation() {
        if passageReturn?.valid() == false { passageReturn = nil }
        refreshSummaryButton()
        updateReadHistory()
        if let citations = assistantSession.citations,
            citations.revision != comparison.summaryInput?.id || !canAskAboutSnapshot
        {
            assistantSession.retire()
        }
        find.update(document: documentURL)
        properties.update(
            comparison.displayedProperties, baseline: comparison.propertyBaseline,
            comparesVersions: comparison.hasPropertyChanges, showsBefore: comparison.showsBefore)
        sidebar.summary.pullNumber = activePull?.number
        updateRepositoryNavigation()
        if toolbarPullNumber != activePull?.number {
            toolbarPullNumber = activePull?.number
            if let pull = activePull { reviewSidebar.repositoryNavigation.remember(pull) }
            window?.toolbar?.validateVisibleItems()
        }
        sidebar.updateSummary(comparison.summaryInput)
        if let report = pullReport, report.input.id != comparison.summaryInput?.id {
            closeReviewBrief()
        }
        if let pending = initialPullReport, let pull = activePull, pending.matches(pull),
            let input = comparison.summaryInput,
            input.snapshot.changes.contains(where: { $0.url == input.snapshot.change.url })
        {
            initialPullReport = nil
            presentPullReport(input.id)
        }
        if pullContext?.root != repositoryRoot { pullContext = nil }
        guard writer == nil else { return }
        sidebar.update(
            comparison.focusedReader.headings, selected: history.current?.fragment,
            status: documentURL == nil ? localized("toolbar.chooseDocument") : nil)
        sidebar.follow(comparison.focusedReader)
    }

    func refreshModePicker() {
        refreshSummaryButton()
        fileBar.update(for: self, canEdit: canEditMarkdown)
        toolbarController.refreshModes()
    }

    private func updateFolderReviewAction() {
        let available = knowledgeRoot != nil
        reviewSidebar.bindIntegrity(available ? integritySession : nil, owner: self, item: contents)
        guard available != (reviewSidebar.checkFolder != nil) else { return }
        reviewSidebar.findFolder = available ? { [weak self] in self?.findInFolder(nil) } : nil
        reviewSidebar.checkFolder = available ? { [weak self] in self?.reviewSavedChanges(nil) } : nil
    }

    private func updateReviewActions() {
        updateFolderReviewAction()
        refreshModePicker()
        review?.isComparisonActive = comparison.isActive
        updateGuidance()
    }

    @objc private func readSelectionChanged() {
        guard comparison.timeline.available, writer == nil, !comparison.isActive,
            !comparison.isPreviewingHistory
        else { return }
        comparison.timeline.follow(paragraphFocus?.range)
    }

    private var trackedParagraph: TimelineController.Focus? {
        guard comparison.timeline.hasPassage, let focus = paragraphFocus,
            focus.range == comparison.timeline.selection
        else { return nil }
        return focus
    }

    private var paragraphFocus: TimelineController.Focus? {
        guard writer == nil, !comparison.isActive, !comparison.isPreviewingHistory,
            reader.textView.selectedRange().length > 0, isInRepository,
            let source = readingSource,
            let range = reader.sourceRange(for: reader.textView.selectedRange()), range.length > 0
        else { return nil }
        return .init(source: source, range: range, question: false)
    }

    @objc func showParagraphHistory() {
        guard let focus = trackedParagraph else { return }
        openTimeline(focus)
    }

    @objc private func sinceVisit() { comparison.timeline.compareVisit() }

    @objc func showFileHistory() { openTimeline(nil) }

    private func openTimeline(_ focus: TimelineController.Focus?) {
        guard canReviewRepository, activeAssistant?.canReplaceDraft != false, canLeaveDocument(),
            refreshReadingCopy(), comparison.timeline.available,
            focus == nil || Self.sameSource(focus?.source, readingSource)
        else { return }
        if comparison.isActive {
            comparison.timeline.bar.setExpanded(true)
        } else if let focus {
            comparison.timeline.follow(focus.range, question: focus.question, expand: true)
        } else {
            comparison.timeline.revealFile()
        }
    }

    @objc func toggleChanges(_ sender: Any?) {
        defer { refreshModePicker() }
        if let group = sender as? NSSegmentedControl {
            guard workspaceDestination == .work, let choice = fileBar.choice(in: group) else { return }
            guard choice != mode else { return }
            if writer != nil { return showDraftMode(choice) }
            if choice == .edit { return editMarkdown(nil) }
        }
        if let writer {
            return showDraftMode(writer.mode == .compare ? .read : .compare)
        }
        guard window?.attachedSheet == nil, let documentURL, isInRepository || comparison.isActive, canLeaveDocument()
        else { return }
        closeReviewBrief()
        if exploreActive { leaveExploreMode() }
        let source = readingSource
        let position =
            comparison.isActive
            ? source.flatMap { comparison.capturePassage(source: $0) }
            : (comparison.isPreviewingHistory ? nil : PassagePosition.capture(reader))
        guard refreshReadingCopy() else { return }
        repositoryStatus.cancel()
        repositoryStatus.clearDestination()
        if comparison.isActive { history.rememberReviewingSource(reviewDestination.isReview) }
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
        let browsing = comparison.timeline.readingPast || comparison.timeline.readFocus != nil
        comparison.nextFocus = comparison.timeline.readFocus
        let valid = Self.sameSource(source, readingSource)
        if !prefersReading, valid, let position, let source {
            comparison.restorePassageOnEntry(position, source: source)
        }
        comparison.toggle(for: documentURL, baseline: browsing ? .workingTree : nil, root: repositoryRoot)
        if !comparison.isActive, valid { position?.restore(in: reader) }
    }

    func refreshAfterReview() {
        guard writer == nil, review?.isComposing != true else { return }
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
        guard window?.attachedSheet == nil, canLeaveDocument() else { return }
        forgetRepository()
        gitHub.refresh(root: repositoryRoot, force: true)
        comparison.stopReadingHistory()
        guard refreshReadingCopy() else { return }
        reviewSidebar.refreshFiles()
        if comparison.isActive, let documentURL {
            reloadComparison(documentURL)
        } else {
            refreshFileStatuses()
        }
    }

    var showsComparisonCommands: Bool { writer == nil && comparison.isActive }

    func comparisonBaselineMenu() -> NSMenu? {
        showsComparisonCommands ? reviewSidebar.comparisonFooter.makeBaselineMenu() : nil
    }

    @objc func showRenderedComparison(_ sender: Any?) { comparison.setRenderMode(.rendered) }
    @objc func showRawComparison(_ sender: Any?) { comparison.setRenderMode(.raw) }
    @objc func showInlineComparison(_ sender: Any?) { comparison.setDisplayMode(.inline) }
    @objc func showSideBySideComparison(_ sender: Any?) { comparison.setDisplayMode(.sideBySide) }

    private var currentViewport: CGPoint? {
        if comparison.isPreviewingHistory { return reader.contentView.bounds.origin }
        return comparison.isLoading ? history.current?.viewport : comparison.focusedReader.contentView.bounds.origin
    }

    // A selected phrase can lie outside the current viewport. Store both
    // positions in source coordinates, without retaining whole documents.
    private func historyLeavingReader() -> ReaderHistory {
        var next = history
        if writer == nil, isReadingPassage, reader.textView.selectedRange().length > 0, let readingSource {
            next.rememberReadingPlace(
                .init(passage: .capture(reader), digest: Data(SHA256.hash(data: Data(readingSource.utf8)))))
        } else {
            next.rememberReadingPlace(nil)
        }
        return next
    }

    func navigate(
        to url: URL, fragment: String? = nil, fromSidebar: Bool = false, discoveryReturn: UUID? = nil
    ) {
        if discoveryReturn == nil, window?.attachedSheet == nil,
            visitFromReview(url, fragment: fragment, fromSidebar: fromSidebar)
                || visitFileTab(url, fragment: fragment, fromSidebar: fromSidebar)
        {
            return
        }
        guard window?.attachedSheet == nil, canLeaveDocument() else { return }
        // An earlier snapshot may still link to a file by its pre-rename path.
        let change = fromSidebar || comparison.isActive ? repositoryStatus.change(at: url) : nil
        let target = change?.url ?? url
        let sameFile = documentURL?.path == target.path
        let snapshotRoot = change?.root ?? (sameFile ? history.current?.snapshotRoot : nil)
        let path = snapshotRoot == nil ? target.resolvingSymlinksInPath() : target.standardizedFileURL
        let destinationRoot = snapshotRoot ?? ReaderRepositoryStatus.repository(containing: path)
        let review: ReaderHistory.Review?
        if sameFile {
            review = history.current?.review
        } else if fromSidebar && !repositoryStatus.isLoading && change == nil {
            review = nil
        } else if comparison.isActive, let destinationRoot {
            review = .init(baseline: destinationRoot == repositoryRoot ? comparison.baseline : .workingTree)
        } else if fromSidebar, change != nil {
            review = .init(baseline: .workingTree)
        } else {
            review = nil
        }
        var entry = ReaderHistory.Entry(url: path, fragment: fragment, review: review, snapshotRoot: snapshotRoot)
        entry.discoveryReturn = discoveryReturn
        if history.current?.url == entry.url && history.current?.fragment == fragment {
            if let fragment {
                if comparison.isLoading {
                    comparison.updatePendingDestination(entry)
                } else {
                    comparison.focusedReader.scrollToHeading(id: fragment)
                }
            }
            return
        }
        var result = historyLeavingReader()
        if result.navigate(to: entry, leaving: currentViewport, load: load) { finishNavigation(result) }
    }

    private var backTab: ReaderWindow? { tabVisits.neighbor(of: self, forward: false) }
    private var forwardTab: ReaderWindow? { tabVisits.neighbor(of: self, forward: true) }

    func recordFileVisit(from origin: ReaderWindow) {
        guard siblingTab(origin) != nil else { return }
        tabVisits = origin.tabVisits
        tabVisits.record(from: origin, to: self)
        refreshTabHistory()
    }

    private func refreshTabHistory() {
        guard let treeRoot else { return }
        let current = documentURL ?? writer?.directory ?? treeRoot
        let composing = review?.isComposing == true
        toolbarController.updatePath(
            current, root: treeRoot, canGoBack: !composing && hasEarlierDestination,
            canGoForward: !composing && hasLaterDestination)
    }

    private var hasEarlierDestination: Bool { history.canGoBack || backTab != nil }

    /// Papers and folder findings cover the document. Only Back leaves them.
    private var showsReviewDetail: Bool { evidenceContent != nil || activeFolderFinding != nil }
    private var hasLaterDestination: Bool {
        !showsReviewDetail && workspaceDestination == .work && (history.canGoForward || forwardTab != nil)
    }

    /// A move through history must not strand a comment, a sheet or a save.
    private var canTraverseHistory: Bool {
        window?.attachedSheet == nil && review?.isComposing != true && writer?.canPerformCommands != false
    }

    @objc func goBack(_ sender: Any?) {
        if let papers = evidenceContent {
            if window?.attachedSheet == nil { papers.rootView.goBack() }
            return
        }
        #if !APP_STORE
            if let merge = pullReport?.merge, merge.route != .overview {
                merge.back()
                return
            }
        #endif
        if let report = activeFolderFinding {
            if window?.attachedSheet == nil { report.returnToResults() }
            return
        }
        if workspaceDestination != .work {
            showWorkspace(.work)
            return
        }
        guard canTraverseHistory else { return }
        if let point = passageReturn {
            passageReturn = nil
            if point.valid() {
                point.restore()
                return
            }
        }
        // A source visit only switches tabs. Keep any unsaved editor, undo
        // stack and comparison alive in this tab, including during Back.
        if let point = sourceReturn {
            sourceVisit = nil
            updateReturnTitle()
            point.restore()
            return
        }
        if let destination = tabVisits.neighbor(of: self, forward: false, move: true) {
            destination.showWindow(nil)
            return
        }
        guard history.canGoBack else { return }
        if writer != nil { return leaveEditing { [weak self] in self?.goBack(nil) } }
        guard canLeaveDocument() else { return }
        var result = historyLeavingReader()
        if result.goBack(leaving: currentViewport, load: load) {
            finishNavigation(result, returning: history.current?.discoveryReturn)
        }
    }

    @objc func goForward(_ sender: Any?) {
        guard canTraverseHistory, hasLaterDestination else { return }
        if let destination = tabVisits.neighbor(of: self, forward: true, move: true) {
            destination.showWindow(nil)
            return
        }
        guard history.canGoForward else { return }
        if writer != nil { return leaveEditing { [weak self] in self?.goForward(nil) } }
        guard canLeaveDocument() else { return }
        var result = historyLeavingReader()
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
        let version = FileVersion(entry.url)
        if version != nil {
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
        if reloading, documentURL == entry.url, Self.sameSource(readingSource, original),
            original != nil || readingVersion == version
        {
            assistantSession.didReloadUnchanged(version)
            readingVersion = version
            if reloadResources, let original {
                try reader.showDocument(original, at: entry.url)
                activeAssistant?.refreshHighlights()
            }
            review?.reload()
            return
        }
        let fallback =
            version != nil
            ? "reader.unsupportedFile"
            : (entry.snapshotRoot != nil || ReaderRepositoryStatus.repository(containing: entry.url) != nil
                ? "comparison.deletedDocument" : "reader.unavailableFile")
        try reader.showDocument(original ?? localized(fallback), at: entry.url)
        passageReturn = nil
        comparison.stopReadingHistory()
        assistantSession.display(reloading: reloading && documentURL == entry.url ? original : nil, version: version)
        // A selected-files review can survive a save in a sibling editor.
        // Its model either rechecks remaining proposals or disables stale actions.
        if !reloading || activeAssistant == nil { closeReviewBrief() }
        let sameFile = reloading && documentURL == entry.url && original != nil
        relatedPassages.documentWillChange(reloading: sameFile ? entry.url : nil)
        readingVersion = version
        readingSource = original
        welcome?.removeFromSuperview()
        window?.title = FileManager.default.displayName(atPath: entry.url.path)
        window?.representedURL = original == nil ? nil : entry.url
        window?.tab.toolTip = entry.url.path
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
        let source = readingSource
        let position = PassagePosition.capture(reader)
        do {
            try display(entry, reloading: true, reloadResources: reloadResources)
            if Self.sameSource(source, readingSource) {
                if reloadResources { reader.restoreScrollPosition(viewport) }
            } else if let source, let readingSource, let moved = position.following(source, to: readingSource) {
                moved.restore(in: reader)
            } else {
                reader.restoreScrollPosition(viewport)
            }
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
        if target === reader, let place = entry.readingPlace, let readingSource,
            place.digest == Data(SHA256.hash(data: Data(readingSource.utf8)))
        {
            place.passage.restore(in: reader)
        } else if let viewport = entry.viewport {
            target.restoreScrollPosition(viewport)
        } else if let fragment = entry.fragment {
            target.scrollToHeading(id: fragment)
        } else {
            target.textView.scrollToBeginningOfDocument(nil)
        }
    }

    private func finishNavigation(_ next: ReaderHistory, returning: UUID? = nil) {
        passageReturn = nil
        pendingEditorPosition = nil
        guard let entry = next.current else { return }
        forgetRepository()
        if documentURL == nil, writer == nil, let window, window.contentLayoutRect.width >= 750 {
            outline.isCollapsed = false
        }
        let changed = entry.url != documentURL
        if changed { comparison.timeline.visits.leave() }
        repositoryStatus.clearDestination()
        history = next
        showDocumentTabs()
        if changed { refreshTabTitles() }
        updateNavigation()
        if let review = entry.review {
            repositoryStatus.cancel()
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
            if comparison.isActive { comparison.toggle(for: entry.url) } else if changed { refreshFileStatuses() }
            restore(entry, in: reader)
        }
        updateDocumentPresentation()
        if changed { documentChanged?(entry.url) }
        relatedPassages.restoreSelection(returning: returning)
        updateReturnTitle()
    }

    private func updateNavigation() {
        guard let root else { return }
        toolbarController.showBrowser()
        gitHub.refresh(root: repositoryRoot)
        // The review actions below lay out the finished toolbar once.
        updatePullToolbar(updatingModes: false)
        let current = documentURL ?? root
        if repositoryStatus.root != repositoryRoot {
            repositoryStatus.cancel()
            setStatuses(nil, root: repositoryRoot, loading: repositoryRoot != nil)
        }
        let visibleRoot = Self.browsingRoot(
            for: current, within: history.current?.browsingRoot ?? treeRoot, project: root,
            snapshotRoot: history.current?.snapshotRoot)
        history.rememberBrowsingRoot(visibleRoot)
        reviewFlow.projectGrant = projectAccessCurrent ? openedProjectRoot : nil
        reviewFlow.navigate(root: repositoryRoot ?? visibleRoot, document: documentURL)
        if visibleRoot != treeRoot {
            reviewSidebar.setRepositoryRoot(visibleRoot)
            treeRoot = visibleRoot
            window?.tabbingIdentifier = "Reader:" + visibleRoot.path
        }
        if let documentURL { reviewSidebar.revealFile(documentURL) }
        refreshTabHistory()
        updateReviewActions()
    }

    var exploreInspectorVisible: Bool {
        exploreActive && !outline.isCollapsed && sidebar.discoveryVisible
    }

    @objc func toggleExploreInspector(_ sender: Any?) {
        guard window?.attachedSheet == nil else { return }
        if exploreInspectorVisible {
            leaveExploreMode()
        } else if exploreActive {
            revealExploration()
        } else {
            enterExploreMode(sender)
        }
        refreshModePicker()
    }

    @objc func resumeExploration(_ sender: Any?) { relatedPassages.resumeWorkspace() }

    func revealExploration() {
        guard sidebar.showsDiscovery else { return }
        outline.isCollapsed = false
        sidebar.revealDiscovery()
    }

    func populateReviewMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        if workspaceDestination != .work {
            addOpenPullCommand(to: menu)
            if canReviewGitHub { addPullActions(to: menu) }
            return
        }
        let reading = writer == nil && !isWelcome
        if reading {
            let modes = menu.addItem(withTitle: guidanceString("Commenting Mode"), action: nil, keyEquivalent: "")
            modes.submenu = makeCommentMenu()
            modes.isEnabled = review?.canEditNotes == true
            menu.addItem(withTitle: guidanceString("Show Notes"), action: #selector(showNotes), keyEquivalent: "")
                .target = self
            if comparison.isActive {
                let item = menu.addItem(
                    withTitle: reviewControlsString("reviewControls.comment"),
                    action: #selector(commentOnChange), keyEquivalent: "m")
                item.keyEquivalentModifierMask = [.command, .option, .shift]
                item.target = self
            }
            review?.appendCommands(to: menu)
            let decision = menu.addItem(
                withTitle: decisionRecordString("Create Decision Record…"),
                action: #selector(createDecisionRecord), keyEquivalent: ""
            )
            decision.target = self
            decision.isHidden = decisionCandidate == nil
        }
        menu.addCommandGroup {
            appendExploreCommands(to: menu)
            if writer != nil && canReviewImpact {
                menu.addItem(
                    withTitle: passageString("impact"), action: #selector(reviewImpact(_:)), keyEquivalent: ""
                ).target = self
            }
            if writer != nil || (documentURL != nil && !reviewFlow.isWaiting) {
                if reading && comparison.isActive {
                    menu.addItem(withTitle: summaryString("menu"), action: #selector(showSummary), keyEquivalent: "")
                        .target = self
                    menu.addItem(
                        withTitle: summaryString("summarize"), action: #selector(summarizeFile), keyEquivalent: ""
                    ).target = self
                }
                menu.addItem(
                    withTitle: assistantString("Ask Assistant…"), action: #selector(askAssistant), keyEquivalent: ""
                ).target = self
            }
        }
        menu.addCommandGroup {
            if knowledgeRoot != nil {
                menu.addItem(withTitle: knowledgeString("check"), action: #selector(checkFolder(_:)), keyEquivalent: "")
                    .target = self
                if integritySession.state.needsReview {
                    menu.addItem(
                        withTitle: integritySession.state.title, action: #selector(reviewSavedChanges(_:)),
                        keyEquivalent: ""
                    )
                    .target = self
                }
            }
            if let pull = activePull, writer == nil, comparison.summaryInput != nil {
                menu.addItem(
                    withTitle: String(format: summaryString("prFiles"), pull.number),
                    action: #selector(showPullReport), keyEquivalent: ""
                ).target = self
            }
            #if !APP_STORE
                if reading && comparison.canCheckTogether {
                    menu.addItem(
                        withTitle: localized("together", table: "Parallel"), action: #selector(checkTogether),
                        keyEquivalent: ""
                    ).target = self
                }
            #endif
        }
        if writer != nil {
            menu.addCommandGroup {
                addOpenPullCommand(to: menu)
                if isInRepository && canReviewGitHub { addPullActions(to: menu) }
            }
        } else if !reviewFlow.isWaiting {
            if isInRepository { menu.addCommandGroup { addHistoryActions(to: menu) } }
            menu.addCommandGroup { addGitHubActions(to: menu) }
        }
    }

    #if !APP_STORE
        @objc private func checkTogether() { comparison.checkTogether() }
    #endif

    @objc private func commentOnChange() { comparison.commentOnChange() }

    private func addHistoryActions(to menu: NSMenu) {
        if comparison.timeline.available {
            menu.addItem(
                withTitle: timelineString("history"), action: #selector(showFileHistory), keyEquivalent: ""
            ).target = self
        }
        if comparison.timeline.canCompareVisit {
            menu.addItem(
                withTitle: timelineString("sinceVisit"), action: #selector(sinceVisit), keyEquivalent: ""
            ).target = self
        }
        if trackedParagraph != nil {
            menu.addItem(
                withTitle: timelineString("passageHistory"), action: #selector(showParagraphHistory),
                keyEquivalent: ""
            ).target = self
        }
        menu.addItem(
            withTitle: guidanceString("Review Changed Files"), action: #selector(reviewChangedFiles),
            keyEquivalent: ""
        ).target = self
    }

    private func addGitHubActions(to menu: NSMenu) {
        addOpenPullCommand(to: menu)
        if canReviewGitHub {
            menu.addItem(
                withTitle: PullRequestWorkspace.Action.comments.title,
                action: #selector(pullComments), keyEquivalent: ""
            ).target = self
            addPullActions(to: menu)
            menu.addItem(
                withTitle: PullRequestWorkspace.Action.create.title,
                action: #selector(createPull), keyEquivalent: ""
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
        guard canAsk, window != nil, let input = comparison.summaryInput, input.id == id,
            input.hasPatch, activeAssistant?.panel.attachedSheet == nil
        else { return }
        if let assistant = activeAssistant, !assistant.canReplaceDraft {
            assistantSession.citations?.reveal()
            return
        }
        askAssistant()
        activeAssistant?.prepareChangeSummary()
    }

    private var canAskAboutSnapshot: Bool {
        guard !comparison.isPreviewingHistory, documentURL != nil else { return false }
        if comparison.isActive { return comparison.summaryInput != nil }
        return readingSource?.unicodeScalars.contains { !$0.properties.isWhitespace } == true
    }

    var canAsk: Bool {
        (writer?.canPerformCommands ?? canAskAboutSnapshot) && !reviewFlow.isWaiting && review?.isComposing != true
            && window?.attachedSheet == nil
    }

    func performShortcut(_ action: ReaderShortcutAction) -> Bool {
        guard let window, window.attachedSheet == nil, documentURL != nil || writer != nil,
            workspaceDestination == .work, activeAssistant?.panel.attachedSheet == nil, review?.isComposing != true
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
            inspectorChanged()
            return true
        case .ask(let question):
            draft = question
        case .summarize:
            draft = assistantString("Summarize the main points, decisions and open questions.")
        }
        guard canAsk else { return false }
        if let citations = assistantSession.citations, citations.revision != comparison.summaryInput?.id {
            return false
        }
        if let assistant = activeAssistant, !assistant.canReplaceDraft {
            // Reopening via a shortcut must not replace the context of an unsent draft.
            assistantSession.citations?.reveal()
        } else {
            // Refresh a changed or cleared selection just like the toolbar does.
            askAssistant()
        }
        return activeAssistant?.prepareDraft(draft) == true
    }

    private func assistantSource(_ scope: ReviewAssistant.Scope) -> String? {
        guard !comparison.isPreviewingHistory else { return nil }
        switch scope {
        case .document:
            guard writer == nil, !comparison.isActive, let url = documentURL,
                let version = FileVersion(url), readingVersion == version
            else { return nil }
            return readingSource
        case .draft:
            guard let writer, !writer.editor.hasMarkedText() else { return nil }
            return writer.editor.string
        case .selection:
            return assistantSession.citations?.selection?.current(in: writer?.visibleText ?? findTarget)
        case .notes:
            guard writer == nil, let documentURL else { return nil }
            return review?.openComments(for: documentURL)
        case .feedback:
            guard let cache = pullCommentsCache, let pull = activePull, cache.pull.matches(pull),
                feedbackSession.matches(repositoryRoot, pull), !cache.items.isEmpty
            else { return nil }
            return AssistantFeedback(cache)?.source
        default: return nil
        }
    }

    // At request, result and review boundaries compare the displayed bytes.
    // An in-place checkout or editor can preserve both size and modification date.
    func matchesSavedReadingSource() -> Bool {
        guard isReadingPassage, let url = documentURL, let source = readingSource,
            let bytes = try? ReaderFileData.read(url, maximumBytes: source.utf8.count)
        else { return false }
        return bytes.elementsEqual(source.utf8)
    }

    /// Visiting a reference while reviewing must not silently offer to edit the
    /// author's working copy. Follow the validated, tab-local return route.
    var visitingReview: Bool {
        if !comparison.isActive && writer == nil && history.current?.reviewingSource == true { return true }
        if let sourceReturn { return sourceReturn.reviewing }
        guard let point = passageReturn, point.reviewing else { return false }
        return point.valid()
    }

    var canDraftPassageComment: Bool { review?.canEditNotes == true }

    @discardableResult
    func composePassageReview(source: String, range: NSRange, previous: Bool, suggestion: String?) -> Bool {
        guard let review, review.canEditNotes, writer == nil, window?.attachedSheet == nil else { return false }
        let surface: ReaderView
        if let input = comparison.summaryInput {
            guard MarkdownDraft.matches(previous ? input.snapshot.old : input.snapshot.new, source: source),
                let pane = comparison.passage(input.id, source: range, earlier: previous, citation: true)
            else { return false }
            surface = pane.0
        } else {
            guard !previous, readingSource?.utf8.elementsEqual(source.utf8) == true else { return false }
            surface = reader
        }
        guard let display = surface.assistantDisplayRange(forSourceRange: range),
            let mapped = surface.sourceRange(for: display),
            NSIntersectionRange(mapped, range).length == range.length
        else { return false }
        closeReviewBrief()
        surface.textView.setSelectedRange(display)
        surface.revealRange(display)
        review.draftComment(in: surface, body: suggestion ?? "", intent: suggestion == nil ? .question : .change)
        return review.isComposing
    }

    @discardableResult
    func draftProjectQuestion(
        _ item: AssistantEvidence, body: String, project: AssistantProject, from origin: ReviewAssistant?,
        onStored: ReviewController.StoredComment? = nil
    ) -> Bool {
        guard project.current, let (url, range) = project.resolve(item),
            let file = project.files.first(where: { $0.url == url }), !file.snapshot,
            ReaderView.isMarkdownFile(url),
            let target = openReadingTab(
                for: url,
                matching: {
                    $0.readingSource?.utf8.elementsEqual(file.bytes) == true
                }),
            target.documentURL == url, target.writer == nil, target.isReadingPassage,
            let surface = target.review, surface.canEditNotes,
            let text = target.readingSource, text.utf8.elementsEqual(file.bytes),
            let span = Range(range, in: text), text[span].utf8.elementsEqual(item.quote.utf8),
            let display = target.reader.assistantDisplayRange(forSourceRange: range),
            let mapped = target.reader.sourceRange(for: display),
            NSIntersectionRange(mapped, range).length == range.length, project.current
        else { return false }
        target.reader.textView.setSelectedRange(display)
        target.reader.revealRange(display)
        if let origin, origin === activeAssistant {
            assistantSession.citations?.rememberReturn(from: target, surface: reader, position: nil)
        } else if exploreActive {
            target.rememberPassageReturn(to: self) {}
        }
        target.window?.makeFirstResponder(target.reader.textView)
        surface.draftComment(in: target.reader, body: body, onStored: onStored)
        return surface.isComposing
    }

    func assistantAction(
        _ scope: ReviewAssistant.Scope, action: AssistantOverview.Action, source: String,
        from origin: ReviewAssistant? = nil
    ) {
        guard let window, window.attachedSheet == nil, let assistant = origin ?? activeAssistant else { return }
        switch action {
        case .history(let item, let question):
            guard scope == .document, Self.sameSource(assistantSource(scope), source),
                let range = Range(item.sourceRange, in: source), source[range].utf8.elementsEqual(item.quote.utf8)
            else { return }
            openTimeline(.init(source: source, range: item.sourceRange, question: question))
        case .compare(let items):
            guard
                let pages = AssistantComparison.pages(
                    items, in: source, scope: scope, document: assistant.sourceURL, project: assistant.project,
                    open: { [weak assistant] item in _ = assistant?.onEvidence?(scope, [item], 0, true) }
                )
            else { return }
            _ = presentEvidence(pages, returningTo: assistantString("Findings"))
        case .editComment(let index):
            let model = assistant.analysis
            guard let link = model.comments[index] else { return }
            let target: ReaderWindow
            if scope == .project {
                guard let project = assistant.project, project.current, let (url, _) = project.resolve(link.passage),
                    let file = project.files.first(where: { $0.url == url }), !file.snapshot,
                    ReviewStore(pinnedDocument: url).url == link.store.url,
                    let tab = openReadingTab(
                        for: url, matching: { $0.readingSource?.utf8.elementsEqual(file.bytes) == true }),
                    tab.documentURL == url, tab.writer == nil, tab.readingSource?.utf8.elementsEqual(file.bytes) == true
                else { return }
                tab.rememberPassageReturn(to: self, assistant: assistant) {}
                target = tab
            } else {
                target = self
            }
            target.review?.editFindingComment(link) { [weak model] in model?.refreshComments() }
        case .comment(let item, let body):
            let model = assistant.analysis
            let revision = model.revision
            let index = model.selection
            let stored: ReviewController.StoredComment = { [weak self, weak model, weak assistant] store, note in
                guard let model, assistant?.analysis === model else { return }
                if let url = self?.documentURL, ReviewStore(pinnedDocument: url).url == store.url,
                    self?.review?.notes.contains(note) == false
                {
                    self?.review?.reload()
                }
                let link = FindingComment(store: store, note: note, passage: item)
                model.recordComment(link, at: index, revision: revision)
            }
            if scope == .project {
                guard let project = assistant.project, project.current,
                    project.source.utf8.elementsEqual(source.utf8),
                    let (url, _) = project.resolve(item)
                else { return }
                if draftProjectQuestion(item, body: body, project: project, from: assistant, onStored: stored) {
                    return
                }
                return ReaderPassageSheet.copyQuestion(
                    body, about: item, name: project.displayName(for: url), in: window)
            }
            if scope == .document, reviewContent != nil, onOpenSourceTab != nil {
                guard let span = Range(item.sourceRange, in: source), source[span].utf8.elementsEqual(item.quote.utf8),
                    let target = openReadingTab(
                        for: assistant.sourceURL,
                        matching: {
                            $0.readingSource?.utf8.elementsEqual(source.utf8) == true
                        }), target.documentURL == assistant.sourceURL,
                    target.assistantSource(.document)?.utf8.elementsEqual(source.utf8) == true,
                    let review = target.review, review.canEditNotes,
                    let display = target.reader.assistantDisplayRange(forSourceRange: item.sourceRange)
                else { return }
                target.reader.textView.setSelectedRange(display)
                target.reader.revealRange(display)
                assistantSession.citations?.rememberReturn(from: target, surface: reader, position: nil)
                review.draftComment(in: target.reader, body: body, onStored: stored)
                return
            }
            guard let surface = assistantSession.citations?.selectComment(item, scope: scope) else { return }
            review?.draftComment(in: surface, body: body, onStored: stored)
        case .replace(let passage, let value):
            ReaderAssistantEdit.propose(
                passage, replacement: value, scope: scope, source: source, assistant: assistant, in: self)
        default: break
        }
    }

    func matchesAssistantEdit(_ scope: ReviewAssistant.Scope, source: String) -> Bool {
        (scope == .document || scope == .draft) && assistantSource(scope)?.utf8.elementsEqual(source.utf8) == true
    }

    func dockDiscovery(_ content: NSView, embedAssistant: ((NSView) -> Void)? = nil) -> Bool {
        guard canDockAssistant, !sidebar.showsDiscovery else { return false }
        let shared = relatedPassages.isPinned || embedAssistant != nil
        inspector.dockDiscovery(content, sharingTabs: shared)
        if let embedAssistant, canAsk, activeAssistant?.isDocked != false {
            presentDocumentAssistant(target: nil)
            if let chat = sidebar.chatView {
                embedAssistant(chat)
                activeAssistant?.setChatVisible(true, focus: false)
            }
        }
        if mode == .read, let range = reader.selectedPassageRange { reader.revealRange(range) }
        return true
    }

    var canExpandExplore: Bool { inspector.canExpandExplore }
    func expandExplore(_ expanded: Bool) { inspector.expandExplore(expanded) }

    func closeDiscovery(restoreCollapse: Bool) {
        inspector.closeDiscovery(restoreCollapse: restoreCollapse)
    }

    private var canDockAssistant: Bool {
        inspector.canDock(in: window, comparing: comparison.isActive)
    }

    /// On entry, let Assistant dock first so we measure the actual page width.
    private func makeRoomForSplit() {
        guard comparison.requestsSplit, !inRequestedSplit else { return }
        inRequestedSplit = true
        split.view.layoutSubtreeIfNeeded()
        guard !comparison.fitsSplit else { return }
        // A restored Outline can take more space than Files, even if a
        // wider Assistant no longer fits. Keep Notes and active chats visible.
        let widerInspector = contents.isCollapsed || sidebar.view.frame.width >= reviewSidebar.view.frame.width
        if followComparison, widerInspector, !outline.isCollapsed,
            !sidebar.showsDiscovery, !sidebar.showsNotes, activeAssistant?.hasExplorationConversation != true
        {
            hiddenForSplit = outline
        } else if !contents.isCollapsed {
            hiddenForSplit = contents
        }
        hiddenForSplit?.isCollapsed = true
    }

    private func syncCompareInspector() {
        // Keep the requested layout through a refresh, including loading.
        if !comparison.isActive || comparison.displayMode == .inline {
            inRequestedSplit = false
            // Leaving Compare restores its own inspector below. Opening the
            // wider chat first can grow a compact window by the whole pane.
            if hiddenForSplit === contents {
                contents.isCollapsed = false
            } else if hiddenForSplit === outline, comparison.isActive, !sidebar.showsChat || canDockAssistant {
                inspector.restore(.init(collapsed: false, tab: inspector.state.tab))
            }
            hiddenForSplit = nil
        }
        defer { makeRoomForSplit() }
        if exploreActive {
            if !comparison.isActive {
                compareInspector = nil
                followComparison = false
            }
            return
        }
        if comparison.isActive {
            guard followComparison, comparison.isReady, writer == nil, activeAssistant == nil,
                activeCommentIntent == nil, canDockAssistant
            else { return }
            openAssistant(automatic: true)
        } else if let prior = compareInspector {
            compareInspector = nil
            followComparison = false
            guard writer == nil, activeCommentIntent == nil, review?.isComposing != true else { return }
            if prior.tab == .chat && !prior.collapsed && canDockAssistant { openAssistant(automatic: true) }
            inspector.restore(prior)
        }
    }

    @objc private func askAssistant() { openAssistant(automatic: false) }

    func openAssistant(automatic: Bool) {
        if sidebar.showsDiscovery { relatedPassages.cancel(restoreCollapse: false) }
        guard canAsk else { return }
        presentDocumentAssistant(target: automatic ? nil : (writer?.visibleText ?? findTarget))
    }

    private func presentDocumentAssistant(target: NSTextView?) {
        assistantSession.open(
            in: self, target: target, readingVersion: readingVersion, pull: activePull != nil,
            configure: configureAssistant
        ) { [weak self] in
            if self?.passageReturn?.valid() == false { self?.passageReturn = nil }
            self?.comparison.resumeDeferredRefresh()
            self?.refreshSummaryButton()
        }
        refreshSummaryButton()
    }

    private func configureAssistant(_ assistant: ReviewAssistant) {
        assistant.services = assistantServices
        // A delayed menu or refresh callback belongs to the originating tab
        // and session, even when the new document contains identical text.
        let current: () -> ReaderWindow? = { [weak self, weak assistant] in
            guard let assistant, self?.activeAssistant === assistant else { return nil }
            return self
        }
        assistant.allowsProjectSuggestions = { current()?.allowsProjectSuggestions == true }
        assistant.relatedRoot = { current()?.relatedDocumentRoot }
        assistant.onRefreshSelection = {
            guard let owner = current(),
                (owner.writer?.visibleText ?? owner.findTarget)?.selectedRange().length ?? 0 > 0
            else { return }
            owner.askAssistant()
        }
        assistant.onRefreshDocument = {
            guard let owner = current(), owner.writer == nil, owner.refreshReadingCopy() else { return }
            if owner.activeAssistant?.hasMountedSummary != true { owner.askAssistant() }
        }
        assistant.currentSource = { current()?.assistantSource($0) }
        if isInRepository && !comparison.isHistorical {
            if writer == nil {
                assistant.feedback = .init(
                    title: { assistantString("PR Comments…") },
                    available: { current()?.canOpenGitHub == true },
                    perform: { current()?.pullComments() })
            }
            let updating = activePull != nil || writer?.reviewPull != nil
            assistant.publish = .init(
                title: {
                    let action: PullPublication = updating ? .update : .create
                    return action.title(saving: current()?.writer?.hasChanges == true)
                },
                available: {
                    guard let owner = current() else { return false }
                    return updating ? owner.canUpdatePullRequest : owner.canCreatePullFromFiles
                },
                perform: { current()?.reviewPullChanges(creating: !updating) })
        }
    }

    func forgetChatDraft(for url: URL) {
        assistantSession.forget(url)
    }

    @objc private func panesDidResize() {
        relatedPassages.panesDidResize()
        toolbarController.updateNavigationLayout()
    }

    func windowDidResize(_ notification: Notification) {
        inspector.windowDidResize()
        panesDidResize()
    }

    /// A citation is a visit, not a document change. Keep the live chat and
    /// its private state in the original tab. Never copy it to a sibling.
    func canVisitPassage(from origin: ReaderWindow) -> Bool {
        guard review?.isComposing != true, !reviewFlow.isWaiting, window?.attachedSheet == nil else { return false }
        if let passageReturn, passageReturn.valid() { return passageReturn.explorer === origin }
        guard let sourceVisit, sourceVisit.point.valid() else { return true }
        return sourceReturn?.explorer === origin
    }

    private struct PassageReturn {
        weak var explorer: ReaderWindow?
        let reviewing: Bool
        let title: String
        let valid: () -> Bool
        let restore: () -> Void
    }

    func rememberPassageReturn(
        to origin: ReaderWindow, assistant: ReviewAssistant? = nil, restore: @escaping () -> Void
    ) {
        if let assistant, assistant.hasMountedSummary, origin.onKeepSourceTab != nil,
            origin.findingsSource == nil, self !== origin,
            origin.documentURL == documentURL, origin.siblingTab(self) != nil, sharesProject(with: origin)
        {
            origin.findingsSource = self
            findingsTab = origin
            refreshSummaryButton()
        }
        let destination = documentURL
        let destinationMode = mode
        let from = origin.documentURL
        let chat = assistant != nil
        let resumable = origin.relatedPassages.folder?.authorized == true
        // The same analysis view can be explicitly closed and opened again.
        // Bind Back to its original mount, never to a later presentation.
        let content = self !== origin ? origin.reviewContent?.superview : nil
        // A folder report can be hidden and resumed. Its investigation identity
        // survives the view, unlike the mount of a closed AI or PR review.
        let reviewVisit = content != nil && !(resumable && origin.exploreActive)
        // The PR report belongs to its pinned input. Its optional chat may
        // refresh independently when the source tab takes focus.
        let reviewRevision = origin.pullReport?.input.id ?? origin.activeAssistant?.analysis.revision
        let visit = reviewVisit || (!chat && self !== origin && (origin.exploreActive || resumable))
        let context = origin.visibleReviewTitle ?? (resumable ? knowledgeString("check") : passageString("related"))
        let title = chat && !reviewVisit ? assistantString("Back to Assistant") : localized("Back") + " · " + context
        let investigation = visit ? origin.relatedPassages.investigationIdentity : nil
        let pinned = investigation != nil
        let point = PassageReturn(
            explorer: chat && !visit ? nil : origin,
            reviewing: origin !== self && origin.reviewDestination.isReview,
            title: title,
            valid: { [weak self, weak origin, weak assistant, weak investigation, weak content] in
                guard let self, let origin, origin.documentURL == from else { return false }
                if visit {
                    guard let host = origin.window, host.tabGroup === window?.tabGroup,
                        host.tabGroup != nil
                    else { return false }
                    if reviewVisit {
                        if chat, let assistant, let content, origin.activeAssistant === assistant,
                            assistant.hasMountedSummary
                        {
                            return (origin.reviewSurface === content || origin.suspendedBrief === content)
                                && origin.canVisitWorkspaceSource
                        }
                        return content != nil && origin.reviewContent?.superview === content
                            && (origin.pullReport?.input.id ?? origin.activeAssistant?.analysis.revision)
                                == reviewRevision
                    }
                    guard origin.exploreActive || (resumable && origin.relatedPassages.hasWorkspace) else {
                        return false
                    }
                    if pinned && investigation == nil { return false }
                    return origin.relatedPassages.investigationIdentity === investigation
                }
                guard documentURL == destination, mode == destinationMode, !comparison.isPreviewingHistory
                else { return false }
                return !chat || (assistant != nil && origin.activeAssistant === assistant)
            },
            restore: { [weak self, weak origin] in
                guard let origin, let host = origin.window else { return }
                if self !== origin {
                    if reviewVisit && chat && origin.workspaceDestination != .work { origin.showWorkspace(.work) }
                    self?.reader.clearAssistantHighlights()
                    host.tabGroup?.selectedWindow = host
                    host.makeKeyAndOrderFront(nil)
                }
                restore()
            })
        if visit {
            let id = UUID()
            history.rememberExploreVisit(id)
            sourceVisit = (id, point)
            passageReturn = nil
        } else {
            passageReturn = point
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

    var canOpenGitHub: Bool {
        guard canReviewGitHub, repositoryRoot != nil, canVisitWorkspaceSource else { return false }
        return writer == nil || onOpenEmptyTab != nil || onOpenReviewTab != nil
    }

    private func updatePullToolbar(updatingModes: Bool = true) {
        toolbarController.refreshWorkspace(updatingModes: updatingModes)
        window?.toolbar?.validateVisibleItems()
    }

    var canVisitWorkspaceSource: Bool {
        writer?.canPerformCommands != false && !pullReplies.writing && !reviewFlow.isWaiting
            && review?.isComposing != true && window?.attachedSheet == nil
    }

    private var canChoosePullRepository: Bool {
        writer == nil && ReaderDistribution.current.supportsExternalTools && repositoryRoot == nil
            && onChoosePullRepository != nil
            && !reviewFlow.isWaiting && review?.isComposing != true && window?.attachedSheet == nil
    }

    @objc func reviewPullRequest() {
        if canChoosePullRepository { onChoosePullRepository?() } else { openPullRequest(.open) }
    }

    @objc func pullComments() { openPullRequest(.comments) }
    private func addOpenPullCommand(to menu: NSMenu) {
        if canReviewGitHub || canChoosePullRepository {
            let open = menu.addItem(
                withTitle: PullRequestWorkspace.Action.open.title,
                action: #selector(reviewPullRequest), keyEquivalent: "p")
            open.keyEquivalentModifierMask = [.command, .shift]
            open.target = self
        }
    }

    private func addPullActions(to menu: NSMenu) {
        if documentURL != nil && (activePull == nil || reviewDestination.pull != nil) {
            menu.addItem(
                withTitle: PullPublication.update.title(saving: writer?.hasChanges == true),
                action: #selector(updatePullRequest), keyEquivalent: ""
            )
            .target = self
        }
        menu.addItem(
            withTitle: PullPublication.create.title(saving: writer?.hasChanges == true),
            action: #selector(createPullFromFiles), keyEquivalent: ""
        )
        .target = self
    }

    var canCreatePullFromFiles: Bool {
        if writer != nil { return canUpdatePullRequest }
        return canOpenGitHub
    }

    var canUpdatePullRequest: Bool {
        guard activePull == nil || reviewDestination.pull != nil else { return false }
        guard canReviewGitHub, isInRepository, !reviewFlow.isWaiting, window?.attachedSheet == nil else { return false }
        if let writer { return writer.canPerformCommands && writer.draft.fileURL == documentURL }
        return canReviewRepository && availableOriginalURL != nil
    }

    @objc func updatePullRequest() { reviewPullChanges(creating: false) }
    @objc func createPullFromFiles() { reviewPullChanges(creating: true) }

    func rememberPullEdit(_ item: PullRequestComment, in pull: GitHubReviewClient.Pull) {
        pullReplies.addressing(item, in: pull)
    }

    func rememberPublishedReplies(_ preview: PullUpdatePreview, head: String) {
        guard repositoryRoot == preview.root else { return }
        pullReplies.didPublish(preview, head: head)
    }

    func refreshUpdatedPull(_ previous: GitHubReviewClient.Pull, in root: URL, head: String) {
        guard activePull?.matches(previous) == true, repositoryRoot == root,
            let repository = previous.base.repo?.name
        else { return }
        Task { [weak self] in
            let client = GitHubReviewClient(root: root)
            guard let origin = try? await client.origin(), origin.lowercased() == repository.lowercased(),
                let target = try? PullRequestTarget(input: String(previous.number), repository: origin),
                let (base, latest) = try? await client.comparePullRequest(target),
                latest.head.sha == head, latest.base.matches(previous.base),
                let self, activePull?.matches(previous) == true, self.repositoryRoot == root,
                canReviewRepository, canLeaveDocument()
            else { return }
            beginPullReview(in: root, target: base, pull: latest)
        }
    }

    @objc private func createPull() { openPullRequest(.create) }

    private var canReviewRepository: Bool {
        writer == nil && !reviewFlow.isWaiting && repositoryRoot != nil && review?.isComposing != true
            && window?.attachedSheet == nil
    }

    func openPullRequest(_ action: PullRequestWorkspace.Action, selected: GitHubReviewClient.Pull? = nil) {
        guard canOpenGitHub, let window, let root = repositoryRoot,
            writer == nil ? canLeaveDocument() : (action == .open || action == .comments)
        else { return }
        let documentURL = self.documentURL
        let begin: (GitComparisonBranch, GitHubReviewClient.Pull, PullRequestComment.Anchor?) -> Void = {
            [weak self] branch, pull, anchor in
            guard let self, self.documentURL == documentURL, repositoryRoot == root else { return }
            beginPullReview(in: root, target: branch, pull: pull, anchor: anchor)
        }
        let cachedComments = action == .comments ? feedbackSession.takeInitialComments(in: root, for: activePull) : nil
        PullRequestWorkspace.present(
            action, on: window, root: root, preferredPull: activePull,
            recovery: { [weak self, weak window] error in
                #if !APP_STORE
                    guard let self, let window, window.isVisible, self.repositoryRoot == root,
                        self.documentURL == documentURL, let issue = PullRequestGuide.Issue(error)
                    else { return }
                    PullRequestGuide.present(issue, on: window) { [weak self] in
                        guard let self, self.repositoryRoot == root, self.documentURL == documentURL else { return }
                        if issue.chooseFolder { self.onChoosePullRepository?() } else { self.reviewPullRequest() }
                    }
                #endif
            }, selectedPull: selected,
            initialComments: cachedComments, writers: writingSessions, replySession: pullReplies,
            commentsUpdated: { [weak self] target, list in
                guard let self, self.repositoryRoot == root, let pull = self.activePull,
                    target.number == pull.number, pull.belongs(to: target.repository)
                else { return }
                self.acceptPullComments(list, for: pull)
            },
            editComment: onEditPullComment,
            showComment: { branch, pull, anchor in
                begin(branch, pull, anchor)
            }, compare: { branch, pull in begin(branch, pull, nil) })
    }

    /// Keep a PR on the verified pair across file navigation, even if HEAD
    /// points elsewhere or the tracking branches move while the reader is open.
    func beginPullReview(
        in root: URL, target: GitComparisonBranch, pull: GitHubReviewClient.Pull,
        anchor: PullRequestComment.Anchor? = nil
    ) {
        guard repositoryRoot == root, target.pinnedCommit == pull.base.sha else { return }
        // Start on the PR's actual destination. The initiating document may
        // be unchanged or unrelated to the requested conversation.
        let canOpenTab = onOpenReviewTab != nil || onOpenEmptyTab != nil
        if writer != nil || (documentURL != nil && activePull?.matches(pull) != true && canOpenTab) {
            guard let tab = openReviewTab(in: root) else { return }
            tab.beginPullReview(in: root, target: target, pull: pull, anchor: anchor)
            return
        }
        initialPullReport = anchor == nil ? pull : nil
        loadPullComments(root: root, pull: pull)
        let source = GitComparisonBranch(
            ref: "refs/pull/\(pull.number)/head", name: pull.head.ref, isRemote: true, pinnedCommit: pull.head.sha)
        startComparison(in: root, baseline: .pair(source: source, target: target), pull: pull, anchor: anchor)
    }

    func acceptPullComments(
        _ list: PullRequestComments?, for pull: GitHubReviewClient.Pull, notice: String? = nil
    ) {
        let prior = reviewDestination
        guard feedbackSession.receive(list, in: repositoryRoot, for: pull, notice: notice) else { return }
        if prior != reviewDestination { refreshReviewActions() }
        if let pullReport { feedbackSession.display(in: pullReport) }
        window?.toolbar?.validateVisibleItems()
    }

    private func refreshReviewActions() {
        if workspaceDestination == .comments { configureCommentSharing() }
        relatedPassages.refreshActions()
        assistantSession.active?.refreshReviewActions()
    }

    var verifyReviewAuthor: (URL, GitHubReviewClient.Pull) async throws -> Void = { root, pull in
        let live = try await GitHubReviewClient(root: root).discover(preferred: pull)
        guard let author = live.pulls.first?.user?.login, author.lowercased() == live.login.lowercased(),
            author.lowercased() == pull.user?.login.lowercased()
        else { throw GitHubReviewError.stale }
    }

    func loadPullComments(root: URL, pull: GitHubReviewClient.Pull) {
        let prior = reviewDestination
        feedbackSession.load(root: root, pull: pull) { [weak self] list, failure in
            self?.acceptPullComments(list, for: pull, notice: failure)
        }
        if prior != reviewDestination { refreshReviewActions() }
        if let pullReport { feedbackSession.display(in: pullReport) }
    }

    @objc private func showPullReport() {
        if let id = comparison.summaryInput?.id { presentPullReport(id) }
    }

    func presentPullReport(_ id: UUID, in comments: CommentWorkspace? = nil) {
        guard let pull = activePull, let input = comparison.summaryInput, input.id == id,
            sidebar.summary.input?.id == id, writer == nil, !reviewFlow.isWaiting,
            review?.isComposing != true, window?.attachedSheet == nil
        else { return }
        guard !pullReplies.writing else { return }
        if let list = pullCommentsCache, list.matchesDestination(pull), pullReplies.hasPrivateDrafts(for: list),
            let root = repositoryRoot
        {
            loadPullComments(root: root, pull: pull)
        }
        let report = PullReviewReport(pull: pull, input: input, session: pullReplies)
        feedbackSession.display(in: report)
        #if !APP_STORE
            if comments == nil, let root = repositoryRoot {
                let grant = projectAccessCurrent ? openedProjectRoot : nil
                if mergeReview?.pull.matches(pull) != true
                    || mergeReview?.matchesScope(root: root, grant: grant) != true
                    || mergeReview?.pull.state != pull.state
                {
                    mergeReview?.cancel()
                    let review = MergeReview(
                        pull: pull, root: root, grant: grant)
                    mergeReview = review
                    review.valid = { [weak self, weak review] in
                        guard let self, let review, mergeReview === review else { return false }
                        return activePull?.matches(pull) == true && activePull?.state == pull.state
                            && repositoryRoot == root
                            && review.matchesScope(root: root, grant: projectAccessCurrent ? openedProjectRoot : nil)
                    }
                    review.inspect = { [weak self, weak review] pages in
                        guard let self, let review, pullReport?.merge === review, review.canDecide else { return }
                        _ = presentEvidence(pages, returningTo: mergeText("decision"))
                    }
                    review.reopen = { [weak self] in
                        guard let self, activePull?.matches(pull) == true, canReviewRepository else { return }
                        openPullRequest(.open)
                    }
                }
                // Restore private responses only after the current account has
                // been verified, including when returning from another file.
                mergeReview?.start()
                report.merge = mergeReview
            }
        #endif
        let current = { [weak self, weak report] () -> ReaderWindow? in
            guard let self, let report, self.pullReport === report, self.activePull?.matches(pull) == true,
                self.comparison.summaryInput?.id == id, self.canReviewRepository
            else { return nil }
            return self
        }
        let host = InspectorHost(
            rootView: PullReviewReportView(
                report: report, summary: sidebar.summary,
                openFile: { url in
                    guard let owner = current() else { return }
                    if owner.visitFromReview(url, fromSidebar: true) { return }
                    owner.closeReviewBrief()
                    if url != owner.documentURL { owner.sidebar.summary.onOpenChange?(id, url) }
                },
                comments: {
                    guard let owner = current() else { return }
                    owner.showWorkspace(.comments)
                    owner.commentsWorkspace.showDiscussion(true)
                },
                inspect: { comment in
                    guard let owner = current() else { return }
                    guard let anchor = comment.location(on: pull) else { return owner.pullComments() }
                    if let file = owner.changedFiles.values.first(where: {
                        $0.path.utf8.elementsEqual(anchor.path.utf8)
                    }),
                        owner.visitFromReview(file.url, fromSidebar: true, comment: anchor)
                    {
                        return
                    }
                    owner.closeReviewBrief()
                    owner.followPullComment(anchor)
                },
                analyze: canAsk && input.hasPatch
                    ? {
                        guard let owner = current() else { return }
                        owner.closeReviewBrief()
                        owner.summarizeChanges(id)
                    } : nil,
                reply: { [weak report] item, body in
                    guard let report else { return }
                    current()?.updateDiscussion(item, reply: body, report: report)
                },
                reviewDecision: { [weak report] reply in
                    guard let report else { return }
                    current()?.reviewTeamDecision(reply, in: report)
                },
                refresh: { [weak report] in
                    guard let owner = current(), let report, !report.busy, let root = owner.repositoryRoot else {
                        return
                    }
                    report.refreshing = true
                    report.notice = nil
                    #if !APP_STORE
                        if report.merge?.receipt == nil { report.merge?.start() }
                    #endif
                    owner.loadPullComments(root: root, pull: pull)
                },
                changeResolution: { [weak report] item in
                    guard let report else { return }
                    current()?.updateDiscussion(item, reply: nil, report: report)
                },
                close: { current()?.showWorkspace(.work) }, commentsOnly: comments != nil,
                askAssistant: { [weak report] messages in
                    current()?.discussFeedback(report) { AssistantFeedback($0, including: messages)?.source }
                },
                editComment: { edit in current()?.onEditPullComment?(edit) },
                askConversation: { [weak report] messages in
                    current()?.discussFeedback(report) { PullConversation.context(for: messages, in: $0) }
                },
                updatePull: {
                    guard let owner = current(), owner.reviewDestination.pull?.matches(pull) == true else { return }
                    owner.updatePullRequest()
                }))
        host.sizingOptions = []
        host.identifier = NSUserInterfaceItemIdentifier("PullReviewReport")
        if let comments {
            pullReport = report
            comments.setPullView(host, for: pull)
            return
        }
        presentReviewBrief(
            host, title: String(format: summaryString("prFiles"), pull.number), destination: .reviews
        ) { [weak self] in self?.pullReport = nil }
        pullReport = report
        if canDockAssistant {
            openAssistant(automatic: true)
            activeAssistant?.showReviewChat()
        }
    }

    private func discussFeedback(
        _ report: PullReviewReport?, source: @escaping (PullRequestComments) -> String?
    ) {
        guard let report, let feedback = report.feedback, let text = source(feedback) else { return }
        openAssistant(automatic: true)
        guard let chat = activeAssistant, chat.canReplaceDraft else {
            report.notice = decisionString("busy")
            return
        }
        let pull = feedback.pull
        closeReviewBrief()
        chat.discussFeedback(text) { [weak self] in
            guard let latest = self?.pullCommentsCache, latest.pull.matches(pull),
                self?.activePull?.matches(pull) == true
            else { return false }
            return source(latest) == text
        }
    }

    private func startComparison(
        in root: URL, baseline: GitComparisonBaseline, pull: GitHubReviewClient.Pull? = nil,
        anchor: PullRequestComment.Anchor? = nil
    ) {
        repositoryStatus.cancel()
        repositoryStatus.clearDestination()
        if let documentURL {
            pullContext = pull.map { (root, baseline, $0) }
            if comparison.isActive {
                comparison.refresh(for: documentURL, baseline: baseline, root: root)
            } else {
                comparison.toggle(for: documentURL, baseline: baseline, root: root)
            }
            beginFileReview()
            repositoryStatus.deferReview(at: documentURL, comment: anchor)
            return
        }

        // Folder windows can open a PR at a changed file even when it was deleted.
        setStatuses(nil, root: root, loading: true)
        repositoryStatus.firstChange(in: root, baseline: baseline, pull: pull, path: anchor?.path) {
            [weak self] result in
            guard let self else { return }
            guard documentURL == nil, repositoryRoot == root, let window else { return }
            guard writer == nil, window.attachedSheet == nil else {
                initialPullReport = nil
                refreshFileStatuses()
                return
            }
            let file: GitChange
            switch result {
            case .file(let change): file = change
            case .noMarkdown, .unavailable:
                refreshFileStatuses()
                let alert = NSAlert()
                if case .unavailable = result {
                    alert.messageText = localized("comparison.unavailable")
                } else {
                    alert.messageText = guidanceString("No Markdown changes")
                }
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
            repositoryStatus.deferReview(at: file.url, comment: anchor)
        }
    }

    private func followPullComment(_ anchor: PullRequestComment.Anchor) {
        // Only navigate to paths present in the pinned local changed-file tree.
        if let pull = activePull,
            let file = changedFiles.values.first(where: { $0.path.utf8.elementsEqual(anchor.path.utf8) })
        {
            if documentURL?.path != file.url.path {
                if onOpenEmptyTab != nil {
                    if let target = comparisonTab(for: file, comment: anchor) {
                        target.recordFileVisit(from: self)
                        return
                    }
                } else {
                    openSidebarFile(file.url)
                }
                if documentURL?.path == file.url.path && comparison.isLoading {
                    repositoryStatus.deferReview(at: file.url, comment: anchor)
                    return
                }
            }
            if comparison.revealPullComment(
                path: anchor.path, line: anchor.line, startLine: anchor.startLine,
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
        guard writer == nil, !reviewFlow.isWaiting, activeAssistant == nil, review?.isComposing != true,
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
        if let writer {
            if let preview = writer.presentation, let active = (window as? ReaderHostWindow)?.lastFocusedReader,
                active.isDescendant(of: preview.view), !active.isHiddenOrHasHiddenAncestor
            {
                return active.textView
            }
            return writer.visibleText
        }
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
        guard reviewContent == nil, workspaceDestination == .work, writer?.canPerformCommands != false else { return }
        if let writer, writer.mode == .edit { return writer.findInDocument(sender) }
        guard let action = NSTextFinder.Action(rawValue: sender.tag), action != .showReplaceInterface else { return }
        find.perform(action)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard window?.attachedSheet == nil, NSApp.keyWindow == nil || NSApp.keyWindow === window else { return false }
        if item.action == #selector(navigateWorkspace(_:)) {
            guard let raw = item.representedObject as? String,
                let destination = ReaderWorkspaceDestination(rawValue: raw)
            else { return false }
            item.state = workspaceDestination == destination ? .on : .off
            return !isWelcome && canVisitWorkspaceSource && (destination != .reviews || workspaceReviewsAvailable)
        }
        if workspaceDestination != .work {
            switch item.action {
            case #selector(goBack(_:)): return canVisitWorkspaceSource
            case #selector(newWindowForTab(_:)), #selector(toggleSidebar(_:)), #selector(toggleOutline(_:)),
                #selector(createPullFromFiles), #selector(updatePullRequest), #selector(reviewPullRequest),
                #selector(pullComments):
                break
            default: return false
            }
        }
        switch item.action {
        case #selector(newWindowForTab(_:)): return onOpenEmptyTab != nil && root != nil
        case #selector(editMarkdown(_:)):
            item.title = mode == .edit ? guidanceString("Read") : writingString("edit")
            return writer != nil || canEditMarkdown
        case #selector(commentOnChange): return comparison.commentTitle() != nil
        case #selector(createDecisionRecord): return decisionCandidate != nil
        case #selector(showSummary): return comparison.summaryInput != nil && review?.isComposing != true
        case #selector(summarizeFile): return canAsk && comparison.summaryInput?.hasPatch == true
        #if !APP_STORE
            case #selector(checkTogether): return comparison.canCheckTogether
        #endif
        case #selector(showRelatedPassages(_:)): return canShowRelatedPassages
        case #selector(checkFolder(_:)): return knowledgeRoot != nil
        case #selector(reviewImpact(_:)): return canReviewImpact
        case #selector(sinceVisit): return comparison.timeline.canCompareVisit && canReviewRepository
        case #selector(showFileHistory):
            return comparison.timeline.available && canReviewRepository && activeAssistant?.canReplaceDraft != false
        case #selector(showParagraphHistory):
            return trackedParagraph != nil && canReviewRepository && activeAssistant?.canReplaceDraft != false
        case #selector(askAssistant): return canAsk
        case #selector(reviewChangedFiles): return documentURL != nil && canReviewRepository
        case #selector(reviewPullRequest): return canOpenGitHub || canChoosePullRepository
        case #selector(updatePullRequest):
            item.title = PullPublication.update.title(saving: writer?.hasChanges == true)
            return canUpdatePullRequest
        case #selector(createPullFromFiles):
            item.title = PullPublication.create.title(saving: writer?.hasChanges == true)
            return canCreatePullFromFiles
        case #selector(createPull): return writer == nil && canOpenGitHub
        case #selector(pullComments): return canOpenGitHub
        case #selector(showNotes): return documentURL != nil && review?.isComposing != true
        case #selector(findInFolder(_:)): return knowledgeRoot != nil
        case #selector(findInDocument(_:)):
            return reviewContent == nil && writer?.canPerformCommands != false
                && findTarget?.allowsFindAction(item) == true
        case #selector(renameDocument(_:)), #selector(trashDocument(_:)): return movableDocument != nil
        case #selector(proposeDocument(_:)): return proposalDocument != nil
        case #selector(goBack(_:)):
            return showsReviewDetail
                || (canTraverseHistory
                    && (passageReturn?.valid() == true || sourceReturn != nil || hasEarlierDestination))
        case #selector(goForward(_:)):
            return canTraverseHistory && hasLaterDestination
        case #selector(printMarkdown(_:)): return canPrint
        case #selector(showInFinder(_:)): return availableOriginalURL != nil
        case #selector(toggleChanges(_:)):
            item.title = localized(mode == .compare ? "toolbar.hideChanges" : "toolbar.compare")
            item.state = mode == .compare ? .on : .off
            return canCompareDocument
        case #selector(refreshChanges(_:)): return writer == nil && treeRoot != nil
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
            return documentURL != nil || writer != nil
        case #selector(showDocumentProperties(_:)):
            if let writer {
                guard writer.canPerformCommands else { return false }
                switch writer.mode {
                case .read: return writer.draftSurface?.propertiesButton?.isHidden == false
                case .edit: return writer.editor.style.header.length > 0
                case .compare: return false
                }
            }
            return properties.hasProperties
        default: return true
        }
    }

    @objc func showDocumentProperties(_ sender: Any?) {
        if let writer {
            guard writer.canPerformCommands else { return }
            switch writer.mode {
            case .read: writer.draftSurface?.propertiesButton?.performClick(sender)
            case .edit: writer.editor.toggleProperties(sender)
            case .compare: break
            }
        } else {
            properties.toggle()
        }
    }

    override func newWindowForTab(_ sender: Any?) {
        guard root != nil, window?.attachedSheet == nil else { return }
        _ = onOpenEmptyTab?()
    }

    @objc func showInFinder(_ sender: Any?) {
        guard window?.attachedSheet == nil, let url = availableOriginalURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private var canPrint: Bool {
        if let writer { return writer.mode == .read && writer.draftSurface != nil }
        return comparison.isActive ? comparison.canPrint : readingSource != nil
    }

    @objc func printMarkdown(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, canPrint,
            let operation = writer != nil
                ? writer?.draftSurface?.printOperation()
                : (comparison.isReady ? comparison.printOperation() : comparison.focusedReader.printOperation())
        else { return }
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    func setTextSize(_ size: ReaderTextSize) {
        reader.textSize = size
        comparison.setTextSize(size)
    }

    private var sidebarTitle: String { toolbarController.sidebarTitle }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.itemIdentifier == ReaderToolbar.sidebarID, item.label != sidebarTitle {
            item.label = sidebarTitle
            item.toolTip = sidebarTitle
            item.image?.accessibilityDescription = sidebarTitle
        }
        return window?.attachedSheet == nil
    }

    @objc func toggleSidebar(_ sender: Any?) {
        guard window?.attachedSheet == nil else { return }
        if hiddenForSplit === contents { hiddenForSplit = nil }
        split.toggleSidebar(sender)
        repositoryStatus.clearReview()
        window?.toolbar?.validateVisibleItems()
    }
    @objc func toggleOutline(_ sender: Any?) { split.toggleInspector(sender) }

    private func previewDiagram(_ url: URL) {
        let file = url.standardizedFileURL
        guard let window, window.attachedSheet == nil, let root = treeRoot,
            file.isFileURL, ReaderMedia.isMermaidFile(file),
            file.isWithin(root), file.pathComponents.count > root.pathComponents.count
        else { return }
        diagramPreview?.cancel()
        diagramPreview = Task { [weak self, weak window] in
            let read = Task.detached(priority: .userInitiated) { try ReaderFileData.text(file) }
            let result = await withTaskCancellationHandler(
                operation: { await read.result }, onCancel: { read.cancel() })
            guard !Task.isCancelled, let self, let window, treeRoot == root, window.attachedSheet == nil else { return }
            do {
                let media = try ReaderMedia.mermaid(
                    result.get(), filename: file.lastPathComponent, appearance: window.effectiveAppearance)
                present(media)
            } catch {
                ProblemReporter.shared.present(error, during: .opening, in: window)
            }
        }
    }

    private func present(_ media: ReaderMedia, fullScreen: Bool = false) {
        let controller = MediaWindow(media, closeAfterFullScreen: fullScreen)
        if let warning = media.diagramWarning { controller.window?.subtitle = warning }
        let key = ObjectIdentifier(controller)
        controller.didClose = { [weak self] in self?.mediaWindows.removeValue(forKey: key) }
        mediaWindows[key] = controller
        controller.showWindow(nil)
        if fullScreen { controller.window?.toggleFullScreen(nil) }
    }

    func canLeaveDocument() -> Bool { writer == nil && review?.canLeaveDocument() != false }

    override func showWindow(_ sender: Any?) {
        if let window, let group = window.tabGroup, group.selectedWindow !== window {
            group.selectedWindow = window
        }
        super.showWindow(sender)
        if tabTitles?.group !== window?.tabGroup { refreshTabTitles() }
        if !hasDocumentTab { outline.isCollapsed = true }
        showDocumentTabs()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let closingTab = (sender as? ReaderHostWindow)?.closingWindow != true
        let prepare = { [weak self] in
            if closingTab { self?.keepFolderAfterLastTab() }
        }
        let allowed = writer?.windowShouldClose(sender, afterConfirmation: prepare) ?? canLeaveDocument()
        if allowed { prepare() }
        return allowed
    }

    func windowWillClose(_ notification: Notification) {
        closeReviewBrief()
        sourceVisit = nil
        passageReturn = nil
        relatedPassages.discardWorkspace()
        comparison.stop()
        writer?.detach()
        writer = nil
        onEditMarkdown = nil
        onEditPullComment = nil
        onFileAction = nil
        sidebar.summary.overview.reset()
        review?.dismissComposer()
        assistantSession.close()
        feedbackSession.reset()
        activity.cancel()
        reviewFlow.close()
        repositoryStatus.cancel()
        diagramPreview?.cancel()
        // Release the document while TextKit can still reach its layout delegates.
        reader.unloadDocument()
        for controller in Array(mediaWindows.values) { controller.close() }
        didClose?()
    }

    func folderAccessChanged() {
        relatedPassages.discardWorkspace()
        reviewSidebar.refreshFiles()
        if writer == nil && ReaderDistribution.current == .appStore && review?.isComposing != true
            && window?.attachedSheet == nil
        {
            // A folder selected after a single file can unlock adjacent images and links.
            if documentURL != nil { _ = refreshReadingCopy(reloadResources: true) }
        }
    }

    func refreshIfChanged() {
        guard let documentURL, writer == nil, window?.attachedSheet == nil, review?.isComposing != true,
            !reviewFlow.isWaiting, !comparison.isActive, activeAssistant?.canReplaceDraft != false,
            FileVersion(documentURL) != readingVersion
        else { return }
        refreshReadingCopy()
    }

    func windowDidEndSheet(_ notification: Notification) {
        // AppKit still reports the closing sheet during this notification.
        // Re-enable document controls only once that sheet has detached.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if pendingBranchRefresh != nil || pendingSaveRefresh != nil { refreshSavedDocument() }
            comparison.resumeDeferredRefresh()
            updateReviewActions()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        activeAssistant?.cancelDeferredCommand()
        activity.cancel()
        relatedPassages.cancelSelectionExplanation()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        forgetRepository()
        if tabTitles?.group !== window?.tabGroup { refreshTabTitles() }
        showDocumentTabs()
        refreshTabHistory()
        relatedPassages.resumeSourcePopover()
        if review?.refreshSessionComments() == true { refreshWritingNotes() }
        writer?.guidance?.revalidateSavedFiles()
        relatedPassages.folder?.refresh(delayed: true)
        if reviewContent != nil || activeAssistant?.analysis.isAnalysis == true {
            activeAssistant?.revalidateSources()
        }
        reviewSidebar.relistFiles()
        if passageReturn?.valid() == false { passageReturn = nil }
        if sourceVisit != nil { updateReturnTitle() }
        defer { refreshSummaryButton() }
        comparison.timeline.recordVisit()
        gitHub.refresh(root: repositoryRoot, force: true)
        refreshSavedDocument()
        guard writer == nil else { return }
        if review?.isComposing != true {
            if window?.attachedSheet == nil { reviewFlow.inspect(returning: true) }
            refreshIfChanged()
            updateReviewActions()
        } else if !comparison.isActive {
            return
        }
        // Dismissing a PR sheet makes this window key while its first file is still loading.
        // An automatic working-copy refresh would cancel the user's comparison request.
        if comparison.isActive {
            // A new revision retires the Assistant's conversation about the old one.
            comparison.refreshIfSourceChanged { [weak self] in
                guard let self else { return false }
                return activeAssistant == nil && review?.isComposing != true && window?.attachedSheet == nil
                    && !reviewFlow.isWaiting
            }
        } else if !repositoryStatus.scanning || repositoryStatus.root != repositoryRoot {
            refreshFileStatuses()
        }
    }
}

extension ReaderWindow {
    var activeCommentIntent: ReviewIntent? { review?.guidedIntent }

    private func configureCommentModes(_ controller: ReviewController) {
        controller.onStateChange = { [weak self] in
            self?.updateGuidance()
            self?.comparison.resumeDeferredRefresh()
            if self?.pendingSaveRefresh != nil || self?.pendingBranchRefresh != nil {
                DispatchQueue.main.async { self?.refreshSavedDocument() }
            }
        }
        reviewSidebar.locations.openDocument = { [weak self] in self?.onOpenDocument?() }
        reviewSidebar.locations.openFolder = { [weak self] in self?.onOpenFolder?() }
        reviewSidebar.locations.browse = { [weak self] url in self?.onBrowseFolder?(url) }
        reviewSidebar.onScopeChange = { [weak self] in
            self?.repositoryStatus.clearReview()
            self?.updateGuidance()
        }
        reviewSidebar.onNotesUpdate = { [weak sidebar] count, changed in
            sidebar?.updateNotes(count: count, changed: changed)
        }
        reviewSidebar.onShowNotes = { [weak self] in self?.revealNotes() }
        sidebar.onNotesVisibility = { [weak self] visible in
            guard let self else { return }
            reviewSidebar.setNotesVisible(visible && !outline.isCollapsed && writer == nil)
            updateGuidance()
        }
        sidebar.onNavigationChange = { [weak self] in self?.inspectorChanged() }
        sidebar.attachNotes(reviewSidebar.notesView)
        inspector.onFilesTransition = { [weak self] in self?.relatedPassages.panesDidResize() }
        // AppKit can deliver this from a nested layout or sheet callback.
        // Read the settled state after the current transition finishes.
        inspectorObservation = outline.observe(\.isCollapsed) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let visible = !self.outline.isCollapsed
                if !visible && self.sidebar.showsDiscovery { self.relatedPassages.cancel(restoreCollapse: false) }
                self.reviewSidebar.setNotesVisible(visible && self.sidebar.showsNotes && self.writer == nil)
                if self.sidebar.showsChat && !self.sidebar.showsDiscovery {
                    self.activeAssistant?.setChatVisible(visible, focus: false)
                }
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

    private func inspectorChanged() {
        if comparison.isActive { followComparison = sidebar.showsChat }
        previousInspector = nil
        if agentReturn != nil { agentReturn?.inspector = inspector.state }
        inspector.navigationChanged()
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

    func chooseCommentMode(_ intent: ReviewIntent?) {
        guard let review, canLeaveDocument(), intent == nil || review.canEditNotes else { return }
        let start = activeCommentIntent == nil && intent != nil ? review.pendingSelectionComment : nil
        agentReturn = nil
        if intent != nil {
            if activeCommentIntent == nil { previousInspector = inspector.state }
            revealNotes()
        } else {
            if let previousInspector { inspector.restore(previousInspector) }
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
            repositoryStatus.clearDestination()
            agentReturn = (activeCommentIntent, inspector.state)
            revealNotes()
            review?.guidedIntent = .change
        } else if let saved = agentReturn {
            agentReturn = nil
            inspector.restore(saved.inspector)
            review?.guidedIntent = saved.intent
        }
        updateGuidance()
        if !waiting { comparison.resumeDeferredRefresh() }
    }

    @objc private func reviewChangedFiles() {
        guard !reviewFlow.isWaiting, let documentURL, isInRepository, canLeaveDocument() else { return }
        beginFileReview()
        if comparison.isLoading || repositoryStatus.isBusy {
            repositoryStatus.deferReview(at: documentURL)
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
        repositoryStatus.clearSelection()
        contents.isCollapsed = false
        reviewSidebar.showChangedFiles()
        outline.isCollapsed = false
        if initialPullReport == nil { sidebar.showSummary() }
        prefersReading = false
        review?.guidedIntent = nil
    }

    private func updateGuidance() {
        guard let review else { return }
        let suspended = review.isComposing || reviewFlow.isWaiting
        if documentCommandsSuspended != suspended {
            documentCommandsSuspended = suspended
            refreshModePicker()
            refreshTabHistory()
        }
        reviewSidebar.repositoryNavigation.isEnabled = writer == nil && !suspended
        let intent = review.guidedIntent
        let enabled = !review.isComposing && window?.attachedSheet == nil
        if sidebar.summary.available != enabled { sidebar.summary.available = enabled }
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
            if repositoryStatus.isLoading || comparison.isLoading {
                hint = localized("comparison.loading")
            } else if repositoryStatus.phase == .unavailable {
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

extension ReaderWindow {
    private func updateDiscussion(_ item: PullRequestComment, reply: String?, report: PullReviewReport) {
        guard let root = repositoryRoot, let list = report.feedback, report.acceptsChanges, !report.busy,
            pullReplies.beginWrite()
        else { return }
        report.sending = reply != nil
        report.resolving = reply == nil
        report.notice = nil
        let drafts = report.drafts
        Task { [weak self] in
            defer {
                self?.pullReplies.endWrite()
                report.sending = false
                report.resolving = false
            }
            guard self?.pullReport === report, self?.repositoryRoot == root else { return }
            do {
                let result = try await GitHubReviewClient(root: root).updateDiscussion(item, in: list, reply: reply)
                if let reply { drafts.sent(reply, to: item) }
                guard let self, self.repositoryRoot == root, self.activePull?.matches(list.pull) == true else { return }
                self.acceptPullComments(result.feedback, for: list.pull, notice: result.message)
            } catch {
                if let reply, error as? GitHubReviewError == .uncertain {
                    drafts.awaitingConfirmation(reply, to: item, in: list)
                }
                let message =
                    PullThreadUpdate.failure(error, reply: reply)
                    ?? (error as? GitHubReviewError)?.message ?? decisionString("uncertain")
                if [GitHubReviewError.uncertain, .stale].contains(error as? GitHubReviewError),
                    let self, self.repositoryRoot == root, self.activePull?.matches(list.pull) == true
                {
                    self.acceptPullComments(nil, for: list.pull, notice: message)
                } else {
                    report.notice = message
                }
            }
        }
    }

    private func reviewTeamDecision(_ item: PullRequestComment, in report: PullReviewReport) {
        guard let root = repositoryRoot, let window, let list = report.feedback, report.canUse(item),
            let id = item.inReplyTo, let discussion = PullDiscussion(list, root: id),
            let reply = discussion.replies.first(where: { $0.id == item.id }), decisionReview == nil
        else { return }
        if activeAssistant == nil { openAssistant(automatic: false) }
        guard let chat = activeAssistant, let destination = chat.decisionDestination else {
            report.notice = decisionString("busy")
            return
        }
        let pull = list.pull
        let input = report.input
        let related = relatedDocumentRoot
        let current = { [weak self, weak chat] in
            guard let self, let chat else { return false }
            return self.repositoryRoot == root && self.activePull?.matches(pull) == true
                && self.activeAssistant === chat
                && self.comparison.summaryInput?.id == input.id && self.relatedDocumentRoot == related
        }
        let sheet = PullDecisionReview(
            discussion: discussion, reply: reply, root: root, relatedRoot: related,
            snapshot: input.snapshot, destination: destination, writers: writingSessions, current: current)
        report.notice = nil
        decisionReview = sheet
        sheet.present(on: window) { [weak self, weak chat, weak report] result in
            self?.decisionReview = nil
            guard let self, let report, let chat, let (answer, project, check) = result, current(),
                self.pullReport === report
            else { return }
            guard chat.decisionDestination == destination else {
                report.notice = decisionString("busy")
                return
            }
            self.rememberPullEdit(reply, in: pull)
            self.closeReviewBrief()
            chat.proposeDecision(question: discussion.question.body, answer: answer, project: project, check: check)
        }
    }
}

extension NSMenu {
    /// Conditional commands can all be absent. Add a divider only between visible groups.
    fileprivate func addCommandGroup(_ populate: () -> Void) {
        let start = numberOfItems
        populate()
        guard start > 0, numberOfItems > start,
            items[start...].contains(where: { !$0.isHidden }),
            items[..<start].last(where: { !$0.isHidden })?.isSeparatorItem == false
        else { return }
        insertItem(.separator(), at: start)
    }
}

extension PassagePosition {
    /// Lines inserted above a passage must not move it. A passage that was
    /// itself rewritten has no counterpart to scroll to.
    fileprivate func following(_ before: String, to current: String) -> Self? {
        let edits = SnapshotEdit.markdown(before: before, current: current)
        var position = map { range in
            var shift = 0
            for edit in edits {
                if NSIntersectionRange(edit.before, range).length > 0 { return nil }
                if edit.before.upperBound <= range.location { shift += edit.current.length - edit.before.length }
            }
            return NSRange(location: range.location + shift, length: range.length)
        }
        position.selection = nil
        return position.anchor == nil ? nil : position
    }
}
