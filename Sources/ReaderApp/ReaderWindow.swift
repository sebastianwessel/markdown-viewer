import AppKit
import ReaderRendering
import SwiftUI

@MainActor
final class ReaderWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, NSToolbarItemValidation {
    private static let sidebarID = NSToolbarItem.Identifier("filesSidebar")
    private static let pullID = NSToolbarItem.Identifier("openPullRequest")
    private static let commentID = NSToolbarItem.Identifier("addComment")
    private static let pathID = NSToolbarItem.Identifier("documentPath")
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
    private enum Mode: Int { case read, edit, compare }
    private var mode: Mode { writer != nil ? .edit : (comparison.isActive ? .compare : .read) }
    private lazy var readingToolbar = makeToolbar("DocumentationReader")
    private lazy var projectToolbar = makeToolbar("DocumentationProject")
    private var browsingToolbar: NSToolbar { documentURL == nil ? projectToolbar : readingToolbar }
    private var changesItem: NSToolbarItemGroup? {
        window?.toolbar?.items.first { $0.itemIdentifier == Self.compareID } as? NSToolbarItemGroup
    }
    private(set) var writer: WritingWindow?
    private var compareInspector: InspectorState?
    private var followComparison = false
    private var readingInspector: InspectorState?
    var writingChanged: (() -> Void)?
    private(set) var changedFiles: [String: GitChange] = [:]
    private var statusRequest: Task<Void, Never>?
    private var statusRevision = 0
    private var statusRoot: URL?
    private var statusBaseline: GitComparisonBaseline = .workingTree
    private var loadingStatuses = false
    private var pendingSidebarSelection: URL?
    private(set) var readingSource: String?
    lazy var relatedPassages = RelatedPassageController(owner: self)
    var isReadingPassage: Bool {
        !comparison.isActive && !comparison.isPreviewingHistory && !comparison.isLoading
    }
    private var readingVersion: FileVersion?

    private typealias FileVersion = WorkspaceFile.Version

    private var chat: (assistant: ReviewAssistant, revision: UUID?, selection: String?, version: FileVersion?)?
    private var chatDrafts: [(url: URL, version: FileVersion, revisions: String?, question: String)] = []
    var activeAssistant: ReviewAssistant? { chat?.assistant }
    private weak var chatSelectionReader: ReaderView?
    private var chatSelectionRange = NSRange()
    private var inspectorWasCollapsed: Bool?
    private var navigationWidth: CGFloat?
    private var chatWidth: CGFloat?
    private var suggestedChatLayout: (window: CGFloat, inspector: CGFloat)?
    private var inspectorObservation: NSKeyValueObservation?
    private let navigator: ReaderNavigationToolbar
    // Each AppKit toolbar owns its view. Sharing the path view would detach
    // it from the reader the first time this tab enters editing.
    private var editingNavigator: ReaderNavigationToolbar?
    private weak var welcome: NSView?
    private let reviewSidebar: ReviewSidebar
    private let contents: NSSplitViewItem
    private let outline: NSSplitViewItem
    private var review: ReviewController?
    private let reviewFlow = ReaderReviewFlow()
    private let gitHub = GitHubAvailability()
    var gitHubOrigin: String? { gitHub.repository(in: repositoryRoot) }
    var canReviewGitHub: Bool { gitHubOrigin != nil }
    private var prefersReading = false
    private enum InspectorTab { case outline, notes, chat }
    private struct InspectorState {
        let collapsed: Bool
        let tab: InspectorTab
    }
    private var previousInspector: InspectorState?
    private var agentReturn: (intent: ReviewIntent?, inspector: InspectorState)?
    private var reviewingFiles = false
    private var pullContext: (root: URL, baseline: GitComparisonBaseline, pull: GitHubReviewClient.Pull)?
    private var pullCommentsRequest: Task<Void, Never>?
    private var pullCommentsCache: PullRequestComments?
    private var pullCommentsRoot: URL?
    private var pullCommentsIdentity: GitHubReviewClient.Pull?
    private var pullCommentsUsed = false
    private var pullCommentsLoading = false
    private var pullCommentsFailed = false
    private var toolbarPullNumber: Int?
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
    var onOpenSourceTab: ((URL) -> ReaderWindow?)?
    var onOpenDocument: (() -> Void)?
    var onSetup: (() -> Void)?
    var onOpenFile: ((URL, ReaderOpenDestination) -> Void)? {
        didSet { reviewSidebar.onOpenSeparately = onOpenFile }
    }
    var onNewTab: (() -> Void)?

