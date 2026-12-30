import Foundation
import XCTest

@testable import ReaderApp

final class AssistantInstallationTests: XCTestCase {
    @MainActor
    func testLeavingDuringLocalDiscoverySkipsExternalInstallationChecks() async {
        let scan = Task {
            await AssistantInstallation.scan(
                availability: {
                    XCTAssertFalse(Thread.isMainThread)
                    withUnsafeCurrentTask { $0?.cancel() }
                    return .available
                },
                installations: {
                    XCTFail("Cancelled discovery should not start looking for external tools")
                    return []
                })
        }
        let (_, providers) = await scan.value
        XCTAssertTrue(scan.isCancelled)
        XCTAssertTrue(providers.isEmpty)
    }

    func testProviderNamesAndUnrelatedAppleSignedBinaries() {
        XCTAssertEqual(AssistantProvider.commandLine.map(\.title), ["Claude Code", "Codex"])
        let systemTool = URL(fileURLWithPath: "/usr/bin/true")
        for provider in AssistantProvider.allCases {
            XCTAssertThrowsError(try AssistantInstallation(provider: provider, executable: systemTool).verify())
        }
    }

    #if APP_STORE
        func testStoreCannotDiscoverInstallations() {
            XCTAssertTrue(AssistantInstallation.discover().isEmpty)
        }
    #else
        private let files = FileManager.default
        private lazy var home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .resolvingSymlinksInPath()
        #if arch(arm64)
            private let platform = "arm64"
            private let target = "aarch64-apple-darwin"
        #else
            private let platform = "x64"
            private let target = "x86_64-apple-darwin"
        #endif

        override func tearDownWithError() throws {
            if files.fileExists(atPath: home.path) { try files.removeItem(at: home) }
        }

