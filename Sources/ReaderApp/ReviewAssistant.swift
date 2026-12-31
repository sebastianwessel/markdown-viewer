import AppKit
import UniformTypeIdentifiers

func assistantString(_ key: String) -> String {
    localized(key, table: "ReviewAssistant")
}

/// The panel belongs to one reader snapshot. A change of source or provider
/// switches threads without forwarding the other thread's replies.
@MainActor
final class ReviewAssistant: NSWindowController, NSTextViewDelegate, NSWindowDelegate, NSMenuDelegate {
    typealias Scope = AssistantConversation.Scope
    let panel: AssistantPanel
    var onClose: (() -> Void)?
    private(set) var isDocked = false
    private var isShowingChat = true
    var onRevealChat: (() -> Void)?
    private var closed = false
    var onEvidence: ((Scope, [AssistantEvidence], Int, Bool) -> Bool)?
    var onClearHighlights: (() -> Void)?
    private var conversation: AssistantConversation
    private var scope: Scope
    private let destination: AssistantDestination
    private var provider: AssistantModel? { destination.provider }
    private var copyOnly: Bool { destination.copyOnly }
    private let composer: AssistantComposer
    private var request: AssistantRequest?
    private var pending: String? { request?.pendingQuestion }
    private var replying: AssistantReply?
    private struct DecisionDraft {
        let check: AssistantOverview.ProposalCheck
        var edited = false
    }
    private var decisionDraft: DecisionDraft?
    private var selectedFeedback: (scope: Scope, source: String, current: () -> Bool)?

    func prepareCommentReview(_ batch: CommentReviewBatch, editable: Bool, check: @escaping PullDecisionReview.Check) {
        guard canReplaceDraft, validateExploration == nil else { return }
        project = batch.project
        useContext(batch.project.source, for: .project, discussion: true)
        replying = AssistantReply(comments: batch, editable: editable)
        decisionDraft = DecisionDraft(check: .init(requiresPull: false, validate: check, comments: batch.items))
        quotedDraft = true
        confirmDraftScope = true
        askAboutComments(workspaceAction(editable ? "propose" : "discuss"))
    }

    func discussFeedback(_ source: String, scope: Scope = .feedback, current: @escaping () -> Bool) {
        guard canReplaceDraft, current() else { return }
        guard scope == .feedback || scope == .notes else { return }
        selectedFeedback = (scope, source, current)
        useContext(source, for: scope)
        confirmDraftScope = true
        askAboutComments(workspaceAction(scope == .notes ? "quotes" : "discuss"))
    }

    private func askAboutComments(_ question: String) {
        composer.setDraft(question)
        resetNotice()
        if destination.scanning {
            afterDiscovery.prepare(.comments(scope, question), defaults: services.defaults)
            updateControls()
        } else if canRunCommand && !copyOnly {
            sendOrStop()
        }
    }

    var decisionDestination: String? {
        guard canReplaceDraft, canRunCommand, !copyOnly, let provider, validateExploration == nil else { return nil }
        #if !APP_STORE
            if let selected, provider.externalProvider != nil {
                return provider.title + " (" + AssistantModelPicker.caption(for: selected.options) + ")"
            }
        #endif
        return provider.title
    }

    func proposeDecision(
        question: String, answer: String, project: AssistantProject, check: @escaping PullDecisionReview.Check
    ) {
        guard decisionDestination != nil, project.editable else { return }
        self.project = project
        useContext(project.source, for: .project, discussion: true)
        replying = AssistantReply(teamQuestion: question)
        decisionDraft = DecisionDraft(check: .init(requiresPull: true, validate: check))
        quotedDraft = true
        confirmDraftScope = true
        composer.setDraft(answer)
        resetNotice()
        sendOrStop()
        if request == nil { finish(nil) }
    }

    private func validateDecision() async -> Bool {
        guard let decisionCheck = decisionDraft?.check else { return true }
        let valid = await decisionCheck.validate()
        guard !Task.isCancelled else { return false }
        if !valid {
            invalidate(.decision(decisionCheck.requiresPull ? decisionString("stale") : workspaceAction("changed")))
        }
        return valid
    }

    // Only explicit user commands can wait for the initial provider scan.
    // Editing the question, changing scope or leaving the chat cancels them.
    private enum DiscoveryAction {
        case summary(Scope)
        case comments(Scope, String)
        case question(Scope, String, recipient: String?)
    }
    private var afterDiscovery = DeferredAssistantCommand<DiscoveryAction>()
    private var runningCommand = false
    private var explainingPassages = false
    private var oversized: Bool { composer.oversized }
    #if APP_STORE
        var writeClipboard: (String) -> Bool = { text in
            NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
            return NSPasteboard.general.setString(text, forType: .string)
        }
    #endif
    struct Services {
        var availability: @Sendable () -> AppleAssistant.Availability = { AppleAssistant.availability() }
        var inference = AssistantInference()
        var defaults: UserDefaults = .standard
        #if APP_STORE
            let discover: @Sendable () -> [AssistantInstallation] = { [] }
        #else
            var discover: @Sendable () -> [AssistantInstallation] = { AssistantInstallation.discover() }
            var confirm: @MainActor (NSAlert, NSWindow) async -> NSApplication.ModalResponse = { alert, panel in
                // AppKit can assign Return and Escape when laying out the alert.
                // Keep sharing opt-in even if Return repeats from the editor.
                alert.layout()
                alert.window.defaultButtonCell = nil
                alert.buttons.first?.keyEquivalent = ""
                return await alert.beginSheetModal(for: panel)
            }
        #endif
    }
    private let navigation: AssistantReviewNavigation
    private let sourceMonitor = AssistantSourceMonitor()
    var analysis: AssistantOverview { navigation.analysis }
    private var memoryKey: AssistantMemory.Key? { navigation.memoryKey }
    private var priorDraftFindings = [AssistantModel: String]()
    let sourceURL: URL
    var allowsProjectSuggestions: () -> Bool = { true }
    var relatedRoot: (() -> URL?)?
    weak var knowledgeOwner: ReaderWindow?
    var resumeReadingScope: Scope? {
        guard !closed, !stale, request == nil, pending == nil else { return nil }
        return scope == .document || scope == .selection ? scope : nil
    }

    var questionRevisions: String? { navigation.comparisonRevision }
    var canSummarizeDocument: Bool {
        canReplaceDraft && !stale && !isWriter && !afterDiscovery.isPending
            && validateExploration == nil && conversation.scopes.contains(.document)
    }

    var offersDocumentReview: Bool {
        canSummarizeDocument && (!isShowingChat || (scope != .document && !summarizesFiles))
    }

    var summarizesFiles: Bool {
        scope == .project && (!navigation.hasDiscussion || project?.documentComments != nil)
            && project?.excerptsOnly == false
            && project?.files.first?.url == sourceURL
    }

    var hasSummary: Bool {
        (scope == .document || summarizesFiles) && analysis.isAnalysis && !analysis.stale
    }

    var hasMountedSummary: Bool {
        navigation.hasBrief && (scope == .document || summarizesFiles) && analysis.isAnalysis && !closed
    }

    var canReopenSummary: Bool {
        hasSummary && !closed && !stale && isCurrent
    }

    func reopenSummary() {
        guard canReopenSummary else { return }
        onRevealChat?()
        navigation.showAnalysis()
        render()
    }

    private func openExistingReview() -> Bool {
        guard scope == .document || summarizesFiles, let owner = knowledgeOwner,
            let result = owner.pairedFindings?.activeAssistant, result.scope == scope,
            scope != .project || project?.revision == result.project?.revision,
            result.provider == provider
        else { return false }
        return owner.revealPairedFindings()
    }

    func summarizeDocument() {
        guard canSummarizeDocument, isShowingChat else { return }
        let target: Scope = summarizesFiles ? .project : .document
        if scope != target, let index = conversation.scopes.firstIndex(of: target) {
            panel.source.selectItem(at: index)
            changeSource()
        }
        guard scope == target, isCurrent else { return invalidate() }
        if hasSummary {
            navigation.showAnalysis()
            render()
        } else {
            prepareSummary(target)
        }
    }

    private var matching = AssistantMatchingPassages()
    private var focusedRequest: AssistantDocumentContext?
    // Cancellation or failure leaves the question in the composer. Retrying
    // with Return must still confirm the expansion to the full document.
    // This follows a stopped or cancelled draft across providers, not the account.
    private var confirmDraftScope = false
    private var analyzing = false
    private var isPull = false
    private var checkpoint: String? {
        didSet { checkpointSelection = nil }
    }
    private var checkpointSelection: (source: String, patch: String)?
    private var stale: Bool { navigation.stale }
    private var isWriter = false
    private var needsFileSelection = false
    private(set) var project: AssistantProject? {
        didSet { needsFileSelection = false }
    }
    weak var timeline: TimelineController? {
        didSet {
            guard oldValue !== timeline else { return }
            analysis.timeline = scope == .document ? timeline : nil
        }
    }
    var onAction: ((Scope, AssistantOverview.Action, String) -> Void)?
    var currentSource: ((Scope) -> String?)?
    var onRefreshSelection: (() -> Void)?
    var onRefreshDocument: (() -> Void)?
    private var quotedDraft = false
    private var latestEdit: (provider: AssistantModel?, source: String, range: NSRange)?
    struct RepositoryAction {
        let title: () -> String
        let available: () -> Bool
        let perform: () -> Void

        func run() {
            if available() { perform() }
        }
    }

    var publish: RepositoryAction?
    var feedback: RepositoryAction?
    private var selectedSource: String { conversation.contexts[scope] ?? "" }
    private var fullSource: String { scope == .diffExcerpts ? conversation.contexts[.diff] ?? "" : selectedSource }
    private var comparing: Bool { [.diff, .diffExcerpts, .current, .previous].contains(scope) }
    private var actionTitle: String {
        switch scope {
        case .selection: return "Explain Selection"
        case .diff, .diffExcerpts: return isPull ? "Analyze Pull Request" : "Analyze Changes"
        case .checkpoint: return "Analyze Changes"
        case .draft: return "Review Draft"
        case .feedback, .notes: return "Analyze Feedback"
        case .project: return "Check Consistency"
        default: return "Analyze Document"
        }
    }

    func configure(summary: ReviewSummaryModel?, revision: String, pull: Bool, writer: Bool) {
        navigation.configure(summary: summary, revision: revision, pull: pull)
        isPull = pull
        isWriter = writer
        let menu = panel.scopeMenu
        menu.isHidden = false
        let commands: [(ContextAction, String?)] = [
            (.related, relatedString("find")), (.files, assistantString("Choose Markdown Files…")),
            (.summaryComments, knowledgeFixString("summarizeComments")),
            (.notes, assistantString("Include Private Notes")), (.feedback, assistantString("Include PR Feedback")),
            (.saveCheckpoint, assistantString("Set Checkpoint")),
            (.reviewCheckpoint, assistantString("Review Since Checkpoint")),
            (.comments, feedback?.title()),
            (.publish, publish?.title()),
            (.clarity, assistantString("Check clarity and consistency")),
        ]
        for (command, title) in commands {
            guard let title else { continue }
            menu.addItem(withTitle: title)
            guard let item = menu.lastItem else { continue }
            item.tag = command.rawValue
            item.target = self
            item.action = #selector(addContext(_:))
        }
        menu.menu?.delegate = self
        menu.menu?.autoenablesItems = false
        refreshMenu()
    }

    private enum ContextAction: Int {
        case files, notes, feedback, saveCheckpoint, reviewCheckpoint
        case comments = 6
        case publish, clarity, related, summaryComments
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === panel.scopeMenu.menu { refreshMenu() }
    }

