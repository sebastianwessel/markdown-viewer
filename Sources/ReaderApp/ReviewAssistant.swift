import AppKit
import Combine
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

func assistantString(_ key: String) -> String {
    localized(key, table: "ReviewAssistant")
}

extension AppleAssistant.Availability {
    var hint: String {
        switch self {
        case .available: return assistantString("local.providerHint")
        case .unsupported:
            return assistantString("On-device chat requires macOS 26 or later and a Mac with Apple Intelligence.")
        case .disabled: return assistantString("Turn on Apple Intelligence in System Settings, then click Rescan.")
        case .preparing: return assistantString("Apple Intelligence is getting ready. Rescan in a few minutes.")
        case .unavailable: return AppleAssistant.Failure.unavailable.message
        }
    }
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
    private var closed = false
    var onEvidence: ((Scope, [AssistantEvidence], Int, Bool) -> Bool)?
    var onClearHighlights: (() -> Void)?
    private var conversation: AssistantConversation
    private var scope: Scope
    private var provider: AssistantModel?
    private var models = [AssistantModel]()
    private var availability = AppleAssistant.Availability.unavailable
    private var preferredModel: String?
    private var copyOnly = false
    private var rescanNeeded = false
    private var setupNeeded = false
    private var pending: String?
    private var replying: AssistantReply?
    private var summaryAfterDiscovery = false
    private var runningCommand = false
    private var oversized: Bool { panel.question.string.utf8.count > 2 * 1024 * 1024 }
    private var notice: String? {
        didSet {
            rescanNeeded = false
            setupNeeded = false
        }
    }
    #if APP_STORE
        var writeClipboard: (String) -> Bool = { text in
            NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
            return NSPasteboard.general.setString(text, forType: .string)
        }
    #endif
    struct Services {
        var availability: @Sendable () -> AppleAssistant.Availability = { AppleAssistant.availability() }
        var localAnalysis: (String) async throws -> String = AppleAssistant.analyze
        var localProposal: (String) async throws -> String = AppleAssistant.propose
        var localAnswer: (String) async throws -> String = AppleAssistant.answer {
            didSet {
                localAnalysis = localAnswer
                localProposal = localAnswer
            }
        }
        var defaults: UserDefaults = .standard
        #if APP_STORE
            let discover: @Sendable () -> [AssistantInstallation] = { [] }
        #else
            var discover: @Sendable () -> [AssistantInstallation] = { AssistantInstallation.discover() }
            var answer: (String, AssistantInstallation) async throws -> String = AssistantRunner.answer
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
    private enum Page: String {
        case changes = "Highlights"
        case analysis = "Findings"
        case chat = "Conversation"
    }
    private var pages = [Page]()
    private var page: Page = .chat
    private var reviewPage: Page?
    private var changeBrowser: NSView?
    private var analysisView: NSView?
    private(set) var analysis = AssistantOverview()
    private var summary: ReviewSummaryModel?
    private var progressObservation: AnyCancellable?
    private var session = AssistantMemory()
    private var priorDraftFindings = [AssistantModel: String]()
    private var memoryKey: AssistantMemory.Key?
    private var revision = ""
    let sourceURL: URL
    var allowsProjectSuggestions: () -> Bool = { true }
    var relatedRoot: (() -> URL?)?
    private var generation: UUID?
    var questionRevisions: String? { summary == nil ? nil : revision }
    private var analyzing = false
    private var isPull = false
    private var checkpoint: String? {
        didSet { checkpointSelection = nil }
    }
    private var checkpointSelection: (source: String, patch: String)?
    private var stale = false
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
        let title: String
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
        if self.summary !== summary { changeBrowser = nil }
        self.summary = summary
        self.revision = revision
        isPull = pull
        isWriter = writer
        session = .shared
        memoryKey = nil
        if let summary {
            progressObservation = summary.objectWillChange.sink { [weak self] _ in
                Task { @MainActor in self?.updateProgress() }
            }
        }
        let menu = panel.scopeMenu
        menu.isHidden = false
        let commands: [(Int, String?)] = [
            (9, relatedString("find")), (0, "Choose Markdown Files…"), (1, "Include Private Notes"),
            (2, "Include PR Feedback"),
            (3, "Set Checkpoint"), (4, "Review Since Checkpoint"), (6, feedback?.title),
            (7, publish?.title), (8, "Check clarity and consistency"),
        ]
        for (index, title) in commands {
            guard let title else { continue }
            menu.addItem(withTitle: index == 9 ? title : assistantString(title))
            guard let item = menu.lastItem else { continue }
            item.tag = index
            item.target = self
            item.action = #selector(addContext(_:))
        }
        menu.menu?.delegate = self
        menu.menu?.autoenablesItems = false
        refreshMenu()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === panel.scopeMenu.menu { refreshMenu() }
    }

    private func refreshMenu() {
        for item in panel.scopeMenu.itemArray.dropFirst() {
            switch item.tag {
            case 1: item.isEnabled = currentSource?(.notes) != nil
            case 2: item.isHidden = currentSource?(.feedback) == nil
            case 3: item.isEnabled = currentSource?(isWriter ? .draft : .document) != nil && summary == nil
            case 4: item.isEnabled = checkpoint != nil
            case 9:
                item.isHidden =
                    !canExtendContext || provider == nil || relatedRoot?() == nil
                    || (panel.related.context?.included.count ?? 12) >= 12
            case 8: item.isEnabled = canCheckClarity
            case 6: item.isHidden = feedback?.available() != true
            case 7: item.isHidden = publish?.available() != true
            default: break
            }
        }
    }

    private var canCheckClarity: Bool {
        canReplaceDraft && canRunCommand && !stale
    }

    @objc private func addContext(_ sender: NSMenuItem) {
        guard request == nil, !closed, let host = panel.question.window else { return }
        let base: Scope = isWriter ? .draft : .document
        switch sender.tag {
        case 9: findRelated()
        case 0:
            chooseFiles(in: host, forReply: canIncludeReplyFiles)
        case 1, 2:
            let extra: Scope = sender.tag == 1 ? .notes : .feedback
            useContext(currentSource?(extra), for: extra)
        case 3:
            checkpoint = currentSource?(base)
            refreshMenu()
            notice = assistantString("Checkpoint saved in memory.")
            updateControls()
        case 4:
            guard let checkpoint, let latest = currentSource?(base) else { return }
            chooseCheckpoint(checkpoint, latest: latest)
        case 6: feedback?.run()
        case 7: publish?.run()
        case 8:
            guard canCheckClarity else { return }
            analyzing = true
            prepareQuestion(assistantString("Check clarity and consistency"))
        default: break
        }
    }

    private var canRefreshContext: Bool {
        guard stale, !comparing else { return false }
        switch scope {
        case .project: return project?.excerptsOnly == false
        case .checkpoint: return checkpoint != nil && currentSource?(isWriter ? .draft : .document) != nil
        case .selection: return onRefreshSelection != nil && currentSource?(.selection) != nil
        case .excerpt, .document: return onRefreshDocument != nil || currentSource?(.document) != nil
        default: return currentSource?(scope) != nil
        }
    }

    #if !APP_STORE
        @objc private func showToolSetup() {
            guard !closed, panel.ready, request == nil else { return }
            NotificationCenter.default.post(name: .readerShowToolSetup, object: nil)
        }
    #endif

