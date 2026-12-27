#if !APP_STORE
    import Foundation

    /// A scan only looks for local installations. Check is a separate explicit
    /// action, since asking an account tool for its status can access the network.
    enum SetupTool: String, CaseIterable, Sendable {
        case git, github, codex, claude

        enum Status: String, Sendable {
            case missing, unsupported, unverified, installed, signedOut, signedIn, insufficientAccess, ready,
                unavailable
        }

        var title: String {
            switch self {
            case .git: return "Git"
            case .github: return "GitHub CLI"
            case .codex: return AssistantProvider.codex.cliTitle
            case .claude: return AssistantProvider.claude.cliTitle
            }
        }

        var setupGuide: URL {
            switch self {
            case .git:
                return URL(
                    string: "https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/")!
            case .github: return URL(string: "https://cli.github.com/")!
            case .codex: return AssistantProvider.codex.setupGuide
            case .claude: return AssistantProvider.claude.setupGuide
            }
        }

        var signInGuide: URL? {
            switch self {
            case .git: return nil
            case .github: return URL(string: "https://cli.github.com/manual/gh_auth_login")
            case .codex: return URL(string: "https://developers.openai.com/codex/auth/")
            case .claude: return URL(string: "https://code.claude.com/docs/en/quickstart")
            }
        }

        private func location() -> ToolLocation {
            switch self {
            case .git: return .git(rescan: true)
            case .github: return .github()
            case .codex: return AssistantInstallation.location(of: .codex)
            case .claude: return AssistantInstallation.location(of: .claude)
            }
        }

        struct Report: Equatable, Sendable {
            let status: Status
            let source: AssistantInstallation.Source?
            private let executable: URL?

            init(_ status: Status, source: AssistantInstallation.Source? = nil, executable: URL? = nil) {
                self.status = status
                self.source = source
                self.executable = executable
            }

            // Two native programs can both be labelled “Installed separately”.
            // Keep the resolved location in memory to distinguish their checks.
            var installation: Report {
                Report(.installed, source: source, executable: executable)
            }
        }

        private func report(_ location: ToolLocation, checked: Status? = nil) -> Report {
            let status = checked ?? location.status
            let file: URL?
            if case .installed(let url) = location { file = url } else { file = nil }
            let source = AssistantProvider(rawValue: rawValue).flatMap {
                AssistantInstallation.source(of: $0, executable: file)
            }
            return Report(status, source: source, executable: file)
        }

        static func scan() async -> [Self: Report] {
            var results = [Self: Report]()
            for tool in allCases {
                guard !Task.isCancelled else { break }
                results[tool] = tool.report(tool.location())
            }
            return results
        }

        func check() async -> Report {
            guard !Task.isCancelled else { return Report(.unavailable) }
            let target = location()
            return report(target, checked: inspect(target, run: Self.run))
        }

        /// Repository permissions and billing can only be evaluated for the
        /// requested operation. Login alone must not be reported as readiness.
        func inspect(_ location: ToolLocation, run: (URL, [String]) throws -> (Int32, Data)) -> Status {
            guard case .installed(let file) = location else { return location.status }
            do {
                try Task.checkCancellation()
                let arguments: [String]
                switch self {
                case .git: arguments = ["--version"]
                case .github:
                    // A refresh rotates the credential and must not be interrupted.
                    // Older gh versions must reject the flag rather than refresh.
                    arguments = ["auth", "status", "--hostname", "github.com", "--active", "--no-refresh"]
                case .codex: arguments = ["login", "status"]
                case .claude: arguments = ["--safe-mode", "auth", "status"]
                }
                let (code, output) = try run(file, arguments)
                try Task.checkCancellation()
                return classify(code, output)
            } catch { return .unavailable }
        }

        private static func run(_ file: URL, _ arguments: [String]) throws -> (Int32, Data) {
            let process = Process()
            process.executableURL = file
            process.currentDirectoryURL = URL(fileURLWithPath: "/")
            // Claude Code looks up its Keychain sign-in by login name.
            process.environment = [
                "HOME": NSHomeDirectory(), "USER": NSUserName(), "PATH": "/usr/bin:/bin", "LC_ALL": "C",
                "NO_COLOR": "1",
                "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "DISABLE_AUTOUPDATER": "1",
                "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            ]
            process.arguments = arguments
            let runner = GitInspection(timeout: .seconds(8), outputLimit: 32 * 1024)
            let data = try runner.runBounded(process, includeDiagnostics: true)
            return (process.terminationStatus, data)
        }

        private func classify(_ code: Int32, _ data: Data) -> Status {
            let text = String(decoding: data, as: UTF8.self).lowercased()
            struct ClaudeStatus: Decodable { let loggedIn: Bool }
            if self == .claude, let status = try? JSONDecoder().decode(ClaudeStatus.self, from: data) {
                switch (code, status.loggedIn) {
                case (0, true): return .signedIn
                case (1, false): return .signedOut
                default: return .unavailable
                }
            }
            if code == 0 {
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .unavailable }
                if self == .claude { return .unavailable }
                if self == .github {
                    if text.contains("missing required token scopes") { return .insufficientAccess }
                    return text.contains("logged in to github.com") ? .signedIn : .unavailable
                }
                if self == .codex {
                    return text.split(whereSeparator: \.isNewline).contains(where: { $0.hasPrefix("logged in") })
                        ? .signedIn : .unavailable
                }
                // Transport requires rev-parse --path-format (Git 2.31).
                let fields = text.split(separator: " ")
                guard fields.count >= 3, fields[0] == "git", fields[1] == "version" else { return .unavailable }
                let version = fields[2].split(separator: ".")
                guard version.count >= 2, let major = Int(version[0]), let minor = Int(version[1]) else {
                    return .unavailable
                }
                return (major, minor) >= (2, 31) ? .ready : .unsupported
            }
            switch AssistantRunner.Failure.classify(output: Data(), diagnostics: data) {
            case .unsupportedCLI: return .unsupported
            case .permissionDenied: return .insufficientAccess
            case .network: return .unavailable
            case .signIn: return self == .git ? .unavailable : .signedOut
            default: break
            }
            if text.contains("403 forbidden") || text.contains("insufficient permissions") {
                return .insufficientAccess
            }
            if self == .github,
                text.contains("token is invalid") || text.contains("has expired")
                    || text.contains("http 401") || text.contains("bad credentials")
            {
                return .signedOut
            }
            return .unavailable
        }
    }

    extension ToolLocation {
        var status: SetupTool.Status {
            switch self {
            case .missing: return .missing
            case .unsupported: return .unsupported
            case .unverified: return .unverified
            case .installed: return .installed
            }
        }
    }
#endif
