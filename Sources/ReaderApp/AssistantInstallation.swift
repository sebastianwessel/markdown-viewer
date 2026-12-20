import Foundation

#if !APP_STORE
    import MachO
    import Security
#endif

enum AssistantProvider: String, CaseIterable, Sendable {
    case claude, codex

    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        }
    }

    #if !APP_STORE
        var setupGuide: URL {
            switch self {
            case .claude: return URL(string: "https://code.claude.com/docs/en/quickstart")!
            case .codex: return URL(string: "https://developers.openai.com/codex/cli/")!
            }
        }
    #endif
}

struct AssistantInstallation: Equatable, Sendable {
    let provider: AssistantProvider
    let executable: URL

    enum Failure: Error { case untrusted }

    /// Settings and Chat check the same local resources. Neither starts a tool or checks credentials.
    static func scan(
        availability: @escaping @Sendable () -> AppleAssistant.Availability = { AppleAssistant.availability() },
        installations: @escaping @Sendable () -> [Self] = { discover() }
    ) async -> (AppleAssistant.Availability, [Self]) {
        let scan = Task.detached(priority: .userInitiated) { (availability(), installations()) }
        return await withTaskCancellationHandler(operation: { await scan.value }, onCancel: { scan.cancel() })
    }

    static func discover() -> [AssistantInstallation] {
        #if APP_STORE
            return []
        #else
            let home = FileManager.default.homeDirectoryForCurrentUser
            return discover(
                home: home,
                prefixes: [URL(fileURLWithPath: "/opt/homebrew"), URL(fileURLWithPath: "/usr/local")],
                applications: [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")],
                authenticate: { try $0.verify() })
        #endif
    }

    /// Check again immediately before launch. A package manager may have replaced
    /// the executable since the user opened the assistant panel.
    func verify() throws {
        #if APP_STORE
            throw Failure.untrusted
        #else
            guard executable.isFileURL,
                executable.resolvingSymlinksInPath().path == executable.path,
                Self.isExecutableFile(executable)
            else { throw Failure.untrusted }

            let identifier: String
            let team: String
            switch provider {
            case .claude: (identifier, team) = ("com.anthropic.claude-code", "Q6L2SF6YDW")
            case .codex: (identifier, team) = ("codex", "2DC432GLL2")
            }
            // Require both the vendor's Developer ID Application certificate and
            // the CLI's actual signing identifier, not the desktop bundle ID.
            let identity = """
                anchor apple generic and identifier "\(identifier)"
                and certificate 1[field.1.2.840.113635.100.6.2.6] exists
                and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
                and certificate leaf[subject.OU] = "\(team)"
                """
            var code: SecStaticCode?
            var requirement: SecRequirement?
            let checks = SecCSFlags(
                rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate
            ).union(.noNetworkAccess)
            guard SecStaticCodeCreateWithPath(executable as CFURL, [], &code) == errSecSuccess, let code,
                SecRequirementCreateWithString(identity as CFString, [], &requirement) == errSecSuccess,
                let requirement, SecStaticCodeCheckValidity(code, checks, requirement) == errSecSuccess
            else { throw Failure.untrusted }
        #endif
    }
}

#if !APP_STORE
    extension AssistantInstallation {
        private static func isExecutableFile(_ url: URL) -> Bool {
            guard FileManager.default.isExecutableFile(atPath: url.path),
                (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                let handle = try? FileHandle(forReadingFrom: url)
            else { return false }
            defer { try? handle.close() }
            // Package managers also provide executable JavaScript and shell wrappers.
            // Never consider a wrapper the native program, even if it is signed.
            guard let header = try? handle.read(upToCount: 4), header.count == 4 else { return false }
            let magic = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            return [MH_MAGIC_64, MH_CIGAM_64, FAT_MAGIC, FAT_CIGAM, FAT_MAGIC_64, FAT_CIGAM_64].contains(magic)
        }

        /// Resolve native payloads directly. Never source shell profiles, consult
        /// PATH, evaluate a package manifest or run an installer to detect a CLI.
        static func discover(
            home: URL, prefixes: [URL], applications: [URL], authenticate: (AssistantInstallation) throws -> Void
        ) -> [AssistantInstallation] {
            let fixed = [home.appendingPathComponent(".local")] + prefixes
            let node = fixed + nodePrefixes(home: home)
            return AssistantProvider.allCases.compactMap { provider in
                var visited = Set<URL>()
                let candidates =
                    fixed.flatMap { nativeCandidates(prefix: $0, provider: provider) }
                    + node.flatMap { npmCandidates(prefix: $0, provider: provider) }
                    + applications.flatMap { desktopCandidates(applications: $0, provider: provider) }
                for url in candidates {
                    if Task.isCancelled { return nil }
                    guard FileManager.default.isExecutableFile(atPath: url.path) else { continue }
                    let file = url.resolvingSymlinksInPath()
                    guard visited.insert(file).inserted, isExecutableFile(file) else { continue }
                    let installation = AssistantInstallation(provider: provider, executable: file)
                    do {
                        try authenticate(installation)
                        return installation
                    } catch { continue }
                }
                return nil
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

        private static func desktopCandidates(applications: URL, provider: AssistantProvider) -> [URL] {
            if provider == .claude {
                return [applications.appendingPathComponent("Claude.app/Contents/Resources/claude")]
            }
            return ["Codex.app", "ChatGPT.app"].flatMap { app in
                let resources = applications.appendingPathComponent(app + "/Contents/Resources")
                return ["codex-cli/" + codexApp, "codex"].map { resources.appendingPathComponent($0) }
            }
        }
    }
#endif