    private func refreshMenu() {
        let hasComments = currentSource?(.notes) != nil
        for item in panel.scopeMenu.itemArray.dropFirst() {
            guard let command = ContextAction(rawValue: item.tag) else { continue }
            switch command {
            case .summaryComments:
                item.isHidden = !hasComments || !canSummarizeWithComments
            case .notes: item.isEnabled = hasComments
            case .feedback: item.isHidden = currentSource?(.feedback) == nil
            case .saveCheckpoint:
                item.isEnabled = currentSource?(isWriter ? .draft : .document) != nil && questionRevisions == nil
            case .reviewCheckpoint: item.isEnabled = checkpoint != nil
            case .related:
                item.isHidden =
                    !canExtendContext || provider == nil || relatedRoot?() == nil
                    || panel.related.context == nil
            case .clarity: item.isEnabled = canCheckClarity
            case .comments: item.isHidden = feedback?.available() != true
            case .publish:
                item.isHidden = publish?.available() != true
                if let title = publish?.title() { item.title = title }
            case .files: break
            }
        }
    }

    private var canCheckClarity: Bool {
        canReplaceDraft && canRunCommand && !stale
    }

    private var canSummarizeWithComments: Bool {
        canSummarizeDocument && canRunCommand && !copyOnly && (scope == .document || summarizesFiles)
            && (scope != .project || project?.documentComments == nil)
    }

    private func summarizeWithComments() {
        guard canSummarizeWithComments, isCurrent, let notes = currentSource?(.notes),
            let document = currentSource?(.document),
            conversation.contexts[.document]?.utf8.elementsEqual(document.utf8) == true
        else { return }
        let files = summarizesFiles ? project?.files : nil
        let urls = files?.map(\.url) ?? [sourceURL]
        guard let selection = AssistantProject(urls, documentComments: notes) else {
            composer.notice = assistantString("Choose saved Markdown files (512 KB total).")
            updateControls()
            return
        }
        guard selection.files.map(\.bytes) == (files?.map(\.bytes) ?? [Data(document.utf8)]) else {
            return invalidate()
        }
        project = selection
        useContext(selection.source, for: .project, discussion: true)
        prepareSummary(.project)
    }

    @objc private func addContext(_ sender: NSMenuItem) {
        guard request == nil, !closed, let host = panel.question.window else { return }
        let base: Scope = isWriter ? .draft : .document
        guard let command = ContextAction(rawValue: sender.tag) else { return }
        switch command {
        case .summaryComments: summarizeWithComments()
        case .related: findRelated()
        case .files:
            chooseFiles(in: host, forReply: canIncludeReplyFiles)
        case .notes, .feedback:
            let extra: Scope = command == .notes ? .notes : .feedback
            if extra == selectedFeedback?.scope { selectedFeedback = nil }
            useContext(currentSource?(extra), for: extra)
        case .saveCheckpoint:
            checkpoint = currentSource?(base)
            refreshMenu()
            composer.notice = assistantString("Checkpoint saved in memory.")
            updateControls()
        case .reviewCheckpoint:
            guard let checkpoint, let latest = currentSource?(base) else { return }
            chooseCheckpoint(checkpoint, latest: latest)
        case .comments: feedback?.run()
        case .publish: publish?.run()
        case .clarity:
            guard canCheckClarity else { return }
            analyzing = true
            prepareQuestion(assistantString("Check clarity and consistency"))
        }
    }

    private var canRefreshContext: Bool {
        guard stale, scope != selectedFeedback?.scope else { return false }
        if comparing { return scope == .project && project?.editable == true && project?.current == false }
        switch scope {
        case .project: return project?.excerptsOnly == false
        case .checkpoint: return checkpoint != nil && currentSource?(isWriter ? .draft : .document) != nil
        case .selection: return onRefreshSelection != nil && currentSource?(.selection) != nil
        case .excerpt, .document: return onRefreshDocument != nil || currentSource?(.document) != nil
        default: return currentSource?(scope) != nil
        }
    }

    #if !APP_STORE
        @objc func showToolSetup() {
            guard !closed, panel.ready, request == nil else { return }
            cancelDeferredCommand()
            NotificationCenter.default.post(name: .readerShowToolSetup, object: self)
        }

        func returnFromSetup() {
            guard !closed, request == nil else { return }
            cancelDeferredCommand()
            revalidateSources()
            guard !stale else { return }
            if isShowingChat, let window = panel.question.window, window.isVisible {
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(panel.question)
            }
            rescan()
        }
    #endif

    #if !APP_STORE
        // Changing a destination alone never sends. Only the button that
        // names a retry can repeat a failed question on this Mac.
        @objc private func useLocalAssistant() {
            guard panel.ready, !panel.useLocal.isHidden, canChangeProvider, !stale,
                destination.availability == .available, provider != .onDevice, !editingDraft,
                panel.question.window?.attachedSheet == nil
            else { return }
            if let attempt = composer.failure?.localRetry {
                retry(attempt.turn, command: attempt.command, locally: true)
            } else {
                panel.providers.selectItem(withTitle: AssistantModel.onDevice.title)
                changeProvider()
            }
        }
    #endif

    /// Start another check only on explicit request, without sharing earlier turns or
    /// silently including private comments. Discussion reviews require a fresh selection.
    func recheckReview() {
        guard navigation.hasBrief, stale, !closed, request == nil else { return }
        onRevealChat?()
        guard isShowingChat, canRefreshContext, scope == .document || (scope == .project && !navigation.hasDiscussion)
        else { return }
        guard !editingDraft, draft.isEmpty else {
            panel.question.window?.makeFirstResponder(panel.question)
            return
        }
        let target = scope
        refreshSource(preservingReview: true)
        guard !closed, scope == target, !stale, isCurrent, canReplaceDraft else { return }
        prepareSummary(target)
    }

    @objc private func recover() {
        guard !closed, panel.ready, !panel.recovery.isHidden else { return }
        if !stale {
            switch composer.recovery {
            case .retry(let turn, let command):
                retry(turn, command: command)
            case .setup:
                #if !APP_STORE
                    showToolSetup()
                #endif
            default: rescan()
            }
            return
        }
        refreshSource(preservingReview: navigation.hasBrief)
    }

    private func refreshSource(preservingReview: Bool) {
        guard canRefreshContext, !navigation.hasBrief || (draft.isEmpty && !editingDraft) else { return }
        let base: Scope = isWriter ? .draft : .document
        if scope == .project, let project {
            if needsFileSelection {
                if let host = panel.question.window { chooseFiles(in: host, forReply: false) }
                return
            }
            guard var next = AssistantProject(project.files.map(\.url)) else {
                needsFileSelection = true
                updateControls()
                return
            }
            next.discovery = project.discovery
            self.project = next
            useContext(next.source, for: .project, preservingReview: preservingReview && !navigation.hasDiscussion)
        } else if scope == .checkpoint {
            if let checkpoint, let latest = currentSource?(base) {
                chooseCheckpoint(checkpoint, latest: latest)
            }
        } else {
            switch scope {
            case .selection: onRefreshSelection?()
            case .excerpt:
                if let text = currentSource?(.document) {
                    useContext(String(text.prefix(2048)), for: .excerpt)
                } else {
                    onRefreshDocument?()
                }
            case .document:
                if let onRefreshDocument {
                    onRefreshDocument()
                    if !closed, stale, let text = currentSource?(.document) {
                        useContext(text, for: .document, preservingReview: preservingReview)
                    }
                } else {
                    useContext(currentSource?(.document), for: .document, preservingReview: preservingReview)
                }
            default: useContext(currentSource?(scope), for: scope)
            }
        }
    }

    private var canIncludeReplyFiles: Bool {
        replying != nil && (scope == .document || (scope == .project && project?.excerptsOnly == false))
    }

    @objc private func includeReplyFiles() {
        guard canIncludeReplyFiles, request == nil, !closed, let host = panel.question.window else { return }
        chooseFiles(in: host, forReply: true)
    }

    private func chooseFiles(in host: NSWindow, forReply: Bool) {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.allowedContentTypes = ["md", "markdown", "mdown", "mkd"].compactMap { UTType(filenameExtension: $0) }
        picker.directoryURL = sourceURL.deletingLastPathComponent()
        let limit = assistantString("Choose saved Markdown files (512 KB total).")
        picker.message = forReply ? replyString("filesTitle") + " " + limit : limit
        let original = memoryKey
        picker.beginSheetModal(for: host) { [weak self] result in
            guard result == .OK, let self, !self.closed, self.request == nil, original == self.memoryKey else { return }
            if forReply {
                self.includeFilesInReply(picker.urls)
            } else if let selection = AssistantProject(picker.urls) {
                self.project = selection
                self.useContext(selection.source, for: .project)
            } else {
                self.composer.notice = limit
                self.updateControls()
            }
        }
    }

    /// Prepare a fresh sensitive scope, without inheriting the question, model
    /// history, or any previous full-file sharing approval.
    @discardableResult
    func includePassages(_ passages: [AssistantPassage]) -> Bool {
        guard !closed, !isWriter, !comparing, request == nil, !editingDraft, !stale,
            canReplaceDraft, isCurrent, let root = relatedRoot?(), allowsProjectSuggestions(),
            let source = conversation.contexts[.document],
            AssistantRelatedContext(document: sourceURL, source: source, root: root, included: [])
                .accepts(passages.map(\.url), allowMermaid: true),
            let selection = AssistantProject(passages: passages, includeSourceStatus: true)
        else { return false }
        project = selection
        useContext(selection.source, for: .project)
        return true
    }

    var allowsProposals: Bool {
        if let route = knowledgeOwner?.reviewDestination, route.isReview || route == .history { return false }
        return scope == .document || scope == .draft
            || (scope == .project && project?.editable == true && canEditExploration?() != false)
    }

    // Only the explicit decision workflow can propose working-copy edits
    // while reviewing a pull request. Approval revalidates the pinned thread.
    var allowsPullDecisionReview: Bool {
        scope == .project && project?.editable == true && knowledgeOwner?.activePull != nil
            && knowledgeOwner?.reviewDestination != .history && validateExploration == nil
    }

    func includeFilesInReply(_ urls: [URL]) {
        guard canIncludeReplyFiles else { return }
        _ = extendContext(urls)
    }

    private(set) var searchSheet: AssistantProjectSearchSheet?

    func findRelated() {
        guard canExtendContext, request == nil, let provider, searchSheet == nil,
            let host = panel.question.window, host.attachedSheet == nil, isCurrent,
            let context = panel.related.context,
            context.root == relatedRoot?()
        else { return }
        let reply = replying ?? relatedReply
        #if !APP_STORE
            let installation = selected
            let sharingMode = permission?.mode
        #endif
        let key = memoryKey
        let valid: () -> Bool = { [weak self] in
            guard let self else { return false }
            #if !APP_STORE
                guard self.selected == installation, self.permission?.mode == sharingMode else { return false }
            #endif
            return self.memoryKey == key && self.provider == provider && self.request == nil
                && self.canExtendContext && self.isCurrent && self.panel.related.context == context
                && self.relatedRoot?() == context.root && !Task.isCancelled
        }
        var assess: AssistantProjectSearchSheet.Assess? = { [weak self] check, window in
            guard let self, valid() else { throw CancellationError() }
            func verify() async throws {
                try await check.validate(in: context)
                guard valid() else {
                    throw CocoaError(.fileReadUnknown)
                }
            }
            try await verify()
            let answer: String
            if provider == .onDevice {
                answer = try await self.services.inference.generate(check.prompt)
            } else {
                #if !APP_STORE
                    guard let permission = self.permission, permission.mode != .never, let selected = self.selected
                    else { return nil }
                    let approval = AssistantConsent.Request(
                        installation: selected, mode: permission.mode, scope: .project,
                        singleUse: true, ordinaryQuestion: false)
                    let decision = self.consent.decision(for: approval)
                    guard decision != .blocked else { return nil }
                    if let alert = approval.alert(
                        for: decision, content: check.prompt,
                        label: relatedString(check.selected ? "chosenScope" : "scope", check.candidates.count),
                        files: "", permission: permission)
                    {
                        guard await self.services.confirm(alert, window) == .alertFirstButtonReturn else { return nil }
                        try await verify()
                    }
                    answer = try await self.services.inference.generate(check.prompt, approved: selected)
                #else
                    return nil
                #endif
            }
            try await verify()
            return try check.suggestions(answer)
        }
        #if !APP_STORE
            if permission?.mode == .never || destination.needsModelChoice { assess = nil }
        #endif
        let sheet = AssistantProjectSearchSheet(
            context: context, provider: provider, reply: reply != nil,
            assess: assess
        ) { [weak self] matches in
            guard valid(), let self, let search = self.searchSheet?.search else { return false }
            return self.extendContext(
                matches.map(\.id), reply: reply, expected: matches.map(\.bytes), checkout: search.checkout)
        }
        searchSheet = sheet
        sheet.present(on: host, focus: reply?.passage) { [weak self] in self?.searchSheet = nil }
    }

