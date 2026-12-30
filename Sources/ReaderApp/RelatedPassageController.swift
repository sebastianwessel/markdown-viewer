import AppKit
import CryptoKit
import ReaderRendering
import SwiftUI

func passageString(_ key: String) -> String {
    localized(key, table: "RelatedPassages")
}

extension ReaderWindow {
    var exploreActive: Bool { relatedPassages.isExploring }
    var exploreAvailable: Bool { relatedPassages.hasWorkspace || exploreRoot != nil || knowledgeRoot != nil }

    @objc func enterExploreMode(_ sender: Any?) {
        guard exploreAvailable, window?.attachedSheet == nil else { return }
        // A mode change is navigation. Only an explicit passage action can
        // replace this tab's investigation, even after Compare selects a change.
        if relatedPassages.hasWorkspace {
            if exploreActive && (relatedPassages.isPinned || relatedPassages.folder != nil) {
                return revealExploration()
            }
            return relatedPassages.resumeWorkspace()
        }
        if knowledgeRoot != nil, exploreRoot == nil {
            return checkFolder(nil)
        }
        relatedPassages.show(fromToolbar: true)
    }

    func leaveExploreMode() {
        relatedPassages.cancel()
    }

    var canShowRelatedPassages: Bool {
        writer?.isViewingBaseline != true
            && ((relatedPassages.root != nil && !comparison.isActive) || captureExploreAnchor() != nil)
    }
    var canReviewImpact: Bool { relatedPassages.root != nil && writer?.hasChanges == true }