    var onOpenFolder: (() -> Void)?
    var onBrowseFolder: ((URL) -> Void)?
    var canReplaceEmptyWindow: Bool {
        writer == nil && documentURL == nil && window?.attachedSheet == nil && !reviewFlow.isWaiting
            && review?.isComposing != true && !loadingStatuses && pendingFileReview == nil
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
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return false }
        return FileManager.default.isReadableFile(atPath: url.path)
    }

    var openedProjectRoot: URL?

    convenience init(url: URL, textSize: ReaderTextSize = .standard) throws {
        try self.init(root: Self.inferredRoot(for: url), document: url, textSize: textSize)
        openedProjectRoot = nil
    }

    init(
        root: URL? = nil, document: URL? = nil, fragment: String? = nil, textSize: ReaderTextSize = .standard,
        firstSteps: Bool = false
    ) throws {
        self.root = (root ?? document.map(Self.inferredRoot(for:)))?.standardizedFileURL.resolvingSymlinksInPath()
        let reader = ReaderView()
        self.reader = reader
        let navigator = ReaderNavigationToolbar()
        self.navigator = navigator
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
        contents.canCollapseFromWindowResize = true
        contents.holdingPriority = .init(260)
        outline = NSSplitViewItem(inspectorWithViewController: sidebar)
        outline.minimumThickness = 180
        outline.maximumThickness = 600
        outline.automaticMaximumThickness = 340
        outline.preferredThicknessFraction = 0.20
        outline.canCollapse = true
        // Opening Assistant for Compare should reflow the document in
        // place, without enlarging the window to preserve its old width.
        outline.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        outline.canCollapseFromWindowResize = true
        outline.holdingPriority = .init(255)
        reader.showsInlineDocumentProperties = false
        split.addSplitViewItem(contents)
        let documentPane = NSSplitViewItem(viewController: comparison)
        comparison.installAccessories(on: documentPane)
        documentPane.minimumThickness = 310
        documentPane.holdingPriority = .defaultLow
        split.addSplitViewItem(documentPane)
        split.addSplitViewItem(outline)
        let window = ReaderHostWindow(contentViewController: split)
        window.styleMask.insert(.fullSizeContentView)
        openedProjectRoot = root?.standardizedFileURL.resolvingSymlinksInPath()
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
        sidebar.onEndChat = { [weak self] in
            self?.followComparison = false
            self?.activeAssistant?.close()
        }
        sidebar.onChatVisibility = { [weak self] visible in
            guard let self else { return }
            resizeInspector(forChat: visible)
            activeAssistant?.setChatVisible(visible)
        }
        sidebar.onOpenHighlights = { [weak self] in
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
                pullCommentsRequest?.cancel()
                pullCommentsCache = nil
                toolbarPullNumber = nil
                sidebar.summary.pullNumber = nil
            }
            updatePullToolbar()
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
            if let writer = self?.writer { writer.draftOutline.jump(to: id) } else { self?.openHeading(id) }
        }
        reviewSidebar.onNewDocument = { [weak self] folder in self?.onNewMarkdown?(folder) }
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
            guard statusRoot != repositoryRoot || statusBaseline != comparison.baseline else { return }
            pendingSidebarSelection = nil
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
                if statusBaseline != .workingTree { setStatuses(nil, root: repositoryRoot, loading: true) }
                refreshFileStatuses()
            }
        }
        comparison.onShowProperties = { [weak self] in self?.properties.show() }
        comparison.onModeChanged = { [weak self] in
            guard let self else { return }
            if comparison.isActive && compareInspector == nil {
                compareInspector = inspectorState
                followComparison = true
            }
            self.review?.comparisonContexts = comparison.reviewContexts
            history.setReview(comparison.isActive ? comparison.baseline : nil,
                              readingViewport: reader.contentView.bounds.origin)
            updateDocumentPresentation()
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
            self, selector: #selector(updateNavigationLayout),
            name: NSSplitView.didResizeSubviewsNotification, object: split.splitView)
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
        review.askAboutSelection = { [weak self] surface in
            guard let self, canAsk, writer == nil, activeAssistant?.canReplaceDraft != false else { return nil }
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
        window.toolbar = browsingToolbar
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

    func showWelcome(firstSteps: Bool = false) {
        guard writer == nil, documentURL == nil else { return }
        welcome?.removeFromSuperview()
        let content = ReaderWelcome(
            folder: !isWelcome, repository: repositoryRoot != nil, firstSteps: firstSteps,
            open: { [weak self] in self?.onOpenDocument?() },
            new: { [weak self] in self?.onNewMarkdown?(self?.draftDirectory) },
            pullRequest: { [weak self] in self?.reviewPullRequest() },
            setup: { [weak self] in self?.onSetup?() })
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        comparison.view.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: reader.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: reader.trailingAnchor),
            host.topAnchor.constraint(equalTo: comparison.view.safeAreaLayoutGuide.topAnchor),
            host.bottomAnchor.constraint(equalTo: comparison.view.safeAreaLayoutGuide.bottomAnchor),
        ])
        welcome = host
    }

    private var canEditMarkdown: Bool {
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
            if writer.draft.fileURL == nil {
                writer.save(asCopy: false) { [weak self] saved in
                    if saved { self?.leaveEditing {} }
                }
            } else {
                leaveEditing {}
            }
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
        pendingSidebarSelection = nil
        pendingFileReview = nil
        pendingEditorPosition = position.map { (url, source, $0) }
        onEditMarkdown?(url, position?.selection, source)
    }

    private var pendingEditorPosition: (url: URL, source: String?, position: PassagePosition)?

    func didBeginEditing(_ editor: WritingWindow) {
        retireChat()
        comparison.stopReadingHistory()
        writer = editor
        pendingSidebarSelection = nil
        pendingFileReview = nil
        review?.guidedIntent = nil
        properties.update(nil)
        welcome?.removeFromSuperview()
        readingInspector = documentURL == nil ? nil : inspectorState
        if let directory = editor.directory, let treeRoot, documentURL == nil {
            window?.tab.toolTip = directory.path
            navigator.update(documentURL: directory, rootURL: treeRoot, canGoBack: false, canGoForward: false)
        }
        sidebar.isEditingDocument = true
        if let file = editor.draft.fileURL, file == documentURL, let saved = editor.draft.savedBytes,
            let open = review?.openNotesForEditing(saved: saved), !open.isEmpty
        {
            let notes = WritingNotes(editor: editor.editor, notes: open, saved: saved)
            editor.writingNotes = notes
            sidebar.attachNotes(notes.makeView(), editing: true)
            if readingInspector?.tab == .notes { sidebar.showNotes() }
        }
        editor.draftOutline.connect(to: editor.editor, in: sidebar)
        if let window, window.contentLayoutRect.width >= 780 {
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

    func detachWritingNotes() {
        sidebar.attachNotes(reviewSidebar.notesView)
    }

    func writerDidSave(_ url: URL) {
        guard writer != nil, documentURL != url else { return }
        if root == nil { root = Self.inferredRoot(for: url) }
        // Save As follows the copy. Back still leads to the original file.
        var next = history
        if next.navigate(to: .init(url: url), leaving: currentViewport, load: load) {
            finishNavigation(next)
            reader.isHidden = true
            window?.makeFirstResponder(writer?.editor)
        }
    }

    private func leaveEditing(_ then: @escaping () -> Void) {
        guard let writer, !writer.isSaving, !writer.editor.hasMarkedText(), window?.attachedSheet == nil else { return }
        writer.confirmClose { [weak self, weak writer] confirmed in
            guard let self, let writer, self.writer === writer else { return }
            guard confirmed else {
                if let documentURL { reviewSidebar.revealFile(documentURL) }
                window?.makeFirstResponder(writer.editor)
                return
            }
            let position =
                !writer.hasChanges && writer.draft.fileURL == documentURL
                ? PassagePosition.captureEditor(writer.editor) : nil
            self.retireChat()
            self.writer = nil
            writer.detach()
            sidebar.isEditingDocument = false
            if let readingInspector { restoreInspector(readingInspector) }
            readingInspector = nil
            updateModeToolbar()
            window?.makeFirstResponder(reader.textView)
            pendingSaveRefresh = nil
            refreshAfterReview()
            if let position, let source = readingSource, MarkdownDraft.matches(writer.draft.savedBytes, source: source)
            {
                position.map { writer.draft.sourceSelection($0, in: source) }.restore(in: reader)
            }
            then()
        }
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

    private func updateModeToolbar() {
        // AppKit synchronizes items across toolbars with the same identifier.
        // Leave the reader toolbar and its search field intact while editing.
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
        if let documentURL, let treeRoot {
            editingNavigator?.update(
                documentURL: documentURL, rootURL: treeRoot,
                canGoBack: history.canGoBack, canGoForward: history.canGoForward)
        }
        writer?.updateWritingToolbar()
        updatePullToolbar()
        updateReviewActions()
        writingChanged?()
    }

    func updateEditingStatus(_ status: String) {
        editingNavigator?.setEditingStatus(status, edited: writer?.hasChanges == true)
    }

    func markdownSaved(at url: URL) {
        activeAssistant?.savedProjectFile(url)
        if documentURL?.path == url.path {
            // Only our own atomic save may carry a pending question across a file-number change.
            if let index = chatDrafts.firstIndex(where: { $0.url == url && $0.revisions == nil }),
                chatDrafts[index].version == readingVersion,
                let saved = FileVersion(url)
            {
                chatDrafts[index].version = saved
            }
            if chat != nil { chat?.version = FileVersion(url) }
            pendingSaveRefresh = url
            refreshSavedDocument()
        } else if [treeRoot, repositoryRoot].compactMap({ $0 }).contains(where: {
            url.pathComponents.starts(with: $0.pathComponents)
        }) {
            reviewSidebar.refreshFiles()
            if !comparison.isActive { refreshFileStatuses() }
        }
    }

    func branchChanged(in root: URL) {
        guard root == repositoryRoot else { return }
        reviewSidebar.repositoryNavigation.refreshAfterGitChange(branchesChanged: true)
        reviewSidebar.refreshFiles()
        // The count still describes the pinned revisions. Recheck the branch
        // before offering editing actions in the next comments sheet.
        pullCommentsUsed = true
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
        return repository(containing: target) ?? target.deletingLastPathComponent()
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

    private static func repository(containing file: URL) -> URL? {
        guard ReaderDistribution.current.supportsExternalTools else { return nil }
        return GitInspection.root(containing: file.deletingLastPathComponent())
    }

    private var repositoryRoot: URL? {
        guard ReaderDistribution.current.supportsExternalTools, let root else { return nil }
        if let root = history.current?.snapshotRoot {
            return GitInspection.root(containing: root)?.path == root.path ? root : nil
        }
        return GitInspection.root(containing: documentURL?.deletingLastPathComponent() ?? root)
    }

    private var isInRepository: Bool { documentURL != nil && repositoryRoot != nil }

    // Searching from a file in a nested checkout must neither skip that
    // checkout nor offer documents from its parent or neighboring projects.
    var allowsProjectSuggestions: Bool {
        guard let treeRoot else { return false }
        return openedProjectRoot?.path == treeRoot.path || repositoryRoot != nil
    }

    var relatedDocumentRoot: URL? {
        guard let treeRoot else { return nil }
        if let repositoryRoot, repositoryRoot.pathComponents.starts(with: treeRoot.pathComponents) {
            return repositoryRoot
        }
        return treeRoot
    }

    private func setStatuses(_ project: ProjectChanges?, root: URL?, loading: Bool = false) {
        let files = project?.markdown
        statusRoot = root
        statusBaseline = comparison.isActive ? comparison.baseline : .workingTree
        loadingStatuses = loading && root != nil
        statusUnavailable = !loadingStatuses && files == nil && root != nil
        changedFiles = Dictionary((files ?? []).map { ($0.url.path, $0) }, uniquingKeysWith: { _, latest in latest })
        reviewSidebar.setChangedFiles(
            files?.map { ($0.url, $0.status) }, root: root, other: project?.other ?? [:], loading: loadingStatuses)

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
        statusRevision &+= 1
    }

    func beginSharedPullStatusRefresh(in root: URL, branchesChanged: Bool) -> Int? {
        guard repositoryRoot == root else { return nil }
        reviewSidebar.repositoryNavigation.refreshAfterGitChange(branchesChanged: branchesChanged)
        pullCommentsUsed = true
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
        guard !reviewingFiles, pendingFileReview == nil else { return nil }
        cancelStatusRequest()
        return statusRevision
    }

    func applySharedPullStatus(_ files: ProjectChanges?, in root: URL, revision: Int) {
        guard repositoryRoot == root, !comparison.isActive, !reviewingFiles,
            pendingFileReview == nil, statusRevision == revision
        else { return }
        setStatuses(files, root: root)
    }

    private func refreshFileStatuses() {
        cancelStatusRequest()
        guard !comparison.isActive else { return }
        let repo = repositoryRoot
        let shouldDiscover = writer == nil && documentURL != nil && readingSource != nil && repo != nil
        if shouldDiscover != (comparison.timeline.readingURL != nil) {
            updateDocumentPresentation()
            updateReviewActions()
        }
        if statusRoot != repo {
            // A checkout can appear or disappear while another app has focus,
            // even in a folder-only window that has no document timeline.
            updateNavigation()
            updateRepositoryNavigation()
        }
        guard let repo else { return }
        statusRequest = Task { [weak self] in
            let files = try? await GitInspection().projectChanges(in: repo)
            guard !Task.isCancelled, let self, !comparison.isActive else { return }
            statusRequest = nil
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
        guard let url = availableOriginalURL, let treeRoot, url.pathComponents.starts(with: treeRoot.pathComponents),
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
        if let destination {
            forgetChatDraft(for: destination)
            for index in chatDrafts.indices where chatDrafts[index].url == source {
                chatDrafts[index].url = destination
            }
        } else {
            forgetChatDraft(for: source)
        }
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
            chat?.assistant.close()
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
            _ = try? reader.showDocument("", at: source)
            outline.isCollapsed = true
            contents.isCollapsed = false
            showWelcome()
            window?.makeFirstResponder(reviewSidebar.fileList)
            writingChanged?()
        }
        if wasCurrent || (treeRoot.map { source.pathComponents.starts(with: $0.pathComponents) } ?? false) {
            updateNavigation()
            updateDocumentPresentation()
            if !comparison.isActive { refreshFileStatuses() }
        }
    }

    private func openSidebarFile(_ item: URL) {
        guard window?.attachedSheet == nil else { return }
        if let writer {
            if let documentURL { reviewSidebar.revealFile(documentURL) }
            guard item != documentURL else { return }
            if writer.hasChanges || writer.isSaving || writer.draft.fileURL == nil {
                // Enumeration can give us a volume alias. Keep Git paths lexical.
                let destination = changedFiles[item.path]?.url ?? item.resolvingSymlinksInPath()
                if destination != documentURL { onOpenFile?(destination, .tab) }
                return
            }
            leaveEditing { [weak self] in self?.openSidebarFile(item) }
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
        // Opening a file can itself enter a checkout and start status discovery.
        if loadingStatuses || (pending && statusRequest != nil) {
            pendingSidebarSelection = documentURL
        } else if marked != comparison.isActive {
            pendingSidebarSelection = nil
            guard refreshReadingCopy() else { return }
            cancelStatusRequest()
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
            navigator.setHistoricalTitle(preview ? window?.title : nil)
            window?.representedURL = preview || readingSource == nil ? nil : url
        }
        showingEarlierTitle = preview
    }

    private func updateRepositoryNavigation() {
        reviewSidebar.repositoryNavigation.update(
            root: repositoryRoot, gitHubOrigin: gitHubOrigin,
            baseline: comparison.isActive ? comparison.baseline : .workingTree, pullNumber: activePull?.number)
    }

    private func updateDocumentPresentation() {
        updateReadHistory()
        if let chat, chat.revision != comparison.summaryInput?.id || !canAskAboutSnapshot {
            retireChat()
        }
        find.update(document: documentURL)
        properties.update(comparison.displayedProperties, baseline: comparison.propertyBaseline,
                          comparesVersions: comparison.hasPropertyChanges, showsBefore: comparison.showsBefore)
        sidebar.summary.pullNumber = activePull?.number
        updateRepositoryNavigation()
        if toolbarPullNumber != activePull?.number {
            toolbarPullNumber = activePull?.number
            if let pull = activePull { reviewSidebar.repositoryNavigation.remember(pull) }
            window?.toolbar?.validateVisibleItems()
        }
        sidebar.updateSummary(comparison.summaryInput)
        if pullContext?.root != repositoryRoot { pullContext = nil }
        guard writer == nil else { return }
        sidebar.update(comparison.focusedReader.headings, selected: history.current?.fragment,
                       status: documentURL == nil ? localized("toolbar.chooseDocument") : nil)
        sidebar.follow(comparison.focusedReader)
    }

    private func updateReviewActions() {
        if let group = changesItem {
            updateNavigationLayout()
            group.selectedIndex = mode.rawValue
            group.isEnabled = documentURL != nil || writer != nil
            group.subitems[Mode.read.rawValue].toolTip =
                writer != nil && documentURL == nil ? writingString("saveToRead") : guidanceString("Read")
            let edit = group.subitems[Mode.edit.rawValue]
            edit.isEnabled = writer != nil || canEditMarkdown
            edit.toolTip =
                comparison.isActive && !edit.isEnabled
                ? writingString("snapshotHelp") : writingString("edit") + " (⇧⌘E)"
            if group.subitems.indices.contains(Mode.compare.rawValue) {
                let compare = group.subitems[Mode.compare.rawValue]
                compare.isEnabled = isInRepository || comparison.isActive
                compare.toolTip =
                    compare.isEnabled ? guidanceString("Compare") + " (⇧⌘D)" : localized("toolbar.noRepository")
            }
        }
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
        guard isInRepository, !comparison.isActive, !comparison.isPreviewingHistory, writer == nil,
            reader.textView.selectedRange().length > 0,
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
        defer { changesItem?.selectedIndex = mode.rawValue }
        if let group = sender as? NSToolbarItemGroup {
            guard let choice = Mode(rawValue: group.selectedIndex), choice != mode else { return }
            if choice == .edit || (choice == .read && writer != nil) { return editMarkdown(nil) }
        }
        if writer != nil {
            if isInRepository { leaveEditing { [weak self] in self?.toggleChanges(nil) } }
            return
        }
        guard window?.attachedSheet == nil, let documentURL, isInRepository || comparison.isActive, canLeaveDocument()
        else { return }
        let source = readingSource
        let position =
            comparison.isActive
            ? source.flatMap { comparison.capturePassage(source: $0) }
            : (comparison.isPreviewingHistory ? nil : PassagePosition.capture(reader))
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
        guard history.canGoBack else { return }
        if writer != nil { return leaveEditing { [weak self] in self?.goBack(nil) } }
        guard window?.attachedSheet == nil, canLeaveDocument() else { return }
        var result = history
        if result.goBack(leaving: currentViewport, load: load) { finishNavigation(result) }
    }

    @objc func goForward(_ sender: Any?) {
        guard history.canGoForward else { return }
        if writer != nil { return leaveEditing { [weak self] in self?.goForward(nil) } }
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
            if let chat, chat.version?.file != version?.file { retireChat() }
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
            : (entry.snapshotRoot != nil || Self.repository(containing: entry.url) != nil
                ? "comparison.deletedDocument" : "reader.unavailableFile")
        try reader.showDocument(original ?? localized(fallback), at: entry.url)
        comparison.stopReadingHistory()
        if reloading, documentURL == entry.url, let original,
            activeAssistant?.reloadProjectDocument(original) == true
        {
            chat?.version = version
            chat?.selection = nil
        } else {
            retireChat()
        }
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
        pendingEditorPosition = nil
        guard let entry = next.current else { return }
        if documentURL == nil, writer == nil, let window, window.contentLayoutRect.width >= 750 {
            outline.isCollapsed = false
        }
        let changed = entry.url != documentURL
        if changed { comparison.timeline.visits.leave() }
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
        relatedPassages.restoreSelection()
    }

    private func updateNavigation() {
        guard let root else { return }
        if writer == nil, window?.toolbar !== browsingToolbar {
            window?.titleVisibility = documentURL == nil ? .visible : .hidden
            window?.toolbar = browsingToolbar
        }
        gitHub.refresh(root: repositoryRoot)
        updatePullToolbar()
        let current = documentURL ?? root
        if statusRoot != repositoryRoot {
            cancelStatusRequest()
            setStatuses(nil, root: repositoryRoot, loading: repositoryRoot != nil)
        }
        let visibleRoot = Self.browsingRoot(
            for: current, within: history.current?.browsingRoot ?? treeRoot, project: root,
            snapshotRoot: history.current?.snapshotRoot)
        history.rememberBrowsingRoot(visibleRoot)
        reviewFlow.navigate(root: repositoryRoot ?? visibleRoot, document: documentURL)
        if visibleRoot != treeRoot {
            reviewSidebar.setRepositoryRoot(visibleRoot)
            treeRoot = visibleRoot
            window?.tabbingIdentifier = "Reader:" + visibleRoot.path
        }
        if let documentURL { reviewSidebar.revealFile(documentURL) }
        navigator.update(documentURL: current, rootURL: visibleRoot,
                         canGoBack: history.canGoBack, canGoForward: history.canGoForward)
        if writer != nil, documentURL != nil, editingNavigator == nil {
            // Saving an untitled draft gives it a real path for the first time.
            updateModeToolbar()
        }
        editingNavigator?.update(
            documentURL: current, rootURL: visibleRoot,
            canGoBack: history.canGoBack, canGoForward: history.canGoForward)
        updateReviewActions()
    }

    func populateReviewMenu(_ menu: NSMenu) {
        if writer != nil {
            if canReviewImpact {
                menu.addItem(
                    withTitle: passageString("impact"), action: #selector(reviewImpact(_:)), keyEquivalent: ""
                ).target = self
            } else if canShowRelatedPassages {
                menu.addItem(
                    withTitle: passageString("related"), action: #selector(showRelatedPassages(_:)), keyEquivalent: ""
                ).target = self
            }
            menu.addItem(
                withTitle: assistantString("Ask Assistant…"), action: #selector(askAssistant), keyEquivalent: ""
            ).target = self
            if isInRepository && canReviewGitHub { addPullActions(to: menu) }
            return
        }
        if isWelcome {
            addGitActions(to: menu)
            return
        }
        review?.populateMenu(menu)
        if canShowRelatedPassages {
            menu.addItem(
                withTitle: passageString("related"), action: #selector(showRelatedPassages(_:)), keyEquivalent: ""
            ).target = self
        }
        #if !APP_STORE
            if comparison.canCheckTogether {
                menu.addItem(
                    withTitle: localized("together", table: "Parallel"), action: #selector(checkTogether),
                    keyEquivalent: ""
                ).target = self
            }
        #endif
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
        let decision = menu.addItem(
            withTitle: decisionRecordString("Create Decision Record…"),
            action: #selector(createDecisionRecord), keyEquivalent: ""
        )
        decision.target = self
        decision.isHidden = decisionCandidate == nil
        addGitActions(to: menu)
    }

    #if !APP_STORE
        @objc private func checkTogether() { comparison.checkTogether() }
    #endif

    @objc private func commentOnChange() { comparison.commentOnChange() }

    private func addGitActions(to menu: NSMenu) {
        guard !reviewFlow.isWaiting else { return }
        if isInRepository || canReviewGitHub || canChoosePullRepository {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            if documentURL != nil, repositoryRoot != nil {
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
        }
        if canReviewGitHub || canChoosePullRepository {
            let open = menu.addItem(
                withTitle: PullRequestWorkspace.Action.open.title,
                action: #selector(reviewPullRequest), keyEquivalent: "p")
            open.keyEquivalentModifierMask = [.command, .shift]
            open.target = self
        }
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
            guard let target = writer?.editor ?? findTarget, target.selectedRange() == chatSelectionRange,
                let span = Range(chatSelectionRange, in: target.string)
            else { return nil }
            return String(target.string[span])
        case .notes:
            guard let review, writer == nil else { return nil }
            let notes = review.notes.filter { !$0.resolved && !$0.comment.isEmpty }
            guard !notes.isEmpty else { return nil }
            return notes.map { $0.anchor.quote + "\n" + $0.comment }.joined(separator: "\n\n")
        case .feedback:
            guard let cache = pullCommentsCache, let pull = activePull, cache.pull.matches(pull),
                repositoryRoot == pullCommentsRoot, !cache.items.isEmpty
            else { return nil }
            return AssistantFeedback(cache)?.source
        default: return nil
        }
    }

    private func assistantAction(_ scope: ReviewAssistant.Scope, action: AssistantOverview.Action, source: String) {
        guard let window, window.attachedSheet == nil, let assistant = activeAssistant else { return }
        switch action {
        case .history(let item, let question):
            guard scope == .document, Self.sameSource(assistantSource(scope), source),
                let range = Range(item.sourceRange, in: source), source[range].utf8.elementsEqual(item.quote.utf8)
            else { return }
            openTimeline(.init(source: source, range: item.sourceRange, question: question))
        case .compare(let items):
            guard items.count >= 2 else { return }
            let alert = NSAlert()
            alert.messageText = assistantString("Compare passages")
            let passages = items.prefix(2).compactMap { item -> String? in
                guard let range = Range(item.sourceRange, in: source), source[range].utf8.elementsEqual(item.quote.utf8)
                else { return nil }
                let location: String
                if scope == .project {
                    guard let resolved = assistant.project?.resolve(item) else { return nil }
                    location = resolved.0.lastPathComponent
                } else {
                    location = assistantString(scope.rawValue)
                }
                return location + "\n" + item.quote
            }
            guard passages.count == 2 else { return }
            alert.accessoryView = Self.passageView(passages.joined(separator: "\n\n"))
            alert.beginSheetModal(for: window)
        case .comment(let item, let body):
            if scope == .project, let (url, _) = assistant.project?.resolve(item) {
                let alert = NSAlert()
                alert.messageText = assistantString("Ask author") + " · " + url.lastPathComponent
                alert.informativeText = item.quote
                let field = Self.passageView(body)
                (field.documentView as? NSTextView)?.isEditable = true
                alert.accessoryView = field
                alert.addButton(withTitle: assistantString("Copy Question"))
                alert.addButton(withTitle: assistantString("Cancel"))
                alert.beginSheetModal(for: window) { response in
                    guard response == .alertFirstButtonReturn, let text = field.documentView as? NSTextView else {
                        return
                    }
                    NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
                    NSPasteboard.general.setString(text.string, forType: .string)
                }
                return
            }
            guard writer == nil, showEvidence(scope, items: [item], selected: 0, scroll: true) else { return }
            var previous = scope == .previous
            var range = item.sourceRange
            if scope == .diff || scope == .diffExcerpts {
                guard let id = chat?.revision, let mapped = comparison.assistantDiffPassage(range, revision: id) else {
                    return
                }
                previous = mapped.previous
                range = mapped.range
            }
            guard
                let surface = scope == .document
                    ? reader : comparison.reviewContexts.first(where: { ($0.side == "previous") == previous })?.reader,
                let display = surface.assistantDisplayRange(forSourceRange: range)
            else { return }
            surface.textView.setSelectedRange(display)
            review?.draftComment(in: surface, body: body)
        case .replace(let passage, let value):
            let review = assistant.analysis
            let revision = review.revision
            let proposals = review.proposals(for: passage)
            guard
                let edit = AssistantFileEdit(
                    passage: passage, replacement: value, proposals: proposals, source: source)
            else { return }
            let item = edit.item
            let replacement = edit.replacement
            let valid = { [weak self, weak assistant] in
                self?.activeAssistant === assistant && assistant?.analysis === review && review.revision == revision
                    && !review.stale && proposals == review.proposals(for: passage)
            }
            if scope == .project {
                guard let project = assistant.project, let (url, range) = project.resolve(item),
                    let file = project.files.first(where: { $0.url == url }),
                    let text = String(data: file.bytes, encoding: .utf8),
                    let target = onOpenSourceTab?(url)
                else { return }
                let location = AssistantEvidence(
                    number: item.number, quote: item.quote, sourceRange: range, markerRange: item.markerRange)
                target.offerEdit(
                    .document, item: location, replacement: replacement, source: text, assistant: assistant,
                    changes: edit.review, projectEdit: true
                ) { [weak assistant] in
                    valid() && assistant?.project?.files.map(\.url) == project.files.map(\.url)
                        && project.current
                }
            } else {
                offerEdit(
                    scope, item: item, replacement: replacement, source: source, assistant: assistant,
                    changes: edit.review, stillCurrent: valid)
            }
        default: break
        }
    }

    private func offerEdit(
        _ scope: ReviewAssistant.Scope, item: AssistantEvidence, replacement: String, source: String,
        assistant: ReviewAssistant, changes: String, projectEdit: Bool = false, stillCurrent: @escaping () -> Bool
    ) {
        guard let window, window.attachedSheet == nil, scope == .draft || scope == .document,
            let span = Range(item.sourceRange, in: source),
            source[span].utf8.elementsEqual(item.quote.utf8), !item.quote.isEmpty,
            replacement.utf8.count <= ReaderFileData.markdownLimit
        else { return }
        let applyApproved: () -> Void = { [weak self, weak assistant] in
            guard let self, let assistant, stillCurrent() else { return }
            // AppKit runs the sheet completion before detaching its window.
            Task { @MainActor [weak self, weak assistant] in
                guard let self, let assistant, stillCurrent() else { return }
                guard self.assistantSource(scope)?.utf8.elementsEqual(source.utf8) == true else {
                    assistant.sourceChanged()
                    return
                }
                let apply: (WritingWindow) -> Void = { [weak self] writer in
                    guard let self, self.writer === writer, writer.canPerformCommands else { return }
                    // A different member can change while the editor opens asynchronously.
                    if projectEdit, !stillCurrent() {
                        assistant.revalidateSources()
                        return
                    }
                    let match =
                        scope == .draft ? item.sourceRange : writer.draft.selection(item.sourceRange, in: source)
                    let before = writer.editor.string
                    guard let match, let span = Range(match, in: before),
                        before[span].utf8.elementsEqual(MarkdownDraft.normalized(item.quote).utf8),
                        scope == .draft
                            || (writer.draft.savedBytes == Data(source.utf8)
                                && before.utf8.elementsEqual(writer.draft.text.utf8))
                    else {
                        NSSound.beep()
                        return
                    }
                    self.window?.makeFirstResponder(writer.editor)
                    writer.editor.breakUndoCoalescing()
                    guard writer.editor.insertLiteral(replacement, replacing: match) else { return }
                    writer.editor.breakUndoCoalescing()
                    let applied = NSRange(
                        location: match.location, length: MarkdownDraft.normalized(replacement).utf16.count)
                    if projectEdit {
                        assistant.registerApprovedDraft(url: self.documentURL, writer: writer)
                    }
                    if let active = self.activeAssistant {
                        active.appliedEdit(before: before, after: writer.editor.string, range: applied)
                    } else {
                        writer.assistantCheckpoint = before
                    }
                }
                if scope == .document {
                    guard let url = self.documentURL, self.canBeginEditing(url), let sessions = self.writingSessions,
                        sessions.existing(for: url) == nil,
                        (try? ReaderFileData.read(url, maximumBytes: source.utf8.count)) == Data(source.utf8)
                    else {
                        NSSound.beep()
                        return
                    }
                    sessions.edit(url, selection: item.sourceRange, source: source, owner: self, afterOpening: apply)
                } else if let writer = self.writer {
                    apply(writer)
                }
            }
        }
        if projectEdit && assistant.approvedSelection(at: documentURL, item: item, replacement: replacement) {
            applyApproved()
            return
        }
        let alert = NSAlert()
        alert.messageText = assistantString("Apply to the draft?")
        let name =
            documentURL.map { url in
                if let files = assistant.project?.files,
                    files.contains(where: { $0.url != url && $0.url.lastPathComponent == url.lastPathComponent })
                {
                    return url.path
                }
                return url.lastPathComponent
            } ?? writingString("untitled")
        alert.informativeText = name + "\n" + assistantString("Review the replacement. You can undo it before saving.")
        alert.accessoryView = Self.passageView(changes)
        alert.addButton(withTitle: assistantString("Apply Edit"))
        alert.addButton(withTitle: assistantString("Cancel"))
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { applyApproved() }
        }
    }

    private static func passageView(_ value: String) -> NSScrollView {
        let view = NSTextView.scrollableTextView()
        view.frame.size = NSSize(width: 360, height: 150)
        if let text = view.documentView as? NSTextView {
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            text.string = value
        }
        return view
    }

    private let draftIdentity = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        .appendingPathComponent("Untitled.md")

    private var canDockAssistant: Bool {
        guard let size = window?.contentLayoutRect.size else { return false }
        return (comparison.isActive || size.width >= (contents.isCollapsed ? 790 : 960)) && size.height >= 480
            && availableInspectorWidth >= Self.minimumChatWidth
    }

    private func syncCompareInspector() {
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
            restoreInspector(prior)
        }
    }

    @objc private func askAssistant() { openAssistant(automatic: false) }

    func openAssistant(automatic: Bool) {
        guard canAsk, let window else { return }
        let documentURL = self.documentURL ?? draftIdentity
        let input = comparison.summaryInput
        let snapshot = input?.snapshot
        let target = automatic ? nil : (writer?.editor ?? findTarget)
        let surface = target?.enclosingScrollView as? ReaderView
        let range = target?.selectedRange() ?? NSRange()
        let selected = target.flatMap { view -> String? in
            let range = view.selectedRange()
            guard range.length > 0, let slice = Range(range, in: view.string) else { return nil }
            return String(view.string[slice])
        }
        if let chat, chat.revision == input?.id {
            let moved = selected != nil && (chatSelectionReader !== surface || range != chatSelectionRange)
            if moved || !Self.sameSource(chat.selection, selected) {
                let prior = (chatSelectionReader, chatSelectionRange)
                chatSelectionReader = surface
                chatSelectionRange = range
                if chat.assistant.replaceSelection(selected) {
                    self.chat?.selection = selected
                } else {
                    (chatSelectionReader, chatSelectionRange) = prior
                }
            } else if selected != nil {
                chat.assistant.preferSelection()
            }
            revealChat(chat.assistant, in: window)
            return
        }
        guard
            let assistant = ReviewAssistant(
                document: documentURL, markdown: comparison.isActive || writer != nil ? nil : readingSource,
                diff: snapshot?.diff, selection: selected,
                current: snapshot?.new.flatMap { String(data: $0, encoding: .utf8) },
                previous: snapshot?.old.flatMap { String(data: $0, encoding: .utf8) }, draft: writer?.editor.string)
        else { return }
        retireChat()
        chat = (assistant, input?.id, selected, readingVersion)
        chatSelectionReader = surface
        chatSelectionRange = range
        assistant.onClearHighlights = { [weak comparison] in comparison?.clearAssistantHighlights() }
        assistant.onEvidence = { [weak self] scope, items, selected, scroll in
            self?.showEvidence(scope, items: items, selected: selected, scroll: scroll) ?? false
        }
        assistant.onRefreshSelection = { [weak self] in
            guard let self, (self.writer?.editor ?? self.findTarget)?.selectedRange().length ?? 0 > 0 else { return }
            self.askAssistant()
        }
        assistant.onRefreshDocument = { [weak self] in
            guard let self, self.writer == nil, self.refreshReadingCopy() else { return }
            self.askAssistant()
        }
        assistant.allowsProjectSuggestions = { [weak self] in self?.allowsProjectSuggestions == true }
        assistant.relatedRoot = { [weak self] in self?.relatedDocumentRoot }
        assistant.currentSource = { [weak self] in self?.assistantSource($0) }
        assistant.onAction = { [weak self] scope, action, source in
            self?.assistantAction(scope, action: action, source: source)
        }
        assistant.timeline =
            comparison.timeline.available && !comparison.isActive && writer == nil ? comparison.timeline : nil
        if isInRepository && !comparison.isHistorical {
            if writer == nil {
                assistant.feedback = .init(
                    title: "PR Comments…",
                    available: { [weak self] in self?.canOpenGitHub == true },
                    perform: { [weak self] in self?.pullComments() })
            }
            let updating = activePull != nil || writer?.reviewPull != nil
            assistant.publish = .init(
                title: updating ? "Review PR Changes…" : "Create Pull Request…",
                available: { [weak self] in
                    guard let self else { return false }
                    return updating ? self.canUpdatePullRequest : self.canCreatePullFromFiles
                },
                perform: { [weak self] in self?.reviewPullChanges(creating: !updating) })
        }
        let revision = [snapshot?.baseCommit, snapshot?.currentCommit].compactMap { $0 }.joined(separator: "/")
        assistant.configure(
            summary: input == nil ? nil : sidebar.summary, revision: revision, pull: activePull != nil,
            writer: writer != nil)
        if let before = writer?.assistantCheckpoint { assistant.restoreCheckpoint(before) }
        assistant.onClose = { [weak self] in self?.endChat() }
        if canDockAssistant {
            inspectorWasCollapsed = outline.isCollapsed
            outline.isCollapsed = false
            assistant.dock(in: sidebar)
        } else {
            assistant.present(in: window)
        }
        if writer == nil,
            let index = chatDrafts.firstIndex(where: {
                $0.url == documentURL && $0.revisions == assistant.questionRevisions
            })
        {
            let saved = chatDrafts.remove(at: index)
            if saved.version == readingVersion { assistant.restoreQuestion(saved.question) }
        }
    }

    // Keep only unsent text for the last eight contexts in this tab. The next
    // session rebuilds its context, history and permissions from scratch.
    private func retireChat() {
        guard let chat else { return }
        if writer == nil, let version = chat.version,
            let question = chat.assistant.unsentQuestion
        {
            let url = chat.assistant.sourceURL
            let revisions = chat.assistant.questionRevisions
            chatDrafts.removeAll { $0.url == url && $0.revisions == revisions }
            if chatDrafts.count == 8 { chatDrafts.removeFirst() }
            chatDrafts.append((url, version, revisions, question))
        }
        chat.assistant.close()
    }

    func forgetChatDraft(for url: URL) {
        chatDrafts.removeAll { $0.url.path == url.path }
    }

    private static let minimumChatWidth: CGFloat = 400

    private var availableInspectorWidth: CGFloat {
        // The sidebar content can be inset from its split item. Measure from
        // the document's actual leading edge, including any system spacing.
        let panes = split.splitView
        let leadingEdge = panes.convert(comparison.view.bounds, from: comparison.view).minX
        return panes.bounds.maxX - leadingEdge - split.splitViewItems[1].minimumThickness
    }

    // Let the same available width choose the mode control's representation
    // in all three modes. AppKit otherwise collapses it for the extra writing
    // actions before moving any of those actions into overflow.
    @objc private func updateNavigationLayout() {
        guard let window, let group = changesItem else { return }
        let sidebar = contents.isCollapsed ? 0 : contents.viewController.view.frame.width
        // A full-height Files pane consumes most of a 520 pt title bar. At
        // narrow widths let AppKit place Files below the shared toolbar.
        let fullHeight = window.frame.width - sidebar >= 650
        if contents.allowsFullHeightLayout != fullHeight { contents.allowsFullHeightLayout = fullHeight }
        let windowButtons: CGFloat = 84
        let available = window.frame.width - max(windowButtons, fullHeight ? sidebar : 0)
        group.useCompactSymbols(["book", "pencil", "rectangle.split.2x1"], when: available < 520)
        let representation: NSToolbarItemGroup.ControlRepresentation = available >= 820 ? .expanded : .collapsed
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
        case ..<680: width = 90
        case ..<820: width = 150
        case ..<920: width = 120  // The mode picker expands at 820.
        default: width = 220
        }
        (editingNavigator ?? navigator).setPathWidth(width)
    }

    func windowDidResize(_ notification: Notification) {
        updateNavigationLayout()
        guard let previous = suggestedChatLayout, !outline.isCollapsed, sidebar.showsChat else { return }
        let panes = split.splitView
        let width = sidebar.view.frame.width
        let available = availableInspectorWidth
        // A divider adjustment is a preference. A width capped by the other
        // panes is temporary and should not become one.
        if abs(width - previous.inspector) > 1, width < available - 1 {
            chatWidth = width
            suggestedChatLayout = nil
            return
        }
        suggestedChatLayout = (panes.bounds.width, width)
        guard panes.bounds.width < previous.window, comparison.view.bounds.width < 450 else { return }
        let suggested = Self.minimumChatWidth
        guard width > suggested + 1 else { return }
        panes.setPosition(panes.bounds.maxX - suggested, ofDividerAt: 1)
        suggestedChatLayout = (panes.bounds.width, sidebar.view.frame.width)
    }

    private func resizeInspector(forChat visible: Bool) {
        let panes = split.splitView
        let current = sidebar.view.frame.width
        let available = availableInspectorWidth
        let target: CGFloat
        if visible {
            // Reopening an existing chat must not overwrite the Outline width.
            guard navigationWidth == nil else { return }
            navigationWidth = current > 0 ? current : panes.bounds.width * 0.20
            outline.automaticMaximumThickness = 580
            outline.minimumThickness = Self.minimumChatWidth
            outline.preferredThicknessFraction = 0.37
            target = chatWidth ?? Self.minimumChatWidth
        } else {
            guard let navigationWidth else { return }
            self.navigationWidth = nil
            // A narrow window can cap Chat without the user moving its divider.
            let moved = suggestedChatLayout.map { abs(current - $0.inspector) > 1 && current < available - 1 } ?? true
            suggestedChatLayout = nil
            if moved && current >= outline.minimumThickness {
                chatWidth = current >= available - 1 ? max(chatWidth ?? 0, current) : current
            }
            outline.minimumThickness = 180
            outline.automaticMaximumThickness = 340
            outline.preferredThicknessFraction = 0.20
            target = navigationWidth
        }
        split.view.layoutSubtreeIfNeeded()
        guard !outline.isCollapsed else { return }
        // AppKit accounts for the divider. Subtracting its thickness again
        // grows the inspector by one point on every tab switch.
        let position = panes.bounds.maxX - max(outline.minimumThickness, min(available, target))
        panes.setPosition(position, ofDividerAt: 1)
        if visible && chatWidth == nil {
            suggestedChatLayout = (panes.bounds.width, sidebar.view.frame.width)
        }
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
        case .draft:
            guard let writer, let range = Range(ranges[selected], in: writer.editor.string),
                writer.editor.string[range].utf8.elementsEqual(items[selected].quote.utf8)
            else { return false }
            if scroll {
                writer.editor.setSelectedRange(ranges[selected])
                writer.editor.scrollRangeToVisible(ranges[selected])
            }
            return true
        case .project, .feedback, .notes, .checkpoint:
            guard scroll, let window, window.attachedSheet == nil else { return false }
            let item = items[selected]
            let target = scope == .project ? chat.assistant.project?.resolve(item) : nil
            if scope == .project && target == nil { return false }
            let alert = NSAlert()
            alert.messageText = target?.0.lastPathComponent ?? assistantString(scope.rawValue)
            alert.accessoryView = Self.passageView(item.quote)
            alert.addButton(withTitle: "OK")
            if target != nil { alert.addButton(withTitle: assistantString("Open in New Tab")) }
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertSecondButtonReturn, let target,
                    self?.activeAssistant?.project?.resolve(item)?.0 == target.0
                {
                    if let sibling = self?.onOpenSourceTab?(target.0), let text = sibling.readingSource,
                        let span = Range(target.1, in: text), text[span].utf8.elementsEqual(item.quote.utf8)
                    {
                        _ = sibling.reader.showAssistantHighlights([target.1], selected: 0, scroll: true)
                    }
                }
            }
            return true
        case .document, .excerpt:
            guard !comparison.isActive else { return false }
            return reader.showAssistantHighlights(ranges, selected: selected, scroll: scroll)
        case .selection:
            if let writer {
                let range = NSRange(
                    location: chatSelectionRange.location + ranges[selected].location, length: ranges[selected].length)
                guard let span = Range(range, in: writer.editor.string),
                    writer.editor.string[span].utf8.elementsEqual(items[selected].quote.utf8)
                else { return false }
                if scroll { writer.editor.scrollRangeToVisible(range) }
                return true
            }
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

    private var canOpenGitHub: Bool { canReviewRepository && canReviewGitHub }

    private func updatePullToolbar() {
        // Inserting or removing items would affect every window with this toolbar identifier.
        guard let toolbar = window?.toolbar,
            let item = toolbar.items.first(where: { $0.itemIdentifier == Self.pullID })
        else { return }
        item.isHidden = repositoryRoot != nil && !canReviewGitHub
        toolbar.validateVisibleItems()
    }

    private var canChoosePullRepository: Bool {
        writer == nil && ReaderDistribution.current.supportsExternalTools && repositoryRoot == nil
            && onChoosePullRepository != nil
            && !reviewFlow.isWaiting && review?.isComposing != true && window?.attachedSheet == nil
    }

    @objc func reviewPullRequest() {
        if canChoosePullRepository { onChoosePullRepository?() } else { openPullRequest(.open) }
    }

    @objc private func pullComments() { openPullRequest(.comments) }
    private func addPullActions(to menu: NSMenu) {
        if documentURL != nil {
            menu.addItem(withTitle: pullUpdateString("menu"), action: #selector(updatePullRequest), keyEquivalent: "")
                .target = self
        }
        menu.addItem(
            withTitle: pullRequestString("createFromFiles"), action: #selector(createPullFromFiles), keyEquivalent: ""
        )
        .target = self
    }

    private var canCreatePullFromFiles: Bool {
        if writer != nil { return canUpdatePullRequest }
        return canOpenGitHub
    }

    private var canUpdatePullRequest: Bool {
        guard canReviewGitHub, isInRepository, !reviewFlow.isWaiting, window?.attachedSheet == nil else { return false }
        if let writer { return writer.canPerformCommands && writer.draft.fileURL == documentURL }
        return canReviewRepository && availableOriginalURL != nil
    }

    @objc func updatePullRequest() { reviewPullChanges(creating: false) }
    @objc func createPullFromFiles() { reviewPullChanges(creating: true) }

    private func reviewPullChanges(creating: Bool) {
        guard creating ? canCreatePullFromFiles : canUpdatePullRequest,
            let root = repositoryRoot, let window
        else { return }
        let file = documentURL
        let editor = writer
        let preferred = editor?.reviewPull ?? activePull
        let source = editor?.reviewOrigin ?? self
        let reviewSaved: (Bool) -> Void = { [weak self, weak editor, weak source] saved in
            guard saved, let self, self.writer === editor, self.documentURL == file,
                self.repositoryRoot == root, creating ? self.canCreatePullFromFiles : self.canUpdatePullRequest,
                editor?.hasChanges != true
            else { return }
            let expected = editor?.draft.savedBytes
            let client = GitHubReviewClient(root: root)
            let sessions = self.writingSessions ?? WritingSessions()
            var preparedWriters: [String: ObjectIdentifier] = [:]
            let validate: (PullUpdatePreview?) throws -> Void = { [weak self, weak editor] preview in
                guard let self, self.documentURL == file, self.repositoryRoot == root, self.writer === editor,
                    editor?.hasChanges != true, editor?.draft.savedBytes == expected
                else { throw PullUpdateError.updateChanged }
                if let preview, let sessions = self.writingSessions,
                    !sessions.validatePullUpdate(preview, sheetHost: window, writers: preparedWriters)
                {
                    throw PullUpdateError.unsavedDraft
                }
            }
            let prepare: PullUpdateSheet.Prepare = { [weak self] in
                let preview: PullUpdatePreview
                if creating {
                    preview = try await client.prepareCreation(file: file, saved: expected)
                } else {
                    guard let file else { throw PullUpdateError.checkoutRequired }
                    preview = try await client.prepareUpdate(file: file, preferred: preferred, saved: expected)
                }
                try validate(nil)
                let filtered = try self?.writingSessions?.filterPullUpdate(preview, sheetHost: window) ?? preview
                preparedWriters = self?.writingSessions?.pullUpdateWriters(filtered) ?? [:]
                return filtered
            }
            if creating {
                PullUpdateSheet.presentCreation(
                    on: window, prepare: prepare,
                    publish: { preview, message, details, retry in
                        try validate(preview)
                        return try await sessions.withGitOperation(in: root) {
                            try await client.publishCreation(preview, message: message, details: details, retry: retry)
                        }
                    },
                    completion: { [weak self] _ in
                        sessions.refreshPullStatuses(in: root, submitting: self, branchesChanged: true)
                    })
                return
            }
            var published: PullUpdatePreview?
            PullUpdateSheet.present(
                on: window, prepare: prepare,
                publish: { preview, message, retry in
                    try validate(preview)
                    let result = try await sessions.withGitOperation(in: root) {
                        try await client.publishUpdate(preview, message: message, retry: retry)
                    }
                    if case .pushed = result { published = preview }
                    return result
                },
                completion: { [weak self, weak editor, weak source] result in
                    // A local commit changes HEAD even when the push could not be verified.
                    sessions.refreshPullStatuses(in: root, submitting: self, branchesChanged: false)
                    guard case .pushed(let sha) = result, let published else { return }
                    sessions.didPublishPullUpdate(published, head: sha, sheetHost: window, skipSource: source)
                    if self?.writingSessions == nil { editor?.reviewComment = nil }
                    DispatchQueue.main.async {
                        guard let preferred, let source else { return }
                        source.refreshUpdatedPull(preferred, in: root, head: sha)
                    }
                })
        }
        if let editor, editor.hasChanges {
            editor.save(asCopy: false, completion: reviewSaved)
        } else {
            reviewSaved(true)
        }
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

    private func openPullRequest(_ action: PullRequestWorkspace.Action, selected: GitHubReviewClient.Pull? = nil) {
        guard canReviewRepository, let window, let root = repositoryRoot, canLeaveDocument() else { return }
        let documentURL = self.documentURL
        let begin: (GitComparisonBranch, GitHubReviewClient.Pull, PullRequestComment.Anchor?) -> Void = {
            [weak self] branch, pull, anchor in
            guard let self, self.documentURL == documentURL, repositoryRoot == root else { return }
            beginPullReview(in: root, target: branch, pull: pull, anchor: anchor)
        }
        let cachedComments: PullRequestComments?
        if action == .comments, !pullCommentsUsed, pullCommentsRoot == root,
            let list = pullCommentsCache, let pull = activePull, list.pull.matches(pull)
        {
            cachedComments = list
            pullCommentsUsed = true
        } else {
            cachedComments = nil
        }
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
            initialComments: cachedComments, writers: writingSessions,
            commentsUpdated: { [weak self] target, list in
                guard let self, self.repositoryRoot == root, self.pullCommentsRoot == root,
                    let pull = self.activePull, self.pullCommentsIdentity?.matches(pull) == true,
                    target.number == pull.number, pull.belongs(to: target.repository)
                else { return }
                self.pullCommentsRequest?.cancel()
                self.pullCommentsLoading = false
                if let list, list.pull.matches(pull) {
                    self.pullCommentsCache = list
                    self.pullCommentsFailed = false
                } else {
                    self.pullCommentsCache = nil
                    self.pullCommentsFailed = true
                }
                self.window?.toolbar?.validateVisibleItems()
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
        pullCommentsRequest?.cancel()
        pullCommentsCache = nil
        pullCommentsRoot = root
        pullCommentsIdentity = pull
        pullCommentsUsed = false
        pullCommentsFailed = false
        pullCommentsLoading = true
        pullCommentsRequest = Task { [weak self] in
            let client = GitHubReviewClient(root: root)
            let list: PullRequestComments?
            do {
                let origin = try await client.origin()
                guard pull.belongs(to: origin) else { throw GitHubReviewError.stale }
                let target = try PullRequestTarget(input: "#\(pull.number)", repository: origin)
                list = try await client.feedback(target)
            } catch { list = nil }
            guard !Task.isCancelled, let self else { return }
            pullCommentsLoading = false
            if let list, list.pull.matches(pull) { pullCommentsCache = list } else { pullCommentsFailed = true }
            window?.toolbar?.validateVisibleItems()
        }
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
        if let writer { return writer.findInDocument(sender) }
        guard let action = NSTextFinder.Action(rawValue: sender.tag) else { return }
        find.perform(action)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard window?.attachedSheet == nil, NSApp.keyWindow == nil || NSApp.keyWindow === window else { return false }
        switch item.action {
        case #selector(newWindowForTab(_:)): return onNewTab != nil && root != nil
        case #selector(editMarkdown(_:)):
            item.title = writer == nil ? writingString("edit") : guidanceString("Read")
            return writer != nil || canEditMarkdown
        case #selector(commentOnChange): return comparison.commentTitle() != nil
        case #selector(createDecisionRecord): return decisionCandidate != nil
        case #selector(showSummary): return comparison.summaryInput != nil && review?.isComposing != true
        case #selector(summarizeFile): return canAsk && comparison.summaryInput?.hasPatch == true
        #if !APP_STORE
            case #selector(checkTogether): return comparison.canCheckTogether
        #endif
        case #selector(showRelatedPassages(_:)): return canShowRelatedPassages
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
            return canUpdatePullRequest
        case #selector(createPullFromFiles): return canCreatePullFromFiles
        case #selector(createPull), #selector(pullComments):
            return canOpenGitHub
        case #selector(showNotes): return documentURL != nil && review?.isComposing != true
        case #selector(findInDocument(_:)):
            return writer?.validateMenuItem(item) ?? (findTarget?.allowsFindAction(item) == true)
        case #selector(renameDocument(_:)), #selector(trashDocument(_:)): return movableDocument != nil
        case #selector(proposeDocument(_:)): return proposalDocument != nil
        case #selector(goBack(_:)): return history.canGoBack && writer?.canPerformCommands != false
        case #selector(goForward(_:)): return history.canGoForward && writer?.canPerformCommands != false
        case #selector(printMarkdown(_:)): return canPrint
        case #selector(showInFinder(_:)): return availableOriginalURL != nil
        case #selector(toggleChanges(_:)):
            item.title = localized(comparison.isActive ? "toolbar.hideChanges" : "toolbar.compare")
            item.state = comparison.isActive ? .on : .off
            return isInRepository || comparison.isActive
        case #selector(refreshChanges(_:)): return writer == nil && repositoryRoot != nil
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
        case #selector(showDocumentProperties(_:)): return writer == nil && properties.hasProperties
        default: return true
        }
    }

    @objc func showDocumentProperties(_ sender: Any?) { properties.toggle() }

    override func newWindowForTab(_ sender: Any?) {
        guard root != nil, window?.attachedSheet == nil else { return }
        onNewTab?()
    }

    @objc func showInFinder(_ sender: Any?) {
        guard window?.attachedSheet == nil, let url = availableOriginalURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private var canPrint: Bool {
        writer == nil && (comparison.isActive ? comparison.canPrint : readingSource != nil)
    }

    @objc func printMarkdown(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, canPrint,
            let operation = comparison.isReady ? comparison.printOperation() : comparison.focusedReader.printOperation()
        else { return }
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
        if item.itemIdentifier == Self.pullID {
            if let pull = activePull {
                let label: String
                let samePull = pullCommentsRoot == repositoryRoot && pullCommentsIdentity?.matches(pull) == true
                if samePull && pullCommentsLoading {
                    label = pullRequestString("loadingComments")
                } else if samePull && pullCommentsFailed {
                    label = pullRequestString("commentsUnavailable")
                } else if samePull, let list = pullCommentsCache, list.pull.matches(pull) {
                    label =
                        list.openCount.map { String(format: pullRequestString("threadCount"), list.items.count, $0) }
                        ?? String(format: pullRequestString("commentCount"), list.items.count)
                } else {
                    label = PullRequestWorkspace.Action.comments.title
                }
                item.label = label
                item.toolTip = label
                item.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: label)
                item.action = #selector(pullComments)
            } else {
                let label = PullRequestWorkspace.Action.open.title
                item.label = label
                item.toolTip = label + " (⇧⌘P)"
                item.image = NSImage(systemSymbolName: "arrow.triangle.pull", accessibilityDescription: label)
                item.action = #selector(reviewPullRequest)
            }
            return canOpenGitHub || canChoosePullRepository
        }
        if item.itemIdentifier == Self.compareID {
            return window?.attachedSheet == nil && (documentURL != nil || writer != nil)
        }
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
        if let writer, toolbar.identifier == "DocumentationEditing" {
            var navigation = [Self.sidebarID]
            if editingNavigator != nil { navigation += [Self.historyID, Self.pathID] }
            navigation += [.flexibleSpace, Self.compareID]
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
            Self.commentID, Self.assistantID, Self.findID, Self.moreID,
            .toggleInspector,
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
            item.visibilityPriority = .init(rawValue: 1700)
            item.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: sidebarTitle)
            item.label = sidebarTitle
            item.paletteLabel = sidebarTitle
            item.toolTip = sidebarTitle
            item.target = self
            item.action = #selector(toggleSidebar(_:))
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
            item.target = self
            item.action = #selector(reviewPullRequest)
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
            item.visibilityPriority = .init(rawValue: 1800)
            return item
        case Self.compareID:
            var titles = [guidanceString("Read"), localized("Edit")]
            if ReaderDistribution.current.supportsExternalTools { titles.append(guidanceString("Compare")) }
            let item = NSToolbarItemGroup(
                itemIdentifier: identifier, titles: titles, selectionMode: .selectOne,
                labels: titles, target: self, action: #selector(toggleChanges(_:)))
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
            item.selectedIndex = mode.rawValue
            return item
        default: return writer?.toolbar(toolbar, itemForItemIdentifier: identifier, willBeInsertedIntoToolbar: flag)
        }
    }

    private func previewDiagram(_ url: URL) {
        let file = url.standardizedFileURL
        guard let window, window.attachedSheet == nil, let root = treeRoot,
            file.isFileURL, ReaderMedia.isMermaidFile(file),
            file.pathComponents.starts(with: root.pathComponents), file.pathComponents.count > root.pathComponents.count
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

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        writer?.windowShouldClose(sender) ?? canLeaveDocument()
    }

    func windowWillClose(_ notification: Notification) {
        relatedPassages.cancel()
        comparison.stopReadingHistory()
        writer?.detach()
        writer = nil
        onEditMarkdown = nil
        onEditPullComment = nil
        onFileAction = nil
        sidebar.summary.overview.reset()
        review?.dismissComposer()
        chat?.assistant.close()
        chatDrafts.removeAll()
        reviewFlow.close()
        cancelStatusRequest()
        diagramPreview?.cancel()
        for controller in Array(mediaWindows.values) { controller.close() }
        didClose?()
    }

    func folderAccessChanged() {
        relatedPassages.cancel()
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
        guard pendingBranchRefresh != nil || pendingSaveRefresh != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.refreshSavedDocument() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        comparison.timeline.recordVisit()
        gitHub.refresh(root: repositoryRoot, force: true)
        refreshSavedDocument()
        guard writer == nil, review?.isComposing != true else { return }
        if window?.attachedSheet == nil { reviewFlow.inspect(returning: true) }
        refreshIfChanged()
        updateReviewActions()
        // Dismissing a PR sheet makes this window key while its first file is still loading.
        // An automatic working-copy refresh would cancel the user's comparison request.
        if !comparison.isActive, statusRequest == nil || statusRoot != repositoryRoot { refreshFileStatuses() }
    }
}

extension ReaderWindow {
    var activeCommentIntent: ReviewIntent? { review?.guidedIntent }

    private func configureCommentModes(_ controller: ReviewController) {
        controller.onStateChange = { [weak self] in
            self?.updateGuidance()
            if self?.pendingSaveRefresh != nil || self?.pendingBranchRefresh != nil {
                DispatchQueue.main.async { self?.refreshSavedDocument() }
            }
        }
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
            reviewSidebar.setNotesVisible(visible && !outline.isCollapsed && writer == nil)
            updateGuidance()
        }
        sidebar.onNavigationChange = { [weak self] in self?.inspectorChanged() }
        sidebar.attachNotes(reviewSidebar.notesView)
        // AppKit can deliver this from a nested layout or sheet callback.
        // Read the settled state after the current transition finishes.
        inspectorObservation = outline.observe(\.isCollapsed) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let visible = !self.outline.isCollapsed
                self.reviewSidebar.setNotesVisible(visible && self.sidebar.showsNotes && self.writer == nil)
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
        } else {
            tab = .outline
        }
        return InspectorState(collapsed: outline.isCollapsed, tab: tab)
    }

    private func inspectorChanged() {
        if comparison.isActive { followComparison = sidebar.showsChat }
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
        reviewSidebar.repositoryNavigation.isEnabled = writer == nil && !review.isComposing && !reviewFlow.isWaiting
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
