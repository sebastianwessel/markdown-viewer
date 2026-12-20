import AppKit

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
final class ReviewAssistant: NSWindowController, NSTextViewDelegate, NSWindowDelegate {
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
    private var pending: String?
    private var summaryAfterDiscovery = false
    private var oversized: Bool { panel.question.string.utf8.count > 2 * 1024 * 1024 }
    private var notice: String?
    private var previewing = false
    #if APP_STORE
        var writeClipboard: (String) -> Bool = { text in
            NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
            return NSPasteboard.general.setString(text, forType: .string)
        }
    #endif
    struct Services {
        var availability: @Sendable () -> AppleAssistant.Availability = { AppleAssistant.availability() }
        var localAnswer: (String) async throws -> String = AppleAssistant.answer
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
            installations.first { $0.provider == provider?.externalProvider }
        }
    #endif

    init?(
        document: URL, markdown: String?, diff: String?, selection: String?, current: String? = nil,
        previous: String? = nil
    ) {
        conversation = AssistantConversation(
            markdown: markdown, diff: diff, selection: selection, current: current, previous: previous)
        guard let initial = conversation.scopes.first else { return nil }
        scope = initial
        panel = AssistantPanel(document: document)
        super.init(window: panel)
        panel.delegate = self
        panel.question.delegate = self
        panel.source.addItems(withTitles: conversation.scopes.map { assistantString($0.rawValue) })
        connect(panel.source, #selector(changeSource))
        for case let item as NSButton in panel.suggestions.arrangedSubviews {
            connect(item, #selector(suggest(_:)))
        }
        panel.transcript.onCitation = { [weak self] turn, number in
            self?.showEvidence(turn: turn, number: number, scroll: true)
        }
        #if !APP_STORE
            connect(panel.sharing, #selector(showSharing))
            NotificationCenter.default.addObserver(
                self, selector: #selector(sharingChanged(_:)), name: AssistantPermission.changed, object: nil)
        #endif
        connect(panel.providers, #selector(changeProvider))
        connect(panel.preview, #selector(togglePreview))
        connect(panel.reset, #selector(newChat))
        connect(panel.refresh, #selector(rescan))
        connect(panel.submit, #selector(sendOrStop))
    }

    required init?(coder: NSCoder) { nil }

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

    func setChatVisible(_ visible: Bool) {
        isShowingChat = visible
        if visible {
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
        guard !previewing, let onEvidence else { return }
        let turns = conversation.turns(scope: scope, provider: provider)
        let index = turn ?? (turns.count - 1)
        guard turns.indices.contains(index) else { return }
        let evidence = turns[index].evidence
        guard !evidence.isEmpty else { return }
        lastCitation = (index, number)
        let candidates = evidence.indices.filter { number == nil || evidence[$0].number == number }
        for item in candidates where onEvidence(scope, evidence, item, scroll) {
            if scroll {
                notice = assistantString("Click a number to see its source.")
                updateControls()
            }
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
    private var prompt: String {
        conversation.prompt(draft, scope: scope, provider: provider, includeCitations: !copyOnly)
    }
    private var promptPreview: String {
        provider == .onDevice ? AppleAssistant.preview(prompt) : prompt
    }

    /// Reusing the reader window keeps the other threads intact. A new
    /// selection must never inherit a session grant from the previous passage.
    func replaceSelection(_ text: String?) -> Bool {
        guard request == nil else { return false }
        consent.removeValue(forKey: .selection)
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
        let starters = [
            scope.summaryQuestion,
            assistantString(
                "Review for errors, inconsistencies and missing details. Cite each relevant passage and suggest a correction."
            ),
            assistantString("Explain this in plain language with an example."),
        ]
        setDraft(starters[sender.tag])
        resetNotice()
    }

    private var editingDraft: Bool {
        if #available(macOS 15, *), panel.question.isWritingToolsActive { return true }
        return panel.question.hasMarkedText()
    }

    var canReplaceDraft: Bool {
        !closed && request == nil && draft.isEmpty && !editingDraft
    }

    /// Keep the exact editable text, including indentation. A request already
    /// sent to a provider must never reappear as an unsent question.
    var unsentQuestion: String? {
        guard !closed, pending == nil, !oversized, !draft.isEmpty else { return nil }
        return panel.question.string
    }

    func restoreQuestion(_ text: String) {
        guard canReplaceDraft else { return }
        setDraft(text)
        notice = assistantString("Question restored. Check the context before sending.")
        updateControls()
    }

    /// Only the explicit Summary action may start a local review. Even an
    /// always-allowed external assistant must wait for the user to press Send.
    @discardableResult
    func prepareChangeSummary() -> Bool {
        guard canReplaceDraft, conversation.scopes.contains(.diff) else { return false }
        previewing = false
        focusDiff(.diff)
        if discovery != nil {
            summaryAfterDiscovery = true
        } else {
            runLocalSummaryIfReady()
        }
        return true
    }

    private func focusDiff(_ source: Scope) {
        guard let index = conversation.scopes.firstIndex(of: source) else { return }
        panel.source.selectItem(at: index)
        scope = source
        setDraft(source.summaryQuestion)
        resetNotice()
    }

    private func runLocalSummaryIfReady() {
        summaryAfterDiscovery = false
        guard provider == .onDevice, isShowingChat, !closed, !previewing, request == nil,
            scope == .diff, draft == scope.summaryQuestion, !editingDraft
        else { return }
        if conversation.scopes.contains(.diffExcerpts) { focusDiff(.diffExcerpts) }
        sendOrStop()
    }

    /// Shortcuts may prepare a question, but cannot submit or replace an unsent one.
    func prepareDraft(_ text: String) -> Bool {
        guard !closed, request == nil, !editingDraft else { return false }
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return true }
        guard draft.isEmpty else { return false }
        setDraft(question)
        resetNotice()
        return true
    }

    private func setDraft(_ text: String) {
        panel.question.resetDraftHistory()
        panel.question.string = text
        panel.question.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        panel.question.scrollRangeToVisible(panel.question.selectedRange())
    }

    func textDidChange(_ notification: Notification) {
        summaryAfterDiscovery = false
        notice = nil
        if previewing { panel.transcript.preview(promptPreview) }
        updateControls()
    }

    private func render() {
        let turns = conversation.turns(scope: scope, provider: provider)
        panel.question.placeholder = assistantString(turns.isEmpty ? "Ask a question" : "Ask a follow-up")
        panel.question.setAccessibilityLabel(panel.question.placeholder)
        if previewing {
            panel.transcript.preview(promptPreview)
        } else {
            panel.transcript.show(turns, provider: provider?.title ?? "", pending: pending)
        }
        panel.suggestions.isHidden = pending != nil || !turns.isEmpty
        panel.welcome.isHidden = previewing || pending != nil || !turns.isEmpty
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
        } else {
            switch scope {
            case .selection: heading = "Ask about this passage"
            case .document, .current, .previous: heading = "Ask about this document"
            case .diff, .diffExcerpts: heading = "Ask about these changes"
            }
            if provider == .onDevice {
                detail = localWelcome
            } else {
                detail = assistantString(
                    "Write a question or choose a starting point below. Preview what will be shared using the eye button."
                )
            }
        }
        panel.heading.stringValue = assistantString(heading)
        panel.detail.stringValue = detail
        let busy = request != nil
        panel.sharing.isHidden = provider?.externalProvider == nil
        #if !APP_STORE
            updateSharingControl()
        #endif
        panel.preview.isHidden = copyOnly
        panel.reset.isHidden = copyOnly
        panel.preview.state = previewing ? .on : .off
        panel.preview.isEnabled = !busy

        panel.refresh.isEnabled = !busy && discovery == nil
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

    private func updateControls() {
        let tooLong = oversized
        let hasQuestion = tooLong || !draft.isEmpty
        for case let button as NSButton in panel.suggestions.arrangedSubviews {
            button.isEnabled = !hasQuestion && pending == nil
        }
        let busy = request != nil
        let approved = provider?.externalProvider.map { consent[scope]?.contains($0) == true } ?? false
        let history = !conversation.turns(scope: scope, provider: provider).isEmpty
        panel.reset.isEnabled = !busy && provider != nil && (approved || history || hasQuestion)
        if busy {
            panel.submit.title = assistantString("Stop")
        } else if copyOnly {
            panel.submit.title = assistantString("Copy Prompt")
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
            busy || (!blocked && discovery == nil && (provider != nil || copyOnly) && hasQuestion && !tooLong)
        if tooLong && !busy {
            panel.status.stringValue = assistantString("Please shorten your question.")
            return
        }
        if provider == nil && !copyOnly {
            panel.status.stringValue = notice ?? ""
            return
        }
        if copyOnly {
            panel.status.stringValue =
                notice ?? (localHint + " " + assistantString("Copy the preview to use it in another app."))
            return
        }
        if blocked && !busy {
            panel.status.stringValue = assistantString("Sending blocked. Use the lock to change sharing.")
            return
        }
        let hint =
            busy
            ? "Waiting for a reply…" : (provider == .onDevice ? "Apple Intelligence · ↩ Ask" : "↩ Send · ⇧↩ New line")
        if !busy && !conversation.hasRecentContext(scope: scope, provider: provider) {
            panel.status.stringValue =
                notice ?? assistantString("Last exchange too long to include. Ask a standalone question.")
        } else {
            panel.status.stringValue = notice ?? assistantString(hint)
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

    @objc private func rescan() {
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
                if copyOnly != models.isEmpty { previewing = models.isEmpty }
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
            if summaryAfterDiscovery { runLocalSummaryIfReady() }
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
            return menu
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
            // A sheet opened under the old policy must never authorize the new one.
            if let alert = activeAlert {
                request?.cancel()
                if let host = alert.window.sheetParent { host.endSheet(alert.window, returnCode: .cancel) }
                finish(nil)
            } else if permission?.mode == .never, let request {
                // A request may still be verifying the executable. Stop it
                // before launch and ignore any reply already on the way.
                request.cancel()
                finish("Stopped waiting. A sent prompt cannot be recalled.")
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
        if provider != model { panel.question.resetDraftHistory() }
        provider = model
        if !draft.isEmpty, let external = model.externalProvider { consent[scope]?.remove(external) }
        panel.providers.selectItem(withTitle: model.title)
        panel.providers.toolTip = model == .onDevice ? localHint : assistantString("Assistant")
        preferredModel = model.preference
        services.defaults.set(model.preference, forKey: AssistantModel.lastUsedKey)
        resetNotice()
    }

    @objc private func togglePreview() {
        previewing = panel.preview.state == .on
        resetNotice()
    }

    @objc private func newChat() {
        guard request == nil, let provider else { return }
        conversation.clear(scope: scope, provider: provider)
        if let external = provider.externalProvider { consent[scope]?.remove(external) }
        setDraft("")
        previewing = false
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
            finish(provider == .onDevice ? "Stopped." : "Stopped waiting. A sent prompt cannot be recalled.")
            return
        }
        guard discovery == nil, !draft.isEmpty, !oversized, !closed, !editingDraft else { return }
        #if APP_STORE
            if copyOnly {
                notice = assistantString(
                    writeClipboard(prompt) ? "Copied to the clipboard." : "Could not copy the text.")
                updateControls()
                return
            }
        #endif
        guard let model = provider, let host = panel.question.window, host.attachedSheet == nil else { return }
        let question = draft
        let text = prompt
        notice = nil
        if model == .onDevice {
            let answer = services.localAnswer
            request = Task { [weak self] in
                guard !Task.isCancelled, let self else { return }
                await run(question, model: model) { try await answer(text) }
            }
            render()
            return
        }
        #if !APP_STORE
            guard let selected, let permission, permission.mode != .never else { return }
            let scope = self.scope
            let provider = selected.provider
            let services = self.services
            let approved = consent[scope]?.contains(provider) == true || permission.mode == .always
            let alert = approved ? nil : permission.alert(context: assistantString(scope.rawValue), prompt: text)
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
                guard let owner = self, owner.selected == selected, owner.scope == scope,
                    owner.prompt.utf8.elementsEqual(text.utf8)
                else {
                    self?.finish(nil)
                    return
                }
                owner.activeAlert = nil
                if let alert, permission.mode == .ask {
                    permission.rememberIfRequested(in: alert)
                    if permission.mode == .ask { owner.consent[scope, default: []].insert(provider) }
                }
                guard
                    permission.mode == .always
                        || (permission.mode == .ask && owner.consent[scope]?.contains(provider) == true)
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
        previewing = false
        pending = question
        setDraft("")
        render()
        do {
            try Task.checkCancellation()
            let answer = try await generate()
            guard !Task.isCancelled else { return }
            conversation.append(question: question, answer: answer, scope: scope, provider: model)
            pending = nil
            finish(nil)
            showEvidence(scroll: true)
        } catch {
            guard !Task.isCancelled else { return }
            switch error {
            case let failure as AppleAssistant.Failure: finish(failure.message)
            #if !APP_STORE
                case AssistantRunner.Failure.installation: finish("Installation changed. Rescan to continue.")
                case AssistantRunner.Failure.timeout: finish("Timed out. Try again.")
                case AssistantRunner.Failure.permissionDenied:
                    finish("Access denied. Check that the assistant can start in Terminal.")
                case AssistantRunner.Failure.signIn:
                    finish("Sign in to the selected assistant in Terminal, then try again.")
                case AssistantRunner.Failure.network: finish("Check your connection, then try again.")
                case AssistantRunner.Failure.usageLimit:
                    finish("Usage limit reached. Try later or choose another assistant.")
                case AssistantRunner.Failure.unsupportedCLI:
                    finish("Update the command-line tool, then rescan.")
            #endif
            default: finish("No answer received. Try again or choose another assistant.")
            }
        }
    }

    private func finish(_ key: String?) {
        activeAlert = nil
        request = nil
        if let pending { setDraft(pending) }
        pending = nil
        notice = key.map(assistantString)
        render()
        if isShowingChat, !isDocked || panel.question.window?.firstResponder === panel.question {
            panel.question.window?.makeFirstResponder(panel.question)
        }
    }
}
