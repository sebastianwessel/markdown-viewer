#if !APP_STORE
    import SwiftUI

    @MainActor
    final class ToolSetup: ObservableObject {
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
            states = [:]
            scanning = true
            work = Task { [weak self, scan] in
                guard !Task.isCancelled else { return }
                let result = await scan()
                guard !Task.isCancelled else { return }
                self?.states = result
                self?.scanning = false
                self?.work = nil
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
                self?.states[tool] = result
                self?.checking = nil
                self?.work = nil
            }
        }

        func cancel() {
            work?.cancel()
            work = nil
            checking = nil
            scanning = false
        }
    }

    private func setupString(_ key: String) -> String { localized(key, table: "Settings") }

    extension SetupTool.Status {
        var allowsCheck: Bool {
            switch self {
            case .missing, .unsupported, .unverified: return false
            default: return true
            }
        }

        fileprivate var symbol: String {
            switch self {
            case .ready, .signedIn: return "checkmark.circle.fill"
            case .installed: return "checkmark.circle"
            case .missing: return "arrow.down.circle"
            case .signedOut: return "person.crop.circle.badge.questionmark"
            case .unavailable: return "questionmark.circle"
            case .insufficientAccess, .unverified, .unsupported: return "exclamationmark.triangle"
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
                HStack {
                    Text(setupString("historyTools"))
                    Spacer()
                    if model.scanning {
                        ProgressView().controlSize(.small).accessibilityLabel(setupString("checking"))
                    }
                    Button(assistantString("Rescan"), action: model.rescan)
                        .disabled(model.scanning || model.checking != nil)
                        .help(setupString("optionalHelp"))
                }
            }

            Section {
                row(.codex)
                row(.claude)
            } header: {
                Text(setupString("external"))
            } footer: {
                if model.states.values.contains(where: { $0.source == .desktopOnly }) {
                    Text(setupString("cliHelp"))
                }
                Text(setupString("accountHelp"))
            }
        }

        private func row(_ tool: SetupTool) -> some View {
            let checking = model.checking == tool
            let report = model.states[tool]
            let status = report?.status
            let detail = report?.source?.label ?? setupString("purpose." + tool.rawValue)
            return HStack(alignment: .top, spacing: 10) {
                Image(systemName: status?.symbol ?? "circle.dotted")
                    .foregroundStyle(status == .ready || status == .signedIn ? Color.green : Color.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(tool.title).fontWeight(.medium)
                        Text("· " + detail).foregroundStyle(.secondary)
                    }
                    if let status {
                        Text(setupString(checking ? "checking" : "state." + status.rawValue))
                            .font(.callout).foregroundStyle(.secondary)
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
                    .help(tool == .git ? setupString("checkGit") : setupString("accountHelp"))
                    .disabled(model.checking != nil && !checking)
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
                return tool.signInGuide.map { (setupString("loginHelp"), $0) }
            }
        }
    }
#endif