    @objc private func recover() {
        guard !closed, panel.ready, !panel.recovery.isHidden else { return }
        if !stale {
            #if !APP_STORE
                if setupNeeded {
                    showToolSetup()
                    return
                }
            #endif
            rescan()
            return
        }
        guard canRefreshContext else { return }
        let base: Scope = isWriter ? .draft : .document
        if scope == .project, let project {
            if needsFileSelection {
                if let host = panel.question.window { chooseFiles(in: host, forReply: false) }
                return
            }
            guard let next = AssistantProject(project.files.map(\.url)) else {
                needsFileSelection = true
                updateControls()
                return
            }
            self.project = next
            useContext(next.source, for: .project)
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
                } else {
                    useContext(currentSource?(.document), for: .document)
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
        let limit = assistantString("Choose up to 12 saved Markdown files (512 KB total).")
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
                self.notice = limit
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
            let selection = AssistantProject(passages: passages)
        else { return false }
        project = selection
        useContext(selection.source, for: .project)
        return true
    }

    private var allowsProposals: Bool {
        scope == .document || scope == .draft || (scope == .project && project?.editable == true)
    }

    func includeFilesInReply(_ urls: [URL]) {
        guard canIncludeReplyFiles else { return }
        _ = extendContext(urls)
    }

    private(set) var searchSheet: AssistantProjectSearchSheet?

    func findRelated() {
        guard canExtendContext, request == nil, let provider, searchSheet == nil,
            let host = panel.question.window, host.attachedSheet == nil, isCurrent,
            let context = panel.related.context, context.included.count < 12,
            context.root == relatedRoot?()
        else { return }
        let reply = replying ?? relatedReply
        let key = memoryKey
        let valid: () -> Bool = { [weak self] in
            guard let self else { return false }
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
                answer = try await self.services.localAnswer(check.prompt)
            } else {
                #if !APP_STORE
                    guard let permission = self.permission, permission.mode != .never, let selected = self.selected
                    else { return nil }
                    let alert = permission.alert(
                        context: relatedString(check.selected ? "chosenScope" : "scope", check.candidates.count)
                            + "\n" + AssistantModelPicker.description(for: selected.options),
                        content: check.prompt, once: true)
                    guard await self.services.confirm(alert, window) == .alertFirstButtonReturn,
                        permission.mode != .never, self.selected == selected
                    else { return nil }
                    try await verify()
                    answer = try await self.services.answer(check.prompt, selected)
                #else
                    return nil
                #endif
            }
            try await verify()
            return try check.suggestions(answer)
        }
        #if !APP_STORE
            if permission?.mode == .never { assess = nil }
        #endif
        let sheet = AssistantProjectSearchSheet(
            context: context, provider: provider, reply: reply != nil,
            assess: assess
        ) { [weak self] matches in
            guard valid() else { return false }
            return self?.extendContext(matches.map(\.id), reply: reply, expected: matches.map(\.bytes)) == true
        }
        searchSheet = sheet
        sheet.present(on: host, focus: reply?.passage) { [weak self] in self?.searchSheet = nil }
    }

    private var rejectedSuggestions: UUID?
    private var inclusion: Task<Void, Never>?

    private func includeRecommendations(_ matches: [AssistantProjectSearch.Match], checkout: URL?, asReply: Bool) {
        guard !matches.isEmpty, canExtendContext, request == nil, !editingDraft,
            let context = panel.related.context, allowsProjectSuggestions()
        else { return }
        let reply = asReply ? relatedReply : replying
        guard !asReply || reply != nil else { return }
        let key = memoryKey
        let revision = analysis.revision
        let position = analysis.selection
        inclusion?.cancel()
        inclusion = Task { [weak self] in
            let valid: Bool
            do {
                try await AssistantProjectSearch.validate(matches, checkout: checkout, in: context)
                valid = true
            } catch { valid = false }
            guard let self, !Task.isCancelled, self.canExtendContext, self.request == nil, self.memoryKey == key,
                self.analysis.revision == revision, self.panel.related.context == context,
                self.relatedRoot?() == context.root, self.analysis.selection == position,
                (asReply ? self.relatedReply : self.replying)?.question == reply?.question
            else { return }
            if !self.isCurrent {
                self.invalidate()
                return
            }
            if !valid || !self.extendContext(matches.map(\.id), reply: reply, expected: matches.map(\.bytes)) {
                self.rejectedSuggestions = revision
                self.panel.related.clearRecommendations()
                self.notice = relatedString("changed")
                self.updateControls()
            }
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
    private func extendContext(_ urls: [URL], reply: AssistantReply? = nil, expected: [Data]? = nil) -> Bool {
        guard !closed, request == nil, !urls.isEmpty, !stale, !editingDraft else { return false }
        let replying = reply ?? self.replying
        let existing = scope == .project ? project?.files.map(\.url) ?? [] : [sourceURL]
        let selected = existing + urls.filter { !existing.contains($0) }
        guard let collection = AssistantProject(selected) else {
            notice = assistantString("Choose up to 12 saved Markdown files (512 KB total).")
            updateControls()
            return false
        }
        if let expected, collection.files.dropFirst(existing.count).map(\.bytes) != expected { return false }
        let previous = scope == .project ? project?.files.map(\.bytes) ?? [] : [Data(selectedSource.utf8)]
        guard isCurrent, collection.files.prefix(existing.count).map(\.bytes) == previous else {
            invalidate()
            return false
        }
        let answer = panel.question.string
        self.project = collection
        useContext(collection.source, for: .project)
        self.replying = replying
        quotedDraft = replying != nil || !answer.isEmpty
        page = .chat
        setDraft(answer)
        resetNotice()
        panel.question.window?.makeFirstResponder(panel.question)
        return true
    }

    private func beginReply(_ item: AssistantFindings.Item, target: Scope) {
        guard canReplaceDraft else {
            notice = replyString("cannotReply")
            updateControls()
            return
        }
        // A local check can refer to Current during a patch review. Never
        // send a local finding outside the visible scope.
        guard target == scope,
            let reply = AssistantReply(
                item, source: fullSource, canEdit: allowsProposals,
                project: scope == .project ? project : nil)
        else { return }
        replying = reply
        quotedDraft = true
        analyzing = false
        setDraft("")
        resetNotice()
        panel.question.window?.makeFirstResponder(panel.question)
    }

    @objc private func cancelReply() {
        guard request == nil else { return }
        replying = nil
        // Keep typed text editable in this conversation. It still belongs
        // to this source and provider, including after closing the banner.
        quotedDraft = !draft.isEmpty
        page = analysis.isAnalysis ? .analysis : .chat
        resetNotice()
    }

    private var selectedFileNames: String {
        guard scope == .project, let files = project?.files else { return "" }
        return files.enumerated().map { index, file in
            let name = file.url.lastPathComponent
            let duplicate = files.contains { $0.url != file.url && $0.url.lastPathComponent == name }
            return "\(index + 1) · " + (duplicate ? file.url.path : name)
        }.joined(separator: "\n")
    }

    private func renderReply() {
        panel.replyBanner.isHidden = replying == nil || pending != nil
        guard let replying else { return }
        panel.suggestions.isHidden = true
        let files = scope == .project ? project?.files ?? [] : []
        let names = selectedFileNames
        panel.replyTitle.stringValue = replying.question
        panel.replyTitle.toolTip = names.isEmpty ? replying.question : replying.question + "\n" + names
        panel.replyFiles.title =
            files.isEmpty ? replyString("files") : String(format: replyString("count"), files.count)
        panel.replyFiles.image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: nil)
        panel.replyFiles.imagePosition = files.isEmpty ? .imageOnly : .imageLeading
        panel.replyFiles.setAccessibilityLabel(panel.replyFiles.title)
        panel.replyFiles.toolTip = names.isEmpty ? replyString("filesHelp") : replyString("filesHelp") + "\n" + names
        panel.replyFiles.setAccessibilityHelp(panel.replyFiles.toolTip)
        panel.replyTitle.setAccessibilityLabel(replying.question)
        panel.replyFiles.isHidden = !canIncludeReplyFiles
        panel.replyFiles.isEnabled = request == nil && !stale
        panel.replyCancel.isEnabled = request == nil
    }

    func useContext(_ text: String?, for next: Scope) {
        guard request == nil, let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            notice = assistantString("No changes or content available.")
            updateControls()
            return
        }
        let previous = scope == next && [.draft, .project, .document].contains(next) ? analysis : nil
        if next == .draft, scope == .draft, let provider, analysis.isAnalysis {
            priorDraftFindings[provider] = openFindings
        }
        clearQuotedDraft()
        consent[next] = nil
        conversation.setContext(text, for: next)
        panel.source.removeAllItems()
        panel.source.addItems(withTitles: conversation.scopes.map { assistantString($0.rawValue) })
        panel.source.selectItem(withTitle: assistantString(next.rawValue))
        analyzing = false
        memoryKey = nil
        page = .chat
        changeSource()
        if let previous { analysis.inheritJudgments(from: previous) }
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
        proposalReview = sheet
        let key = memoryKey
        sheet.present(on: host) { [weak self] confirmed in
            guard let self else { return }
            self.proposalReview = nil
            guard confirmed, !self.closed, self.memoryKey == key, self.request == nil,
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
        notice = assistantString("Edit applied. Review Since Checkpoint to recheck.")
        updateControls()
    }

    func revalidateSources() {
        if !isCurrent { invalidate() }
    }

    private struct ApprovedDraft {
        weak var writer: WritingWindow?
        let original: Data
        let text: String
        let revision: UUID
    }

    private var approvedDrafts = [URL: ApprovedDraft]()
    private var approvedSelection: (url: URL, item: AssistantEvidence, replacement: String)?

    /// Valid only during synchronous dispatch from the confirmed grouped preview.
    /// Other commands still go through the ordinary per-file confirmation.
    func approvedSelection(at url: URL?, item: AssistantEvidence, replacement: String) -> Bool {
        guard let approval = approvedSelection, url == approval.url, item == approval.item,
            item.quote.utf8.elementsEqual(approval.item.quote.utf8),
            replacement.utf8.elementsEqual(approval.replacement.utf8)
        else { return false }
        approvedSelection = nil
        return true
    }

    func registerApprovedDraft(url: URL?, writer: WritingWindow) {
        guard scope == .project, let url, let project, writer.draft.fileURL == url,
            let original = project.files.first(where: { $0.url == url })?.bytes, writer.draft.savedBytes == original,
            writer.hasChanges, !stale
        else { return }
        approvedDrafts[url] = ApprovedDraft(
            writer: writer, original: original, text: writer.editor.string,
            revision: analysis.revision)
    }

    func savedProjectFile(_ url: URL) {
        guard scope == .project,
            project?.files.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) == true,
            !isCurrent
        else { return }
        if resumeRemaining(afterSaving: url) { return }
        invalidate()
    }