    func appendExploreCommands(to menu: NSMenu) {
        let resume =
            relatedPassages.hasWorkspace && !relatedPassages.isPinned
            && (relatedPassages.folder == nil || !exploreActive)
        if resume {
            let item = menu.addItem(
                withTitle: passageString("resume"), action: #selector(resumeExploration(_:)), keyEquivalent: "e")
            item.keyEquivalentModifierMask = [.command, .option]
            item.target = self
        }
        guard !isWelcome, writer?.isViewingBaseline != true else { return }
        let selection = captureExploreAnchor()
        if let selection {
            if relatedPassages.matches(selection), relatedPassages.chat?.hasConversation != false { return }
        } else if relatedPassages.root == nil || resume || exploreActive || comparison.isActive {
            return
        }
        let title = passageString(selection == nil ? "related" : "exploreSelection")
        let item = menu.addItem(withTitle: title, action: #selector(showRelatedPassages(_:)), keyEquivalent: "")
        item.target = self
        if selection != nil { item.toolTip = relatedPassages.selectionHelp }
    }

    @objc func showRelatedPassages(_ sender: Any?) { relatedPassages.show(explainSelection: true) }

    @objc func reviewImpact(_ sender: Any?) {
        guard canReviewImpact else { return }
        relatedPassages.show(impact: true)
    }
}

/// One in-memory investigation belongs to this tab, independently of the
/// current selection, the inspector page and the ordinary Assistant.
@MainActor
final class RelatedPassageController: NSObject, NSPopoverDelegate {
    var selectionHelp: String? {
        passageString(root == nil ? "selectionOnlyHelp" : "selectionHelp")
    }

    private weak var owner: ReaderWindow?
    private weak var paperView: NSView?
    private var worker: Task<Void, Never>?
    private var lookupFix: Task<Void, Never>?
    var chatServices = ReviewAssistant.Services()
    var openInSelectedFolder: ((URL, URL) -> ReaderWindow?)?
    private var cache: RelatedPassageIndex?
    // Leaving Explore drops its results but keeps the saved pages of this
    // grant. The next search checks every file version before reusing one.
    private(set) var savedPages: PassageLibrary?
    private var popover: NSPopover?
    private var popoverRequest: Request?
    private var suspended = false
    private var choosingFolder = false
    private var savedResults: RelatedPassageList.Bookmark?
    private var revision = UUID()

    private var pendingExplanation = DeferredAssistantCommand<(revision: UUID, recipient: AssistantModel?)>()

    func cancelSelectionExplanation() {
        guard pendingExplanation.isPending else { return }
        pendingExplanation.cancel()
        if worker == nil {
            list?.finishActivity()
            list?.preparingChat = false
        }
    }

    /// Cancel only the check that owns the visible progress line. Preserve
    /// the pin, chat and previous choices for an explicit retry.
    private func startLocalCheck(_ title: String) -> UUID {
        worker?.cancel()
        let token = UUID()
        revision = token
        list?.showActivity(title) { [weak self] in
            guard let self, self.revision == token, self.worker != nil else { return }
            self.stopLocalCheck()
            if self.list?.sourcesReady == true || self.list?.needsRecheck == true {
                self.list?.notice(assistantString("Stopped."))
            } else {
                self.failSearch(assistantString("Stopped."))
            }
        }
        return token
    }

    private struct ReturnPoint {
        let id = UUID()
        let document: URL
        let folder: URL
        let heading: String?
        let bookmark: RelatedPassageList.Bookmark?
        let pinned: Bool
        let selection: NSRange
        let viewport: CGPoint
        let digest: SHA256.Digest
    }
    private var positions = [ReturnPoint]()
    private(set) var list: RelatedPassageList?

    init(owner: ReaderWindow) { self.owner = owner }

    var root: URL? { owner?.exploreRoot }

    private final class Workspace {
        let anchor: ExploreAnchor
        var bookmark: RelatedPassageList.Bookmark?
        var bookmarkMatchesChat = false
        var chat: ExploreChat?
        // A tab or sidebar can temporarily leave room for only one column.
        // Only a reader action changes the preferred layout.
        var prefersExpanded = false
        // Open directly on the existing Assistant surface. Showing it never
        // sends a request. Visiting Sources records the reader’s own choice.
        var discussing = true
        var evidence: [RelatedPassage] = []
        var decision: SuggestionDecision?
        var retainedScope = false
        var needsRanking = false
        init(_ anchor: ExploreAnchor) { self.anchor = anchor }
    }

    private(set) var folder: FolderReview?
    private weak var folderView: NSView?
    private var workspace: Workspace?
    var investigationIdentity: AnyObject? {
        if let folder { return folder }
        if suspended, let popoverRequest, !valid(popoverRequest) { return nil }
        // A whole-document search or draft impact check lives only as long
        // as its results. A hidden conversation is a different investigation.
        if !isPinned, let list { return list }
        return workspace
    }
    private(set) var isExploring = false {
        didSet {
            guard isExploring != oldValue else { return }
            owner?.refreshModePicker()
            owner?.updateTabTitle()
        }
    }
    private(set) var isPinned = false
    private var comparisonIntroduction: UUID?
    var showsCurrentComparisonIntroduction: Bool {
        guard let comparisonIntroduction else { return false }
        return owner?.comparison.summaryInput?.id == comparisonIntroduction
    }
    var chat: ExploreChat? { workspace?.chat }
    var hasWorkspace: Bool {
        if let folder { return folder.authorized }
        guard let owner, let pinned = workspace?.anchor else { return false }
        guard let root = pinned.root else {
            return owner.openedProjectRoot == nil && owner.documentURL == pinned.document
        }
        guard owner.projectAccessCurrent, let grant = owner.openedProjectRoot else { return false }
        return root == owner.relatedDocumentRoot && root.isWithin(grant)
    }

    func discardWorkspace() {
        cancel()
        folder = nil
        workspace?.chat?.close()
        workspace = nil
        savedPages = nil
        positions.removeAll()
        owner?.refreshModePicker()
    }

    func resumeWorkspace() {
        if let folder, hasWorkspace { return showFolder(folder.root) }
        guard let workspace, let owner, hasWorkspace, owner.window?.attachedSheet == nil else { return }
        cancel()
        present(request(for: workspace.anchor), restoring: workspace.bookmark, resuming: true)
    }

    func panesDidResize() {
        guard isPinned, let owner, let workspace, let list, list.expand != nil else { return }
        let available = owner.canExpandExplore
        guard list.allowsExpansion != available else { return }
        list.allowsExpansion = available
        setExpanded(available && workspace.prefersExpanded, in: list, owner: owner)
    }

    private func toggleExpansion() {
        guard let owner, let workspace, let list, isPinned, popoverRequest == nil,
            list.expanded || owner.canExpandExplore
        else { return }
        workspace.prefersExpanded = !list.expanded
        setExpanded(workspace.prefersExpanded, in: list, owner: owner)
    }

    private func setExpanded(_ expanded: Bool, in list: RelatedPassageList, owner: ReaderWindow) {
        guard list.expanded != expanded else { return }
        if expanded { owner.expandExplore(true) }
        list.expanded = expanded
        if expanded { resumeVisibleChat() } else { owner.expandExplore(false) }
    }

    // Discussing tracks the front column in compact mode. In expanded
    // mode a remounted transcript also needs live citations beside the list.
    private func resumeVisibleChat() {
        guard let workspace, let list, let chat = workspace.chat,
            list.expanded || workspace.discussing, chat.view.isDescendant(of: list.view),
            chat.view.window != nil, !chat.view.isHiddenOrHasHiddenAncestor
        else { return }
        chat.resume()
    }

    private func returnToPin() {
        guard let owner, let workspace else { return }
        let pin = workspace.anchor
        if owner.documentURL != pin.document && !pin.isDraft && !pin.isComparison {
            owner.navigate(to: pin.document)
            resumeWorkspace()
        }
        if !owner.restoreExploreAnchor(pin) { list?.notice(passageString("stale")) }
    }

    func selectionAction() -> (title: String, perform: () -> Void)? {
        guard let owner, !owner.comparison.isActive, let pin = owner.captureExploreAnchor()
        else { return nil }
        let surface = owner.writer?.draftSurface ?? owner.reader
        surface.selectionRelatedHelp = selectionHelp
        return (
            passageString("related"),
            { [weak self, weak surface] in
                guard let self, let owner = self.owner, let surface,
                    surface === (owner.writer?.draftSurface ?? owner.reader),
                    owner.exploreAnchorIsCurrent(pin), owner.captureExploreAnchor()?.range == pin.range
                else { return }
                self.show(explainSelection: true)
            }
        )
    }

    func headingAction(id: String) -> (title: String, perform: () -> Void)? {
        guard let root, let owner else { return nil }
        let url = owner.documentURL
        return (
            passageString("related"),
            { [weak self] in
                guard let self, self.root == root, self.owner?.documentURL == url else { return }
                self.show(heading: id)
            }
        )
    }

    func hasReturn(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return positions.contains { $0.id == id && $0.bookmark != nil }
    }

    func restoreSelection(returning: UUID?) {
        cancel()
        guard let returning, let index = positions.firstIndex(where: { $0.id == returning }) else { return }
        resume(positions.remove(at: index))
    }

    private func resume(_ point: ReturnPoint) {
        guard let owner, owner.documentURL == point.document, let source = owner.readingSource,
            owner.writer == nil, root == point.folder, point.digest == SHA256.hash(data: Data(source.utf8)),
            Range(point.selection, in: owner.reader.textView.string) != nil
        else { return }
        owner.reader.textView.setSelectedRange(point.selection)
        owner.window?.makeFirstResponder(owner.reader.textView)
        if point.pinned {
            resumeWorkspace()
        } else if let bookmark = point.bookmark {
            show(heading: point.heading, restoring: bookmark)
        }
        owner.reader.restoreScrollPosition(point.viewport)
    }

    /// Saving an approved edit reloads the reader. Keep the invalidated
    /// conversation attached so Check Again can revisit its exact excerpts.
    /// Never carry it across navigation, permission changes or snapshots.
    func documentWillChange(reloading url: URL?) {
        guard let url, url == workspace?.anchor.document, isPinned, list?.needsRecheck == true,
            savedConversation != nil
        else { return cancel() }
    }

    private var savedConversation: ExploreChat? {
        guard hasWorkspace, let workspace, let chat = workspace.chat, chat.assistant.analysis.stale,
            let project = chat.assistant.project, project.excerptsOnly, !project.files.contains(where: \.snapshot),
            let root = workspace.anchor.root, owner?.knowledgeRoot == root,
            !workspace.anchor.isDraft, !workspace.anchor.historical,
            owner?.documentURL == workspace.anchor.document, project.files.first?.url == workspace.anchor.document
        else { return nil }
        return chat
    }

    private func showSavedConversation(_ chat: ExploreChat) {
        closePapers()
        stopLocalCheck()
        clearReviewFix()
        cache = nil
        workspace?.discussing = true
        list?.showChangedSources(chat.view)
        chat.resume()
    }

    private func stopLocalCheck() {
        revision = UUID()
        worker?.cancel()
        worker = nil
        cancelSelectionExplanation()
        list?.finishActivity()
    }

    func cancel(restoreCollapse: Bool = true) {
        closePapers()
        stopLocalCheck()
        comparisonIntroduction = nil
        folder?.pause()
        if let folderView { owner?.hideFolderReview(folderView) }
        folderView = nil
        let wasExploring = isExploring
        isExploring = false
        if isPinned, let workspace {
            if let list, !list.rows.isEmpty {
                workspace.bookmark = list.bookmark()
                workspace.bookmarkMatchesChat = workspace.chat.map { sameScope(checkedPassages, chat: $0) } ?? false
            }
            workspace.chat?.pause()
            list?.unmount()
            workspace.chat?.view.removeFromSuperview()
            isPinned = false
        }
        list?.dismiss = nil
        if (wasExploring && folder == nil) || list != nil { owner?.closeDiscovery(restoreCollapse: restoreCollapse) }
        list?.reload = nil
        list?.open = nil
        list?.include = nil
        list?.onExplain = nil
        list?.switchSurface = nil
        lookupFix?.cancel()
        lookupFix = nil
        list?.review.openFix = nil
        list?.scopeChanged = nil
        list?.end = nil
        list?.expand = nil
        list?.returnToPin = nil
        let old = popover
        suspended = false
        popoverRequest = nil
        savedResults = nil
        popover = nil
        old?.close()
        list = nil
        cache = nil
    }

    func popoverDidClose(_ notification: Notification) {
        guard let popover, popover === notification.object as? NSPopover else { return }
        let target = owner?.writer?.visibleText ?? owner?.reader.textView
        cancel()
        if let target { owner?.window?.makeFirstResponder(target) }
    }

    // AppKit dismisses a transient popover when the source tab takes focus.
    // Detach it first so this visit cannot be mistaken for an explicit close.
    func suspendSourcePopover() {
        guard let panel = popover, popoverRequest != nil, let list else { return }
        cancelSelectionExplanation()
        if !list.rows.isEmpty { savedResults = list.bookmark() }
        if isPinned { chat?.pause() }
        popover = nil
        panel.delegate = nil
        panel.animates = false
        panel.close()
        panel.contentViewController = nil
        suspended = true
    }

    func resumeSourcePopover(afterRestoring decision: EvidenceAction? = nil) {
        guard suspended, !choosingFolder, paperView == nil, let request = popoverRequest, let list, let owner,
            let host = owner.window,
            host.tabGroup == nil || host.tabGroup?.selectedWindow === host
        else { return }
        suspended = false
        guard request.root == nil || owner.projectAccessCurrent, valid(request) else { return cancel() }
        let text = owner.writer?.visibleText ?? owner.comparison.focusedReader.textView
        if isPinned { list.unmount() }
        list.fail(relatedString("searching"))
        load(request, restoring: savedResults, afterRestoring: decision)
        presentPopover(list, over: text, size: NSSize(width: 456, height: 510), resuming: true)
    }

    private struct Request: Sendable {
        let root: URL?
        let document: URL
        let source: String
        let saved: String?
        let range: NSRange?
        let heading: String?
        let impact: Bool
        var pinned: ExploreAnchor? = nil
        var evidence: [RelatedPassage] = []

        func search(
            previous: RelatedPassageIndex?, pages: PassageLibrary?, validating: [RelatedPassage]?,
            session: KnowledgeSession?
        ) async throws -> (RelatedPassageIndex?, RelatedPassage?) {
            var prepared = previous?.library ?? pages
            if let root, prepared == nil, validating == nil { prepared = await session?.preparedPages(in: root) }
            try Task.checkCancellation()
            let baseline = saved ?? source
            let bytes = try ReaderFileData.read(document, maximumBytes: 512 * 1024, requireSingleLink: true)
            guard let original = String(data: bytes, encoding: .utf8),
                pinned?.historical == true
                    || (saved == nil ? original : MarkdownDraft.normalized(original)).utf8.elementsEqual(baseline.utf8)
            else {
                throw CocoaError(.fileReadUnknown)
            }
            // A file opened on its own authorizes neither a folder inventory
            // nor evidence outside the marked range, including on refresh.
            guard let root else {
                guard let pinned, pinned.root == nil, pinned.range == range,
                    let span = Range(pinned.range, in: source),
                    validating?.isEmpty != false, evidence.isEmpty
                else { throw CocoaError(.fileReadNoPermission) }
                let selection = RelatedPassage(
                    url: document, bytes: Data(source.utf8), range: pinned.range, quote: String(source[span]),
                    heading: nil, metadata: "", reason: .selection, score: 0)
                return (nil, selection)
            }
            // A stale heading must never fall back to an unrelated text selection.
            let selected: NSRange?
            if let heading {
                guard let headingRange = ReaderDraftOutline(source: source).range(for: heading) else {
                    throw CocoaError(.fileReadUnknown)
                }
                selected = headingRange
            } else {
                selected = range
            }
            let span = selected.flatMap { Range($0, in: source) }
            if selected != nil && span == nil { throw CocoaError(.fileReadUnknown) }
            if impact {
                let change = RelatedPassageIndex.impact(before: baseline, current: source)
                return (
                    try RelatedPassageIndex.scan(
                        root: root, document: document, source: source,
                        focus: change.focus, focusRange: change.anchor, previous: prepared, impact: true), nil
                )
            }
            if let validating, let previous {
                let context = AssistantRelatedContext(
                    document: document, source: source, root: root, included: [document])
                if try previous.stillAdmitted(for: context, range: selected) {
                    guard validating.allSatisfy({ $0.reason == .selection || $0.current }) else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    guard saved == nil || pinned != nil, let selected, let span, !span.isEmpty else {
                        return (previous, nil)
                    }
                    return (
                        previous,
                        previous.selection(
                            in: document, range: selected, text: String(source[span]),
                            bytes: pinned == nil ? bytes : Data(source.utf8))
                    )
                }
            }
            let subject = span.map { String(source[$0]) } ?? ""
            let result = try RelatedPassageIndex.scan(
                root: root, document: document, source: source,
                focus: subject, focusRange: selected, previous: prepared, includeAdditional: pinned != nil,
                includeOrigin: pinned != nil && pinned?.historical == false && pinned?.saved == nil
            ).including(evidence)
            guard saved == nil || pinned != nil, let selected, let span, !span.isEmpty else { return (result, nil) }
            let selection = result.selection(
                in: document, range: selected, text: String(source[span]),
                bytes: pinned == nil ? bytes : Data(source.utf8))
            return (pinned == nil ? result : result.suggesting(for: selection), selection)
        }
    }

    private func request(for pin: ExploreAnchor) -> Request {
        Request(
            root: pin.root, document: pin.document, source: pin.source, saved: pin.saved,
            range: pin.contextRange, heading: nil, impact: false, pinned: pin, evidence: workspace?.evidence ?? [])
    }

    private var canAttach: Bool {
        guard let owner, owner.writer == nil, owner.canAsk, owner.allowsProjectSuggestions else { return false }
        return owner.activeAssistant?.canReplaceDraft != false
    }

    fileprivate func matches(_ pin: ExploreAnchor) -> Bool {
        guard let prior = workspace?.anchor else { return false }
        return pin.document == prior.document && pin.root == prior.root
            && (!pin.requiresSourcePreview || prior.requiresSourcePreview)
            && pin.range == prior.range && pin.isDraft == prior.isDraft && pin.previous == prior.previous
            && pin.comparisonID == prior.comparisonID && pin.source.utf8.elementsEqual(prior.source.utf8)
            && owner?.exploreAnchorIsCurrent(prior) == true
    }

    func show(
        heading: String? = nil, impact: Bool = false, restoring: RelatedPassageList.Bookmark? = nil,
        fromToolbar: Bool = false, explainSelection: Bool = false
    ) {
        guard let owner, let document = owner.documentURL else { return }
        if !impact, heading == nil, let pin = owner.captureExploreAnchor() {
            if matches(pin) {
                if isPinned, list != nil { owner.revealExploration() } else { resumeWorkspace() }
                if explainSelection, isPinned, chat?.hasConversation != true {
                    workspace?.discussing = true
                    pendingExplanation.prepare((revision, nil), defaults: chatServices.defaults)
                    if let chat, list?.sourcesReady == true {
                        if chat.assistant.explorationProvider != nil { discuss(true) }
                        explainSelectionIfReady(chat)
                    }
                }
                return
            }
            if let chat, chat.hasConversation {
                confirmReplacement(of: chat) { [weak self] in
                    guard let self, self.owner?.exploreAnchorIsCurrent(pin) == true else { return }
                    self.begin(pin, explain: explainSelection)
                }
            } else {
                begin(pin, explain: explainSelection)
            }
            return
        }
        guard let root else { return }
        if fromToolbar && isExploring { return owner.revealExploration() }
        if fromToolbar && owner.comparison.isActive {
            showComparisonIntroduction(in: owner)
            return
        }
        guard !owner.comparison.isActive, let original = owner.readingSource else { return }
        let writer = owner.writer
        guard
            impact || heading != nil
                || (writer?.isViewingBaseline != true
                    && (writer?.visibleText ?? owner.reader.textView).selectedRange().length == 0)
        else {
            return
        }
        cancel()
        present(
            Request(
                root: root, document: document, source: writer?.editor.string ?? original,
                saved: writer?.draft.text, range: nil, heading: heading, impact: impact), restoring: restoring)
    }

    private func showComparisonIntroduction(in owner: ReaderWindow) {
        cancel()
        comparisonIntroduction = owner.comparison.summaryInput?.id
        let hint = NSTextField(wrappingLabelWithString: passageString("choosePassage"))
        hint.textColor = .secondaryLabelColor
        hint.font = .preferredFont(forTextStyle: .callout)
        hint.setContentCompressionResistancePriority(.required, for: .vertical)
        let intro = NSView()
        hint.translatesAutoresizingMaskIntoConstraints = false
        intro.addSubview(hint)
        NSLayoutConstraint.activate([
            hint.leadingAnchor.constraint(equalTo: intro.leadingAnchor, constant: ReaderChrome.inset),
            hint.trailingAnchor.constraint(equalTo: intro.trailingAnchor, constant: -ReaderChrome.inset),
        ])
        let centered = hint.centerYAnchor.constraint(equalTo: intro.centerYAnchor)
        centered.isActive = true
        isExploring = true
        let docked = owner.dockDiscovery(intro) { assistant in
            centered.isActive = false
            assistant.translatesAutoresizingMaskIntoConstraints = false
            intro.addSubview(assistant)
            NSLayoutConstraint.activate([
                hint.topAnchor.constraint(equalTo: intro.topAnchor, constant: ReaderChrome.gap),
                assistant.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: ReaderChrome.gap),
                assistant.leadingAnchor.constraint(equalTo: intro.leadingAnchor),
                assistant.trailingAnchor.constraint(equalTo: intro.trailingAnchor),
                assistant.bottomAnchor.constraint(equalTo: intro.bottomAnchor),
            ])
        }
        if !docked {
            let controller = NSViewController()
            controller.view = intro
            presentPopover(
                controller, over: owner.comparison.focusedReader.textView,
                size: NSSize(width: 316, height: 110), resuming: true)
        }
    }

    private func confirmReplacement(of previous: ExploreChat, proceed: @escaping () -> Void) {
        guard let window = owner?.window, window.attachedSheet == nil else { return }
        let alert = NSAlert.reviewConfirmation(
            passageString("replace"), detail: passageString("replaceInfo"), action: passageString("start"))
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertSecondButtonReturn, self?.chat === previous else { return }
            proceed()
        }
    }

