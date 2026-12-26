#if !APP_STORE
    import Foundation
    import MachO
    import Security

    /// Discovery and actual use share the same executable policy. Only the
    /// status leaves the backend. No shell, PATH, or project settings participate.
    enum ToolLocation: Equatable {
        case missing, unsupported, unverified
        case installed(URL)

        static let prefixes = ["/opt/homebrew", "/usr/local", "/opt/local"].map { URL(fileURLWithPath: $0) }

        static func resolve(_ candidates: [URL], authenticate: (URL) -> Bool) -> Self {
            verified(candidates, authenticate: authenticate).location
        }

        /// A package update can replace the payload while Security checks it.
        /// Only cache the generation that passed the entire check.
        private static func verified(_ candidates: [URL], authenticate: (URL) -> Bool)
            -> (location: Self, generation: Identity?)
        {
            var visited = Set<URL>()
            var result: Self = .missing
            for candidate in candidates {
                guard !Task.isCancelled else { break }
                guard FileManager.default.fileExists(atPath: candidate.path) else { continue }
                if result == .missing { result = .unsupported }
                let file = candidate.resolvingSymlinksInPath()
                guard visited.insert(file).inserted, let generation = identity(file), isNativeExecutable(file)
                else { continue }
                if authenticate(file), identity(file) == generation, !Task.isCancelled {
                    return (.installed(file), generation)
                }
                result = .unverified
            }
            return (result, nil)
        }

        static func isNativeExecutable(_ url: URL) -> Bool {
            guard FileManager.default.isExecutableFile(atPath: url.path),
                (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                let handle = try? FileHandle(forReadingFrom: url)
            else { return false }
            defer { try? handle.close() }
            // Never consider a wrapper the native program, even if it is signed.
            guard let header = try? handle.read(upToCount: 4), header.count == 4 else { return false }
            let magic = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            return [MH_MAGIC_64, MH_CIGAM_64, FAT_MAGIC, FAT_CIGAM, FAT_MAGIC_64, FAT_CIGAM_64].contains(magic)
        }

        static func validSignature(_ file: URL, requirement: String? = nil) -> Bool {
            // Assistant launches also check signatures outside discovery.
            guard let generation = identity(file) else { return false }
            var code: SecStaticCode?
            var rule: SecRequirement?
            if let requirement {
                guard SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, rule != nil
                else { return false }
            }
            let checks = SecCSFlags(
                rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate
            ).union(.noNetworkAccess)
            guard SecStaticCodeCreateWithPath(file as CFURL, [], &code) == errSecSuccess, let code else { return false }
            return SecStaticCodeCheckValidity(code, checks, rule) == errSecSuccess && identity(file) == generation
        }

        /// Homebrew bottles can be locally signed. Check their integrity, not a
        /// vendor identity. Git also embeds this path in a credential helper
        /// command, so never allow shell metacharacters or external link targets.
        static func github(prefixes: [URL] = ToolLocation.prefixes) -> Self {
            resolve(prefixes.map { $0.appendingPathComponent("bin/gh") }) { file in
                guard
                    prefixes.contains(where: { prefix in
                        let base = prefix.path + "/"
                        guard file.path.hasPrefix(base) else { return false }
                        let name = String(file.path.dropFirst(base.count))
                        return name == "bin/gh"
                            || name.range(
                                of: #"\ACellar/gh/[0-9][0-9A-Za-z._+-]*/bin/gh\z"#, options: .regularExpression) != nil
                    })
                else { return false }
                var info = stat()
                guard lstat(file.path, &info) == 0, info.st_uid == 0 || info.st_uid == getuid(),
                    info.st_mode & 0o022 == 0
                else { return false }
                return validSignature(file)
            }
        }

        static func gitExecutable() throws -> URL {
            guard case .installed(let file) = git() else {
                try Task.checkCancellation()
                throw GitInspectionError.unavailable
            }
            return file
        }

        // Reuse a verified Apple binary across the many subprocesses in a
        // comparison. Check for replacement on each launch. Rescan on demand.
        private static let gitLock = NSLock()
        private static var selectedGit: (file: URL, identity: Identity)?

        private struct Identity: Equatable {
            let device: dev_t
            let inode: ino_t
            let seconds: Int
            let nanos: Int
        }

        private static func identity(_ file: URL) -> Identity? {
            var info = stat()
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return Identity(
                device: info.st_dev, inode: info.st_ino,
                seconds: info.st_ctimespec.tv_sec, nanos: info.st_ctimespec.tv_nsec)
        }

        static func git(rescan: Bool = false) -> Self {
            gitLock.lock()
            defer { gitLock.unlock() }
            if !rescan, let cached = selectedGit, identity(cached.file) == cached.identity {
                return .installed(cached.file)
            }
            selectedGit = nil
            // /usr/bin/git is an installer shim on a fresh Mac. xcode-select
            // reports a missing developer directory without prompting for tools.
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
            process.arguments = ["--print-path"]
            process.environment = ["PATH": "/usr/bin:/bin"]
            process.currentDirectoryURL = URL(fileURLWithPath: "/")
            let runner = GitInspection(timeout: .seconds(3), outputLimit: 4096)
            guard let output = try? runner.runBounded(process), process.terminationStatus == 0,
                let path = String(data: output, encoding: .utf8), path.hasPrefix("/"), path.hasSuffix("\n")
            else { return .missing }
            let (result, generation) = verifiedGit(in: URL(fileURLWithPath: String(path.dropLast())))
            if case .installed(let file) = result, let generation {
                selectedGit = (file, generation)
            }
            return result
        }

        static func appleGit(in directory: URL) -> Self {
            verifiedGit(in: directory).location
        }

        private static func verifiedGit(in directory: URL) -> (location: Self, generation: Identity?) {
            verified([directory.appendingPathComponent("usr/bin/git")]) {
                validSignature($0, requirement: #"anchor apple and identifier "com.apple.git""#)
            }
        }
    }
#endif
