import AppKit

func assistantString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "ReviewAssistant")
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
    private var provider: AssistantProvider?
    private var pending: String?
    private var oversized: Bool { panel.question.string.utf8.count > 2 * 1024 * 1024 }
    private var notice: String?
    private var previewing = false
    #if APP_STORE
        var writeClipboard: (String) -> Bool = { text in
            NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
            return NSPasteboard.general.setString(text, forType: .string)
        }
    #else
        struct Services {
            var defaults: UserDefaults = .standard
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
        }
        private let preference = "PreferredAssistant"
        var services = Services()
        private var installations = [AssistantInstallation]()
        private var discovery: Task<Void, Never>?
        private var request: Task<Void, Never>?
        private weak var activeAlert: NSAlert?
        private var permission: AssistantPermission? {
            provider.map { AssistantPermission(provider: $0, defaults: services.defaults) }
        }
        private var consent = [Scope: Set<AssistantProvider>]()
        private var selected: AssistantInstallation? {
            installations.first { $0.provider == provider }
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
        #if APP_STORE
            previewing = true
            panel.submit.title = assistantString("Copy Prompt")
            connect(panel.submit, #selector(copyPrompt))
        #else
            panel.transcript.onCitation = { [weak self] turn, number in
                self?.showEvidence(turn: turn, number: number, scroll: true)
            }
            connect(panel.sharing, #selector(showSharing))
            NotificationCenter.default.addObserver(
                self, selector: #selector(sharingChanged(_:)), name: AssistantPermission.changed, object: nil)
            connect(panel.providers, #selector(changeProvider))
            connect(panel.preview, #selector(togglePreview))
            connect(panel.reset, #selector(newChat))
            connect(panel.refresh, #selector(rescan))
            connect(panel.submit, #selector(sendOrStop))
        #endif
    }

    required init?(coder: NSCoder) { nil }

    private func connect(_ control: NSControl, _ action: Selector) {
        control.target = self
        control.action = action
    }

    func present(in reader: NSWindow) {
        #if APP_STORE
            render()
        #else
            if panel.parent == nil { rescan() }
        #endif
        panel.reveal(beside: reader)
    }

    func dock(in sidebar: ContentsSidebar) {
        guard !isDocked, let content = panel.contentView else { return }
        isDocked = true
        panel.contentView = nil
        sidebar.attachChat(content)
        #if APP_STORE
            render()
        #else
            rescan()
        #endif
    }

    func setChatVisible(_ visible: Bool) {
        isShowingChat = visible
        if visible {
            refreshHighlights()
            panel.question.window?.makeFirstResponder(panel.question)
        } else {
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
            discovery?.cancel()
            request?.cancel()
            if let sheet = activeAlert?.window, let host = sheet.sheetParent {
                host.endSheet(sheet, returnCode: .cancel)
            }
        #endif
        panel.parent?.removeChildWindow(panel)
        onClose?()
    }

    private var draft: String { panel.question.string.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var prompt: String { conversation.prompt(draft, scope: scope, provider: provider) }

    /// Reusing the reader window keeps the other threads intact. A new
    /// selection must never inherit a session grant from the previous passage.
    func replaceSelection(_ text: String?) -> Bool {
        #if !APP_STORE
            guard request == nil else { return false }
            consent.removeValue(forKey: .selection)
        #endif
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
        #if !APP_STORE
            guard request == nil else { return }
        #endif
        panel.source.selectItem(at: index)
        changeSource()
    }

    @objc private func changeSource() {
        let index = panel.source.indexOfSelectedItem
        guard conversation.scopes.indices.contains(index) else { return }
        let next = conversation.scopes[index]
        #if !APP_STORE
            if next != scope, !draft.isEmpty, let provider { consent[next]?.remove(provider) }
        #endif
        scope = next
        resetNotice()
    }

    private func resetNotice() {
        notice = nil
        render()
        showEvidence(scroll: false)
        panel.question.window?.makeFirstResponder(panel.question)
    }

    @objc private func suggest(_ sender: NSButton) {
        let starters = [
            "Summarize the main points, decisions and open questions.",
            "Review for errors, inconsistencies and missing details. Cite each relevant passage and suggest a correction.",
            "Explain this in plain language with an example.",
        ]
        setDraft(assistantString(starters[sender.tag]))
        resetNotice()
    }

    private func setDraft(_ text: String) {
        panel.question.string = text
        panel.question.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        panel.question.scrollRangeToVisible(panel.question.selectedRange())
    }

    func textDidChange(_ notification: Notification) {
        notice = nil
        if previewing { panel.transcript.preview(prompt) }
        updateControls()
    }

    private func render() {
        let turns = conversation.turns(scope: scope, provider: provider)
        panel.question.placeholder = assistantString(turns.isEmpty ? "Ask a question" : "Ask a follow-up")
        panel.question.setAccessibilityLabel(panel.question.placeholder)
        if previewing {
            panel.transcript.preview(prompt)
        } else {
            panel.transcript.show(turns, provider: provider?.title ?? "", pending: pending)
        }
        #if !APP_STORE
            panel.suggestions.isHidden = pending != nil || !turns.isEmpty
            panel.welcome.isHidden = previewing || pending != nil || !turns.isEmpty
            panel.transcript.isHidden = !panel.welcome.isHidden
            let heading: String
            let detail: String
            if discovery != nil {
                heading = "Looking for assistants…"
                detail = "You can start writing your question."
            } else if installations.isEmpty {
                heading = "Set up an assistant"
                detail = "Install the signed Claude Code or Codex command-line tool, sign in, then click Rescan."
            } else if provider == nil {
                heading = "Choose an assistant"
                detail = "Your previous assistant is unavailable. Choose another above or rescan."
            } else {
                switch scope {
                case .selection: heading = "Ask about this passage"
                case .document, .current, .previous: heading = "Ask about this document"
                case .diff: heading = "Ask about these changes"
                }
                detail =
                    "Write a question or choose a starting point below. Preview what will be shared using the eye button."
            }
            panel.heading.stringValue = assistantString(heading)
            panel.detail.stringValue = assistantString(detail)
            let busy = request != nil
            updateSharingControl()
            panel.preview.state = previewing ? .on : .off
            panel.preview.isEnabled = !busy

            panel.refresh.isEnabled = !busy && discovery == nil
            panel.progress.isHidden = !busy && discovery == nil
            panel.providers.isEnabled = !busy && discovery == nil && !installations.isEmpty
            panel.question.isEditable = !busy
            panel.source.isEnabled = !busy && conversation.scopes.count > 1
            if busy || discovery != nil {
                panel.progress.startAnimation(nil)
            } else {
                panel.progress.stopAnimation(nil)
            }
        #else
            panel.source.isEnabled = conversation.scopes.count > 1
        #endif
        updateControls()
    }

    private func updateControls() {
        for case let button as NSButton in panel.suggestions.arrangedSubviews {
            button.isEnabled = draft.isEmpty && pending == nil
        }
        #if APP_STORE
            panel.submit.isEnabled = !draft.isEmpty
            panel.status.stringValue = notice ?? assistantString("Copy the preview to use it in another app.")
        #else
            let busy = request != nil
            let approved = provider.map { consent[scope]?.contains($0) == true } ?? false
            let history = !conversation.turns(scope: scope, provider: provider).isEmpty
            panel.reset.isEnabled = !busy && provider != nil && (approved || history || !draft.isEmpty)
            panel.submit.title =
                busy
                ? assistantString("Stop")
                : provider.map { assistantString("Send to %@").replacingOccurrences(of: "%@", with: $0.title) }
                    ?? assistantString("Send")
            let blocked = permission?.mode == .never
            panel.submit.isEnabled =
                busy || (!blocked && discovery == nil && selected != nil && !draft.isEmpty && !oversized)
            if blocked && !busy {
                panel.status.stringValue = assistantString("Sending blocked. Use the lock to change sharing.")
                return
            }
            let hint = busy ? "Waiting for a reply…" : "↩ Send · ⇧↩ New line"
            if !busy && !conversation.hasRecentContext(scope: scope, provider: provider) {
                panel.status.stringValue =
                    notice ?? assistantString("Last exchange too long to include. Ask a standalone question.")
            } else {
                panel.status.stringValue = notice ?? assistantString(oversized ? "Please shorten your question." : hint)
            }
        #endif
    }

    #if APP_STORE
        @objc private func copyPrompt() {
            guard !draft.isEmpty else { return }
            notice = assistantString(writeClipboard(prompt) ? "Copied to the clipboard." : "Could not copy the text.")
            updateControls()
        }
    #else
        @objc private func rescan() {
            guard request == nil, discovery == nil else { return }
            let discover = services.discover
            discovery = Task { [weak self] in
                let scan = Task.detached(priority: .userInitiated, operation: discover)
                let available = await withTaskCancellationHandler(
                    operation: { await scan.value }, onCancel: { scan.cancel() })
                guard !Task.isCancelled, let self else { return }
                discovery = nil
                installations = available
                let saved = provider ?? services.defaults.string(forKey: preference).flatMap(AssistantProvider.init)
                provider = saved.flatMap { value in available.contains { $0.provider == value } ? value : nil }
                if saved == nil { provider = available.first?.provider }
                let menu = panel.providers
                menu.removeAllItems()
                menu.addItems(withTitles: available.map { $0.provider.title })
                for (idx, installation) in available.enumerated() {
                    menu.item(at: idx)?.toolTip = installation.executable.path
                }
                if let provider {
                    menu.selectItem(withTitle: provider.title)
                } else {
                    menu.insertItem(withTitle: assistantString("Assistant"), at: 0)
                    menu.selectItem(at: 0)
                }
                render()
                showEvidence(scroll: false)
            }
            notice = nil
            consent.removeAll()
            if panel.providers.numberOfItems == 0 { panel.providers.addItem(withTitle: assistantString("Assistant")) }
            render()
        }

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
            guard let permission, let provider else { return nil }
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
            guard !closed, panel.sharing.isEnabled, let provider, item.identifier?.rawValue == provider.rawValue,
                let mode = item.representedObject as? AssistantPermission.Mode
            else { return }
            permission?.mode = mode
        }

        @objc private func sharingChanged(_ notification: Notification) {
            guard !closed, let defaults = notification.object as? UserDefaults, defaults === services.defaults,
                let changed = notification.userInfo?["provider"] as? AssistantProvider
            else { return }
            for key in Array(consent.keys) { consent[key]?.remove(changed) }
            guard changed == provider else { return }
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

        @objc private func changeProvider() {
            guard request == nil,
                let installation = installations.first(where: {
                    $0.provider.title == panel.providers.titleOfSelectedItem
                })
            else { return }
            if provider == nil { panel.providers.removeItem(at: 0) }
            provider = installation.provider
            if !draft.isEmpty { consent[scope]?.remove(installation.provider) }
            panel.providers.selectItem(withTitle: installation.provider.title)
            services.defaults.set(installation.provider.rawValue, forKey: preference)
            resetNotice()
        }

        @objc private func togglePreview() {
            previewing = panel.preview.state == .on
            resetNotice()
        }

        @objc private func newChat() {
            guard request == nil, let provider else { return }
            conversation.clear(scope: scope, provider: provider)
            consent[scope]?.remove(provider)
            setDraft("")
            previewing = false
            resetNotice()
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else {
                return false
            }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else if request == nil && panel.submit.isEnabled {
                sendOrStop()
            }
            return true
        }

        @objc private func sendOrStop() {
            if let request {
                request.cancel()
                finish("Stopped waiting. A sent prompt cannot be recalled.")
                return
            }
            guard let selected, discovery == nil, !draft.isEmpty, !oversized else { return }
            let question = draft
            let text = prompt
            guard let host = panel.question.window, host.attachedSheet == nil, !closed, let permission,
                permission.mode != .never
            else { return }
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
                services.defaults.set(provider.rawValue, forKey: owner.preference)
                owner.previewing = false
                owner.pending = question
                owner.setDraft("")
                owner.render()
                do {
                    try Task.checkCancellation()
                    let answer = try await services.answer(text, selected)
                    guard !Task.isCancelled else { return }
                    owner.conversation.append(question: question, answer: answer, scope: scope, provider: provider)
                    owner.pending = nil
                    owner.finish(nil)
                    owner.showEvidence(scroll: true)
                } catch {
                    guard !Task.isCancelled else { return }
                    switch error {
                    case AssistantRunner.Failure.installation: owner.finish("Installation changed. Rescan to continue.")
                    case AssistantRunner.Failure.timeout: owner.finish("Timed out. Try again.")
                    case AssistantRunner.Failure.permissionDenied:
                        owner.finish("Access denied. Check that the assistant can start in Terminal.")
                    case AssistantRunner.Failure.signIn:
                        owner.finish("Sign in to the selected assistant in Terminal, then try again.")
                    case AssistantRunner.Failure.network: owner.finish("Check your connection, then try again.")
                    case AssistantRunner.Failure.usageLimit:
                        owner.finish("Usage limit reached. Try later or choose another assistant.")
                    case AssistantRunner.Failure.unsupportedCLI:
                        owner.finish("Update the command-line tool, then rescan.")
                    default: owner.finish("No answer received. Try again or choose another assistant.")
                    }
                }
            }
            notice = nil
            render()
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
    #endif
}