    func startReview(_ pin: ExploreAnchor, evidence: [RelatedPassage], retained: Bool, needsRanking: Bool) {
        begin(pin, evidence: evidence, retained: retained, needsRanking: needsRanking)
    }

    private func chooseFolder(for pin: ExploreAnchor) {
        guard let window = owner?.window, window.attachedSheet == nil, pin.canIncludeFolder, matches(pin) else {
            list?.notice(passageString("stale"))
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.directoryURL = pin.document.deletingLastPathComponent()
        panel.prompt = passageString("explainWithFolder")
        panel.message = String.localizedStringWithFormat(passageString("folderHelp"), pin.document.lastPathComponent)
        // A transient Explore popover would otherwise be dismissed as the
        // folder picker takes focus, losing the pending action on small windows.
        choosingFolder = true
        suspendSourcePopover()
        panel.beginSheetModal(for: window) { [weak self, weak workspace] result in
            guard let self else { return }
            self.choosingFolder = false
            guard let workspace, self.workspace === workspace else { return }
            if result == .OK, let url = panel.url { self.includeFolder(url) }
            self.resumeSourcePopover()
        }
    }

    /// Opening a file never grants access to its neighbours. Give the
    /// expanded explanation its own tab and leave the first chat intact.
    func includeFolder(_ url: URL) {
        guard let pin = workspace?.anchor, let list, isPinned, pin.canIncludeFolder, matches(pin), list.sourcesReady,
            chat?.assistant.explorationIsCurrent != false
        else {
            list?.notice(passageString("stale"))
            return
        }
        let folder = url.standardizedFileURL.resolvingSymlinksInPath()
        guard pin.document.isWithin(folder), AssistantProjectSearch.canSuggest(in: folder),
            let identity = ProjectFolderIdentity(folder)
        else {
            let message = passageString("folderRequired")
            list.notice(String.localizedStringWithFormat(message, pin.document.lastPathComponent))
            return
        }
        let recipient = chat?.assistant.explorationProvider
        guard let target = openInSelectedFolder?(pin.document, folder), target !== owner,
            target.openedProjectRoot == folder, target.projectIdentity == identity,
            let expanded = pin.restoringSelection(in: target)
        else {
            list.notice(passageString("unavailable"))
            return
        }
        // A tab can have a different provider from the default for new chats.
        // Never send the broader context to a different recipient automatically.
        target.relatedPassages.begin(expanded, explain: recipient != nil, recipient: recipient)
    }

    func showFolder(_ root: URL, destination: FolderReview.Destination = .resume) {
        guard let owner, owner.knowledgeRoot == root, owner.window?.attachedSheet == nil, workspace == nil else {
            return
        }
        if isExploring, folder?.root == root {
            folder?.open(destination)
            return
        }
        cancel()
        if folder?.root != root || folder?.authorized != true { folder = FolderReview(root: root, owner: owner) }
        guard let model = folder else { return }
        model.onClose = { [weak self] in self?.cancel() }
        let view = InspectorHost(rootView: FolderReviewPane(model: model))
        view.sizingOptions = []
        folderView = view
        isExploring = true
        owner.displayFolderReview(view, folder: model)
        model.activate(destination)
    }

    private func begin(
        _ pin: ExploreAnchor, evidence: [RelatedPassage] = [], retained: Bool = false,
        needsRanking: Bool = false, explain: Bool = false, recipient: AssistantModel? = nil
    ) {
        let pages = savedPages
        discardWorkspace()
        savedPages = pages
        workspace = Workspace(pin)
        workspace?.evidence = evidence
        workspace?.retainedScope = retained
        workspace?.needsRanking = needsRanking
        present(request(for: pin))
        if explain, isPinned {
            pendingExplanation.prepare((revision, recipient), defaults: chatServices.defaults)
        }
    }

    private func present(_ request: Request, restoring: RelatedPassageList.Bookmark? = nil, resuming: Bool = false) {
        guard let owner else { return }
        let text =
            owner.writer?.visibleText
            ?? (owner.comparison.isActive ? owner.comparison.focusedReader.textView : owner.reader.textView)
        guard text.window != nil else { return }
        isPinned = request.pinned != nil
        // Draft impact results use the same source tabs and Back route as
        // other local searches. The draft stays mounted in this tab.
        isExploring = true
        let content = RelatedPassageList()
        list = content
        content.presentCanvas = { [weak self, weak content] pages in
            guard let self, let content, self.list === content else { return false }
            return self.showPapers(pages, in: content)
        }
        content.configure(
            root: request.root, impact: request.impact, canAttach: isPinned || canAttach, document: request.document)
        var embedAssistant: ((NSView) -> Void)?
        if !isPinned, !request.impact, request.heading == nil {
            embedAssistant = { content.installDocumentChat($0) }
            content.checkFolder = { [weak owner] in owner?.checkFolder(nil) }
        }
        content.reload = { [weak self] in
            guard let self else { return }
            self.cancelSelectionExplanation()
            // A saved conversation stays frozen in this tab, including any
            // unsent question. Only its last reviewed excerpts can be revisited.
            if self.list?.needsRecheck == true {
                return self.recheck()
            }
            // After a failed visit, recover the unchanged checks here first.
            if self.isPinned, self.savedResults == nil, self.owner?.onOpenSourceTab != nil,
                let assistant = self.chat?.assistant, assistant.canReplaceDraft,
                let project = assistant.project, !project.current, !project.files.contains(where: \.snapshot)
            {
                return self.recheck()
            }
            self.load(request)
        }
        content.open = { [weak self] passage in
            guard let self else { return }
            if passage.reason == .selection, let anchor = request.pinned {
                // A saved source can open beside the papers. Only the original
                // surface can reveal a draft, historical side or standalone pin.
                if self.paperView != nil, anchor.root != nil, !anchor.isDraft, !anchor.isComparison,
                    self.owner?.onOpenSourceTab != nil, self.valid(request)
                {
                    self.open(passage)
                } else {
                    self.closePapers()
                    self.returnToPin()
                }
            } else {
                self.validate(request, chosen: [passage], attach: false)
            }
        }
        content.include = { [weak self] passages in self?.validate(request, chosen: passages, attach: true) }
        if let pin = request.pinned {
            content.pin(pin)
            if openInSelectedFolder != nil, pin.canIncludeFolder {
                content.offerFolder { [weak self] in self?.chooseFolder(for: pin) }
            }
            content.canDiscuss = false
            content.preparingChat = workspace?.discussing == true
            content.onExplain = { [weak self] in
                #if !APP_STORE
                    if let self, let list, let chat, list.offerSetup, !chat.assistant.explorationAvailable {
                        self.cancelSelectionExplanation()
                        self.workspace?.discussing = true
                        chat.assistant.showToolSetup()
                        return
                    }
                #endif
                guard let self, let list, let chat, list.explainTitle != nil,
                    chat.assistant.explorationProvider != nil, !chat.hasConversation,
                    sameScope(checkedPassages, chat: chat)
                else { return }
                guard chat.assistant.explorationIsCurrent else {
                    list.notice(passageString("changed"))
                    return
                }
                discuss(true)
                chat.assistant.explainExploration()
            }
            content.returnToPin = { [weak self] in self?.returnToPin() }
            content.end = { [weak self] in self?.discardWorkspace() }
            content.scopeChanged = { [weak self] checked in
                self?.cancelSelectionExplanation()
                guard let self else { return }
                self.closePapers()
                self.updateReviewFix()
                guard let chat = self.workspace?.chat else { return }
                let adopt = { !chat.hasConversation && chat.update(passages: checked) }
                if self.sameScope(checked, chat: chat) || adopt() { return self.mountChat() }
                // Never leave an active send button beside a different set of check marks.
                chat.pause()
                self.list?.explainTitle = nil
                self.list?.unmount()
                // Stopping a first request can free the chat for the new checks.
                if adopt() { self.mountChat() }
            }
            content.switchSurface = { [weak self] discussing in
                self?.cancelSelectionExplanation()
                guard let self, self.isPinned else { return }
                if discussing, self.chat.map({ !self.sameScope(self.checkedPassages, chat: $0) }) ?? true {
                    self.validate(request, chosen: self.checkedPassages, attach: true)
                } else {
                    self.discuss(discussing)
                }
            }
        }
        content.dismiss = { [weak self] in
            guard let self else { return }
            if self.isPinned && self.list?.expanded == true {
                self.toggleExpansion()
                return
            }
            self.cancel()
            if let owner = self.owner {
                owner.window?.makeFirstResponder(owner.writer?.visibleText ?? owner.comparison.focusedReader.textView)
            }
        }
        if owner.dockDiscovery(content.view, embedAssistant: embedAssistant) {
            if isPinned || embedAssistant != nil { content.didDock() }
            content.initialFocus = owner.window?.firstResponder
            if isPinned {
                content.expand = { [weak self] in self?.toggleExpansion() }
                panesDidResize()
            }
            load(request, restoring: restoring)
            return
        }
        popoverRequest = request
        presentPopover(content, over: text, size: NSSize(width: 456, height: 510), resuming: resuming)
        load(request, restoring: restoring)
    }

    private func closePapers() {
        if let paperView { owner?.dismissEvidence(paperView) }
    }

    private func showPapers(_ pages: EvidencePages, in content: RelatedPassageList) -> Bool {
        guard let owner, let window = owner.window, window.attachedSheet == nil,
            content.view.window === window || popover?.contentViewController === content
        else { return false }
        var presentation = pages
        var pending: EvidenceAction?
        if popover != nil {
            // Closing the canvas rebuilds a narrow popover's source list.
            // Keep the decision with this presentation until its checks finish.
            presentation.stageDecision = { pending = $0 }
            suspendSourcePopover()
        }
        paperView = owner.presentEvidence(presentation, returningTo: passageString("related")) { [weak self] in
            self?.paperView = nil
            self?.resumeSourcePopover(afterRestoring: pending)
            pending = nil
        }
        if paperView == nil { resumeSourcePopover() }
        return paperView != nil
    }

    private func presentPopover(_ content: NSViewController, over text: NSTextView, size: NSSize, resuming: Bool) {
        guard let owner else { return }
        let panel = NSPopover()
        popover = panel
        panel.delegate = self
        panel.behavior = .transient
        panel.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.contentViewController = content
        panel.contentSize = size
        let visible = text.visibleRect
        let fallback = NSRect(x: visible.midX, y: visible.midY, width: 1, height: 1)
        let reader = owner.writer?.draftSurface ?? owner.reader
        let anchor =
            text === reader.textView && !resuming
            ? reader.selectionAnchorRect(for: text.selectedRange()) : nil
        panel.show(relativeTo: anchor ?? fallback, of: text, preferredEdge: .minY)
    }

    private func valid(_ request: Request) -> Bool {
        if let anchor = request.pinned {
            guard isPinned, hasWorkspace, let owner else { return false }
            if owner.documentURL != anchor.document {
                return !anchor.isDraft && !anchor.isComparison && owner.writer == nil && root == request.root
            }
            return owner.exploreAnchorIsCurrent(anchor)
        }
        guard root == request.root, let owner, owner.documentURL == request.document,
            (owner.writer == nil) == (request.saved == nil),
            let active = owner.writer?.editor.string ?? owner.readingSource
        else { return false }
        if let writer = owner.writer, let saved = request.saved,
            !writer.draft.text.utf8.elementsEqual(saved.utf8)
        {
            return false
        }
        guard active.utf8.elementsEqual(request.source.utf8) else { return false }
        guard let range = request.range else { return true }
        if let writer = owner.writer {
            return !writer.isViewingBaseline && writer.capturePosition()?.selection == range
        }
        return owner.reader.selectedPassageRange.flatMap { owner.reader.sourceRange(for: $0) } == range
    }

    private func failSearch(_ message: String) {
        closePapers()
        cancelSelectionExplanation()
        if let list, !list.rows.isEmpty { savedResults = list.bookmark() }
        if isPinned, let workspace, let list {
            if let savedResults { workspace.bookmark = savedResults }
            workspace.chat?.pause()
            workspace.discussing = false
            list.explainTitle = nil
            list.unmount()
        }
        list?.fail(message)
    }

    private func run(
        _ request: Request, validating: [RelatedPassage]? = nil,
        completion: @escaping (RelatedPassageIndex?, RelatedPassage?) -> Void
    ) {
        let generation = startLocalCheck(
            request.root == nil || validating != nil ? relatedString("localProgress") : relatedString("searching"))
        let previous = cache
        let pages = savedPages
        let session = owner?.knowledgeSession
        worker = Task { [weak self] in
            let scan = Task.detached(priority: .userInitiated) {
                try await request.search(
                    previous: previous, pages: pages, validating: validating, session: session)
            }
            let result = await withTaskCancellationHandler(
                operation: { await scan.result }, onCancel: { scan.cancel() })
            guard let self, !Task.isCancelled, self.revision == generation else { return }
            worker = nil
            list?.finishActivity()
            guard valid(request) else {
                failSearch(passageString("stale"))
                return
            }
            // The chosen action may dismiss the panel. Its synchronous safety
            // reads must not inherit cancellation from the completed search.
            switch result {
            case .success(let (index, selection)):
                cache = index
                if validating == nil { savedPages = index?.library.savedOnly }
                completion(index, selection)
            case .failure: failSearch(request.pinned != nil ? passageString("stale") : relatedString("failed"))
            }
        }
    }

    private func load(
        _ request: Request, restoring: RelatedPassageList.Bookmark? = nil,
        afterRestoring decision: EvidenceAction? = nil
    ) {
        if isPinned, list?.rows.isEmpty == true, workspace?.bookmarkMatchesChat == true, let savedConversation {
            return showSavedConversation(savedConversation)
        }
        closePapers()
        let prior =
            restoring ?? (list?.rows.isEmpty == false ? list?.bookmark() : savedResults)
            ?? (isPinned ? workspace?.bookmark : nil)
        if isPinned, let chat {
            // Invalidate the visible send target until source and selection agree.
            chat.pause()
            list?.unmount()
            list?.explainTitle = nil
            if chat.assistant.explorationProvider == nil { chat.assistant.rescan() }
        }
        list?.hasConversation = chat?.hasConversation == true
        lookupFix?.cancel()
        list?.review.fix = nil
        list?.wait()
        run(request) { [weak self] index, selection in
            guard let self else { return }
            list?.display(index, selection: selection)
            if !isPinned && !request.impact && request.heading == nil && index?.matches.isEmpty == true {
                list?.notice(passageString("choosePassage"))
            }
            guard let list else { return }
            var restored = false
            if let prior, !prior.rows.isEmpty {
                // A manual exclusion is a decision, including "pin only".
                // Refresh and Back may remove stale rows but never add new ones.
                restored = list.restore(prior)
                if !restored { list.notice(passageString("updated")) }
            }
            savedResults = nil
            guard isPinned, let workspace, !list.rows.isEmpty else { return }
            if let chat = workspace.chat, !chat.assistant.explorationIsCurrent {
                workspace.discussing = false
                list.unmount()
                list.notice(passageString("updated"))
                if chat.hasConversation {
                    list.canDiscuss = chat.assistant.explorationAvailable
                    return
                }
                chat.close()
                workspace.chat = nil
            }
            if let chat = workspace.chat {
                // Losing a source must not strand an unused composer on the old checks.
                if !chat.hasConversation, !sameScope(checkedPassages, chat: chat) {
                    chat.update(passages: checkedPassages)
                }
                mountChat()
                explainSelectionIfReady(chat)
            } else {
                if prior?.rows.isEmpty != false {
                    if workspace.retainedScope || (!workspace.needsRanking && !workspace.evidence.isEmpty) {
                        let retained = list.rows.indices.filter { index in
                            workspace.evidence.contains { row in
                                row.url == list.rows[index].url && row.range == list.rows[index].range
                                    && row.bytes == list.rows[index].bytes && row.reason != .ambiguous
                            }
                        }
                        list.suggest(Set(retained))
                        if workspace.retainedScope && retained.count != workspace.evidence.count {
                            list.notice(passageString("changed"))
                            return
                        }
                    } else {
                        list.suggest(list.recommended)
                    }
                }
                openChat(workspace.anchor, passages: checkedPassages, presenting: false)
            }
            updateReviewFix()
            if restored && list.sourcesReady { decision?.perform() }
        }
    }

    /// Reuse local, admitted excerpts without adding anything to a prompt.
    /// The approval flow reconciles again before opening a draft.
    func refreshActions() {
        closePapers()
        if isPinned, list?.sourcesReady == true { updateReviewFix() }
    }

    private func clearReviewFix() {
        lookupFix?.cancel()
        lookupFix = nil
        list?.review = .init()
    }

    private func updateReviewFix() {
        guard isPinned, let list, let workspace, let owner else { return clearReviewFix() }
        let anchor = workspace.anchor
        let destination = owner.reviewDestination
        let snapshot = owner.comparison.summaryInput?.snapshot
        let checked = checkedPassages
        let current = { [weak self, weak list, weak owner, weak workspace] in
            guard let self, let list, let owner, let workspace else { return false }
            return self.list === list && self.workspace === workspace && self.isPinned
                && owner.reviewDestination == destination && list.sourcesReady
                && self.checkedPassages.elementsEqual(checked, by: { $0.sameSource(as: $1) })
                && owner.exploreAnchorIsCurrent(anchor)
        }
        guard current() else { return clearReviewFix() }
        lookupFix?.cancel()
        lookupFix = nil
        list.review = .init(primary: owner.passageAction(anchor, destination: destination, valid: current))
        guard let index = cache, !anchor.previous, !anchor.isDraft, destination != .history,
            destination.isReview ? owner.canDraftPassageComment : owner.onOpenSourceTab != nil,
            let sessions = owner.writingSessions,
            owner.knowledgeRoot == anchor.root, !checked.isEmpty
        else { return }
        lookupFix = Task { [weak list, weak owner] in
            let lookup = Task.detached(priority: .utility) {
                guard
                    let fix = try KnowledgeFix.selected(
                        in: index.library, directory: index.directory, anchor: anchor, passages: checked),
                    fix.supports(snapshot, destination: destination)
                else { return nil as KnowledgeFix? }
                return fix
            }
            let candidate = await withTaskCancellationHandler(
                operation: { try? await lookup.value }, onCancel: { lookup.cancel() })
            guard !Task.isCancelled, let candidate, current(), candidate.available(in: sessions),
                destination.isReview || candidate.source.current, candidate.evidence.current
            else { return }
            guard let owner else { return }
            if workspace.decision?.fix.matches(candidate) != true || workspace.decision?.destination != destination {
                workspace.decision = SuggestionDecision(
                    candidate, destination: destination, owner: owner, current: current)
            }
            guard let action = workspace.decision?.bind(current: current), var review = list?.review else { return }
            review.fix = candidate
            review.fixAction = action
            review.openFix = { fix in if candidate.matches(fix) { action.perform() } }
            list?.review = review
        }
    }

    private func canRevisit(_ chat: ExploreChat) -> Bool {
        if list?.needsRecheck == true { return savedConversation === chat }
        return chat.assistant.canReplaceDraft && sameScope(checkedPassages, chat: chat)
    }

    private func recheck() {
        guard let owner, let root, owner.knowledgeRoot == root, hasWorkspace, owner.onOpenSourceTab != nil,
            let chat, let project = chat.assistant.project, canRevisit(chat)
        else {
            list?.notice(passageString("stale"))
            return
        }
        let token = startLocalCheck(relatedString("localProgress"))
        worker = Task { [weak self, weak chat] in
            let scan = Task.detached(priority: .userInitiated) { try project.revisited(in: root) }
            let result = await withTaskCancellationHandler(
                operation: { await scan.result }, onCancel: { scan.cancel() })
            guard let self, !Task.isCancelled, self.revision == token else { return }
            self.worker = nil
            self.list?.finishActivity()
            guard self.isPinned, self.root == root,
                let owner = self.owner, owner.knowledgeRoot == root, owner.window?.attachedSheet == nil
            else { return }
            guard let chat, chat === self.chat, self.canRevisit(chat),
                case .success(let rows) = result, let first = rows.first, rows.allSatisfy(\.current),
                let target = owner.onOpenSourceTab?(first.url), target !== owner,
                target.knowledgeRoot == root,
                target.showKnowledgeSource(first, explore: true, related: Array(rows.dropFirst()), retained: true)
            else {
                self.list?.notice(passageString("stale"))
                return
            }
            target.rememberPassageReturn(to: owner) {}
        }
    }

    private var checkedPassages: [RelatedPassage] {
        guard let list else { return [] }
        return list.selected.sorted().map { list.rows[$0] }
    }

    // Prepare the same composer for either layout without starting a request.
    // The compact action must always name the destination of the next message.
    private func mountChat() {
        // A provider scan can finish while the old scope is being rechecked.
        // Do not reattach the previous send target until that check completes.
        guard isPinned, let list, list.sourcesReady, let workspace, let chat = workspace.chat else { return }
        let assistant = chat.assistant
        list.hasConversation = chat.hasConversation
        list.canDiscuss = assistant.explorationAvailable
        #if !APP_STORE
            list.offerSetup = assistant.panel.ready && !assistant.explorationAvailable
        #endif
        guard assistant.explorationAvailable, sameScope(checkedPassages, chat: chat) else {
            list.explainTitle = nil
            if assistant.panel.ready {
                list.preparingChat = false
                if !assistant.explorationAvailable {
                    list.notice(assistant.localHint)
                }
            }
            // A provider scan can temporarily leave the destination unknown.
            // Keep the preferred surface until a usable chat is available.
            if chat.view.isDescendant(of: list.view) {
                list.unmount()
                chat.pause()
            }
            return
        }
        if !chat.view.isDescendant(of: list.view) {
            list.mount(chat.view, discussing: workspace.discussing, conversation: chat.assistant.panel.transcript)
            resumeVisibleChat()
        }
        if let provider = assistant.explorationProvider, !chat.hasConversation {
            list.explainTitle = String.localizedStringWithFormat(passageString("explainWith"), provider.title)
        } else {
            list.explainTitle = nil
        }
    }

    private func validate(_ request: Request, chosen: [RelatedPassage], attach: Bool) {
        guard !chosen.isEmpty || (attach && isPinned) else { return }
        let bookmark = list?.bookmark()
        // Opening a sibling leaves this list mounted. Disabling it until
        // the next scan would strand the user after the first source visit.
        if !isPinned && attach { list?.wait() }
        run(request, validating: chosen) { [weak self] index, selection in
            guard let self, let owner = self.owner else { return }
            let fresh = (index?.matches ?? []) + [selection].compactMap { $0 }
            guard
                chosen.allSatisfy({ old in
                    fresh.contains { $0.sameSource(as: old) }
                })
            else {
                self.failSearch(passageString("changed"))
                return
            }
            if attach, let anchor = request.pinned {
                guard self.list?.selected == bookmark?.included else {
                    // Discuss what is checked now. Opening the chat sends nothing.
                    self.validate(request, chosen: self.checkedPassages, attach: true)
                    return
                }
                self.openChat(anchor, passages: chosen)
            } else if attach {
                guard self.canAttach else {
                    self.failSearch(relatedString("changed"))
                    return
                }
                let excerpts = chosen.map { AssistantPassage(url: $0.url, bytes: $0.bytes, range: $0.range) }
                self.cancel()
                owner.openAssistant(automatic: false)
                guard owner.activeAssistant?.includePassages(excerpts) == true else {
                    if let window = owner.window, window.attachedSheet == nil {
                        window.showNotice(relatedString("changed"))
                    }
                    return
                }
            } else if let passage = chosen.first {
                self.open(passage, heading: request.heading, bookmark: bookmark)
            }
        }
    }

    private func discuss(_ show: Bool) {
        guard let workspace, let chat = workspace.chat else { return }
        workspace.discussing = show
        list?.mount(chat.view, discussing: show, conversation: chat.assistant.panel.transcript)
        if show { chat.focus() }
    }

    private func sameScope(_ checked: [RelatedPassage], chat: ExploreChat) -> Bool {
        guard let files = chat.assistant.project?.files else { return false }
        let passages = checked.filter { $0.reason != .selection }
        // A refresh can change rank without changing a single source. Keep
        // the conversation's original ordering so its citation IDs stay valid.
        var remaining = Array(files.dropFirst())
        guard remaining.count == passages.count else { return false }
        for item in passages {
            guard
                let i = remaining.firstIndex(where: {
                    $0.url == item.url && $0.excerpt == item.range && $0.bytes == item.bytes
                })
            else { return false }
            remaining.remove(at: i)
        }
        return true
    }

    private func openChat(
        _ anchor: ExploreAnchor, passages: [RelatedPassage], presenting: Bool = true
    ) {
        guard let owner, let workspace else { return }
        if let chat = workspace.chat {
            if !sameScope(passages, chat: chat) || !chat.assistant.explorationIsCurrent, chat.hasConversation {
                confirmReplacement(of: chat) { [weak self, weak workspace] in
                    guard let self, let workspace, self.workspace === workspace, self.isPinned,
                        self.owner?.exploreAnchorIsCurrent(anchor) == true,
                        self.checkedPassages.elementsEqual(passages, by: { $0.sameSource(as: $1) })
                    else { return }
                    chat.close()
                    workspace.chat = nil
                    self.list?.unmount()
                    self.openChat(anchor, passages: passages)
                }
                return
            }
            guard chat.update(passages: passages) else {
                list?.notice(passageString("updated"))
                return
            }
        } else {
            guard
                let thread = ExploreChat(
                    owner: owner, anchor: anchor, passages: passages, services: chatServices)
            else {
                list?.notice(passageString("changed"))
                return
            }
            workspace.chat = thread
            thread.assistant.canEditExploration = { [weak owner] in
                guard let owner, owner.onOpenSourceTab != nil, owner.writingSessions != nil else { return false }
                return !owner.reviewDestination.isReview && owner.reviewDestination != .history
            }
            thread.assistant.explorationReadinessChanged = { [weak self, weak thread] in
                guard let self, let thread, self.chat === thread else { return }
                self.mountChat()
                self.explainSelectionIfReady(thread)
            }
            thread.onSource = { [weak self, weak thread] url, range in
                guard let self, let thread, self.chat === thread, self.isPinned else { return }
                if let owner = self.owner, owner.onOpenSourceTab != nil, url != owner.documentURL,
                    let item = self.list?.exploreCitation(at: url, range: range)
                {
                    self.visitCitation(item, from: thread)
                    return
                }
                self.discuss(false)
                self.list?.preview(url, range)
            }
            thread.onApplied = { [weak self] in
                guard let self, self.isPinned else { return }
                if let chat = self.savedConversation,
                    self.list?.needsRecheck == true || self.sameScope(self.checkedPassages, chat: chat)
                {
                    self.showSavedConversation(chat)
                } else {
                    self.clearReviewFix()
                    self.discuss(false)
                    self.list?.notice(passageString("updated"))
                }
            }
        }
        mountChat()
        if presenting { discuss(true) }
        if let chat { explainSelectionIfReady(chat) }
    }

    private func explainSelectionIfReady(_ chat: ExploreChat) {
        let assistant = chat.assistant
        guard worker == nil, let list, list.sourcesReady else { return }
        // The compass and an explicit explanation share discovery. Either
        // can return to the local sources before a provider becomes ready.
        guard assistant.panel.ready else {
            guard pendingExplanation.isPending || list.preparingChat else { return }
            list.showActivity(assistantString("Looking for assistants…")) { [weak self, weak chat] in
                guard let self, let chat, self.chat === chat, self.worker == nil else { return }
                self.cancelSelectionExplanation()
                self.workspace?.discussing = false
                self.list?.finishActivity()
                self.list?.notice(assistantString("Stopped."))
            }
            return
        }
        list.finishActivity()
        guard pendingExplanation.isPending, let owner, let window = owner.window,
            let command = pendingExplanation.take(in: window, defaults: chatServices.defaults),
            command.revision == revision,
            command.recipient == nil || command.recipient == assistant.explorationProvider,
            window.isVisible,
            assistant.canExplainSelection(preferred: AssistantModel.preferred(in: chatServices.defaults)),
            let anchor = workspace?.anchor, owner.documentURL == anchor.document,
            isPinned, !chat.hasConversation, sameScope(checkedPassages, chat: chat)
        else { return }
        // A rendered selection can hide a link destination. Show the original
        // passage before an external request, even with a connected provider.
        if anchor.requiresSourcePreview, assistant.explorationProvider != .onDevice {
            discuss(false)
            list.preview(anchor.document, anchor.range)
            list.notice(passageString("reviewSource"))
            return
        }
        assistant.explainExploration()
    }

    /// Chat citations can cover only part of a checked passage. Keep that
    /// precise range, but recheck the file grant and Git rules before opening it.
    private func visitCitation(_ item: RelatedPassage, from thread: ExploreChat) {
        guard let root, let list, hasWorkspace else { return }
        let generation = startLocalCheck(relatedString("localProgress"))
        worker = Task { [weak self, weak thread, weak list] in
            let admitted = await item.admitted(in: root)
            guard let self, !Task.isCancelled, revision == generation else { return }
            worker = nil
            list?.finishActivity()
            guard let thread, chat === thread, let list, self.list === list, isPinned else { return }
            guard admitted, hasWorkspace, self.root == root, thread.assistant.explorationIsCurrent,
                list.exploreCitation(at: item.url, range: item.range)?.sameSource(as: item) == true
            else { return list.notice(passageString("changed")) }
            open(item, bookmark: list.bookmark())
        }
    }

    func open(_ item: RelatedPassage, heading: String? = nil, bookmark: RelatedPassageList.Bookmark? = nil) {
        guard let owner, let root, item.url.isWithin(root),
            let document = owner.documentURL, let source = owner.readingSource, item.current
        else {
            failSearch(passageString("changed"))
            return
        }
        let point = ReturnPoint(
            document: document, folder: root, heading: heading, bookmark: bookmark, pinned: isPinned,
            selection: owner.reader.textView.selectedRange(), viewport: owner.reader.contentView.bounds.origin,
            digest: SHA256.hash(data: Data(source.utf8)))
        let exploring = isExploring
        let separate =
            owner.writer != nil || owner.comparison.isActive
            || (exploring && (item.url != document || paperView != nil) && owner.onOpenSourceTab != nil)
        if !separate || !exploring { cancel() }
        let target: ReaderWindow
        if separate {
            guard let sibling = exploring ? owner.exploreSourceTab(for: item) : owner.onOpenSourceTab?(item.url) else {
                list?.notice(passageString("changed"))
                return
            }
            target = sibling
            if exploring {
                target.rememberPassageReturn(to: owner) { [weak self, pinned = point.pinned] in
                    if pinned { self?.returnToPin() }
                    self?.resumeSourcePopover()
                }
            }
        } else {
            if item.url != document {
                if positions.count >= 32 { positions.removeFirst() }
                positions.append(point)
                owner.navigate(to: item.url, discoveryReturn: point.id)
                guard owner.documentURL == item.url else {
                    positions.removeAll { $0.id == point.id }
                    resume(point)
                    return
                }
            }
            target = owner
        }
        if point.pinned && target === owner { resumeWorkspace() }
        guard let loaded = target.readingSource, MarkdownDraft.matches(item.bytes, source: loaded),
            let span = Range(item.range, in: loaded), loaded[span].utf8.elementsEqual(item.quote.utf8)
        else { return }
        if ReaderMedia.isMermaidFile(item.url) { try? target.reader.showRawMarkdown(loaded, at: item.url) }
        guard
            let display = target.reader.assistantDisplayRange(forSourceRange: item.range)
                ?? target.reader.displayRange(forSourceRange: item.range)
        else { return }
        target.reader.textView.setSelectedRange(display)
        target.reader.revealRange(display)
        target.window?.makeFirstResponder(target.reader.textView)
        if item.url == document, target === owner, bookmark != nil {
            target.rememberPassageReturn(to: owner) { [weak self] in self?.resume(point) }
        }
    }
}