    /// Accept only a save from the same writer with the approved text. Undo,
    /// intervening edits, external writes and changes to other files invalidate.
    private func resumeRemaining(afterSaving url: URL) -> Bool {
        guard canReplaceDraft, !stale, proposalReview == nil, let old = project,
            !old.excerptsOnly, let approved = approvedDrafts.removeValue(forKey: url),
            approved.revision == analysis.revision, let writer = approved.writer,
            writer.draft.fileURL == url, writer.draft.text.utf8.elementsEqual(approved.text.utf8),
            writer.editor.string.utf8.elementsEqual(approved.text.utf8),
            let next = AssistantProject(old.files.map(\.url)),
            zip(old.files, next.files).allSatisfy({ before, after in
                before.url == url
                    ? before.bytes == approved.original && after.bytes == writer.draft.savedBytes
                    : before.bytes == after.bytes
            })
        else { return false }
        let opened = Set(
            approvedDrafts.compactMap { path, draft in
                draft.revision == analysis.revision && draft.writer?.hasChanges == true ? path : nil
            })
        var remaining = AssistantFindings()
        for (index, item) in analysis.findings.items.enumerated() where analysis.status[index] == nil {
            remaining.appendRemaining(item, previous: old, current: next, excluding: opened.union([url]))
        }
        guard !remaining.items.isEmpty else { return false }
        remaining.partial = true
        analysis.stale = true
        project = next
        useContext(next.source, for: .project)
        analysis.resume(remaining)
        page = .analysis
        render()
        return true
    }

    /// Keep a selected-files review through a reload of its own document.
    /// Replace the old document and clear selection before another scope can be shared.
    func reloadProjectDocument(_ text: String) -> Bool {
        guard scope == .project, !closed, !comparing, !isWriter else { return false }
        if !isCurrent { invalidate() }
        conversation.setContext(text, for: .document)
        conversation.replaceSelection(nil)
        let prefix = String(text.prefix(2048))
        conversation.setContext(prefix.utf8.count < text.utf8.count ? prefix : nil, for: .excerpt)
        consent.removeAll()
        panel.source.removeAllItems()
        panel.source.addItems(withTitles: conversation.scopes.map { assistantString($0.rawValue) })
        panel.source.selectItem(withTitle: assistantString(scope.rawValue))
        render()
        return true
    }

    func sourceChanged() {
        guard !closed else { return }
        guard !stale, [.draft, .checkpoint, .selection].contains(scope) else { return }
        invalidate()
    }

