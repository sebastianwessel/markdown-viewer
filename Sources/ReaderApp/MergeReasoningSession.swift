#if !APP_STORE
    import AppKit

    /// A one-shot explanation has no conversation history, saved draft, project
    /// access or grant to reuse. The report still owns all decision state.
    @MainActor
    final class MergeReasoningSession: ObservableObject {
        let context: MergeReasoningContext
        let services: ReviewAssistant.Services
        @Published private(set) var scanning = true
        @Published private(set) var models = [AssistantModel]()
        @Published private(set) var selected: AssistantModel?
        @Published private(set) var request: AssistantRequest?
        @Published private(set) var answer: MergeReasoningContext.Answer?
        @Published private(set) var message: String?
        @Published private(set) var retry = false
        /// Setup or a rescan is the only way forward after some failures.
        @Published private(set) var needsSetup = false
        private var installations = [AssistantInstallation]()
        private var preferred: String?

        init(context: MergeReasoningContext, services: ReviewAssistant.Services = .init()) {
            self.context = context
            self.services = services
            preferred = AssistantModel.preferred(in: services.defaults)
        }

        func scan() async {
            guard request == nil else { return }
            scanning = true
            if needsSetup { clearResult() }
            let (local, tools) = await AssistantInstallation.scan(
                availability: services.availability, installations: services.discover)
            guard !Task.isCancelled else { return }
            installations = tools
            models = AssistantModel.available(local, tools)
            selected = AssistantModel.choose(from: models, preferred: &preferred)
            scanning = false
        }

        private func clearResult() {
            answer = nil
            message = nil
            retry = false
            needsSetup = false
        }

        func select(_ model: AssistantModel) {
            guard request == nil, !scanning, models.contains(model), selected != model else { return }
            clearResult()
            preferred = model.preference
            selected = model
        }

        var permission: AssistantPermission? {
            selected?.externalProvider.map { AssistantPermission(provider: $0, defaults: services.defaults) }
        }

        private var approval: AssistantConsent.Request? {
            guard let permission,
                var tool = installations.first(where: { $0.provider == permission.provider })
            else { return nil }
            tool.options = .load(for: tool.provider, defaults: services.defaults)
            guard tool.options.isValid(for: tool.provider) else { return nil }
            return .init(
                installation: tool, mode: permission.mode, scope: .diffExcerpts,
                singleUse: !permission.mode.allowsRoutineRequests, ordinaryQuestion: false)
        }

        var unavailable: String? {
            guard !scanning else { return nil }
            if models.isEmpty { return localized("noAssistants", table: "Settings") }
            guard selected != nil else { return assistantString("Choose an assistant") }
            guard let permission else { return nil }
            if permission.mode == .never {
                return String(format: localized("blockedDestination", table: "Settings"), permission.provider.title)
            }
            return approval == nil ? assistantString("model.invalid") : nil
        }

        func openCodeChanged() {
            guard selected == .external(.opencode) else { return }
            stop()
            clearResult()
        }

        func permissionChanged(_ change: Notification) {
            guard change.object as? UserDefaults === services.defaults,
                let provider = change.userInfo?["provider"] as? AssistantProvider,
                provider == selected?.externalProvider
            else { return }
            stop()
            objectWillChange.send()
        }

        func stop() {
            guard let request else { return }
            request.cancel()
            message = assistantString(request.stoppedNotice)
            self.request = nil
            retry = true
        }

        func explain(from button: NSButton) {
            guard let host = button.window, host.isVisible, !scanning, let selected, unavailable == nil,
                request == nil, context.eligible, context.isCurrent()
            else { return }
            let prompt = context.prompt
            guard !prompt.isEmpty else { return }
            let approval = self.approval
            let alert: NSAlert?
            if selected == .onDevice {
                alert = nil
            } else {
                guard let approval, let permission else { return }
                let decision = AssistantConsent().decision(for: approval)
                guard decision != .blocked else { return }
                alert = approval.alert(
                    for: decision, content: context.preview,
                    label: mergeReasoningString("scope"), files: "", permission: permission)
                guard alert != nil || decision == .allowed else { return }
            }
            clearResult()
            let turn = AssistantTurn(
                question: mergeReasoningString("task"), provider: selected, scope: .diffExcerpts, project: nil,
                replying: nil, analyzing: false, focused: nil, exploring: false, requireCheckedEvidence: true)
            let input = AssistantComposer.Input(text: turn.question, selection: NSRange(location: 0, length: 0))
            request = AssistantRequest(turn: turn, input: input, alert: alert) { [weak self, weak button] operation in
                guard let self, self.request === operation else { return }
                defer { if self.request === operation { self.request = nil } }
                if let alert {
                    guard await self.services.confirm(alert, host) == .alertFirstButtonReturn else { return }
                }
                guard self.request === operation, !Task.isCancelled, button?.window === host, host.isVisible,
                    self.context.isCurrent(), self.selected == selected, self.approval == approval
                else { return }
                operation.beginAnswer()
                self.objectWillChange.send()
                do {
                    let reply = try await self.services.inference.generate(prompt, approved: approval?.installation)
                    guard self.request === operation, !Task.isCancelled, self.context.isCurrent(),
                        button?.window === host, host.isVisible
                    else {
                        return
                    }
                    guard let checked = self.context.checked(reply) else {
                        self.message = mergeReasoningString("unverified")
                        self.retry = true
                        return
                    }
                    self.answer = checked
                } catch {
                    guard self.request === operation, !Task.isCancelled else { return }
                    let failure = AssistantFailure(error, turn: turn, command: true)
                    self.message = failure.message
                    switch failure.recovery {
                    case .retry: self.retry = true
                    case .setup, .rescan: self.needsSetup = true
                    case nil: break
                    }
                }
            }
        }
    }
#endif
