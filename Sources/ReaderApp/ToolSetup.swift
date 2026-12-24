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
        @Published private(set) var scanning = false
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
            scanning = true
            work = Task { [weak self, scan] in
                guard !Task.isCancelled else { return }
                let result = await scan()
                guard !Task.isCancelled else { return }
                guard let self else { return }
                // A local discovery is never an account check. Keep a dated
                // result only while the matching installation is still present.
                self.lastChecks = self.lastChecks.filter { tool, check in
                    result[tool]?.status == .installed && result[tool]?.source == check.report.source
                }
                self.states = result
                self.scanning = false
                self.work = nil
            }
        }

        func check(_ tool: SetupTool) {
            guard work == nil, states[tool]?.status.allowsCheck == true else { return }
            states[tool] = SetupTool.Report(.installed, source: states[tool]?.source)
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
            scanning = false
        }
    }

    private func setupString(_ key: String) -> String { localized(key, table: "Settings") }

    struct LastToolCheck: View {
        @ObservedObject var model: ToolSetup
        let tool: SetupTool

        var body: some View {
            if let check = model.lastChecks[tool] {
                let date = check.at.formatted(date: .abbreviated, time: .shortened)
                let text =
                    assistantDecisionString("checkedAt", date) + " · " + tool.explanation(for: check.report.status)
                Text(verbatim: text)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(tool.title + " · " + text)
            }
        }
    }

    extension SetupTool {
        func explanation(for status: Status) -> String {
            if self == .git, status == .unavailable { return setupString("gitUnavailable") }
            return setupString("state." + status.rawValue)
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
            case .installed: return "checkmark.circle"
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

    struct ToolSetupPane: View {
        @ObservedObject var model: ToolSetup

        var body: some View {
            Section {
                row(.git)
                row(.github)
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
                        .accessibilityIdentifier("rescanTools")
                        .help(model.scanning ? setupString("cancelCheck") : setupString("optionalHelp"))
                    }
                    Text(model.states.isEmpty ? setupString("optionalHelp") : setupString("accountHelp"))
                        .font(.callout).fontWeight(.regular).foregroundStyle(.secondary)
                        .textCase(nil).fixedSize(horizontal: false, vertical: true)
                }
            }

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

        private func row(_ tool: SetupTool) -> some View {
            let checking = model.checking == tool
            let report = model.states[tool]
            let status = checking ? report?.status : (model.lastChecks[tool]?.report.status ?? report?.status)
            let detail = report?.source?.label ?? setupString("purpose." + tool.rawValue)
            return HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: status?.symbol ?? "circle.dotted")
                    .foregroundStyle(status?.tint ?? .secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(tool.title).fontWeight(.medium)
                        Text("· " + detail).foregroundStyle(.secondary)
                    }
                    if let status {
                        if checking {
                            ProgressView(setupString("checking")).controlSize(.small).progressViewStyle(.circular)
                        } else if model.lastChecks[tool] != nil {
                            LastToolCheck(model: model, tool: tool)
                        } else {
                            let explanation = tool.explanation(for: status)
                            Text(explanation)
                                .font(.callout).foregroundStyle(.secondary)
                                .accessibilityLabel(tool.title + " · " + explanation)
                        }
                        if let link = guide(tool, status: status), !checking {
                            Link(link.0, destination: link.1)
                                .accessibilityLabel(tool.title + " · " + link.0)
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
                    .accessibilityLabel(tool.title + " · " + title)
                    .accessibilityIdentifier("check." + tool.rawValue)
                    .help(checking || tool == .git ? title : setupString("accountHelp"))
                    .disabled(model.scanning || (model.checking != nil && !checking))
                    .fixedSize()
                }
            }
        }

        private func guide(_ tool: SetupTool, status: SetupTool.Status) -> (String, URL)? {
            switch status {
            case .ready, .signedIn, .installed: return nil
            case .missing, .unsupported, .unverified:
                return (setupString("installHelp"), tool.setupGuide)
            default:
                if tool == .git { return (setupString("installHelp"), tool.setupGuide) }
                return tool.signInGuide.map { (setupString("loginHelp"), $0) }
            }
        }
    }
#endif