    private var isCurrent: Bool {
        if scope == .project { return project?.current == true }
        guard let currentSource else { return true }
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

    private func invalidate() {
        if stale { return }
        searchSheet?.close()
        proposalReview?.close()
        stale = true
        analysis.stale = true
        consent[scope] = nil
        onClearHighlights?()
        request?.cancel()
        if let sheet = activeAlert?.window, let host = sheet.sheetParent { host.endSheet(sheet, returnCode: .cancel) }
        finish(nil)
    }

    // Git navigation belongs to the pinned comparison. Opening it must not
    // replace a selected passage or broaden the scope of the next question.
    func showLocal() {
        guard request == nil, let summary, summary.input != nil else { return }
        if changeBrowser == nil {
            let view = SummaryHost(rootView: ReviewSummaryPane(model: summary))
            view.sizingOptions = []
            changeBrowser = view
        }
        summary.load()
        page = .changes
        render()
    }

    @objc private func foldReview() {
        guard analysis.isAnalysis, request == nil, !closed, page != .changes else { return }
        page = page == .analysis ? .chat : .analysis
        render()
    }

    @objc private func changePage() {
        guard pages.indices.contains(panel.modes.indexOfSelectedItem) else { return }
        page = pages[panel.modes.indexOfSelectedItem]
        render()
    }

    private(set) var proposalReview: AssistantProposalReview?

    func reviewProposals(at index: Int) {
        guard let host = panel.question.window, host.attachedSheet == nil, proposalReview == nil,
            request == nil, allowsProposals, !closed, !stale
        else { return }
        guard isCurrent else {
            invalidate()
            return
        }
        let project = scope == .project ? project : nil
        let model = analysis
        guard
            let sheet = AssistantProposalReview(
                model: model, index: index, project: project,
                document: sourceURL, source: fullSource)
        else { return }
        proposalReview = sheet
        sheet.present(on: host) { [weak self, weak model] confirmed in
            guard let self else { return }
            self.proposalReview = nil
            guard confirmed, let model else { return }
            Task { @MainActor [weak self] in
                guard let self, self.analysis === model, !self.closed, self.request == nil,
                    !self.stale, model.revision == sheet.revision
                else { return }
                guard self.isCurrent else {
                    self.invalidate()
                    return
                }
                model.approveSelection(sheet) { index in
                    let item = model.findings.items[index]
                    guard let passage = item.evidence.first, let replacement = item.replacement else { return }
                    if let project {
                        let group = model.proposals(for: passage)
                        guard !group.isEmpty,
                            let edit = AssistantFileEdit(
                                passage: passage, replacement: replacement, proposals: group, source: project.source),
                            let (url, range) = project.resolve(edit.item)
                        else { return }
                        let local = AssistantEvidence(
                            number: edit.item.number, quote: edit.item.quote,
                            sourceRange: range, markerRange: edit.item.markerRange)
                        self.approvedSelection = (url, local, edit.replacement)
                    }
                    model.perform(.propose, at: index, revision: sheet.revision)
                    self.approvedSelection = nil
                }
            }
        }
    }

    private func host(_ model: AssistantOverview) -> NSView {
        let view = InspectorHost(rootView: AssistantOverviewPane(model: model))
        view.sizingOptions = []
        model.canEdit = allowsProposals
        model.timeline = scope == .document ? timeline : nil
        model.canComment = [.document, .current, .previous, .diff, .diffExcerpts, .project].contains(scope)
        model.onReview = { [weak self, weak model] index in
            guard let self, self.analysis === model else { return }
            self.reviewProposals(at: index)
        }
        model.onChange = { [weak self] in
            self?.updateProgress()
            self?.updateRelated()
        }
        model.onAction = { [weak self, weak model] action in
            guard let self, let model, !self.closed, self.request == nil, !self.stale,
                model === self.analysis
            else { return }
            guard self.isCurrent else {
                self.invalidate()
                return
            }
            let target: Scope = self.scope
            switch action {
            case .show(let item):
                if self.onEvidence?(target, [item], 0, true) != true {
                    self.notice = assistantString("No matching passage in this view.")
                    self.updateControls()
                }
            case .reply(let item):
                self.beginReply(item, target: target)
            case .explain(let item):
                guard self.canReplaceDraft else { return }
                self.prepareQuestion(assistantString("Explain this passage in context.") + "\n" + item.quote)
                self.quotedDraft = true
            default:
                self.onAction?(
                    target, action, target == .current ? self.conversation.contexts[.current] ?? "" : self.fullSource)
            }
        }
        return view
    }

    private func loadPages() {
        guard memoryKey?.scope != scope || memoryKey?.provider != provider else { return }
        // Two selected sets can contain identical basenames and bytes.
        // Keep their proposal targets distinct without sharing absolute paths.
        var digest = SHA256()
        if scope == .project, let project {
            for file in project.files {
                digest.update(data: Data(file.url.absoluteString.utf8))
                if let excerpt = file.excerpt {
                    digest.update(data: Data("\(excerpt.location):\(excerpt.length)".utf8))
                    digest.update(data: Data(SHA256.hash(data: file.bytes)))
                }
                digest.update(data: Data([0]))
            }
        }
        digest.update(data: Data(fullSource.utf8))
        let key = AssistantMemory.Key(
            document: sourceURL, revision: revision, scope: scope, provider: provider,
            digest: digest.finalize())

        memoryKey = key
        reviewPage = nil
        analysis = session.overview(key) { AssistantOverview() }
        stale = !isCurrent
        analysis.stale = stale
        analysisView = host(analysis)
        page = page == .changes && changeBrowser != nil ? .changes : (analysis.isAnalysis ? .analysis : .chat)
    }

    private var navigationPage: Page? {
        page == .chat ? (analysis.isAnalysis ? .analysis : reviewPage) : page
    }

    private var canStepFinding: Bool {
        request == nil && pending == nil && !stale && !closed && navigationModel?.stale != true
    }

    private var navigationModel: AssistantOverview? {
        switch navigationPage {
        case .analysis: return analysis
        default: return nil
        }
    }

    private var navigationSummary: ReviewSummaryModel? {
        guard navigationPage == .changes, changeBrowser is SummaryHost,
            let summary, summary.available, !summary.showsOverview
        else { return nil }
        return summary
    }

    @objc private func stepFinding(_ sender: NSButton) {
        guard canStepFinding, let destination = navigationPage else { return }
        let delta = sender === panel.previousFinding ? -1 : 1
        if let model = navigationModel, !model.stale {
            model.go(to: model.selection + delta)
        } else if let summary = navigationSummary {
            summary.show((summary.position ?? 0) + delta, comment: false, snapshot: summary.input?.id)
        } else {
            return
        }
        guard !closed else { return }
        if page != destination {
            page = destination
            renderPages()
        }
        updateProgress()
    }

    private func updateProgress() {
        let model = navigationModel
        let file = navigationSummary
        let count = model?.total ?? file?.brief?.items.count ?? 0
        let index = model?.selection ?? file?.position ?? 0
        let previous = file == nil ? overviewString("previous") : summaryString("previousHighlight")
        let next = file == nil ? overviewString("next") : summaryString("nextHighlight")
        for (button, title, enabled) in [
            (panel.previousFinding, previous, index > 0),
            (panel.nextFinding, next, index + 1 < count),
        ] {
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.isHidden = count < 2
            button.isEnabled = enabled && canStepFinding
        }
        let progress = model?.progress ?? file?.progressText ?? ""
        let prefix = isPull && [.diff, .diffExcerpts].contains(scope) ? assistantString("Current file") + " · " : ""
        let label = progress.isEmpty ? "" : prefix + progress
        let position = String(format: overviewString("position"), index + 1, count)
        let hint = count > 1 && !progress.hasPrefix(position) ? position + " · " + label : label
        panel.progressLabel.stringValue = label
        panel.progressLabel.toolTip = hint
        panel.progressLabel.setAccessibilityValue(hint)
        panel.progressLabel.isHidden = label.isEmpty
    }

    private func renderPages() {
        pages = changeBrowser == nil ? [] : [.changes]
        pages.append(.chat)
        if !pages.contains(page) && !(page == .analysis && analysis.isAnalysis) { page = .chat }
        let active: Page = pending != nil ? .chat : page
        let control = panel.modes
        let titles = pages.map { assistantString($0.rawValue) }
        let review = panel.reviewDisclosure
        let expanded = active == .analysis
        review.isHidden = !analysis.isAnalysis || active == .changes
        review.isEnabled = request == nil
        review.title = assistantString("Findings")
        review.image = NSImage(
            systemSymbolName: expanded ? "chevron.down" : "chevron.forward", accessibilityDescription: nil)
        review.setAccessibilityExpanded(expanded)
        review.toolTip = assistantString(expanded ? "Conversation" : "Findings")
        panel.setPages(titles, progress: !review.isHidden)
        control.selectItem(at: pages.firstIndex(of: expanded ? .chat : active) ?? 0)
        control.isEnabled = request == nil && pending == nil
        control.toolTip = control.titleOfSelectedItem
        if active != .chat { reviewPage = active }
        switch active {
        case .changes: panel.display(changeBrowser)
        case .analysis: panel.display(analysisView)
        case .chat: panel.display(nil)
        }
        if active != .chat {
            panel.welcome.isHidden = true
            panel.transcript.isHidden = true
        }
        panel.scopeMenu.isEnabled = request == nil
        if let primary = panel.suggestions.arrangedSubviews.first as? NSButton {
            primary.title = assistantString(analysis.isAnalysis ? "Recheck" : actionTitle)
            primary.toolTip = assistantString(actionTitle)
            primary.setAccessibilityLabel(primary.title)
        }
        updateProgress()
    }

    private func prepareQuestion(_ question: String) {
        guard request == nil, !closed, !stale else { return }
        guard canRunCommand else {
            analyzing = false
            page = .chat
            render()
            return
        }
        setDraft(question)
        if copyOnly {
            page = .chat
            resetNotice()
            return
        }
        runningCommand = true
        sendOrStop()
        if request == nil { finish(nil) }
    }

    private var canRunCommand: Bool {
        #if !APP_STORE
            if permission?.mode == .never { return false }
        #endif
        return discovery == nil && (provider != nil || copyOnly)
    }

    var services = Services()
    private var installations = [AssistantInstallation]()
    private var discovery: Task<Void, Never>?
    private var request: Task<Void, Never>?
    private weak var activeAlert: NSAlert?
    private var consent = [Scope: Set<AssistantProvider>]()
    #if !APP_STORE
        private var permission: AssistantPermission? {
            provider?.externalProvider.map { AssistantPermission(provider: $0, defaults: services.defaults) }
        }
        private var selected: AssistantInstallation? {
            guard var selected = installations.first(where: { $0.provider == provider?.externalProvider })
            else { return nil }
            selected.options = panel.modelPicker.options
            return selected
        }
    #endif

    init?(
        document: URL, markdown: String?, diff: String?, selection: String?, current: String? = nil,
        previous: String? = nil, draft: String? = nil
    ) {
        self.sourceURL = document
        conversation = AssistantConversation(
            markdown: markdown, diff: diff, selection: selection, current: current, previous: previous)
        if let draft { conversation.setContext(draft, for: .draft) }
        if let markdown, markdown.utf8.count > 8192 {
            let prefix = String(markdown.prefix(2048))
            if prefix.utf8.count < markdown.utf8.count { conversation.setContext(prefix, for: .excerpt) }
        }
        guard let initial = conversation.scopes.first else { return nil }
        scope = initial
        panel = AssistantPanel(document: document)
        super.init(window: panel)
        panel.delegate = self
        panel.question.delegate = self
        connect(panel.replyFiles, #selector(includeReplyFiles))
        connect(panel.replyCancel, #selector(cancelReply))
        panel.source.addItems(withTitles: conversation.scopes.map { assistantString($0.rawValue) })
        connect(panel.modes, #selector(changePage))
        connect(panel.reviewDisclosure, #selector(foldReview))
        panel.related.onRecommendation = { [weak self] matches, checkout, asReply in
            self?.includeRecommendations(matches, checkout: checkout, asReply: asReply)
        }
        panel.related.onInclude = { [weak self] urls, asReply in
            guard let self, self.canExtendContext else { return false }
            let reply = asReply ? self.relatedReply : nil
            guard !asReply || reply != nil else { return false }
            return self.extendContext(urls, reply: reply)
        }
        connect(panel.previousFinding, #selector(stepFinding(_:)))
        connect(panel.nextFinding, #selector(stepFinding(_:)))
        connect(panel.source, #selector(changeSource))
        for case let item as NSButton in panel.suggestions.arrangedSubviews {
            connect(item, #selector(suggest(_:)))
        }
        panel.transcript.onCitation = { [weak self] turn, number in
            self?.showEvidence(turn: turn, number: number, scroll: true)
        }
        #if !APP_STORE
            connect(panel.sharing, #selector(showSharing))
            connect(panel.setup, #selector(showToolSetup))
            panel.modelPicker.onChange = { [weak self] in
                guard let self, self.request == nil, !self.closed else { return }
                if self.notice == assistantString("model.rejected") {
                    self.notice = nil
                    self.updateControls()
                }
                self.panel.question.window?.makeFirstResponder(self.panel.question)
            }
            NotificationCenter.default.addObserver(
                self, selector: #selector(sharingChanged(_:)), name: AssistantPermission.changed, object: nil)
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
        if let menu = panel.more.menu {
            let close = menu.addItem(
                withTitle: sidebarString("Close Assistant"), action: #selector(ContentsSidebar.endChat),
                keyEquivalent: "")
            close.target = sidebar
            close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        }
        sidebar.attachChat(content)
        rescan()
    }

    func setChatVisible(_ visible: Bool) {
        isShowingChat = visible
        if visible {
            revalidateSources()
            refreshHighlights()
            panel.question.window?.makeFirstResponder(panel.question)
        } else {
            summaryAfterDiscovery = false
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
            notice = assistantString("No matching passage in this view.")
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
        panel.related.cancel()
        inclusion?.cancel()
        searchSheet?.close()
        proposalReview?.close()
        onClearHighlights?()
        #if !APP_STORE
            NotificationCenter.default.removeObserver(self, name: AssistantPermission.changed, object: nil)
        #endif
        discovery?.cancel()
        request?.cancel()
        if let sheet = activeAlert?.window, let host = sheet.sheetParent {
            host.endSheet(sheet, returnCode: .cancel)
        }
        panel.parent?.removeChildWindow(panel)
        onClose?()
    }

    private var draft: String { panel.question.string.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var openFindings: String {
        return analysis.openInterpretations.prefix(4).map { String($0.prefix(220)) }.joined(separator: "\n")
    }

    private var analysisScope: Scope {
        guard provider == .onDevice else { return scope }
        if scope == .diff, conversation.scopes.contains(.diffExcerpts) { return .diffExcerpts }
        if scope == .document, conversation.scopes.contains(.excerpt) { return .excerpt }
        return scope
    }

    var sharedContent: String { makeRequest(contentOnly: true) }
    private var prompt: String { makeRequest(contentOnly: false) }

    private func makeRequest(contentOnly: Bool) -> String {
        if let replying { return replying.prompt(answer: draft, source: selectedSource, contentOnly: contentOnly) }
        let target = scope
        let query =
            analyzing && (draft.isEmpty || draft == assistantString(actionTitle))
            ? target.summaryQuestion : draft
        var state: String?
        if !analyzing, analysis.isAnalysis {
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
        let instructions = provider == .onDevice ? assistantString("local.analysis") : AssistantOverview.instructions
        let quality = assistantString(
            "Could a reader act or decide without guessing? Check the entire supplied scope, including unchanged sections when present. Flag contradictions, inconsistent names, missing units, ranges, defaults, time zones, thresholds, undefined terms, vague conditions, missing prerequisites, steps, expected outcomes, error handling and rollback triggers. Compare prose with tables, schemas, code and diagrams. Check nearby definitions and approved sources first. Match parameter, version, environment, audience and authority. Normalize equivalent units. Historical examples and deliberate revisions are not contradictions. Cite both sides of conflicts. Distinguish proven issues from open questions and say what you checked. Never guess a missing value. Group duplicates and prioritize reader impact."
        )
        return conversation.prompt(
            query, scope: target, provider: provider,
            includeCitations: !copyOnly && !(analyzing && provider == .onDevice),
            instructions: analyzing ? instructions + "\n" + quality : nil, state: state, contentOnly: contentOnly)
    }

    /// Reusing the reader window keeps the other threads intact. A new
    /// selection must never inherit a session grant from the previous passage.
    func replaceSelection(_ text: String?) -> Bool {
        guard request == nil else { return false }
        consent.removeValue(forKey: .selection)
        memoryKey = nil
        clearQuotedDraft()
        conversation.replaceSelection(text)
        panel.source.removeAllItems()
        panel.source.addItems(withTitles: conversation.scopes.map { assistantString($0.rawValue) })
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
        if next != scope, !draft.isEmpty, let external = provider?.externalProvider { consent[next]?.remove(external) }
        if scope == .diffExcerpts || next == .diffExcerpts, draft == scope.summaryQuestion {
            setDraft(next.summaryQuestion)
        }
        if scope != next {
            clearQuotedDraft()
            analyzing = false
            page = .chat
        }
        scope = next
        resetNotice()
    }

    private func resetNotice() {
        summaryAfterDiscovery = false
        notice = nil
        render()
        showEvidence(scroll: false)
        panel.question.window?.makeFirstResponder(panel.question)
    }

    @objc private func suggest(_ sender: NSButton) {
        guard canReplaceDraft, canRunCommand, !stale else { return }
        if analysisScope == .diffExcerpts && scope == .diff {
            focusDiff(.diffExcerpts)
        } else if analysisScope == .excerpt && scope == .document {
            panel.source.selectItem(withTitle: assistantString(Scope.excerpt.rawValue))
            changeSource()
        }
        analyzing = true
        prepareQuestion(assistantString(actionTitle))
    }

    private var editingDraft: Bool {
        if panel.question.isWritingToolsActive { return true }
        return panel.question.hasMarkedText()
    }

    var canReplaceDraft: Bool {
        !closed && request == nil && replying == nil && draft.isEmpty && !editingDraft
    }

    /// Keep the exact editable text, including indentation. A request already
    /// sent to a provider must never reappear as an unsent question.
    var unsentQuestion: String? {
        guard !closed, !quotedDraft, !scope.sensitive, pending == nil, !oversized, !draft.isEmpty else { return nil }
        return panel.question.string
    }

    func restoreQuestion(_ text: String) {
        guard canReplaceDraft else { return }
        setDraft(text)
        notice = assistantString("Question restored. Check the context before sending.")
        updateControls()
    }

    /// Only an explicit menu command may queue an analysis during discovery.
    @discardableResult
    func prepareChangeSummary() -> Bool {
        guard canReplaceDraft, conversation.scopes.contains(.diff) else { return false }
        focusDiff(.diff)
        if discovery != nil {
            summaryAfterDiscovery = true
        } else {
            runSummaryIfReady()
        }
        return true
    }

    private func focusDiff(_ source: Scope) {
        guard let index = conversation.scopes.firstIndex(of: source) else { return }
        panel.source.selectItem(at: index)
        scope = source
        analyzing = true
        setDraft(source.summaryQuestion)
        resetNotice()
    }

    private func runSummaryIfReady() {
        summaryAfterDiscovery = false
        guard isShowingChat, !closed, request == nil,
            scope == .diff, draft == scope.summaryQuestion, !editingDraft
        else { return }
        if analysisScope == .diffExcerpts { focusDiff(.diffExcerpts) }
        prepareQuestion(scope.summaryQuestion)
    }

    /// Shortcuts may prepare a question, but cannot submit or replace an unsent one.
    func prepareDraft(_ text: String) -> Bool {
        guard !closed, request == nil, !editingDraft else { return false }
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return true }
        guard draft.isEmpty, replying == nil else { return false }
        analyzing = false
        setDraft(question)
        resetNotice()
        return true
    }

    private func clearQuotedDraft() {
        replying = nil
        guard quotedDraft else { return }
        quotedDraft = false
        setDraft("")
    }

    private func setDraft(_ text: String) {
        panel.question.resetDraftHistory()
        panel.question.string = text
        panel.question.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        panel.question.scrollRangeToVisible(panel.question.selectedRange())
    }

    func textDidChange(_ notification: Notification) {
        analyzing = false
        summaryAfterDiscovery = false
        notice = nil
        updateControls()
    }

    private func render() {
        loadPages()
        let turns = conversation.turns(scope: scope, provider: provider)
        panel.question.placeholder =
            replying == nil
            ? assistantString(turns.isEmpty ? "Ask a question" : "Ask a follow-up")
            : replyString("answerPlaceholder")
        panel.question.setAccessibilityLabel(panel.question.placeholder)
        panel.transcript.show(
            turns, provider: provider?.title ?? "", pending: analyzing && pending != nil ? "" : pending)
        let showingFiles = scope == .project && project != nil && !stale
        panel.welcome.isHidden = pending != nil || !turns.isEmpty || (replying != nil && !showingFiles)
        panel.transcript.isHidden = !panel.welcome.isHidden
        let heading: String
        let detail: String
        if discovery != nil {
            heading = "Looking for assistants…"
            detail = assistantString("You can start writing your question.")
        } else if models.isEmpty {
            heading = "Set up an assistant"
            #if APP_STORE
                detail = localHint
            #else
                detail = localHint + "\n" + assistantString("setupHelp")
            #endif
        } else if provider == nil {
            heading = "Choose an assistant"
            detail = assistantString("unavailableHelp")
        } else if showingFiles, let project {
            heading = "Selected files"
            // Keep the composer visible in compact panels. The file-count button lists every path.
            let names = project.files.prefix(3).map { file in
                let name = file.url.lastPathComponent
                let duplicate = project.files.contains { $0.url != file.url && $0.url.lastPathComponent == name }
                return duplicate ? file.url.deletingLastPathComponent().lastPathComponent + "/" + name : name
            }
            detail = (names + (project.files.count > names.count ? ["…"] : [])).joined(separator: "\n")
        } else {
            switch scope {
            case .selection: heading = "Ask about this passage"
            case .document, .current, .previous, .project, .draft, .notes, .feedback, .checkpoint, .excerpt:
                heading = "Ask about this document"
            case .diff, .diffExcerpts: heading = "Ask about these changes"
            }
            if provider == .onDevice {
                detail = localWelcome
            } else {
                detail = assistantString("welcome.question")
            }
        }
        panel.heading.stringValue =
            showingFiles && heading == "Selected files" && project?.excerptsOnly == true
            ? proposalReviewString("excerpts") : assistantString(heading)
        panel.detail.maximumNumberOfLines = showingFiles && heading == "Selected files" ? 4 : 0
        panel.detail.toolTip = showingFiles ? selectedFileNames : nil
        panel.detail.stringValue = detail
        let busy = request != nil
        renderPages()
        renderReply()
        panel.sharing.isHidden = provider?.externalProvider == nil
        #if !APP_STORE
            let missingExternal = provider == nil && preferredModel != AssistantModel.onDevice.preference
            panel.setup.isHidden =
                busy || discovery != nil || showingFiles && provider != nil
                || !(missingExternal || installations.isEmpty)
            panel.modelPicker.isHidden = provider?.externalProvider == nil
            panel.modelPicker.isEnabled = !busy && discovery == nil
            if !busy, let external = provider?.externalProvider {
                panel.modelPicker.configure(provider: external, defaults: services.defaults)
            }
            updateSharingControl()
        #endif
        panel.setReady(!busy && discovery == nil)
        panel.providers.isEnabled = !busy && discovery == nil && !models.isEmpty
        panel.question.isEditable = !busy
        panel.source.toolTip = panel.source.titleOfSelectedItem
        panel.source.isEnabled = !busy && conversation.scopes.count > 1
        panel.progress.indicate(
            discovery != nil
                ? assistantString("Looking for assistants…")
                : busy ? assistantString("Waiting for a reply…") : nil)
        updateControls()
    }

    private var relatedReply: AssistantReply? {
        let index = analysis.selection
        guard page == .analysis, canReplaceDraft, !analysis.stale, analysis.status[index] == nil,
            analysis.findings.items.indices.contains(index)
        else { return nil }
        return AssistantReply(
            analysis.findings.items[index], source: fullSource, canEdit: true,
            project: scope == .project ? project : nil)
    }

    private func updateRelated() {
        let included = scope == .project ? project?.files.map(\.url) ?? [] : [sourceURL]
        let suggest =
            scope == .document && analysis.fullAnalysis && !analysis.loading && !analysis.stale
            && analysis.revision != rejectedSuggestions && allowsProjectSuggestions()
            && canExtendContext && provider != nil
        panel.related.update(
            document: sourceURL, source: canExtendContext ? conversation.contexts[.document] : nil,
            root: relatedRoot?(), included: included, enabled: request == nil && !stale && provider != nil,
            offerReply: canExtendContext && relatedReply != nil,
            analysis: suggest ? analysis.revision : nil,
            evidence: suggest ? analysis.findings.items.prefix(12).flatMap { $0.evidence.map(\.quote) } : [])
    }

    private func updateControls() {
        defer { panel.updateComposer() }
        updateRelated()
        let tooLong = oversized
        let hasQuestion = tooLong || !draft.isEmpty
        panel.suggestions.isHidden = hasQuestion || request != nil || replying != nil || !canRunCommand || stale
        for case let button as NSButton in panel.suggestions.arrangedSubviews {
            button.isEnabled = !panel.suggestions.isHidden
        }
        let busy = request != nil
        let approved = provider?.externalProvider.map { consent[scope]?.contains($0) == true } ?? false
        let history = !conversation.turns(scope: scope, provider: provider).isEmpty
        panel.reset.isEnabled = !busy && provider != nil && (approved || history || hasQuestion || analysis.isAnalysis)
        panel.reset.isHidden = !panel.reset.isEnabled
        panel.more.isHidden = !isDocked && panel.reset.isHidden
        panel.recovery.isHidden = true
        if busy {
            panel.submit.title = assistantString("Stop")
        } else if copyOnly {
            panel.submit.title = assistantString("Copy Question and Context")
        } else if provider == .onDevice {
            panel.submit.title = assistantString("Ask")
        } else {
            panel.submit.title =
                provider.map { assistantString("Send to %@").replacingOccurrences(of: "%@", with: $0.title) }
                ?? assistantString("Send")
        }
        #if APP_STORE
            let blocked = false
        #else
            let blocked = permission?.mode == .never
        #endif
        panel.submit.isEnabled =
            busy || (!stale && !blocked && discovery == nil && (provider != nil || copyOnly) && hasQuestion && !tooLong)
        if stale {
            if scope == .project && needsFileSelection {
                panel.status.stringValue = assistantString("Some files are no longer available.")
                panel.recovery.title = assistantString("Choose Markdown Files…")
                panel.recovery.isHidden = false
            } else if scope == .checkpoint, let checkpoint, let latest = currentSource?(isWriter ? .draft : .document),
                latest.utf8.elementsEqual(checkpoint.utf8)
            {
                panel.status.stringValue = assistantString("No changes or content available.")
            } else if canRefreshContext {
                panel.status.stringValue = assistantString("Source changed.")
                panel.recovery.title = assistantString("Refresh Context")
                panel.recovery.isHidden = false
            } else {
                panel.status.stringValue = assistantString(
                    comparing ? "Reopen the comparison to refresh it." : "Source changed. Reopen Assistant.")
            }
            return
        }
        if tooLong && !busy {
            panel.status.stringValue = assistantString("Please shorten your question.")
            return
        }
        if panel.ready && (provider == nil || rescanNeeded) && !(copyOnly && availability == .unsupported) {
            panel.recovery.title = assistantString("Rescan")
            panel.recovery.isHidden = false
        }
        #if !APP_STORE
            if panel.ready && setupNeeded && !blocked {
                panel.recovery.title = assistantString("setup.open")
                panel.recovery.isHidden = false
            }
        #endif
        if provider == nil {
            if copyOnly {
                panel.status.stringValue =
                    notice ?? assistantString("Copy your question and context to use in another app.")
            } else if panel.ready {
                panel.status.stringValue =
                    notice
                    ?? assistantString(models.isEmpty ? "No assistant available." : "Preferred assistant unavailable.")
            } else {
                panel.status.stringValue = notice ?? ""
            }
            return
        }
        if blocked && !busy {
            panel.status.stringValue = assistantString("Sending blocked. Use the lock to change sharing.")
            return
        }
        if !busy && !conversation.hasRecentContext(scope: scope, provider: provider) {
            panel.status.stringValue =
                notice ?? assistantString("Last exchange too long to include. Ask a standalone question.")
        } else {
            panel.status.stringValue = notice ?? ""
        }
    }

    private var localWelcome: String {
        #if !APP_STORE
            let choices = models.compactMap(\.externalProvider).filter {
                AssistantPermission(provider: $0, defaults: services.defaults).mode != .never
            }
            if !choices.isEmpty {
                let names = choices.map(\.title).formatted(.list(type: .or))
                return localHint + "\n"
                    + assistantString("local.reviewHint").replacingOccurrences(of: "%@", with: names)
            }
        #endif
        return localHint
    }

    private var localHint: String { availability.hint }

    func rescan() {
        guard request == nil, discovery == nil else { return }
        #if !APP_STORE
            // Capture the default before discovery. A change in Settings only affects new chats.
            if panel.providers.numberOfItems == 0 {
                preferredModel =
                    services.defaults.string(forKey: AssistantModel.defaultKey)
                    ?? services.defaults.string(forKey: AssistantModel.lastUsedKey)
            }
        #endif
        let discover = services.discover
        let check = services.availability
        discovery = Task { [weak self] in
            let (local, available) = await AssistantInstallation.scan(availability: check, installations: discover)
            guard !Task.isCancelled, let self else { return }
            discovery = nil
            availability = local
            installations = available
            models = (local == .available ? [.onDevice] : []) + available.map { .external($0.provider) }
            // A missing model must never route its draft to a different provider on rescan.
            if let preferredModel {
                provider = models.first { $0.preference == preferredModel }
            } else {
                provider = models.first
                preferredModel = provider?.preference
            }
            #if APP_STORE
                copyOnly = models.isEmpty
            #endif
            let menu = panel.providers
            menu.removeAllItems()
            menu.addItems(withTitles: models.map(\.title))
            for (idx, model) in models.enumerated() {
                menu.item(at: idx)?.toolTip =
                    available.first { $0.provider == model.externalProvider }?.executable.path ?? localHint
            }
            menu.toolTip = provider == .onDevice || models.isEmpty ? localHint : assistantString("Assistant")
            if local != .available && !models.isEmpty {
                menu.autoenablesItems = false
                menu.addItem(withTitle: AssistantModel.onDevice.title)
                menu.lastItem?.isEnabled = false
                menu.lastItem?.toolTip = localHint
            }
            if let provider {
                menu.selectItem(withTitle: provider.title)
            } else {
                menu.insertItem(withTitle: assistantString("Assistant"), at: 0)
                menu.selectItem(at: 0)
            }
            render()
            showEvidence(scroll: false)
            if summaryAfterDiscovery { runSummaryIfReady() }
        }
        notice = nil
        consent.removeAll()
        if panel.providers.numberOfItems == 0 { panel.providers.addItem(withTitle: assistantString("Assistant")) }
        render()
    }

    #if !APP_STORE
        private func updateSharingControl() {
            let button = panel.sharing
            button.isEnabled = permission != nil && discovery == nil && activeAlert == nil
            let title = permission?.menuTitle ?? assistantString("Sharing")
            let mode = permission?.mode ?? .ask
            let symbol: String
            switch mode {
            case .ask: symbol = "lock"
            case .always: symbol = "lock.open"
            case .never: symbol = "lock.slash"
            }
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.setAccessibilityLabel(title)
            button.setAccessibilityValue(mode.title)
            button.toolTip = title + " · " + mode.title + " · " + assistantString("All documents")
        }

        func sharingMenu() -> NSMenu? {
            guard let permission, let provider = provider?.externalProvider else { return nil }
            let menu = NSMenu()
            menu.autoenablesItems = false
            let heading = permission.menuTitle + " · " + assistantString("All documents")
            menu.addItem(withTitle: heading, action: nil, keyEquivalent: "").isEnabled = false
            menu.addItem(.separator())
            for mode in AssistantPermission.Mode.allCases {
                let item = menu.addItem(withTitle: mode.title, action: #selector(setSharing(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = mode
                item.identifier = NSUserInterfaceItemIdentifier(provider.rawValue)
                item.state = permission.mode == mode ? .on : .off
            }
            if !draft.isEmpty && !oversized && !stale && panel.ready && permission.mode != .never {
                menu.addItem(.separator())
                let inspect = menu.addItem(
                    withTitle: assistantString("Review Shared Content"), action: #selector(inspectSharing),
                    keyEquivalent: "")
                inspect.target = self
            }
            return menu
        }

        @objc private func inspectSharing() {
            guard panel.ready, !closed, !draft.isEmpty, !oversized, let provider = provider?.externalProvider,
                permission?.mode != .never, !stale
            else { return }
            guard isCurrent else {
                invalidate()
                return
            }
            AssistantPermission.showContent(
                sharedContent, context: provider.title + " · " + assistantString(scope.rawValue), from: panel.sharing)
        }

        @objc private func showSharing() {
            guard panel.sharing.isEnabled else { return }
            sharingMenu()?.popUp(
                positioning: nil, at: NSPoint(x: 0, y: panel.sharing.bounds.minY - 4), in: panel.sharing)
        }

        @objc private func setSharing(_ item: NSMenuItem) {
            guard !closed, panel.sharing.isEnabled, let provider = provider?.externalProvider,
                item.identifier?.rawValue == provider.rawValue,
                let mode = item.representedObject as? AssistantPermission.Mode
            else { return }
            permission?.mode = mode
        }

        @objc private func sharingChanged(_ notification: Notification) {
            guard !closed, let defaults = notification.object as? UserDefaults, defaults === services.defaults,
                let changed = notification.userInfo?["provider"] as? AssistantProvider
            else { return }
            for key in Array(consent.keys) { consent[key]?.remove(changed) }
            if provider == .onDevice, discovery == nil {
                panel.detail.stringValue = localWelcome
            }
            guard changed == provider?.externalProvider else { return }
            searchSheet?.close()
            // A sheet opened under the old policy must never authorize the new one.
            if let alert = activeAlert {
                request?.cancel()
                if let host = alert.window.sheetParent { host.endSheet(alert.window, returnCode: .cancel) }
                finish(nil)
            } else if permission?.mode == .never, let request {
                // A request may still be verifying the executable. Stop it
                // before launch and ignore any reply already on the way.
                request.cancel()
                finish("Stopped waiting. A sent message can’t be recalled.")
            }
            updateSharingControl()
            updateControls()
        }

    #endif

    @objc private func changeProvider() {
        guard request == nil, discovery == nil,
            let model = models.first(where: { $0.title == panel.providers.titleOfSelectedItem })
        else { return }
        if provider == nil { panel.providers.removeItem(at: 0) }
        if provider != model {
            panel.related.clearRecommendations()
            clearQuotedDraft()
            panel.question.resetDraftHistory()
        }
        provider = model
        if !draft.isEmpty, let external = model.externalProvider { consent[scope]?.remove(external) }
        panel.providers.selectItem(withTitle: model.title)
        panel.providers.toolTip = model == .onDevice ? localHint : assistantString("Assistant")
        preferredModel = model.preference
        services.defaults.set(model.preference, forKey: AssistantModel.lastUsedKey)
        resetNotice()
    }

    @objc private func newChat() {
        guard request == nil, let provider else { return }
        panel.related.clearRecommendations()
        replying = nil
        if scope == .draft {
            priorDraftFindings[provider] = nil
            latestEdit = nil
        }
        if let memoryKey { session.forget(memoryKey) }
        memoryKey = nil
        quotedDraft = false
        analyzing = false
        page = .chat
        conversation.clear(scope: scope, provider: provider)
        if let external = provider.externalProvider { consent[scope]?.remove(external) }
        setDraft("")
        resetNotice()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else {
            return false
        }
        if copyOnly || NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
            textView.insertNewlineIgnoringFieldEditor(nil)
        } else if request == nil && panel.submit.isEnabled {
            sendOrStop()
        }
        return true
    }

    @objc private func sendOrStop() {
        if let request {
            request.cancel()
            finish(provider == .onDevice ? "Stopped." : "Stopped waiting. A sent message can’t be recalled.")
            return
        }
        guard discovery == nil, !draft.isEmpty, !oversized, !closed, !editingDraft else { return }
        guard !stale, isCurrent else {
            invalidate()
            return
        }
        #if APP_STORE
            if copyOnly {
                let content = sharedContent
                page = .chat
                render()
                panel.welcome.isHidden = true
                panel.transcript.isHidden = false
                panel.transcript.showSharedContent(content)
                notice = assistantString(
                    writeClipboard(content) ? "Copied to the clipboard." : "Could not copy the text.")
                updateControls()
                return
            }
        #endif
        guard let model = provider, let host = panel.question.window, host.attachedSheet == nil else { return }
        let question = draft
        let text = prompt
        notice = nil
        if model == .onDevice {
            let answer =
                replying?.canEdit == true
                ? services.localProposal
                : analyzing ? services.localAnalysis : services.localAnswer
            request = Task { [weak self] in
                guard !Task.isCancelled, let self else { return }
                await run(question, model: model) {
                    try Task.checkCancellation()
                    return try await answer(text)
                }
            }
            render()
            return
        }
        #if !APP_STORE
            guard let selected, let permission, permission.mode != .never else { return }
            let scope = self.scope
            let provider = selected.provider
            let services = self.services
            let restricted = scope.sensitive || (isWriter && scope == .selection)
            let chatApproved = !analyzing && replying == nil && consent[scope]?.contains(provider) == true
            let approved = !restricted && (chatApproved || permission.mode == .always)
            let context = [
                assistantString(scope.rawValue), selectedFileNames,
                AssistantModelPicker.description(for: selected.options),
            ]
            .filter { !$0.isEmpty }.joined(separator: "\n")
            let alert = approved ? nil : permission.alert(context: context, content: sharedContent, once: restricted)
            activeAlert = alert
            request = Task { [weak self] in
                guard !Task.isCancelled else { return }
                if let alert {
                    let decision = await services.confirm(alert, host)
                    guard !Task.isCancelled else { return }
                    guard decision == .alertFirstButtonReturn else {
                        self?.finish(nil)
                        return
                    }
                }
                guard self?.isCurrent == true else {
                    self?.invalidate()
                    return
                }
                guard let owner = self, owner.selected == selected, owner.scope == scope,
                    owner.prompt.utf8.elementsEqual(text.utf8)
                else {
                    self?.finish(nil)
                    return
                }
                owner.activeAlert = nil
                if let alert, !restricted, permission.mode == .ask {
                    permission.rememberIfRequested(in: alert)
                    if permission.mode == .ask { owner.consent[scope, default: []].insert(provider) }
                }
                guard
                    permission.mode == .always
                        || (permission.mode == .ask
                            && (alert != nil || owner.consent[scope]?.contains(provider) == true))
                else {
                    owner.finish(nil)
                    return
                }
                await owner.run(question, model: model) { try await services.answer(text, selected) }
            }
            render()
        #endif
    }

    private func run(_ question: String, model: AssistantModel, generate: @MainActor () async throws -> String) async {
        services.defaults.set(model.preference, forKey: AssistantModel.lastUsedKey)
        page = .chat
        pending = question
        setDraft("")
        render()
        do {
            try Task.checkCancellation()
            let id = UUID()
            generation = id
            let receive: @MainActor @Sendable (String) -> Void = { [weak self] snapshot in
                guard let self, self.generation == id, !self.closed, !self.stale,
                    self.request != nil, !Task.isCancelled
                else { return }
                let preview: String
                if self.replying?.canEdit == true {
                    let names =
                        self.scope == .project
                        ? self.project?.files.map { $0.url.lastPathComponent } ?? []
                        : [self.sourceURL.lastPathComponent]
                    preview = AssistantPreview.edits(snapshot, names: names)
                } else {
                    preview = AssistantPreview.prose(snapshot, analysis: self.analyzing)
                }
                self.panel.transcript.preview(preview)
            }
            let answer = try await AssistantStream.$onPartial.withValue(receive) {
                try await generate()
            }
            try Task.checkCancellation()
            guard generation == id else { return }
            generation = nil
            guard isCurrent else {
                invalidate()
                return
            }
            if let replying, replying.canEdit {
                let result = try replying.review(
                    answer, answer: question, source: selectedSource, project: scope == .project ? project : nil)
                conversation.append(result.turn, scope: scope, provider: model)
                if !result.turn.proposals.isEmpty {
                    analysis.reviewProposals(
                        result.turn, source: selectedSource, project: scope == .project ? project : nil,
                        partial: result.partial)
                    page = .analysis
                }
            } else {
                conversation.append(
                    question: replying?.message(question) ?? question, answer: answer, scope: scope, provider: model,
                    analysis: analyzing)
            }
            replying = nil
            if analyzing, let turn = conversation.turns(scope: scope, provider: model).last, turn.question == question {
                analysis.load(
                    source: fullSource, turn: turn,
                    partial: scope == .diffExcerpts || scope == .excerpt || scope == .checkpoint
                        || (scope == .project && project?.excerptsOnly == true),
                    project: scope == .project ? project : nil, background: true)
                page = .analysis
            }
            analyzing = false
            quotedDraft = false
            pending = nil
            finish(nil)
            showEvidence(scroll: true)
        } catch {
            guard !Task.isCancelled else { return }
            switch error {
            case AssistantReply.Failure.unreadable:
                finish(nil)
                notice = replyString("unreadable")
                updateControls()
            case let failure as AppleAssistant.Failure: finish(failure.message, rescan: failure == .unavailable)
            #if !APP_STORE
                case AssistantRunner.Failure.installation:
                    finish("Installation changed. Rescan to continue.", rescan: true)
                case AssistantRunner.Failure.timeout: finish("Timed out. Try again.")
                case AssistantRunner.Failure.permissionDenied:
                    finish("setup.denied", setup: true)
                case AssistantRunner.Failure.signIn:
                    finish("setup.signIn", setup: true)
                case AssistantRunner.Failure.network: finish("Check your connection, then try again.")
                case AssistantRunner.Failure.usageLimit:
                    finish("Usage limit reached. Try later or choose another assistant.")
                case AssistantRunner.Failure.unsupportedModel:
                    finish("model.rejected")
                case AssistantRunner.Failure.unsupportedCLI:
                    finish("setup.update", setup: true)
            #endif
            default: finish("No answer received. Try again or choose another assistant.")
            }
        }
    }

    private func finish(_ key: String?, rescan: Bool = false, setup: Bool = false) {
        generation = nil
        activeAlert = nil
        request = nil
        if runningCommand {
            runningCommand = false
            analyzing = false
            quotedDraft = false
            setDraft("")
        } else if let pending {
            setDraft(pending)
        }
        pending = nil
        notice = key.map(assistantString)
        rescanNeeded = rescan
        setupNeeded = setup
        render()
        if isShowingChat, !isDocked || panel.question.window?.firstResponder === panel.question {
            panel.question.window?.makeFirstResponder(panel.question)
        }
    }
}
