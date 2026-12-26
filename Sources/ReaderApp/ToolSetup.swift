#if !APP_STORE
    import ReaderRendering
    import SwiftUI

    @MainActor
    final class ToolSetup: ObservableObject {
        struct Check {
            let report: SetupTool.Report
            let at: Date
        }
        @Published private(set) var lastChecks: [SetupTool: Check] = [:]
        @Published var returnToAssistant: (() -> Void)?
        @Published private(set) var states: [SetupTool: SetupTool.Report] = [:]
        private enum Discovery { case idle, scanning, stopped }
        @Published private var discovery = Discovery.idle
        var scanning: Bool { discovery == .scanning }
        var scanStopped: Bool { discovery == .stopped }
        @Published private(set) var checking: SetupTool?
        private var work: Task<Void, Never>?
        private let scan: () async -> [SetupTool: SetupTool.Report]
        private let probe: (SetupTool) async -> SetupTool.Report

        init(
            scan: @escaping () async -> [SetupTool: SetupTool.Report] = { await SetupTool.scan() },
            probe: @escaping (SetupTool) async -> SetupTool.Report = { await $0.check() }
        ) {
            self.scan = scan
            self.probe = probe
        }

        func rescan() {
            cancel()
            // Replace the visible snapshot only after discovery completes.
            // Cancellation should leave a usable pane with its dated results.
            discovery = .scanning
            work = Task { [weak self, scan] in
                guard !Task.isCancelled else { return }
                let result = await scan()
                guard !Task.isCancelled else { return }
                guard let self else { return }
                // A local discovery is never an account check. Keep a dated
                // result only while the matching installation is still present.
                self.lastChecks = self.lastChecks.filter { tool, check in
                    result[tool] == check.report.installation
                }
                self.states = result
                self.discovery = .idle
                self.work = nil
            }
        }

        /// Assistant discovers installations without probing accounts. A dated
        /// login for a removed or replaced CLI must disappear in both panes.
        func reconcile(_ provider: AssistantProvider, installation: SetupTool.Report?) {
            guard let tool = SetupTool(rawValue: provider.rawValue), let previous = states[tool],
                previous.status.allowsCheck, previous.installation != installation
            else { return }
            lastChecks[tool] = nil
            states[tool] = installation
        }

        func check(_ tool: SetupTool) {
            guard work == nil, let current = states[tool], current.status.allowsCheck else { return }
            discovery = .idle
            states[tool] = current.installation
            checking = tool
            work = Task { [weak self, probe] in
                guard !Task.isCancelled else { return }
                let result = await probe(tool)
                guard !Task.isCancelled else { return }
                self?.lastChecks[tool] = result.status.allowsCheck ? Check(report: result, at: Date()) : nil
                self?.states[tool] = result
                self?.checking = nil
                self?.work = nil
            }
        }

        func cancel() {
            guard let work else { return }
            work.cancel()
            self.work = nil
            checking = nil
            if scanning { discovery = .stopped }
        }
    }

    private func setupString(_ key: String) -> String { localized(key, table: "Settings") }

    struct LastToolCheck: View {
        @ObservedObject var model: ToolSetup
        let tool: SetupTool

        var body: some View {
            if let check = model.lastChecks[tool] {
                let result = tool.explanation(for: check.report.status)
                let date = assistantDecisionString(
                    "checkedAt", check.at.formatted(date: .abbreviated, time: .shortened))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: result).font(.callout)
                    Text(verbatim: date).font(.caption)
                }
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(tool.title + " · " + result + " · " + date)
            }
        }
    }

    extension SetupTool {
        func explanation(for status: Status) -> String {
            if self == .git, status == .unavailable { return setupString("gitUnavailable") }
            return setupString("state." + status.rawValue)
        }

        func recoveryGuide(for status: Status) -> (title: String, url: URL)? {
            switch status {
            case .ready, .signedIn, .installed: return nil
            case .missing, .unsupported, .unverified:
                return (setupString("installHelp"), setupGuide)
            case .unavailable:
                // A failed network check does not imply the user needs to sign in.
                return self == .git ? (setupString("installHelp"), setupGuide) : nil
            case .signedOut, .insufficientAccess:
                return signInGuide.map { (setupString("loginHelp"), $0) }
            }
        }
    }

    extension SetupTool.Status {
        var allowsCheck: Bool {
            switch self {
            case .missing, .unsupported, .unverified: return false
            default: return true
            }
        }

        var symbol: String {
            switch self {
            case .ready, .signedIn: return "checkmark.circle.fill"
            case .installed: return "shippingbox"
            case .missing: return "arrow.down.circle"
            case .signedOut: return "person.crop.circle.badge.questionmark"
            case .unavailable: return "questionmark.circle"
            case .insufficientAccess, .unverified, .unsupported: return "exclamationmark.triangle"
            }
        }

        fileprivate var tint: Color {
            switch self {
            case .signedIn, .ready: .green
            case .insufficientAccess, .unverified, .unsupported: .orange
            case .installed, .signedOut, .unavailable, .missing: .secondary
            }
        }
    }

    /// Use the same status cues for the installation and its dated account
    /// check in both panes. The adjoining text carries the spoken meaning.
    struct ToolStatusIcon: View {
        let status: SetupTool.Status?
        var checking = false

        var body: some View {
            Group {
                if checking {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: status?.symbol ?? "circle.dotted")
                        .foregroundStyle(status?.tint ?? .secondary)
                }
            }
            .frame(width: 18)
            .accessibilityHidden(true)
        }
    }

    struct ToolSetupPane: View {
        @ObservedObject var model: ToolSetup

        var body: some View {
            let stoppedBeforeResults = model.scanStopped && model.states.isEmpty
            Section {
                if model.scanStopped {
                    Label(flowString("stopped"), systemImage: "pause.circle")
                        .foregroundStyle(.secondary)
                }
                if !stoppedBeforeResults {
                    row(.git)
                    row(.github)
                }
            } header: {
                VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                    SettingsSectionHeader(title: setupString("historyTools")) {
                        if let resume = model.returnToAssistant {
                            Button(assistantDecisionString("return"), systemImage: "chevron.backward", action: resume)
                                .accessibilityIdentifier("returnToAssistant")
                        }
                        if model.scanning {
                            ProgressView().controlSize(.small).accessibilityLabel(setupString("checking"))
                        }
                        Button(
                            model.scanning ? setupString("cancelCheck") : assistantString("Rescan"),
                            systemImage: model.scanning ? "xmark" : "arrow.clockwise"
                        ) {
                            if model.scanning { model.cancel() } else { model.rescan() }
                        }
                        .disabled(model.checking != nil)
                        .keyboardShortcut(model.scanning ? .cancelAction : nil)
                        .accessibilityIdentifier("rescanTools")
                        .help(model.scanning ? setupString("cancelCheck") : setupString("optionalHelp"))
                    }
                    Text(model.states.isEmpty ? setupString("optionalHelp") : setupString("accountHelp"))
                        .font(.callout).fontWeight(.regular).foregroundStyle(.secondary)
                        .textCase(nil).fixedSize(horizontal: false, vertical: true)
                }
            }

            if !stoppedBeforeResults {
                Section {
                    ForEach(AssistantProvider.allCases, id: \.self) { provider in
                        if let tool = SetupTool(rawValue: provider.rawValue) { row(tool) }
                    }
                } header: {
                    Text(setupString("external"))
                } footer: {
                    if model.states.values.contains(where: { $0.source == .desktopOnly }) {
                        Text(setupString("cliHelp"))
                    }
                }
            }
        }

        private func row(_ tool: SetupTool) -> some View {
            let checking = model.checking == tool
            let report = model.states[tool]
            let status = checking ? report?.status : (model.lastChecks[tool]?.report.status ?? report?.status)
            let detail = report?.source?.label ?? setupString("purpose." + tool.rawValue)
            return HStack(spacing: 10) {
                ToolStatusIcon(status: status, checking: checking)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(tool.title).fontWeight(.medium)
                        Text(verbatim: "·").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(detail).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    if let status {
                        if checking {
                            Text(setupString("checking")).font(.callout).foregroundStyle(.secondary)
                                .accessibilityLabel(tool.title + " · " + setupString("checking"))
                        } else if model.lastChecks[tool] != nil {
                            LastToolCheck(model: model, tool: tool)
                        } else {
                            let explanation = tool.explanation(for: status)
                            Text(explanation)
                                .font(.callout).foregroundStyle(.secondary)
                                .accessibilityLabel(tool.title + " · " + explanation)
                        }
                        if status.allowsCheck, !checking, let link = tool.recoveryGuide(for: status) {
                            helpLink(link, for: tool)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let status, status.allowsCheck {
                    let title = setupString(checking ? "cancelCheck" : tool == .git ? "checkGit" : "checkLogin")
                    Button(title) {
                        if checking { model.cancel() } else { model.check(tool) }
                    }
                    .keyboardShortcut(checking ? .cancelAction : nil)
                    .accessibilityLabel(tool.title + " · " + title)
                    .accessibilityIdentifier("check." + tool.rawValue)
                    .help(checking || tool == .git ? title : setupString("accountHelp"))
                    .disabled(model.scanning || (model.checking != nil && !checking))
                    .fixedSize()
                } else if let status, let link = tool.recoveryGuide(for: status) {
                    helpLink(link, for: tool)
                        .buttonStyle(.bordered)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        private func helpLink(_ link: (title: String, url: URL), for tool: SetupTool) -> some View {
            Link(destination: link.url) {
                Label(link.title, systemImage: "arrow.up.forward")
            }
            .accessibilityLabel(tool.title + " · " + link.title)
        }
    }
#endif