    private var rejectedSuggestions: UUID?

    private func includeRecommendations(
        _ matches: [AssistantProjectSearch.Match], checkout: URL?, asReply: Bool, recheck: Bool = false
    ) async {
        guard !matches.isEmpty, canExtendContext, request == nil, !editingDraft,
            let context = panel.related.context, allowsProjectSuggestions()
        else { return }
        let reply = asReply ? relatedReply : replying
        guard !asReply || reply != nil else { return }
        let key = memoryKey
        let revision = analysis.revision
        let position = analysis.selection
        #if !APP_STORE
            let destination = sharingRequest
        #endif
        let valid: Bool
        do {
            try await AssistantProjectSearch.validate(matches, checkout: checkout, in: context)
            valid = true
        } catch { valid = false }
        guard !Task.isCancelled, canExtendContext, request == nil, memoryKey == key,
            analysis.revision == revision, panel.related.context == context,
            relatedRoot?() == context.root, analysis.selection == position,
            (asReply ? relatedReply : replying)?.question == reply?.question
        else { return }
        guard isCurrent else { return invalidate() }
        if recheck {
            guard canCheckLink, matches.allSatisfy({ panel.related.reviewedLinks.contains($0) }) else { return }
            #if !APP_STORE
                guard destination == sharingRequest else { return }
            #endif
            if !isShowingChat { onRevealChat?() }
            guard isShowingChat, canCheckLink else { return }
        }
        if !valid || !extendContext(matches.map(\.id), reply: reply, expected: matches.map(\.bytes), checkout: checkout)
        {
            rejectedSuggestions = revision
            panel.related.clearRecommendations()
            panel.related.onUnavailable?()
        } else if recheck {
            prepareSummary(.project)
        }
    }

    private var canExtendContext: Bool {
        guard !isWriter, !stale, !closed, let document = conversation.contexts[.document] else { return false }
        if scope == .document { return true }
        return scope == .project && project?.excerptsOnly == false
            && project?.files.contains { $0.url == sourceURL && $0.bytes.elementsEqual(document.utf8) } == true
    }

    /// The picker, a clicked suggestion and a drop share the same explicit
    /// context change. Preserve only the draft and its current reply target.
    private func extendContext(
        _ urls: [URL], reply: AssistantReply? = nil, expected: [Data]? = nil, checkout: URL? = nil
    ) -> Bool {
        guard !closed, request == nil, !urls.isEmpty, !stale, !editingDraft else { return false }
        let replying = reply ?? self.replying
        let existing = scope == .project ? project?.files.map(\.url) ?? [] : [sourceURL]
        let selected = existing + urls.filter { !existing.contains($0) }
        let comments = scope == .project ? project?.documentComments : nil
        guard var collection = AssistantProject(selected, documentComments: comments) else {
            composer.notice = assistantString("Choose saved Markdown files (512 KB total).")
            updateControls()
            return false
        }
        if scope == .project { collection.discovery = project?.discovery }
        if let expected {
            guard collection.files.dropFirst(existing.count).map(\.bytes) == expected, let root = relatedRoot?()
            else { return false }
            var selection = collection.discovery ?? .init(root: root, checkout: checkout, files: [])
            guard selection.root == root, selection.checkout == checkout else { return false }
            selection.files.append(contentsOf: urls)
            collection.discovery = selection
        }
        let previous = scope == .project ? project?.files.map(\.bytes) ?? [] : [Data(selectedSource.utf8)]
        guard isCurrent, collection.files.prefix(existing.count).map(\.bytes) == previous else {
            invalidate()
            return false
        }
        let answer = composer.input
        let decision = decisionDraft
        self.project = collection
        useContext(collection.source, for: .project, discussion: decision != nil || comments != nil)
        self.replying = replying
        decisionDraft = decision
        quotedDraft = replying != nil || !answer.text.isEmpty
        navigation.showConversation()
        composer.setDraft(answer.text, selection: answer.selection)
        resetNotice()
        panel.question.window?.makeFirstResponder(panel.question)
        return true
    }

    private func beginReply(
        _ item: AssistantFindings.Item, target: Scope, suggest: Bool = false
    ) {
        guard canReplaceDraft else {
            composer.notice = replyString("cannotReply")
            updateControls()
            return
        }
        // A local check can refer to Current during a patch review. Never
        // send a local finding outside the visible scope.
        guard target == scope,
            !suggest || (allowsProposals && canRunCommand && !copyOnly && !item.evidence.isEmpty),
            var reply = AssistantReply(
                item, source: fullSource, canEdit: allowsProposals,
                project: scope == .project ? project : nil)
        else { return }
        let items = analysis.findings.items
        if items.indices.contains(analysis.selection) {
            let selected = items[analysis.selection]
            if selected == item {
                reply.origin = (analysis.revision, analysis.selection)
            } else if let batch = selected.proposalBatch, item.evidence == selected.evidence,
                let question = items.firstIndex(where: { $0.addresses(batch) })
            {
                // A refinement replaces the suggestion, but still answers the same finding.
                reply.origin = (analysis.revision, question)
            }
        }
        reply.requestingSuggestion = suggest
        replying = reply
        quotedDraft = true
        analyzing = false
        composer.setDraft(suggest ? assistantDecisionString("prepare") : "")
        resetNotice()
        if suggest {
            sendOrStop()
        } else {
            panel.question.window?.makeFirstResponder(panel.question)
        }
    }

    @objc private func cancelReply() {
        guard request == nil else { return }
        decisionDraft = nil
        replying = nil
        // Keep typed text editable in this conversation. It still belongs
        // to this source and provider, including after closing the banner.
        quotedDraft = !draft.isEmpty
        if analysis.isAnalysis { navigation.showAnalysis() } else { navigation.showConversation() }
        resetNotice()
    }

    private var selectedFileNames: String {
        guard scope == .project, let project else { return "" }
        let names = project.files.enumerated().map { index, file in
            "\(index + 1) · " + project.displayName(file, fullPath: true)
        }
        let comments = project.documentComments == nil ? [] : [knowledgeFixString("summarizeComments")]
        return (names + comments).joined(separator: "\n")
    }

