import Foundation

enum AssistantProvider: String, CaseIterable, Sendable {
    case claude, codex
    #if !APP_STORE
        case opencode
    #endif

    static let commandLine: [Self] = [.claude, .codex]

    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        #if !APP_STORE
            case .opencode: return "OpenCode Console"
        #endif
        }
    }

    #if !APP_STORE
        var cliTitle: String { title + " CLI" }

        var setupGuide: URL {
            switch self {
            case .claude: return URL(string: "https://code.claude.com/docs/en/quickstart")!
            case .codex: return URL(string: "https://developers.openai.com/codex/cli/")!
            case .opencode: return URL(string: "https://opencode.ai/docs/console/models/")!
            }
        }
    #endif
}

struct AssistantInstallation: Equatable, Sendable {
    let provider: AssistantProvider
    let executable: URL?
    #if !APP_STORE
        var options = AssistantModelOptions()
        var sessionID: UUID?
    #endif

    enum Failure: Error { case untrusted }

    /// Settings and Chat check the same local resources. Neither starts a tool or checks credentials.
    @concurrent
    static func scan(
        availability: @Sendable () -> AppleAssistant.Availability = { AppleAssistant.availability() },
        installations: @Sendable () -> [Self] = { discover() }
    ) async -> (AppleAssistant.Availability, [Self]) {
        guard !Task.isCancelled else { return (.unavailable, []) }
        let local = availability()
        return (local, Task.isCancelled ? [] : installations())
    }

    static func discover() -> [AssistantInstallation] {
        #if APP_STORE
            return []
        #else
            var found = AssistantProvider.commandLine.compactMap { provider -> Self? in
                guard !Task.isCancelled, case .installed(let url) = location(of: provider) else { return nil }
                return AssistantInstallation(provider: provider, executable: url)
            }
            if !Task.isCancelled, let connection = OpenCodeSession.shared.installation { found.append(connection) }
            return found
        #endif
    }

    /// Check again immediately before launch. A package manager may have replaced
    /// the executable since the user opened the assistant panel.
    func verify() throws {
        #if APP_STORE
            throw Failure.untrusted
        #else
            guard let executable, executable.isFileURL,
                executable.resolvingSymlinksInPath().path == executable.path,
                ToolLocation.isNativeExecutable(executable)
            else { throw Failure.untrusted }

            let identifier: String
            let team: String
            switch provider {
            case .claude: (identifier, team) = ("com.anthropic.claude-code", "Q6L2SF6YDW")
            case .codex: (identifier, team) = ("codex", "2DC432GLL2")
            case .opencode: throw Failure.untrusted
            }
            // Require both the vendor's Developer ID Application certificate and
            // the CLI's actual signing identifier, not the desktop bundle ID.
            let identity = """
                anchor apple generic and identifier "\(identifier)"
                and certificate 1[field.1.2.840.113635.100.6.2.6] exists
                and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
                and certificate leaf[subject.OU] = "\(team)"
                """
            guard ToolLocation.validSignature(executable, requirement: identity) else { throw Failure.untrusted }
        #endif
    }
}

