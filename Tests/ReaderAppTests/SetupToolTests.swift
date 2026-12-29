#if !APP_STORE
    import Foundation
    import XCTest

    @testable import ReaderApp

    final class SetupToolTests: XCTestCase {
        private let placeholder = URL(fileURLWithPath: "/never-run")

        func testScanIsLocalAndGitChecksTheActualBinaryRatherThanTheInstaller() async throws {
            let statuses = await SetupTool.scan()
            XCTAssertEqual(Set(statuses.keys), Set(SetupTool.allCases))
            XCTAssertTrue(
                statuses.values.allSatisfy { [.missing, .unverified, .unsupported, .installed].contains($0.status) })
            XCTAssertEqual(statuses[.git]?.status, .installed)
            let executable = try ToolLocation.gitExecutable()
            XCTAssertNotEqual(executable.path, "/usr/bin/git")
            let git = await SetupTool.git.check()
            XCTAssertEqual(git.status, .ready)
            for tool in SetupTool.allCases {
                XCTAssertEqual(tool.setupGuide.scheme, "https")
                XCTAssertFalse(tool.title.isEmpty)
                XCTAssertEqual(tool.signInGuide?.scheme, tool == .git ? nil : "https")
            }
        }

        func testUnavailableToolsNeverProbeAndUnrelatedAppleCodeCannotActAsGit() throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            XCTAssertEqual(ToolLocation.appleGit(in: directory), .missing)
            let path = directory.appendingPathComponent("usr/bin/git")
            try FileManager.default.createDirectory(
                at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: path, withDestinationURL: URL(fileURLWithPath: "/usr/bin/true"))
            XCTAssertEqual(ToolLocation.appleGit(in: directory), .unverified)
            for location in [ToolLocation.missing, .unverified, .unsupported] {
                for tool in SetupTool.allCases {
                    let result = tool.inspect(location) { _, _ in
                        XCTFail("No command allowed")
                        return (0, Data())
                    }
                    XCTAssertEqual(result, location.status)
                }
            }
        }

        func testReplacementDuringVerificationDoesNotInheritTheOriginalTrustCheck() throws {
            let files = FileManager.default
            let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
            try files.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: root) }
            let candidate = root.appendingPathComponent("tool")
            let next = root.appendingPathComponent("update")
            try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: candidate)
            try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/false"), to: next)
            XCTAssertEqual(ToolLocation.resolve([candidate]) { _ in true }, .installed(candidate))
            let result = ToolLocation.resolve([candidate]) { file in
                do {
                    try files.removeItem(at: file)
                    try files.moveItem(at: next, to: file)
                } catch { XCTFail("Could not simulate an installation update") }
                return true
            }
            XCTAssertEqual(result, .unverified)
            XCTAssertFalse(files.fileExists(atPath: next.path))
            XCTAssertEqual(ToolLocation.resolve([candidate]) { _ in true }, .installed(candidate))
        }

        func testGitHubRefusesShellScriptsAndSymlinksOutOfInstallation() throws {
            let files = FileManager.default
            let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
            defer { try? files.removeItem(at: root) }
            let cli = root.appendingPathComponent("bin/gh")
            try files.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cli)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
            XCTAssertEqual(ToolLocation.github(prefixes: [root]), .unsupported)
            try files.removeItem(at: cli)
            try files.createSymbolicLink(at: cli, withDestinationURL: URL(fileURLWithPath: "/usr/bin/true"))
            XCTAssertEqual(ToolLocation.github(prefixes: [root]), .unverified)
            try files.removeItem(at: cli)
            let target = root.appendingPathComponent("Cellar/gh/2.108.0/bin/gh")
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: target)
            try files.createSymbolicLink(at: cli, withDestinationURL: target)
            try files.setAttributes([.posixPermissions: 0o777], ofItemAtPath: target.path)
            XCTAssertEqual(ToolLocation.github(prefixes: [root]), .unverified)
        }

        func testAuthenticationChecksRunOneStatusCommandWithoutPathsOrPrompts() {
            let expected: [SetupTool: [String]] = [
                .git: ["--version"],
                .github: ["auth", "status", "--hostname", "github.com", "--active", "--no-refresh"],
                .codex: ["login", "status"],
                .claude: ["--safe-mode", "auth", "status"],
            ]
            for (tool, arguments) in expected {
                var calls = 0
                let result = tool.inspect(.installed(placeholder)) { file, args in
                    XCTAssertEqual(file, placeholder)
                    XCTAssertEqual(args, arguments)
                    calls += 1
                    switch tool {
                    case .git: return (0, Data("git version 2.31.0".utf8))
                    case .github: return (0, Data("Logged in to github.com account x".utf8))
                    case .codex: return (0, Data("Logged in using ChatGPT".utf8))
                    case .claude: return (0, Data(#"{"loggedIn":true,"email":"private"}"#.utf8))
                    }
                }
                XCTAssertEqual(calls, 1)
                XCTAssertEqual(result, tool == .git ? .ready : .signedIn)
            }
        }

        func testProbeFailuresDoNotConflateIncompatibleToolsOfflineAndLoginErrors() {
            func probe(_ tool: SetupTool, _ value: String, code: Int32 = 1) -> SetupTool.Status {
                tool.inspect(.installed(placeholder)) { _, _ in (code, Data(value.utf8)) }
            }
            XCTAssertEqual(probe(.git, "git version 2.30.0", code: 0), .unsupported)
            XCTAssertEqual(probe(.git, "unknown", code: 0), .unavailable)
            XCTAssertEqual(probe(.github, "unknown flag: --no-refresh"), .unsupported)
            for tool in SetupTool.allCases { XCTAssertEqual(probe(tool, "", code: 0), .unavailable) }
            XCTAssertEqual(probe(.github, "403 Forbidden"), .insufficientAccess)
            XCTAssertEqual(probe(.github, "Missing required token scopes: repo", code: 0), .insufficientAccess)
            XCTAssertEqual(probe(.github, "Token for github.com account x has expired"), .signedOut)
            XCTAssertEqual(probe(.github, "Authentication failed"), .signedOut)
            XCTAssertEqual(probe(.codex, "Please sign in again"), .signedOut)
            XCTAssertEqual(probe(.claude, "not json", code: 0), .unavailable)
            XCTAssertEqual(probe(.claude, #"{"loggedIn":false}"#, code: 0), .unavailable)
            XCTAssertEqual(probe(.github, "You are not logged in to any GitHub hosts."), .signedOut)
            XCTAssertEqual(probe(.github, "The token is invalid."), .signedOut)
            XCTAssertEqual(probe(.codex, "Not logged in"), .signedOut)
            XCTAssertEqual(probe(.codex, "Not logged in", code: 0), .unavailable)
            XCTAssertEqual(probe(.codex, "unexpected argument"), .unsupported)
            XCTAssertEqual(probe(.claude, #"{"loggedIn":false,"email":"secret"}"#), .signedOut)
            XCTAssertEqual(probe(.claude, "permission denied"), .insufficientAccess)
            XCTAssertEqual(probe(.claude, "connection refused"), .unavailable)
            XCTAssertEqual(probe(.codex, "private diagnostic"), .unavailable)
            let interrupted = SetupTool.claude.inspect(.installed(placeholder)) { _, _ in throw CancellationError() }
            XCTAssertEqual(interrupted, .unavailable)
        }

        func testProbeBudgetIncludesDiagnosticsAndDefaultCommandsStillDiscardThem() throws {
            func run(includeDiagnostics: Bool, limit: Int) throws -> Data {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.arguments = ["-c", "printf hello >&2"]
                return try GitInspection(outputLimit: limit).runBounded(process, includeDiagnostics: includeDiagnostics)
            }
            XCTAssertEqual(try run(includeDiagnostics: false, limit: 1), Data())
            XCTAssertEqual(try run(includeDiagnostics: true, limit: 5), Data("hello".utf8))
            XCTAssertThrowsError(try run(includeDiagnostics: true, limit: 4))
        }
    }
#endif