    func useContext(_ text: String?, for next: Scope, discussion: Bool = false, preservingReview: Bool = false) {
        guard request == nil, let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            composer.notice = assistantString("No changes or content available.")
            updateControls()
            return
        }
        let carryJudgments =
            next == .draft || next == .document
            || (next == .project && !discussion && !navigation.hasDiscussion)
        let previous = scope == next && carryJudgments ? analysis : nil
        if next == .project { navigation.replaceProject(discussion: discussion) }
        if next == .draft, scope == .draft, let provider, analysis.isAnalysis {
            priorDraftFindings[provider] = openFindings
        }
        clearQuotedDraft()
        consent.clear(next)
        conversation.setContext(text, for: next, preservingReviewFor: preservingReview ? provider : nil)
        reloadScopes(selecting: next)
        analyzing = false
        navigation.detach()
        navigation.showConversation()
        changeSource()
        if let previous { analysis.inheritJudgments(from: previous) }
    }

    /// Without a choice the menu starts at the first, narrowest scope.
    private func reloadScopes(selecting scope: Scope? = nil) {
        panel.source.removeAllItems()
        panel.source.addItems(withTitles: conversation.scopes.map { assistantString($0.rawValue) })
        if let scope { panel.source.selectItem(withTitle: assistantString(scope.rawValue)) }
    }

    private func chooseCheckpoint(_ before: String, latest: String) {
        guard let host = panel.question.window, host.attachedSheet == nil, proposalReview == nil else { return }
        let hunks = AssistantCheckpoint.hunks(from: before, to: latest)
        func include(_ patch: String?) {
            guard let patch else {
                useContext(nil, for: .checkpoint)
                return
            }
            checkpointSelection = (latest, patch)
            useContext(patch, for: .checkpoint)
        }
        guard hunks.count > 1 else {
            include(hunks.first?.patch)
            return
        }
        let sheet = AssistantProposalReview(changes: hunks, document: sourceURL)
        let key = memoryKey
        proposals.present(sheet, on: host) { [weak self] confirmed in
            guard let self, confirmed, !self.closed, self.memoryKey == key, self.request == nil,
                self.checkpoint?.utf8.elementsEqual(before.utf8) == true,
                self.currentSource?(self.isWriter ? .draft : .document)?.utf8.elementsEqual(latest.utf8) == true
            else { return }
            include(sheet.selectedPatch)
        }
    }

    func restoreCheckpoint(_ before: String) {
        checkpoint = before
        refreshMenu()
    }

    func appliedEdit(before: String, after: String, range: NSRange) {
        if checkpoint == nil { checkpoint = before }
        latestEdit = (provider, after, range)
        refreshMenu()
        composer.notice = assistantString("Edit applied. Review Since Checkpoint to recheck.")
        updateControls()
    }

    func revalidateSources() {
        guard !closed, !stale else { return }
        guard isCurrent else { return invalidate() }
        analysis.refreshComments()
    }

    private func monitorVisibleReview() {
        guard !closed, !stale, request == nil, knowledgeOwner != nil,
            navigation.showingAnalysis, analysis.isAnalysis
        else { return sourceMonitor.stop() }
        let snapshot: AssistantSourceMonitor.Snapshot
        switch scope {
        case .document: snapshot = .document(sourceURL, selectedSource)
        case .project:
            guard let project else { return sourceMonitor.stop() }
            snapshot = .project(project)
        default: return sourceMonitor.stop()
        }
        sourceMonitor.watch(snapshot, revision: analysis.revision) { [weak self] in
            self?.revalidateSources()
        }
    }

    private let proposals = AssistantProposalSession()

    var openingDraftGroup: AssistantDraftGroup? { proposals.openingGroup }

    func approvedSelection(at url: URL?, item: AssistantEvidence, replacement: String) -> Bool {
        proposals.approvedSelection(at: url, item: item, replacement: replacement)
    }

    func registerApprovedDraft(url: URL?, writer: WritingWindow) {
        guard !stale, scope == .project, let url, let project else { return }
        proposals.register(writer, at: url, project: project, revision: analysis.revision)
    }

    func draftUnavailable() {
        composer.notice = knowledgeFixString("unavailable")
        updateControls()
    }

    func commentRecordingFailed() {
        composer.notice = suggestionString("recordFailed")
        updateControls()
    }

    func savedProjectFile(_ url: URL) {
        guard scope == .project,
            project?.files.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) == true,
            !isCurrent
        else { return }
        if resumeRemaining(afterSaving: url) { return }
        invalidate()
    }

    private func resumeRemaining(afterSaving url: URL) -> Bool {
        guard canReplaceDraft, !stale, analysis.decisionChecks.isEmpty, let old = project,
            old.commentsAreCurrent(currentSource?(.notes)),
            let (next, remaining) = proposals.remaining(afterSaving: url, in: old, analysis: analysis)
        else { return false }
        let savedTab = knowledgeOwner?.writingSessions?.existing(for: url)?.readerOwner
        analysis.stale = true
        project = next
        useContext(next.source, for: .project, preservingReview: true)
        analysis.resume(remaining)
        navigation.showAnalysis(behindWorkspace: knowledgeOwner.map { $0.workspaceDestination != .work } == true)
        render()
        if let origin = knowledgeOwner, origin.workspaceDestination == .work, navigation.hasBrief,
            let tab = origin.siblingTab(savedTab), tab.documentURL == url, tab.sharesProject(with: origin)
        {
            tab.rememberPassageReturn(to: origin, assistant: self) {}
        }
        return true
    }

    static func documentExcerpt(_ text: String) -> String? {
        guard text.utf8.count > 8192 else { return nil }
        let prefix = String(text.prefix(2048))
        return prefix.utf8.count < text.utf8.count ? prefix : nil
    }

    /// Keep a selected-files review through a reload of its own document.
    /// Replace the old document and clear selection before another scope can be shared.
    func reloadProjectDocument(_ text: String) -> Bool {
        // Keep a dedicated report visible when the neighboring tab saves.
        // Never attach existing decisions to the new bytes.
        if scope == .document, !closed, navigation.hasBrief {
            if !selectedSource.utf8.elementsEqual(text.utf8) { invalidate() }
            return true
        }
        guard scope == .project, !closed, !comparing, !isWriter else { return false }
        if !isCurrent { invalidate() }
        conversation.setContext(text, for: .document)
        conversation.replaceSelection(nil)
        conversation.setContext(Self.documentExcerpt(text), for: .excerpt)
        consent.clear()
        reloadScopes(selecting: scope)
        render()
        return true
    }

    func sourceChanged() {
        guard !closed else { return }
        guard !stale, [.draft, .checkpoint, .selection].contains(scope) else { return }
        invalidate()
    }

    private var validateExploration: (() -> Bool)?
    var explorationReadinessChanged: (() -> Void)?
    var validateExploreFiles: ((AssistantProject) async -> Bool)?
    var canEditExploration: (() -> Bool)?
    private struct ExplorationReadiness: Equatable {
        let provider: AssistantModel?
        let available: Bool
        let ready: Bool
        let sharing: String?
        let hasConversation: Bool
    }
    private var lastExplorationReadiness: ExplorationReadiness?

    var explorationAvailable: Bool {
        !closed && validateExploration != nil && destination.hasModels
    }

    var localHint: String { destination.localHint }

    var explorationProvider: AssistantModel? {
        guard explorationAvailable, !stale, scope == .project, !destination.scanning, request == nil,
            let provider
        else { return nil }
        if provider == .onDevice { return provider }
        #if APP_STORE
            return nil
        #else
            guard selected != nil, permission?.mode != .never else { return nil }
            return provider
        #endif
    }

    private func updateExplorationReadiness() {
        guard validateExploration != nil else { return }
        #if APP_STORE
            let sharing: String? = nil
        #else
            let sharing = permission?.mode.rawValue
        #endif
        let current = ExplorationReadiness(
            provider: explorationProvider, available: explorationAvailable,
            ready: !destination.scanning && request == nil && !stale && !closed,
            sharing: sharing, hasConversation: hasExplorationConversation)
        guard current != lastExplorationReadiness else { return }
        lastExplorationReadiness = current
        explorationReadinessChanged?()
    }

    // A selection command cannot authorize a different recipient while
    // discovery is in flight. Local inference needs no sharing approval.
    func canExplainSelection(preferred: String?) -> Bool {
        guard let model = explorationProvider else { return false }
        if let preferred { return preferred == model.preference }
        if model == .onDevice { return true }
        #if APP_STORE
            return false
        #else
            return panel.providers.itemArray.count(where: \.isEnabled) == 1 || requiresApproval
        #endif
    }

    func explainExploration() {
        guard explorationProvider != nil, panel.ready, canReplaceDraft, isShowingChat,
            !panel.question.isHiddenOrHasHiddenAncestor, let window = panel.question.window,
            window.isVisible, window.attachedSheet == nil, explorationIsCurrent
        else { return }
        analyzing = false
        explainingPassages = true
        prepareQuestion(explorationTitle)
    }

    var explorationIsCurrent: Bool {
        !closed && !stale && validateExploration != nil && scope == .project && isCurrent
    }

    func isCurrentProject(_ snapshot: AssistantProject) -> Bool {
        scope == .project && project?.revision == snapshot.revision && isCurrent
    }

    private var isCurrent: Bool {
        if validateExploration?() == false { return false }
        if scope == .project {
            guard let project, project.current else { return false }
            return project.commentsAreCurrent(currentSource?(.notes))
        }
        if let selectedFeedback, scope == selectedFeedback.scope {
            return selectedFeedback.source.utf8.elementsEqual(selectedSource.utf8) && selectedFeedback.current()
        }
        guard let currentSource else { return true }
        if !isWriter, questionRevisions == nil, [.document, .selection, .excerpt, .checkpoint].contains(scope),
            knowledgeOwner?.matchesSavedReadingSource() == false
        {
            return false
        }
        switch scope {
        case .checkpoint:
            guard let checkpoint, let latest = currentSource(isWriter ? .draft : .document) else { return false }
            if let checkpointSelection {
                return checkpointSelection.source.utf8.elementsEqual(latest.utf8)
                    && checkpointSelection.patch.utf8.elementsEqual(selectedSource.utf8)
            }
            return AssistantCheckpoint.changes(from: checkpoint, to: latest)?.utf8.elementsEqual(selectedSource.utf8)
                == true
        case .excerpt: return currentSource(.document)?.utf8.starts(with: selectedSource.utf8) == true
        case .diff, .diffExcerpts, .previous, .current: return true
        default: return currentSource(scope)?.utf8.elementsEqual(selectedSource.utf8) == true
        }
    }

    private func invalidate(_ reason: AssistantReviewNavigation.Invalidation = .source) {
        if stale { return }
        searchSheet?.close()
        proposalReview?.close()
        navigation.invalidate(reason)
        consent.clear(scope)
        onClearHighlights?()
        request?.cancel()
        finish(nil)
    }

    func showLocal() { navigation.showChanges() }

    func showReviewChat() {
        navigation.showConversation()
        render()
    }

    var proposalReview: AssistantProposalReview? { proposals.sheet }

    func reviewProposals(at index: Int, fromCard: Bool = false) {
        if navigation.hasBrief, !isShowingChat { onRevealChat?() }
        guard let host = panel.question.window, host.attachedSheet == nil, proposalReview == nil,
            request == nil, analysis.canReviewEdit(at: index), !closed, !stale
        else { return }
        guard isCurrent else {
            invalidate()
            return
        }
        proposals.review(
            model: analysis, index: index, project: scope == .project ? project : nil,
            document: sourceURL, source: fullSource, provider: provider, fromCard: fromCard, on: host
        ) { [weak self] model in
            guard let self, self.analysis === model, !self.closed, self.request == nil, model.canReviewEdit(at: index),
                !self.stale
            else { return false }
            self.revalidateSources()
            return !self.stale
        }
    }

    func refreshReviewActions() {
        analysis.clearKnowledgeFixes()
        guard analysis.requestedReviewActions, !analysis.stale, let owner = knowledgeOwner else { return }
        analysis.findKnowledgeFixes(in: owner, scope: scope, source: fullSource, document: sourceURL) {
            [weak self, weak model = analysis] in
            guard let self, let model else { return false }
            return self.analysis === model && !self.closed && !self.stale && self.request == nil && self.isCurrent
        }
    }

    private func configureOverview(_ model: AssistantOverview) {
        model.presentCanvas = { [weak self, weak model] pages in
            guard let self, self.analysis === model, !self.closed, let owner = self.knowledgeOwner else { return false }
            var presentation = pages
            if self.comparing { presentation.revision = assistantString(Scope.current.rawValue) }
            return owner.presentEvidence(presentation, returningTo: assistantString("Findings")) != nil
        }
        model.onCheckLink = { [weak self, weak model] label in
            guard let self, self.analysis === model, self.canCheckLink,
                let context = self.panel.related.context,
                let page = self.panel.related.reviewedLinks.first(where: { context.label($0.id) == label })
            else { return }
            let checkout = self.panel.related.reviewCheckout
            let revision = self.analysis.revision
            Task { [weak self, weak model] in
                guard let self, self.analysis === model, self.analysis.revision == revision,
                    self.canCheckLink
                else { return }
                await self.includeRecommendations([page], checkout: checkout, asReply: false, recheck: true)
            }
        }
        model.onResumeReply = { [weak self, weak model] in
            guard let self, self.analysis === model, !self.closed, self.replying != nil, self.request == nil else {
                return
            }
            self.onRevealChat?()
            self.panel.question.window?.makeFirstResponder(self.panel.question)
        }
        model.onBriefStatus = { [weak self, weak model] status in
            guard let self, let model, model === self.analysis, self.navigation.hasBrief, !self.closed,
                !self.isShowingChat, model.briefStatus == status
            else { return }
            switch status {
            case .working:
                if self.request != nil { self.sendOrStop() }
            case .notice: self.onRevealChat?()
            }
        }
        model.canEdit = allowsProposals
        model.canReviewPullDecision = { [weak self, weak model] in
            guard let self, self.analysis === model else { return false }
            return self.allowsPullDecisionReview
        }
        model.timeline = scope == .document ? timeline : nil
        model.revealsSourceOnActivation = [
            .document, .excerpt, .selection, .draft, .current, .previous, .diff, .diffExcerpts,
        ].contains(scope)
        model.canComment = [.document, .current, .previous, .diff, .diffExcerpts, .project].contains(scope)
        if scope == .document, validateExploration == nil {
            model.onOpenDraft = { [weak self, weak model] index in
                guard let self, self.analysis === model, self.navigation.hasBrief, self.scope == .document else {
                    return
                }
                self.reviewProposals(at: index, fromCard: true)
            }
        }
        model.onReview = { [weak self, weak model] index in
            guard let self, self.analysis === model else { return }
            self.reviewProposals(at: index)
        }
        model.onChange = { [weak self] in
            self?.navigation.updateProgress()
            self?.updateRelated()
        }
        model.onAction = { [weak self, weak model] action in
            guard let self, let model, !self.closed, self.request == nil, !self.stale,
                model === self.analysis
            else { return }
            if case .editComment = action {
                guard self.isCurrent else { return self.invalidate() }
                self.onAction?(self.scope, action, self.fullSource)
                return
            }
            if self.navigation.hasBrief, !self.isShowingChat {
                self.onRevealChat?()
                guard self.isShowingChat, !self.stale, self.analysis === model else { return }
            }
            guard self.isCurrent else {
                self.invalidate()
                return
            }
            let target: Scope = self.scope
            switch action {
            case .show(let item):
                if self.onEvidence?(target, [item], 0, true) != true {
                    self.composer.notice = assistantString("No matching passage in this view.")
                    self.updateControls()
                }
            case .suggest(let item):
                self.beginReply(item, target: target, suggest: true)
            case .reply(let item):
                self.beginReply(item, target: target)
            case .explain(let item):
                guard self.canReplaceDraft else {
                    self.composer.notice = replyString("cannotReply")
                    self.updateControls()
                    return
                }
                self.prepareQuestion(assistantString("Explain this passage in context.") + "\n" + item.quote)
                self.quotedDraft = true
            default:
                switch action {
                case .history:
                    _ = self.navigation.leaveBrief()
                case .replace, .comment:
                    let visitsSource = target == .document && self.knowledgeOwner?.onOpenSourceTab != nil
                    if target != .project && !visitsSource { _ = self.navigation.leaveBrief() }
                default: break
                }
                self.onAction?(
                    target, action, target == .current ? self.conversation.contexts[.current] ?? "" : self.fullSource)
            }
        }
        if model.requestedReviewActions { refreshReviewActions() }
    }

    private func prepareQuestion(_ question: String) {
        guard request == nil, !closed, !stale else { return }
        guard canRunCommand else {
            analyzing = false
            navigation.showConversation()
            render()
            return
        }
        composer.setDraft(question)
        if copyOnly {
            navigation.showConversation()
            resetNotice()
            return
        }
        runningCommand = true
        sendOrStop()
        if request == nil { finish(nil) }
    }

    private var canRunCommand: Bool {
        if validateExploration != nil { return explorationProvider != nil }
        #if !APP_STORE
            if permission?.mode == .never || destination.needsModelChoice { return false }
        #endif
        return !destination.scanning && (provider != nil || copyOnly)
    }

    var services = Services()
    private var consent = AssistantConsent()
    #if !APP_STORE
        private var permission: AssistantPermission? {
            provider?.externalProvider.map { AssistantPermission(provider: $0, defaults: services.defaults) }
        }
        private var selected: AssistantInstallation? { destination.selected }
    #endif

    init?(
        document: URL, markdown: String?, diff: String?, selection: String?, current: String? = nil,
        previous: String? = nil, draft: String? = nil
    ) {
        self.sourceURL = document
        conversation = AssistantConversation(
            markdown: markdown, diff: diff, selection: selection, current: current, previous: previous)
        if let draft { conversation.setContext(draft, for: .draft) }
        if let markdown { conversation.setContext(Self.documentExcerpt(markdown), for: .excerpt) }
        guard let initial = conversation.scopes.first else { return nil }
        scope = initial
        panel = AssistantPanel(document: document)
        destination = AssistantDestination(panel: panel)
        composer = AssistantComposer(panel: panel, destination: destination)
        navigation = AssistantReviewNavigation(panel: panel, document: document)
        super.init(window: panel)
        navigation.onRecheck = { [weak self] in self?.recheckReview() }
        navigation.onOpenExistingReview = { [weak self] in self?.openExistingReview() ?? false }
        navigation.onPageChange = { [weak self] in
            guard let self else { return }
            if navigation.showingAnalysis { revalidateSources() }
            render()
        }
        panel.delegate = self
        panel.question.delegate = self
        connect(panel.replyFiles, #selector(includeReplyFiles))
        connect(panel.replyCancel, #selector(cancelReply))
        reloadScopes()
        panel.related.onLinksChanged = { [weak self] in self?.updateReviewLinks() }
        panel.related.onRecommendation = { [weak self] matches, checkout, asReply in
            await self?.includeRecommendations(matches, checkout: checkout, asReply: asReply)
        }
        panel.related.onUnavailable = { [weak self] in
            self?.composer.notice = relatedString("changed")
            self?.updateControls()
        }
        panel.related.onInclude = { [weak self] urls, asReply in
            guard let self, self.canExtendContext else { return false }
            let reply = asReply ? self.relatedReply : nil
            guard !asReply || reply != nil else { return false }
            return self.extendContext(urls, reply: reply)
        }
        connect(panel.source, #selector(changeSource))
        for case let item as NSButton in panel.suggestions.arrangedSubviews {
            connect(item, #selector(suggest(_:)))
        }
        panel.transcript.onCitation = { [weak self] turn, number in
            self?.showEvidence(turn: turn, number: number, scroll: true)
        }
        #if !APP_STORE
            connect(panel.sharing, #selector(showSharing))
            sharing.onInspect = { [weak self] focused in
                guard let self else { return }
                let match = focused ? self.matchingContext : nil
                guard !focused || match != nil else { return }
                self.previewSharing(focused: match)
            }
            connect(panel.setup, #selector(showToolSetup))
            panel.modelPicker.onChange = { [weak self] in
                guard let self, self.request == nil, !self.closed else { return }
                self.refreshModelChoice()
                self.panel.question.window?.makeFirstResponder(self.panel.question)
            }
            panel.modelPicker.onExternalChange = { [weak self] in self?.refreshModelChoice() }
            NotificationCenter.default.addObserver(
                self, selector: #selector(sharingChanged(_:)), name: AssistantPermission.changed, object: nil)
            for name in [Notification.Name.openCodeSessionChanged, AssistantModelPicker.changed] {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(openCodeSessionChanged(_:)), name: name, object: nil)
            }
            connect(panel.useLocal, #selector(useLocalAssistant))
        #endif
        connect(panel.providers, #selector(changeProvider))
        connect(panel.reset, #selector(newChat))
        connect(panel.recovery, #selector(recover))
        connect(panel.submit, #selector(sendOrStop))
    }

    required init?(coder: NSCoder) { nil }

    private func connect(_ item: NSMenuItem, _ action: Selector) {
        item.target = self
        item.action = action
    }

    private func connect(_ control: NSControl, _ action: Selector) {
        control.target = self
        control.action = action
    }

    func present(in reader: NSWindow) {
        if panel.parent == nil { rescan() }
        panel.reveal(beside: reader)
    }

    func dock(in sidebar: ContentsSidebar) {
        guard !isDocked, let content = panel.contentView else { return }
        isDocked = true
        panel.contentView = nil
        sidebar.attachChat(content)
        rescan()
    }

    func leaveBriefForSource() -> (() -> Void)? { navigation.leaveBrief() }

    /// Discovery can outlast a tab visit. Leave the prepared question in
    /// place, but require a new Send if the reader leaves before it runs.
    func cancelDeferredCommand() {
        dismissSharingPreview()
        guard afterDiscovery.isPending else { return }
        afterDiscovery.cancel()
        updateControls()
    }

    func setChatVisible(_ visible: Bool, focus: Bool = true) {
        navigation.setChatVisible(visible)
        isShowingChat = visible
        defer {
            updateBriefStatus()
            knowledgeOwner?.refreshSummaryButton()
        }
        if visible {
            revalidateSources()
            refreshHighlights()
            if focus { panel.question.window?.makeFirstResponder(panel.question) }
        } else {
            cancelDeferredCommand()
            onClearHighlights?()
        }
    }

    private var lastCitation: (turn: Int, number: Int?)?

    func refreshHighlights() {
        showEvidence(turn: lastCitation?.turn, number: lastCitation?.number, scroll: false)
    }

    private func showEvidence(turn: Int? = nil, number: Int? = nil, scroll: Bool) {
        if turn == nil { lastCitation = nil }
        guard !closed, isShowingChat else { return }
        onClearHighlights?()
        guard !stale, let onEvidence else { return }
        if scroll && !isCurrent {
            invalidate()
            return
        }
        if number == nil && [.project, .feedback, .notes, .checkpoint].contains(scope) { return }
        let turns = conversation.turns(scope: scope, provider: provider)
        let index = turn ?? (turns.count - 1)
        guard turns.indices.contains(index) else { return }
        let evidence = turns[index].evidence
        guard !evidence.isEmpty else { return }
        lastCitation = (index, number)
        let candidates = evidence.indices.filter { number == nil || evidence[$0].number == number }
        for item in candidates where onEvidence(scope, evidence, item, scroll) {
            return
        }
        if scroll {
            composer.notice = assistantString("No matching passage in this view.")
            updateControls()
        }
    }

    override func close() {
        if isDocked { endSession() } else { super.close() }
    }

    func windowWillClose(_ notification: Notification) { endSession() }

    private func endSession() {
        guard !closed else { return }
        closed = true
        sourceMonitor.stop()
        dismissSharingPreview()
        analysis.clearKnowledgeFixes()
        navigation.close()
        matching.clear()
        panel.related.cancel()
        searchSheet?.close()
        proposalReview?.close()
        onClearHighlights?()
        #if !APP_STORE
            sharing.update(permission: nil, enabled: false, requiresApproval: false)
            NotificationCenter.default.removeObserver(self, name: AssistantPermission.changed, object: nil)
        #endif
        destination.cancel()
        request?.cancel()
        panel.parent?.removeChildWindow(panel)
        onClose?()
    }

    private var draft: String { composer.draft }
    private var openFindings: String {
        return analysis.openInterpretations.joined(separator: "\n")
    }

    /// Try the complete review first. Only the local model can tell us that
    /// its window is exhausted. An excerpt owns a separate, visible thread.
    private func retryWithExcerpt(_ turn: AssistantTurn) -> Bool {
        guard runningCommand, turn.provider == .onDevice, provider == .onDevice, turn.analyzing,
            turn.scope == scope, !closed, !stale, isCurrent, isShowingChat, draft.isEmpty
        else { return false }
        let excerpt: Scope
        switch scope {
        case .document: excerpt = .excerpt
        case .diff: excerpt = .diffExcerpts
        default: return false
        }
        guard let index = conversation.scopes.firstIndex(of: excerpt) else { return false }
        request = nil
        panel.source.selectItem(at: index)
        changeSource()
        analyzing = true
        prepareQuestion(excerpt.summaryQuestion)
        return true
    }

    var sharedContent: String { makeRequest(contentOnly: true, focused: focusedRequest) }
    private var prompt: String { makeRequest(contentOnly: false, focused: focusedRequest) }

    /// Only an ordinary question carries history. One exchange has nothing to drop.
    private var latestExchangePrompt: String? {
        guard replying == nil, !analyzing, conversation.turns(scope: scope, provider: provider).count > 1
        else { return nil }
        return makeRequest(contentOnly: false, focused: focusedRequest, historyTurns: 1)
    }

    private func makeRequest(
        contentOnly: Bool, focused: AssistantDocumentContext?,
        historyTurns: Int = AssistantConversation.promptHistoryTurns
    ) -> String {
        if let replying { return replying.prompt(answer: draft, source: selectedSource, contentOnly: contentOnly) }
        let target = scope
        let command =
            target == .project || target == .document ? summaryCommand(for: target) : assistantString(actionTitle)
        let query = analyzing && (draft.isEmpty || draft == command) ? target.summaryQuestion : draft
        var state: String?
        if !analyzing, analysis.isAnalysis, focused == nil {
            state =
                String(
                    format: assistantString("Remaining findings: %ld of %ld."), analysis.aiRemaining, analysis.aiTotal)
                + "\n" + openFindings
        } else if scope == .draft, let provider, let previous = priorDraftFindings[provider], !previous.isEmpty {
            state = assistantString("Earlier draft findings to recheck against the current text:") + "\n" + previous
        }
        if let latestEdit, latestEdit.provider == provider, scope == .draft,
            latestEdit.source.utf8.elementsEqual(selectedSource.utf8),
            let span = Range(latestEdit.range, in: selectedSource)
        {
            state = [state, assistantString("Last approved edit in this draft:") + " " + String(selectedSource[span])]
                .compactMap { $0 }.joined(separator: "\n")
        }
        if validateExploration != nil, target == .project, let highlight = project?.highlight {
            state = [assistantString("Selection") + "\n" + highlight, state].compactMap { $0 }.joined(separator: "\n\n")
        }
        if analyzing, target == .project, let comments = project?.documentComments {
            state = knowledgeFixString("summarizeComments") + " · " + sourceURL.lastPathComponent + "\n" + comments
        }
        var savedEdits = [String]()
        if runningCommand, !analyzing, canRecheckSavedChanges, let project, let provider {
            savedEdits = proposals.savedPassages(in: project, provider: provider)
        }
        let request = conversation.prompt(
            query, scope: target, provider: provider,
            includeCitations: !copyOnly && !(analyzing && provider == .onDevice),
            instructions: analyzing
                ? AssistantConversation.analysisInstructions(
                    for: provider, project: target == .project, includesComments: project?.documentComments != nil)
                : nil,
            state: state, contentOnly: contentOnly, focused: focused, explainPassages: explainingPassages,
            exploring: validateExploration != nil && !analyzing, historyTurns: historyTurns,
            savedEdits: savedEdits)
        guard target == .project, provider == .onDevice, !analyzing, !contentOnly, let project
        else { return request }
        return project.recheckPrompt(request, question: query)
    }

    /// Reusing the reader window keeps the other threads intact. A new
    /// selection must never inherit a session grant from the previous passage.
    func replaceSelection(_ text: String?) -> Bool {
        guard request == nil else { return false }
        consent.clear(.selection)
        navigation.replaceSelection()
        clearQuotedDraft()
        conversation.replaceSelection(text)
        reloadScopes()
        changeSource()
        return true
    }

    /// Asking about the same passage again should restore its existing thread
    /// even if the user previously switched to the full document.
    func preferSelection() {
        guard scope != .selection, let index = conversation.scopes.firstIndex(of: .selection) else { return }
        guard request == nil else { return }
        panel.source.selectItem(at: index)
        changeSource()
    }

    @objc private func changeSource() {
        let index = panel.source.indexOfSelectedItem
        guard conversation.scopes.indices.contains(index) else { return }
        let next = conversation.scopes[index]
        panel.question.resetDraftHistory()
        if next != scope, !draft.isEmpty {
            if let external = provider?.externalProvider { consent.revoke(external, for: next) }
            if scope == .selection || scope == .diffExcerpts || (scope == .excerpt && next == .document) {
                confirmDraftScope = true
            }
        }
        if scope == .diffExcerpts || next == .diffExcerpts, draft == scope.summaryQuestion {
            composer.setDraft(next.summaryQuestion)
        }
        if scope != next {
            clearQuotedDraft()
            analyzing = false
            navigation.showConversation()
        }
        scope = next
        resetNotice()
    }

    private func resetNotice() {
        afterDiscovery.cancel()
        composer.notice = nil
        render()
        showEvidence(scroll: false)
        panel.question.window?.makeFirstResponder(panel.question)
    }

    @objc private func suggest(_ sender: NSButton) {
        if !draft.isEmpty {
            guard let context = matchingContext else { return }
            focusedRequest = context
            sendOrStop()
            if request == nil { focusedRequest = nil }
            return
        }
        guard canReplaceDraft, canRunCommand, !stale else { return }
        if canRecheckSavedChanges {
            analyzing = false
            prepareQuestion(assistantDecisionString("recheckQuestion"))
            return
        }
        if validateExploration != nil {
            explainExploration()
            return
        }
        if scope == .document || summarizesFiles {
            if openExistingReview() { return }
            prepareSummary(scope)
        } else {
            analyzing = true
            prepareQuestion(assistantString(actionTitle))
        }
    }

    private var canRecheckSavedChanges: Bool {
        guard scope == .project, let project, let provider, validateExploration == nil,
            conversation.turns(scope: scope, provider: provider).isEmpty
        else { return false }
        return proposals.canRecheck(project, provider: provider)
    }

    private var editingDraft: Bool { composer.editingDraft }

    var canReplaceDraft: Bool {
        !closed && request == nil && replying == nil && draft.isEmpty && !editingDraft
    }

    /// Keep the exact editable text, including indentation. A request already
    /// sent to a provider must never reappear as an unsent question.
    struct QuestionDraft {
        let text: String
        let scope: Scope
        let destination: String?
        let confirmScope: Bool
    }

    var unsentQuestion: QuestionDraft? {
        guard !closed, !quotedDraft, !scope.sensitive, pending == nil, !oversized, !draft.isEmpty else { return nil }
        let focused = conversation.turns(scope: scope, provider: provider).last?.focused == true
        return QuestionDraft(
            text: panel.question.string, scope: scope, destination: provider?.preference ?? destination.preferredModel,
            confirmScope: confirmDraftScope || focused || scope == .selection)
    }

    func restoreQuestion(_ question: QuestionDraft) {
        guard canReplaceDraft else { return }
        destination.restore(question.destination)
        confirmDraftScope = question.confirmScope || question.scope != scope || question.destination == nil
        composer.setDraft(question.text)
        composer.notice = assistantString("Question restored. Check the context before sending.")
        updateControls()
    }

    /// Only a reader command may queue an analysis during discovery.
    @discardableResult
    func prepareChangeSummary() -> Bool {
        guard canReplaceDraft, conversation.scopes.contains(.diff) else { return false }
        prepareSummary(.diff)
        return true
    }

    private func prepareSummary(_ source: Scope) {
        guard let index = conversation.scopes.firstIndex(of: source) else { return }
        panel.source.selectItem(at: index)
        scope = source
        analyzing = true
        composer.setDraft(summaryCommand(for: source))
        resetNotice()
        if destination.scanning {
            afterDiscovery.prepare(.summary(source), defaults: services.defaults)
            updateControls()
        } else {
            runSummaryIfReady(source)
        }
    }

    private func summaryCommand(for source: Scope) -> String {
        if source == .document { return assistantString("Analyze Document") }
        if source == .project {
            return project?.documentComments == nil
                ? assistantString("Check Consistency") : knowledgeFixString("summarizeComments")
        }
        return source.summaryQuestion
    }

    private func runSummaryIfReady(_ source: Scope) {
        afterDiscovery.cancel()
        guard isShowingChat, !closed, request == nil,
            scope == source, draft == summaryCommand(for: source), !editingDraft
        else { return }
        prepareQuestion(draft)
    }

    /// Shortcuts may prepare a question, but cannot submit or replace an unsent one.
    func prepareDraft(_ text: String) -> Bool {
        guard !closed, request == nil, !editingDraft else { return false }
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return true }
        guard draft.isEmpty, replying == nil else { return false }
        analyzing = false
        composer.setDraft(question)
        resetNotice()
        return true
    }

    private func clearQuotedDraft() {
        decisionDraft = nil
        replying = nil
        guard quotedDraft else { return }
        quotedDraft = false
        composer.setDraft("")
    }

    func textDidChange(_ notification: Notification) {
        dismissSharingPreview()
        if request == nil { decisionDraft?.edited = true }
        if confirmDraftScope && draft.isEmpty && !editingDraft {
            confirmDraftScope = false
            #if !APP_STORE
                updateSharingControl()
            #endif
        }
        analyzing = false
        afterDiscovery.cancel()
        composer.notice = nil
        updateControls()
    }

    private func welcomeState(project: AssistantProject?) -> AssistantPanel.Welcome {
        if destination.scanning { return .looking }
        if !destination.hasModels { return .setup }
        guard let provider else { return .choose }
        if let project { return .project(project, paths: selectedFileNames) }
        return .ask(scope, onDevice: provider == .onDevice)
    }

    private func dismissSharingPreview() {
        #if !APP_STORE
            sharingPreview?.close()
            sharingPreview = nil
        #endif
    }

    private func render() {
        dismissSharingPreview()
        navigation.activate(
            scope: scope, provider: provider, project: project, source: fullSource,
            defaults: services.defaults, isCurrent: isCurrent, configure: configureOverview)
        let turns = conversation.turns(scope: scope, provider: provider)
        panel.question.placeholder =
            replying == nil
            ? assistantString(turns.isEmpty ? "Ask a question" : "Ask a follow-up")
            : replyString("answerPlaceholder")
        panel.question.setAccessibilityLabel(panel.question.placeholder)
        let previous = conversation.previousReview(scope: scope, provider: provider)
        panel.transcript.show(
            turns, provider: provider?.title ?? "", pending: analyzing && pending != nil ? "" : pending,
            project: scope == .project ? project : nil, stale: stale, previous: previous)
        let showingFiles = scope == .project && project != nil && !stale
        panel.welcome.isHidden =
            pending != nil || !turns.isEmpty || !previous.isEmpty || (replying != nil && !showingFiles)
        panel.transcript.isHidden = !panel.welcome.isHidden
        if !panel.welcome.isHidden {
            panel.showWelcome(
                welcomeState(project: showingFiles ? project : nil), localHint: destination.localHint,
                exploring: validateExploration != nil)
        }
        let busy = request != nil
        if analysis.composingReply != (replying != nil) { analysis.composingReply = replying != nil }
        navigation.render(busy: busy, pending: pending != nil)
        monitorVisibleReview()
        composer.showReply(
            replying, files: scope == .project ? project?.files ?? [] : [], names: selectedFileNames,
            canIncludeReplyFiles: canIncludeReplyFiles, pending: pending != nil, busy: busy, stale: stale)
        destination.render(busy: busy, defaults: services.defaults)
        #if !APP_STORE
            updateSharingControl()
        #endif
        panel.setReady(!busy && !destination.scanning)
        panel.question.isEditable = !busy
        panel.source.toolTip = panel.source.titleOfSelectedItem
        panel.source.isEnabled = !busy && conversation.scopes.count > 1
        updateControls()
    }

    private var relatedReply: AssistantReply? {
        let index = analysis.selection
        guard navigation.showingAnalysis, canReplaceDraft, !analysis.stale, analysis.status[index] == nil,
            analysis.knowledgeFixes[index] == nil,
            analysis.findings.items.indices.contains(index)
        else { return nil }
        return AssistantReply(
            analysis.findings.items[index], source: fullSource, canEdit: true,
            project: scope == .project ? project : nil)
    }

    private var canCheckLink: Bool {
        scope == .document && hasSummary && canSummarizeDocument && canRunCommand && !copyOnly
            && analysis.fullAnalysis && analysis.requestedReviewActions && !analysis.loading
            && allowsProjectSuggestions() && relatedRoot?() != nil
    }

    private func updateReviewLinks() {
        let row = panel.related
        var pages = [String]()
        if canCheckLink, let context = row.context, context.document == sourceURL {
            pages = row.reviewedLinks.map { context.label($0.id) }
        }
        if analysis.linkedPages != pages { analysis.linkedPages = pages }
    }

    private func updateRelated() {
        defer { updateReviewLinks() }
        let included = scope == .project ? project?.files.map(\.url) ?? [] : [sourceURL]
        let canExtend = canExtendContext
        let suggest =
            scope == .document && analysis.fullAnalysis && analysis.requestedReviewActions
            && !analysis.loading && !analysis.stale
            && analysis.revision != rejectedSuggestions && allowsProjectSuggestions()
            && canExtend && provider != nil
        panel.related.update(
            document: sourceURL, source: canExtend ? conversation.contexts[.document] : nil,
            root: relatedRoot?(), included: included, enabled: request == nil && !stale && provider != nil,
            offerReply: canExtend && relatedReply != nil,
            analysis: suggest ? analysis.revision : nil,
            evidence: suggest ? analysis.findings.items.flatMap { $0.evidence.map(\.quote) } : [])
    }

    private var canFocusQuestion: Bool {
        guard scope == .document, !isWriter, !stale, !closed, !analyzing, !runningCommand,
            !editingDraft, !copyOnly, request == nil, replying == nil, canRunCommand,
            !oversized, !draft.isEmpty, !selectedSource.isEmpty, selectedSource.utf8.count <= AssistantProject.maxBytes
        else { return false }
        // A follow-up may depend on the previous answer. Never silently omit it.
        return conversation.turns(scope: scope, provider: provider).isEmpty
    }

    private var matchingContext: AssistantDocumentContext? {
        guard canFocusQuestion else { return nil }
        return matching.result(for: draft, source: selectedSource, onDevice: provider == .onDevice)
    }

    private func updateControls() {
        let canRequestSuggestions = canRunCommand && !copyOnly && canReplaceDraft
        if analysis.canRequestSuggestions != canRequestSuggestions {
            analysis.canRequestSuggestions = canRequestSuggestions
        }
        knowledgeOwner?.refreshSummaryButton()
        defer {
            updateBriefStatus()
            updateExplorationReadiness()
        }
        updateRelated()
        let tooLong = oversized
        let hasQuestion = tooLong || !draft.isEmpty
        if canFocusQuestion {
            matching.prepare(question: draft, source: selectedSource, onDevice: provider == .onDevice) {
                [weak self] in self?.updateControls()
            }
        } else {
            matching.clear()
        }
        let offer = matching.context != nil
        let includesComments = scope == .project && project?.documentComments != nil
        let title =
            includesComments && !offer
            ? summaryCommand(for: scope)
            : assistantString(offer ? "focused.ask" : analysis.isAnalysis ? "Recheck" : actionTitle)
        let exploring = validateExploration != nil
        let canSuggest = request == nil && replying == nil && canRunCommand && !stale
        let busy = request != nil
        let approved = provider?.externalProvider.map { consent.contains($0, for: scope) } ?? false
        let history = !conversation.turns(scope: scope, provider: provider).isEmpty
        let recheck = !hasQuestion && canRecheckSavedChanges
        let edits = exploring && allowsProposals && provider != nil && canSuggest
        panel.transcript.offerPreparation(edits && !hasQuestion && hasExplanation) { [weak self] in
            self?.prepareFromExplanation()
        }
        composer.showActions(
            title: recheck ? assistantDecisionString("recheck") : exploring ? explorationTitle : title,
            hint: exploring
                ? passageString(hasCheckedPassages ? "explainHint" : "explainPinHint")
                : recheck
                    ? assistantDecisionString("recheckQuestion")
                    : includesComments && !offer ? title : assistantString(offer ? "focused.limit" : actionTitle),
            offer: (!hasQuestion || offer) && canSuggest && !(exploring && history) && composer.recovery == nil,
            canSuggestEdits: edits && !panel.transcript.offersPreparation,
            canReset: !busy && provider != nil && (approved || history || hasQuestion || analysis.isAnalysis),
            canChangeProvider: canChangeProvider)
        #if APP_STORE
            let blocked = false
        #else
            let blocked = permission?.mode == .never
            let localRetry = composer.failure?.localRetry != nil
            panel.useLocal.isHidden =
                !canChangeProvider || stale || editingDraft || provider == .onDevice
                || destination.availability != .available
                || !(provider == nil || blocked || destination.needsModelChoice || localRetry)
            if !panel.useLocal.isHidden {
                panel.useLocal.title = assistantString(localRetry ? "local.retry" : "local.switch")
            }
        #endif
        let discovery = destination.scanning ? assistantString("Looking for assistants…") : nil
        let activity = afterDiscovery.isPending ? discovery : request?.activity
        panel.showProgress(request?.awaitingPermission == true ? nil : discovery ?? activity)
        composer.showSubmission(
            activity: activity, submitted: pending != nil, blocked: blocked, stale: staleSource, exploring: exploring,
            hasRecentContext: conversation.hasRecentContext(scope: scope, provider: provider))
    }

    private func updateBriefStatus() {
        var status: AssistantOverview.BriefStatus?
        if !isShowingChat, navigation.hasBrief, !stale {
            if let request {
                status = .working(panel.status.stringValue, request: request.id)
            } else if let notice = composer.notice {
                status = .notice(notice)
            }
        }
        if analysis.briefStatus != status { analysis.briefStatus = status }
    }

    private var staleSource: AssistantComposer.StaleSource? {
        guard let reason = navigation.invalidation else { return nil }
        if case .decision(let message) = reason { return .decision(message) }
        // Refreshing from currentSource would substitute every open note or
        // cached PR comment for the messages chosen in the original review.
        if scope == selectedFeedback?.scope { return .decision(workspaceAction("changed")) }
        if scope == .project && needsFileSelection { return .files }
        if scope == .checkpoint, let checkpoint, let latest = currentSource?(isWriter ? .draft : .document),
            latest.utf8.elementsEqual(checkpoint.utf8)
        {
            return .unchanged
        }
        if canRefreshContext {
            if navigation.hasBrief && (!draft.isEmpty || editingDraft) { return .decision(briefString("keepDraft")) }
            return .refresh
        }
        if validateExploration != nil { return .exploration }
        return comparing ? .comparison : .unavailable
    }

    /// A Console connection can change while another provider answers.
    private var needsRescan = false

    func rescan() { rescan(keepingNotice: false) }

    private func rescan(keepingNotice: Bool) {
        guard request == nil, !destination.scanning, !closed else { return }
        guard !(stale && quotedDraft) else { return }
        needsRescan = false
        if panel.providers.numberOfItems > 0, !keepingNotice { composer.notice = nil }
        consent.clear()
        destination.rescan(
            exploring: validateExploration != nil, defaults: services.defaults, check: services.availability,
            discover: services.discover
        ) { [weak self] in
            guard let self, !closed else { return }
            let action = afterDiscovery.take(in: panel.parent ?? panel.question.window, defaults: services.defaults)
            render()
            showEvidence(scroll: false)
            switch action {
            case .summary(let source): runSummaryIfReady(source)
            case .comments(let originalScope, let question):
                guard isShowingChat, request == nil, !editingDraft, scope == originalScope, draft == question,
                    canRunCommand, !copyOnly
                else { return }
                sendOrStop()
            case .question(let originalScope, let question, let recipient):
                // Without an intended recipient only this Mac can answer. The
                // reader has not seen the name of any external provider yet.
                guard isShowingChat, request == nil, !editingDraft, scope == originalScope, draft == question,
                    canRunCommand, !copyOnly,
                    recipient == nil ? provider == .onDevice : provider?.preference == recipient
                else { return }
                sendOrStop()
            case nil: break
            }
        }
        render()
    }

    #if !APP_STORE
        private func refreshModelChoice() {
            guard !closed, request == nil, provider?.externalProvider != nil else { return }
            if composer.notice == assistantString("model.rejected") { composer.notice = nil }
            updateControls()
        }

        private var requiresApproval: Bool {
            let wasFocused =
                scope == .document && conversation.turns(scope: scope, provider: provider).last?.focused == true
            return AssistantConsent.requiresSingleUse(
                scope: scope, mode: permission?.mode, focused: focusedRequest != nil,
                expanding: confirmDraftScope || wasFocused, writer: isWriter)
        }

        private var sharingRequest: AssistantConsent.Request? {
            guard let selected, let permission, permission.provider == selected.provider else { return nil }
            return .init(
                installation: selected, mode: permission.mode, scope: scope,
                singleUse: requiresApproval, ordinaryQuestion: !analyzing && replying == nil)
        }

        private lazy var sharing = AssistantSharingMenu(button: panel.sharing)

        private func updateSharingControl() {
            sharing.update(
                permission: permission,
                enabled: !closed && !destination.scanning && request?.awaitingPermission != true,
                requiresApproval: requiresApproval)
        }

        func sharingMenu() -> NSMenu? {
            guard let permission else { return nil }
            return sharing.menu(
                permission: permission, requiresApproval: requiresApproval,
                canInspect: !draft.isEmpty && !oversized && !stale && panel.ready && !destination.needsModelChoice,
                matching: matchingContext != nil)
        }

        private(set) weak var sharingPreview: NSPopover?

        private func previewSharing(focused: AssistantDocumentContext?) {
            guard panel.ready, !closed, !draft.isEmpty, !oversized, let provider = provider?.externalProvider,
                permission?.mode != .never, !stale
            else { return }
            guard isCurrent else {
                invalidate()
                return
            }
            let content = makeRequest(contentOnly: true, focused: focused)
            guard !content.isEmpty else { return }
            let label = assistantString(focused == nil ? scope.rawValue : "focused.label")
            sharingPreview?.close()
            sharingPreview = AssistantPermission.showContent(
                content, context: provider.title + " · " + label, from: panel.sharing)
        }

        @objc private func showSharing() {
            guard panel.sharing.isEnabled else { return }
            sharingMenu()?.popUp(
                positioning: nil, at: NSPoint(x: 0, y: panel.sharing.bounds.minY - 4), in: panel.sharing)
        }

        // A replacement connection can change accounts. A model change
        // can also send the next question to a different downstream vendor.
        @objc private func openCodeSessionChanged(_ notification: Notification) {
            guard !closed else { return }
            let modelChanged = notification.name == AssistantModelPicker.changed
            if modelChanged {
                guard notification.object as? UserDefaults === services.defaults,
                    notification.userInfo?["provider"] as? AssistantProvider == .opencode
                else { return }
            }
            let model = AssistantModel.external(.opencode)
            consent.revoke(.opencode)
            for scope in conversation.scopes { conversation.clear(scope: scope, provider: model) }
            priorDraftFindings[model] = nil
            if latestEdit?.provider == model { latestEdit = nil }
            if provider == model {
                cancelDeferredCommand()
                if let request {
                    request.cancel()
                    finish(request.awaitingPermission ? nil : request.stoppedNotice)
                }
                proposalReview?.close()
                searchSheet?.close()
                proposals.reset()
                navigation.resetConversation()
                decisionDraft = nil
                replying = nil
                quotedDraft = quotedDraft && !draft.isEmpty
                confirmDraftScope = !draft.isEmpty
                panel.question.resetDraftHistory()
                if modelChanged { resetNotice() }
            }
            guard !modelChanged else { return }
            guard request == nil else {
                needsRescan = true
                return
            }
            destination.cancel()
            rescan()
        }

        @objc private func sharingChanged(_ notification: Notification) {
            guard !closed, let defaults = notification.object as? UserDefaults, defaults === services.defaults,
                let changed = notification.userInfo?["provider"] as? AssistantProvider
            else { return }
            consent.revoke(changed)
            if provider == .onDevice, !destination.scanning {
                panel.detail.stringValue = destination.localHint
            }
            guard changed == provider?.externalProvider else { return }
            sharingPreview?.close()
            searchSheet?.close()
            // A sheet opened under the old policy must never authorize the new one.
            // An answer in flight was already sent, so only Never Allow stops it.
            if let request, request.pendingQuestion == nil || permission?.mode == .never {
                request.cancel()
                finish(request.awaitingPermission ? nil : request.stoppedNotice)
            }
            updateSharingControl()
            updateControls()
        }

    #endif

    // Cancel Reply keeps the author's words in the composer. Treat that
    // text as part of this provider's exchange until it is sent or cleared.
    private var canChangeProvider: Bool {
        !closed && request == nil && !destination.scanning && destination.hasModels && replying == nil
            && (!quotedDraft || (draft.isEmpty && !editingDraft))
    }

    @objc private func changeProvider() {
        let previous = provider
        guard let model = destination.select(allowed: canChangeProvider, defaults: services.defaults) else { return }
        if previous != model {
            panel.related.clearRecommendations()
            clearQuotedDraft()
            panel.question.resetDraftHistory()
        }
        if !draft.isEmpty, let external = model.externalProvider { consent.revoke(external, for: scope) }
        resetNotice()
    }

    @objc private func newChat() {
        guard request == nil, let provider else { return }
        panel.related.clearRecommendations()
        decisionDraft = nil
        replying = nil
        if scope == .draft {
            priorDraftFindings[provider] = nil
            latestEdit = nil
        }
        navigation.resetConversation()
        quotedDraft = false
        analyzing = false
        navigation.showConversation()
        confirmDraftScope = false
        conversation.clear(scope: scope, provider: provider)
        if let external = provider.externalProvider { consent.revoke(external, for: scope) }
        composer.setDraft("")
        resetNotice()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard textView === panel.question, !editingDraft else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)), request != nil || afterDiscovery.isPending {
            sendOrStop()
            return true
        }
        guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
        if copyOnly || NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
            textView.insertNewlineIgnoringFieldEditor(nil)
        } else if request == nil && !afterDiscovery.isPending && panel.submit.isEnabled {
            sendOrStop()
        }
        return true
    }

    private func retry(_ turn: AssistantTurn, command: Bool, locally: Bool = false) {
        guard request == nil, !editingDraft, locally || canRunCommand, !copyOnly, isShowingChat,
            provider == turn.provider, scope == turn.scope, panel.question.window?.attachedSheet == nil
        else { return }
        guard isCurrent, turn.project?.revision == (scope == .project ? project?.revision : nil),
            turn.focused?.matches(selectedSource) != false
        else { return invalidate() }
        guard command ? canReplaceDraft : draft.utf8.elementsEqual(turn.question.utf8) else { return }
        if locally {
            guard turn.replying == nil, canChangeProvider, destination.availability == .available else { return }
            panel.providers.selectItem(withTitle: AssistantModel.onDevice.title)
            changeProvider()
            guard provider == .onDevice, canRunCommand else { return }
        }
        // Recreate only the action, never a saved payload or prior approval.
        // The usual send path rebuilds the prompt and validates the sources.
        if command {
            analyzing = turn.analyzing
            explainingPassages = turn.requireCheckedEvidence
            prepareQuestion(turn.question)
        } else {
            focusedRequest = turn.focused
            sendOrStop()
            if request == nil { focusedRequest = nil }
        }
    }

    @objc private func sendOrStop() {
        if afterDiscovery.isPending {
            composer.notice = assistantString("Stopped.")
            cancelDeferredCommand()
            return
        }
        if let request {
            request.cancel()
            finish(request.stoppedNotice)
            return
        }
        guard !draft.isEmpty, !oversized, !closed, !editingDraft else { return }
        guard !stale, isCurrent else {
            invalidate()
            return
        }
        if destination.scanning {
            guard panel.submit.isEnabled else { return }
            // Send names its recipient only once one is selected. Before that,
            // only this Mac may answer without the reader pressing Send again.
            afterDiscovery.prepare(
                .question(scope, draft, recipient: provider?.preference), defaults: services.defaults)
            updateControls()
            return
        }
        if validateExploration != nil, explorationProvider == nil { return }
        #if APP_STORE
            if copyOnly {
                let content = sharedContent
                navigation.showConversation()
                render()
                panel.welcome.isHidden = true
                panel.transcript.isHidden = false
                panel.transcript.showSharedContent(content)
                composer.notice = assistantString(
                    writeClipboard(content) ? "Copied to the clipboard." : "Could not copy the text.")
                updateControls()
                return
            }
        #endif
        guard let model = provider, let host = panel.question.window, host.attachedSheet == nil else { return }
        let turn = AssistantTurn(
            question: draft, provider: model, scope: scope, project: scope == .project ? project : nil,
            replying: replying, analyzing: analyzing, focused: focusedRequest,
            exploring: validateExploration != nil, requireCheckedEvidence: explainingPassages)
        let text = prompt
        guard !text.isEmpty else { return }
        composer.notice = nil
        if focusedRequest != nil { confirmDraftScope = true }
        let services = self.services
        if model == .onDevice {
            let context = AssistantEvidenceContext(turn: turn, conversation: conversation)
            let shorter = latestExchangePrompt
            // Instructions and optional notes can inform the review, but only
            // the selected document bodies can substantiate its findings.
            let evidence = turn.analyzing ? (turn.project?.documentBodies ?? selectedSource) : nil
            start(turn, text: text, host: host) {
                try await services.inference.respond(
                    text, shorter: shorter, turn: turn, context: context, analysisSource: evidence)
            }
            return
        }
        #if !APP_STORE
            // No possible citation means no useful external request. Keep
            // the question in place so the reader can add another source.
            if turn.exploring, !turn.requireCheckedEvidence, !turn.analyzing, turn.replying == nil,
                turn.project?.evidenceRanges(excluding: turn.question).isEmpty == true
            {
                composer.notice = assistantString("evidence.unknown")
                updateControls()
                return
            }
            guard let approval = sharingRequest, let permission else { return }
            let decision = consent.decision(for: approval)
            guard decision != .blocked else { return }
            let alert = approval.alert(
                for: decision, content: sharedContent,
                label: assistantString(focusedRequest == nil ? scope.rawValue : "focused.label"),
                files: selectedFileNames, permission: permission)
            start(
                turn, text: text, host: host, alert: alert,
                authorize: { owner in
                    guard owner.sharingRequest == approval, owner.consent.decision(for: approval) == decision else {
                        return false
                    }
                    if alert != nil { owner.consent.confirmed(approval) }
                    return true
                },
                generate: {
                    try await services.inference.respond(
                        text, turn: turn, context: nil, approved: approval.installation)
                })
        #endif
    }

    // Both the approval and generation can outlive a checkout or access grant.
    // A changed ignore rule leaves the selected bytes untouched.
    private func validateRequestSources(_ operation: AssistantRequest) async -> Bool {
        let project = operation.turn.project
        let eligible: Bool
        if let selection = project?.discovery {
            let allowed = await selection.isEligible(for: sourceURL)
            eligible = allowed && relatedRoot?() == selection.root
        } else if let project, let check = validateExploreFiles {
            eligible = await check(project)
        } else {
            eligible = true
        }
        guard !Task.isCancelled, request === operation, !closed else { return false }
        guard eligible, isCurrent else {
            invalidate()
            return false
        }
        return true
    }

    private func start(
        _ turn: AssistantTurn, text: String, host: NSWindow, alert: NSAlert? = nil,
        authorize: @escaping @MainActor (ReviewAssistant) -> Bool = { _ in true },
        generate: @escaping @MainActor () async throws -> AssistantInference.Reply
    ) {
        request = AssistantRequest(turn: turn, input: composer.input, alert: alert) { [weak self] operation in
            guard let self, request === operation else { return }
            #if !APP_STORE
                if let alert {
                    let response = await services.confirm(alert, host)
                    guard !Task.isCancelled, request === operation else { return }
                    guard response == .alertFirstButtonReturn else { return finish(nil) }
                    operation.checkingSources()
                    updateControls()
                }
            #endif
            guard await validateDecision(), await validateRequestSources(operation) else { return }
            guard prompt.utf8.elementsEqual(text.utf8), authorize(self) else { return finish(nil) }
            await run(operation, generate: generate)
        }
        render()
    }

    private func run(_ operation: AssistantRequest, generate: @MainActor () async throws -> AssistantInference.Reply)
        async
    {
        let turn = operation.turn
        services.defaults.set(turn.provider.preference, forKey: AssistantModel.lastUsedKey)
        navigation.showConversation(preservingBrief: true)
        operation.beginAnswer()
        composer.setDraft("")
        render()
        do {
            try Task.checkCancellation()
            let receive: @MainActor @Sendable (String) -> Void = { [weak self, weak operation] snapshot in
                guard let self, let operation, self.request === operation, operation.acceptsPreview,
                    !self.closed, !self.stale, !Task.isCancelled
                else { return }
                self.panel.transcript.preview(turn.preview(snapshot, document: self.sourceURL))
            }
            let answer = try await AssistantStream.$onPartial.withValue(turn.allowsPreview ? receive : nil) {
                try await generate()
            }
            try Task.checkCancellation()
            guard request === operation else { return }
            operation.finishStreaming()
            updateControls()
            let verified = try await turn.verified(answer, in: conversation)
            guard request === operation, !closed, !Task.isCancelled else { return }
            // Local comment batches may have changed during generation.
            // Remote threads are checked on approval, without an extra fetch.
            if decisionDraft?.check.requiresPull == false {
                updateControls()
                guard await validateDecision() else { return }
            }
            guard await validateRequestSources(operation) else { return }
            guard let (result, exchange) = verified else {
                finish(nil, failure: AssistantFailure(nil, turn: turn, command: runningCommand))
                return
            }
            conversation.append(exchange, scope: turn.scope, provider: turn.provider)
            let previousRevision = analysis.revision
            var hasDecisionEdits = false
            if result.present(on: analysis, source: fullSource, project: turn.project, origin: turn.replying?.origin) {
                navigation.showAnalysis(
                    behindWorkspace: knowledgeOwner.map { $0.workspaceDestination != .work } == true)
                if let decisionCheck = decisionDraft?.check, analysis.revision != previousRevision,
                    let batch = analysis.findings.items.first?.proposalBatch
                {
                    analysis.decisionChecks[batch] = decisionCheck
                    hasDecisionEdits = true
                }
                if case .analysis = result { analysis.requestedReviewActions = true }
                refreshReviewActions()
            }
            if case .clarification(let followUp) = result {
                replying = followUp
                quotedDraft = true
                confirmDraftScope = true
            } else {
                replying = nil
                quotedDraft = false
                confirmDraftScope = focusedRequest != nil
            }
            analyzing = false
            finish(nil, answered: true)
            showEvidence(scroll: !navigation.hasBrief)
            // Complete the decision in the same main-actor turn. Once the composer
            // is ready, a later selection must not receive a previous turn’s sheet.
            let requestReview =
                hasDecisionEdits
                || (!navigation.hasBrief && turn.replying?.followsExplanation == true
                    && analysis.revision != previousRevision)
            let canPresent =
                knowledgeOwner.map { owner in
                    guard owner.workspaceDestination == .work, let window = owner.window else { return false }
                    return (window.tabGroup?.selectedWindow ?? window) === window
                } ?? true
            if requestReview && canPresent {
                reviewProposals(at: 0)
            }
        } catch {
            guard request === operation, !Task.isCancelled else { return }
            if error as? AppleAssistant.Failure == .context, retryWithExcerpt(turn) { return }
            finish(nil, failure: AssistantFailure(error, turn: turn, command: runningCommand))
        }
    }

    private func finish(_ key: String?, failure: AssistantFailure? = nil, answered: Bool = false) {
        let restore = !answered && pending != nil ? request?.input : nil
        focusedRequest = nil
        request = nil
        explainingPassages = false
        if let decisionDraft, stale || (answered && replying == nil) {
            // Retire the action, but keep the author's own wording available
            // to copy in this stale thread. Never transfer it to a new source.
            let keepDraft = stale && decisionDraft.edited && (restore != nil || !panel.question.string.isEmpty)
            self.decisionDraft = nil
            replying = nil
            quotedDraft = keepDraft
            confirmDraftScope = keepDraft
            if !keepDraft {
                composer.setDraft("")
            } else if let restore {
                composer.setDraft(restore.text, selection: restore.selection)
            }
        } else if runningCommand {
            runningCommand = false
            analyzing = false
            quotedDraft = false
            composer.setDraft("")
        } else if let restore {
            composer.setDraft(restore.text, selection: restore.selection)
        }
        composer.notice = failure?.message ?? key.map(assistantString)
        composer.failure = failure
        render()
        if isShowingChat, !isDocked || panel.question.window?.firstResponder === panel.question {
            panel.question.window?.makeFirstResponder(panel.question)
        }
        if needsRescan { rescan(keepingNotice: true) }
    }
}

extension ReviewAssistant {
    // Embedded Explore owns a private session. There is deliberately no source
    // picker, project search, implicit document context or shared overview cache.
    func embedExploration(
        _ selection: AssistantProject, question: String?, validate: @escaping () -> Bool
    ) -> NSView? {
        guard !isDocked, let content = panel.contentView else { return nil }
        isDocked = true
        panel.contentView = nil
        validateExploration = validate
        panel.transcript.previewsCitations = true
        connect(panel.suggestEdits, #selector(suggestExplorationEdits))
        conversation.replaceSelection(nil)
        guard updateExploration(selection, question: question) else { return nil }
        rescan()
        return content
    }

    private var hasCheckedPassages: Bool { (project?.files.count ?? 0) > 1 }

    private var explorationTitle: String {
        passageString(hasCheckedPassages ? "explainPassages" : "explainPin")
    }

    var lastExplorationTurn: AssistantConversation.Turn? {
        guard validateExploration != nil else { return nil }
        return conversation.turns(scope: .project, provider: provider).last
    }

    var hasExplorationConversation: Bool {
        conversation.hasTurns || request != nil || replying != nil || !draft.isEmpty || editingDraft
    }

    func updateExploration(_ next: AssistantProject, question: String?) -> Bool {
        guard !closed, !stale, let file = next.files.first,
            let span = Range(file.range, in: next.source)
        else { return false }
        let same =
            project?.highlight == next.highlight
            && project?.files.elementsEqual(
                next.files,
                by: {
                    $0.url == $1.url && $0.excerpt == $1.excerpt && $0.bytes == $1.bytes && $0.snapshot == $1.snapshot
                }) == true
        if same && question == nil { return explorationIsCurrent }
        guard request == nil, !editingDraft, draft.isEmpty, proposalReview == nil else { return false }
        var reply: AssistantReply?
        if let question {
            reply = AssistantReply(
                question: question, anchor: next.highlight ?? String(next.source[span]), canEdit: next.editable)
            guard reply != nil else { return false }
        }
        if !same {
            navigation.resetExploration()
            proposals.reset()
            project = next
            useContext(next.source, for: .project)
        }
        if let reply {
            replying = reply
            quotedDraft = true
            analyzing = false
            navigation.showConversation()
            resetNotice()
        }
        return !stale
    }

    /// Switch the composer to an explicit edit request. Keep any typed decision
    /// editable until the reader presses Send and confirms the destination.
    @objc private func suggestExplorationEdits() {
        guard !panel.suggestEdits.isHidden else { return }
        _ = beginExplorationEdits()
    }

    private var hasExplanation: Bool {
        guard let last = lastExplorationTurn, !last.analysis, last.proposals.isEmpty,
            !last.evidence.isEmpty
        else { return false }
        return conversation.hasRecentContext(scope: scope, provider: provider)
    }

    /// Only a deliberate click starts a second request. Do not consume a typed
    /// message, reuse an old provider's history or expand the approved passages.
    func prepareFromExplanation() {
        guard canReplaceDraft, hasExplanation, isShowingChat, panel.question.window?.attachedSheet == nil,
            beginExplorationEdits()
        else { return }
        composer.setDraft(assistantDecisionString("prepare"))
        sendOrStop()
    }

    private func beginExplorationEdits() -> Bool {
        guard !editingDraft, canRunCommand, request == nil, replying == nil, explorationIsCurrent, allowsProposals,
            let project, project.editable, let file = project.files.first,
            let span = Range(file.range, in: project.source),
            let reply = AssistantReply(
                question: replyString("changeQuestion"), anchor: project.highlight ?? String(project.source[span]),
                canEdit: true,
                history: hasExplanation ? conversation.recentHistory(scope: scope, provider: provider) : [])
        else { return false }
        replying = reply
        quotedDraft = true
        analyzing = false
        navigation.showConversation()
        resetNotice()
        return true
    }

    func pauseExploration() {
        setChatVisible(false)
        guard !closed, request != nil else { return }
        sendOrStop()
    }
}
