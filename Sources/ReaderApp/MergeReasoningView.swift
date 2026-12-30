#if !APP_STORE
    import SwiftUI

    struct MergeReasoningView: View {
        let context: MergeReasoningContext
        let use: (String) -> Void

        var body: some View {
            if context.eligible && context.isCurrent() {
                MergeReasoningPanel(session: MergeReasoningSession(context: context), use: use)
                    .id(context.id)
            }
        }
    }

    struct MergeReasoningPanel: View {
        @StateObject var session: MergeReasoningSession
        let use: (String) -> Void
        @State private var scanID = UUID()

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                if session.scanning {
                    Text(assistantString("Looking for assistants…")).foregroundStyle(.secondary)
                } else {
                    if !session.models.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            HStack { destination }
                            VStack(alignment: .leading) { destination }
                        }
                    }
                    if let notice = session.unavailable {
                        Text(notice).foregroundStyle(.secondary)
                        setupActions
                    } else {
                        HStack {
                            MergeReasoningButton(session: session)
                            if let request = session.request {
                                ProgressView().controlSize(.small)
                                Text(request.activity)
                            } else {
                                Text(mergeReasoningString("scope")).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let message = session.message {
                        Text(message).foregroundStyle(.secondary).textSelection(.enabled)
                        if session.needsSetup && session.unavailable == nil { setupActions }
                    }
                    if let answer = session.answer {
                        result(answer)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .task(id: scanID) { await session.scan() }
            .onReceive(NotificationCenter.default.publisher(for: AssistantPermission.changed)) {
                session.permissionChanged($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: .openCodeSessionChanged)) { _ in
                session.openCodeChanged()
                scanID = UUID()
            }
            .onReceive(NotificationCenter.default.publisher(for: AssistantModelPicker.changed)) { change in
                guard change.object as? UserDefaults === session.services.defaults,
                    change.userInfo?["provider"] as? AssistantProvider == .opencode
                else { return }
                session.openCodeChanged()
            }
            .onDisappear { session.stop() }
        }

        private var setupActions: some View {
            HStack {
                Button(assistantString("setup.open")) {
                    NotificationCenter.default.post(name: .readerShowToolSetup, object: nil)
                }
                Button(assistantString("Rescan")) { scanID = UUID() }
            }
        }

        @ViewBuilder private var destination: some View {
            Picker(
                assistantString("Assistant"),
                selection: Binding(
                    get: { session.selected },
                    set: { if let model = $0 { session.select(model) } })
            ) {
                if session.selected == nil { Text(assistantString("Choose an assistant")).tag(AssistantModel?.none) }
                ForEach(session.models, id: \.self) { Text($0.title).tag(Optional($0)) }
            }
            .fixedSize()
            .disabled(session.request != nil)
            if let provider = session.selected?.externalProvider {
                HStack {
                    MergeModelPicker(session: session, provider: provider)
                    MergeSharing(session: session).fixedSize()
                }
            }
        }

        @ViewBuilder private func result(_ answer: MergeReasoningContext.Answer) -> some View {
            Text(mergeReasoningString("interpretation")).font(.headline)
            Text(verbatim: answer.impact).textSelection(.enabled)
            Text(verbatim: answer.question).fontWeight(.medium).textSelection(.enabled)
            DisclosureGroup(assistantString("Show source")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(mergeReasoningString("proposed")).font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: answer.proposedQuote)
                    Text(mergeReasoningString("team")).font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: answer.teamQuote)
                }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let draft = answer.proposedDraft { suggestion("ifProposed", draft) }
            if let draft = answer.teamDraft { suggestion("ifTeam", draft) }
        }

        private func suggestion(_ title: String, _ text: String) -> some View {
            DisclosureGroup(mergeReasoningString(title)) {
                VStack(alignment: .leading) {
                    Text(verbatim: text).textSelection(.enabled)
                    Button(mergeReasoningString("edit")) {
                        guard session.context.isCurrent(), session.request == nil,
                            let result = session.answer, result.proposedDraft == text || result.teamDraft == text
                        else { return }
                        use(text)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// Keep a stable window anchor through consent, cancellation and retry.
    private struct MergeReasoningButton: NSViewRepresentable {
        @ObservedObject var session: MergeReasoningSession

        final class Button: NSButton {
            weak var session: MergeReasoningSession?
            @objc func pressed() {
                if session?.request == nil { session?.explain(from: self) } else { session?.stop() }
            }
        }

        func makeNSView(context: Context) -> Button {
            let button = Button()
            button.target = button
            button.action = #selector(Button.pressed)
            button.bezelStyle = .push
            button.identifier = .init("MergeReasoningAction")
            button.setAccessibilityIdentifier(button.identifier?.rawValue)
            return button
        }

        func updateNSView(_ button: Button, context: Context) {
            button.session = session
            button.isEnabled = context.environment.isEnabled
            button.title =
                session.request != nil
                ? assistantString("Stop")
                : session.retry ? pullRequestString("retry") : mergeReasoningString("explain")
            button.setAccessibilityLabel(button.title)
            button.keyEquivalent = session.request == nil ? "" : "\u{1b}"
            button.invalidateIntrinsicContentSize()
        }
    }

    private struct MergeSharing: NSViewRepresentable {
        @ObservedObject var session: MergeReasoningSession

        @MainActor final class Coordinator: NSObject {
            let button = NSButton()
            weak var session: MergeReasoningSession?
            lazy var sharing = AssistantSharingMenu(button: button)

            @objc func pressed() {
                guard let session, let permission = session.permission else { return }
                let menu = sharing.menu(
                    permission: permission, requiresApproval: false, canInspect: true, matching: false)
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 4), in: button)
            }
        }

        func makeCoordinator() -> Coordinator { Coordinator() }

        func makeNSView(context: Context) -> NSButton {
            let target = context.coordinator
            let button = target.button
            button.target = target
            button.action = #selector(Coordinator.pressed)
            button.bezelStyle = .accessoryBarAction
            button.imagePosition = .imageOnly
            target.sharing.onInspect = { [weak target] _ in
                guard let target, let session = target.session, let provider = session.selected else { return }
                AssistantPermission.showContent(
                    session.context.preview, context: provider.title + " · " + mergeReasoningString("scope"),
                    from: target.button)
            }
            return button
        }

        func updateNSView(_ button: NSButton, context: Context) {
            context.coordinator.session = session
            context.coordinator.sharing.update(
                permission: session.permission, enabled: session.request == nil && context.environment.isEnabled,
                requiresApproval: false)
        }
    }

    private struct MergeModelPicker: NSViewRepresentable {
        @ObservedObject var session: MergeReasoningSession
        let provider: AssistantProvider

        func makeNSView(context: Context) -> AssistantModelPicker { AssistantModelPicker() }

        func updateNSView(_ view: AssistantModelPicker, context: Context) {
            view.configure(provider: provider, defaults: session.services.defaults)
            view.isEnabled = session.request == nil && context.environment.isEnabled
            view.onChange = { [weak session] in session?.objectWillChange.send() }
            view.onExternalChange = view.onChange
        }
    }
#endif