#if !APP_STORE
    extension AssistantInstallation {
        enum Source: Equatable, Sendable {
            case standalone
            case bundled(String)
            case desktopOnly

            var label: String {
                switch self {
                case .standalone: return localized("standalone", table: "Settings")
                case .bundled(let name): return String(format: localized("bundled", table: "Settings"), name)
                case .desktopOnly: return localized("desktopOnly", table: "Settings")
                }
            }
        }

        private static var applicationFolders: [URL] {
            [
                URL(fileURLWithPath: "/Applications"),
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
            ]
        }

        /// Describe the resolved payload, never infer an installation from a running app.
        static func source(
            of provider: AssistantProvider, executable: URL?, applications: [URL]? = nil
        ) -> Source? {
            guard provider != .opencode else { return nil }
            let folders = applications ?? applicationFolders
            for folder in folders {
                for app in desktopApps(provider) {
                    let bundle = folder.appendingPathComponent(app)
                    if let executable {
                        if executable.path.hasPrefix(bundle.appendingPathComponent("Contents/Resources").path + "/") {
                            return .bundled(bundle.deletingPathExtension().lastPathComponent)
                        }
                    } else if (try? bundle.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        return .desktopOnly
                    }
                }
            }
            return executable == nil ? nil : .standalone
        }

        /// Resolve native payloads directly. Never source shell profiles, consult
        /// PATH, evaluate a package manifest or run an installer to detect a CLI.
        static func location(
            of provider: AssistantProvider, home: URL = FileManager.default.homeDirectoryForCurrentUser,
            prefixes: [URL] = ToolLocation.prefixes, applications: [URL]? = nil,
            authenticate: (AssistantInstallation) throws -> Void = { try $0.verify() }
        ) -> ToolLocation {
            guard provider != .opencode else { return .missing }
            let apps =
                applications ?? [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
            let fixed = [home.appendingPathComponent(".local")] + prefixes
            let node = fixed + nodePrefixes(home: home)
            let candidates =
                fixed.flatMap { nativeCandidates(prefix: $0, provider: provider) }
                + node.flatMap { npmCandidates(prefix: $0, provider: provider) }
                + apps.flatMap { desktopCandidates(applications: $0, provider: provider) }
            return ToolLocation.resolve(candidates) { file in
                do {
                    try authenticate(AssistantInstallation(provider: provider, executable: file))
                    return true
                } catch { return false }
            }
        }

        private static func nodePrefixes(home: URL) -> [URL] {
            func versions(in directory: URL) -> [URL] {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
                return names.filter { $0.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil }
                    .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                    .map { directory.appendingPathComponent($0) }
            }
            var paths = [home.appendingPathComponent(".npm-global"), home.appendingPathComponent(".npm-packages")]
            for location in ["Library/Application Support/fnm", ".local/share/fnm", ".fnm"] {
                let root = home.appendingPathComponent(location)
                paths.append(root.appendingPathComponent("aliases/default"))
                paths += versions(in: root.appendingPathComponent("node-versions")).map {
                    $0.appendingPathComponent("installation")
                }
            }
            return paths + versions(in: home.appendingPathComponent(".nvm/versions/node"))
        }

        private static let codexApp = "CodexCLI.app/Contents/MacOS/codex"

        private static func nativeCandidates(prefix: URL, provider: AssistantProvider) -> [URL] {
            let entry = prefix.appendingPathComponent("bin/" + provider.rawValue)
            guard provider == .codex, FileManager.default.isExecutableFile(atPath: entry.path) else {
                return [entry]
            }
            // Homebrew links bin/codex to a wrapper in the versioned cask.
            // Find its sibling CLI bundle without evaluating the wrapper.
            let bin = entry.resolvingSymlinksInPath().deletingLastPathComponent()
            guard bin.lastPathComponent == "bin" else { return [entry] }
            return [entry, bin.deletingLastPathComponent().appendingPathComponent(codexApp)]
        }

        private static func npmCandidates(prefix: URL, provider: AssistantProvider) -> [URL] {
            #if arch(arm64)
                let arch = "arm64"
                let target = "aarch64-apple-darwin"
            #else
                let arch = "x64"
                let target = "x86_64-apple-darwin"
            #endif
            let modules = prefix.appendingPathComponent("lib/node_modules")
            let package = provider == .codex ? "@openai/codex" : "@anthropic-ai/claude-code"
            let native = package + "-darwin-" + arch
            // npm can nest the platform package, hoist it or bundle vendor/ directly.
            let roots = [package + "/node_modules/" + native, native, package]
            return roots.flatMap { path -> [URL] in
                let root = modules.appendingPathComponent(path)
                if provider == .claude { return [root.appendingPathComponent("claude")] }
                let vendor = root.appendingPathComponent("vendor/" + target)
                return [codexApp, "bin/codex", "codex/codex"].map { vendor.appendingPathComponent($0) }
            }
        }

        private static func desktopApps(_ provider: AssistantProvider) -> [String] {
            provider == .claude ? ["Claude.app"] : ["Codex.app", "ChatGPT.app"]
        }

        private static func desktopCandidates(applications: URL, provider: AssistantProvider) -> [URL] {
            desktopApps(provider).flatMap { app in
                let resources = applications.appendingPathComponent(app + "/Contents/Resources")
                if provider == .claude { return [resources.appendingPathComponent("claude")] }
                return ["codex-cli/" + codexApp, "codex"].map { resources.appendingPathComponent($0) }
            }
        }
    }
#endif