        @discardableResult
        private func fixture(_ path: String, script: Bool = false) throws -> URL {
            let url = home.appendingPathComponent(path)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if script {
                try Data("#!/bin/sh\nexit 1\n".utf8).write(to: url)
                try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            } else {
                // A native binary stands in for the signed payload only when
                // the test explicitly injects a successful signature check.
                try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: url)
            }
            return url.resolvingSymlinksInPath()
        }

        private func discover(_ authenticate: (AssistantInstallation) throws -> Void) -> [AssistantInstallation] {
            AssistantProvider.allCases.compactMap { provider in
                let result = AssistantInstallation.location(
                    of: provider, home: home, prefixes: [home.appendingPathComponent("brew")],
                    applications: [home.appendingPathComponent("Applications")], authenticate: authenticate)
                guard case .installed(let file) = result else { return nil }
                return AssistantInstallation(provider: provider, executable: file)
            }
        }

        func testNativeLinksAreResolvedAndUntrustedCandidatesCannotShadowAValidInstall() throws {
            let bad = try fixture(".local/bin/claude")
            let good = try fixture("versions/claude")
            let link = home.appendingPathComponent("brew/bin/claude")
            try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: link, withDestinationURL: good)
            try fixture("Applications/Claude.app/Contents/Resources/claude")
            var calls = [URL]()
            let discovered = discover { candidate in
                calls.append(try XCTUnwrap(candidate.executable))
                guard candidate.executable == good else { throw AssistantInstallation.Failure.untrusted }
            }
            XCTAssertEqual(calls, [bad, good])
            XCTAssertEqual(discovered, [AssistantInstallation(provider: .claude, executable: good)])
            XCTAssertThrowsError(try discovered.first?.verify())
            XCTAssertTrue(discover { try $0.verify() }.isEmpty)
        }

        func testFnmUsesDefaultAliasAndNestedNativePackageInsteadOfJavaScript() throws {
            let fnm = "Library/Application Support/fnm"
            let version = "\(fnm)/node-versions/v24.3.0/installation"
            let package = "lib/node_modules/@openai/codex/node_modules/@openai/codex-darwin-\(platform)"
            let native = "\(package)/vendor/\(target)/codex/codex"
            let expected = try fixture("\(version)/\(native)")
            try fixture("\(version)/bin/codex", script: true)
            try fixture("\(fnm)/node-versions/v26.0.0/installation/\(native)")
            let defaultAlias = home.appendingPathComponent("\(fnm)/aliases/default")
            try files.createDirectory(at: defaultAlias.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: defaultAlias, withDestinationURL: home.appendingPathComponent(version))
            XCTAssertEqual(discover { _ in }, [.init(provider: .codex, executable: expected)])
            var checked = [URL]()
            XCTAssertTrue(
                discover {
                    checked.append(try XCTUnwrap($0.executable))
                    throw AssistantInstallation.Failure.untrusted
                }.isEmpty)
            XCTAssertEqual(checked.count, 2)
            XCTAssertEqual(checked.filter { $0 == expected }.count, 1)
        }

        func testVersionManagersPreferTheHighestNumericInstallationAndSupportHoistedPackages() throws {
            let native = "lib/node_modules/@openai/codex-darwin-\(platform)/vendor/\(target)/bin/codex"
            try fixture(".nvm/versions/node/v24.9.0/\(native)")
            let codex = try fixture(".nvm/versions/node/v24.10.0/\(native)")
            let claude = try fixture(".npm-global/lib/node_modules/@anthropic-ai/claude-code-darwin-\(platform)/claude")
            XCTAssertEqual(
                discover { _ in },
                [.init(provider: .claude, executable: claude), .init(provider: .codex, executable: codex)])
        }

        func testHomebrewCaskResolvesTheSignedPayloadBesideItsWrapper() throws {
            let package = "brew/Caskroom/codex/0.179.0"
            let wrapper = try fixture(package + "/bin/codex", script: true)
            let native = try fixture(package + "/CodexCLI.app/Contents/MacOS/codex")
            let link = home.appendingPathComponent("brew/bin/codex")
            try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: link, withDestinationURL: wrapper)
            XCTAssertEqual(discover { _ in }, [.init(provider: .codex, executable: native)])
            XCTAssertTrue(discover { try $0.verify() }.isEmpty)
        }

        func testDesktopPresenceCannotProvideAnAssistantWithoutAVerifiedCLI() throws {
            let folders = [home.appendingPathComponent("Applications")]
            func source(_ provider: AssistantProvider, _ file: URL? = nil) -> AssistantInstallation.Source? {
                AssistantInstallation.source(of: provider, executable: file, applications: folders)
            }
            XCTAssertNil(source(.codex))
            let desktop = try fixture("Applications/ChatGPT.app/Contents/MacOS/ChatGPT")
            XCTAssertEqual(source(.codex), .desktopOnly)
            XCTAssertTrue(discover { _ in XCTFail("Desktop app executable must not be used") }.isEmpty)
            let bundled = try fixture("Applications/ChatGPT.app/Contents/Resources/codex")
            XCTAssertEqual(source(.codex, bundled), .bundled("ChatGPT"))
            XCTAssertEqual(source(.codex, desktop), .standalone)
            let cli = try fixture("brew/bin/codex")
            let selected = try XCTUnwrap(discover { _ in }.first)
            XCTAssertEqual(selected.executable, cli)
            XCTAssertEqual(source(.codex, selected.executable), .standalone)
            let claude = try fixture("Applications/Claude.app/Contents/Resources/claude")
            XCTAssertEqual(source(.claude, claude), .bundled("Claude"))
            XCTAssertEqual(SetupTool.claude.title, "Claude Code CLI")
            XCTAssertEqual(SetupTool.codex.title, "Codex CLI")
        }

        func testDesktopNativeFallbackSkipsScriptsDirectoriesAndNonExecutables() throws {
            try fixture(".local/bin/codex", script: true)
            let disabled = try fixture("brew/bin/codex")
            try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: disabled.path)
            try files.createDirectory(
                at: home.appendingPathComponent(".local/bin/claude"), withIntermediateDirectories: true)
            let desktop = try fixture(
                "Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
            XCTAssertEqual(discover { _ in }, [.init(provider: .codex, executable: desktop)])
            try files.removeItem(at: desktop)
            XCTAssertTrue(discover { _ in XCTFail("No native executable") }.isEmpty)
        }
    #endif
}
