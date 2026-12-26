#if !APP_STORE
    import SwiftUI

    /// A failed prerequisite should never replace the reader's document or start a sign-in.
    struct PullRequestGuide: View {
        enum Result: Equatable {
            case choose
            case open(URL)
            case help(Issue)
        }

        enum Issue: String, CaseIterable {
            case git, github, folder, origin, login, access, offline, limit

            init?(_ error: GitHubReviewError) {
                switch error {
                case .missingGit: self = .git
                case .missingCLI: self = .github
                case .noOrigin, .unsupportedOrigin: self = .origin
                case .signIn: self = .login
                case .insufficientAccess, .notFound: self = .access
                case .offline: self = .offline
                case .rateLimited: self = .limit
                default: return nil
                }
            }

            var chooseFolder: Bool { self == .folder || self == .origin }
            var tools: Bool { [.git, .github, .login, .access].contains(self) }
            var symbol: String {
                switch self {
                case .git, .github: "wrench.and.screwdriver"
                case .origin, .folder: "folder"
                case .login, .access: "person.crop.circle.badge.checkmark"
                case .offline: "wifi.slash"
                case .limit: "clock"
                }
            }

            var help: URL? {
                switch self {
                case .git: SetupTool.git.setupGuide
                case .github: SetupTool.github.setupGuide
                case .login, .access: SetupTool.github.signInGuide
                case .folder, .origin:
                    URL(
                        string:
                            "https://docs.github.com/en/repositories/creating-and-managing-repositories/cloning-a-repository"
                    )
                case .offline, .limit: URL(string: "https://www.githubstatus.com/")
                }
            }

            func text(_ field: String) -> String {
                localized(rawValue + "." + field, table: "PullRequestGuide")
            }
        }

        nonisolated private static func readOrigin(_ root: URL) async throws -> String {
            let client = GitHubReviewClient(root: root)
            return try await client.origin()
        }

        @concurrent
        static func prepare(
            folder: URL?, git: @Sendable () -> ToolLocation = { .git(rescan: true) },
            github: @Sendable () -> ToolLocation = { .github() },
            origin: @Sendable (URL) async throws -> String = { try await readOrigin($0) }
        ) async -> Result {
            guard case .installed = git() else { return .help(.git) }
            guard !Task.isCancelled, case .installed = github() else { return .help(.github) }
            guard let folder else { return .choose }
            guard let root = ReaderLaunchWorkspace.repositoryRoot(for: folder) else { return .help(.folder) }
            do {
                _ = try await origin(root)
                return .open(root)
            } catch {
                return .help((error as? GitHubReviewError).flatMap(Issue.init) ?? .origin)
            }
        }

        static func present(_ issue: Issue, on window: NSWindow, proceed: @escaping () -> Void) {
            guard window.attachedSheet == nil else { return }
            let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
            panel.title = PullRequestWorkspace.Action.open.title
            panel.isReleasedWhenClosed = false
            let guide = Self(issue: issue, compact: window.frame.width < 630) { [weak panel] response in
                guard let panel else { return }
                panel.sheetParent?.endSheet(panel, returnCode: response)
            }
            let host = NSHostingView(rootView: guide)
            panel.contentView = host
            panel.setContentSize(host.fittingSize)
            window.beginSheet(panel) { response in
                if response == .OK { DispatchQueue.main.async { proceed() } }
            }
        }

        let issue: Issue
        let compact: Bool
        let finish: (NSApplication.ModalResponse) -> Void

        var body: some View {
            let layout =
                compact
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 22))
            VStack(alignment: .leading, spacing: 24) {
                layout {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: issue.symbol).font(.system(size: 30, weight: .medium))
                            .foregroundStyle(.tint).accessibilityHidden(true)
                        Text(issue.text("title")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text(issue.text("reason")).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    .frame(maxWidth: compact ? .infinity : 212, alignment: .leading)
                    .accessibilityElement(children: .contain)
                    .accessibilitySortPriority(2)
                    if !compact { Divider() }
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(1...2, id: \.self) { step in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Image(systemName: "\(step).circle.fill").font(.title3).foregroundStyle(.tint)
                                    .accessibilityLabel(String(step))
                                Text(issue.text("step\(step)")).textSelection(.enabled)
                            }.accessibilityElement(children: .combine)
                        }
                        if let url = issue.help {
                            Link(destination: url) {
                                Label(issue.text("link"), systemImage: "arrow.up.forward")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .contain)
                    .accessibilitySortPriority(1)
                }.fixedSize(horizontal: false, vertical: true)
                HStack {
                    if issue.tools {
                        Button(localized("tools", table: "Settings") + "…", systemImage: "gearshape") {
                            NotificationCenter.default.post(name: .readerShowToolSetup, object: nil)
                        }
                    }
                    Spacer()
                    Button(reviewString("Cancel")) { finish(.cancel) }.keyboardShortcut(.cancelAction)
                    Button(
                        issue.chooseFolder
                            ? localized("chooseRepository", table: "WorkspaceLaunch")
                            : pullRequestString("retry")
                    ) { finish(.OK) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: compact ? 390 : 608)
        }
    }
#endif
