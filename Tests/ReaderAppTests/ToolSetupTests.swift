import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class ToolSetupTests: XCTestCase {
    func testWelcomeShortcutSelectsAnAvailablePaneAndBackRestoresReading() {
        _ = NSApplication.shared
        let settings = ReaderSettings()
        settings.scan = { (.available, []) }
        settings.showSetup()
        defer { settings.window.close() }
        #if APP_STORE
            XCTAssertEqual(settings.navigation.selected, .assistant)
        #else
            XCTAssertEqual(settings.navigation.selected, .setup)
        #endif
        settings.navigation.back()
        XCTAssertEqual(settings.navigation.selected, .reading)
    }

    #if !APP_STORE
        func testDatedAccountResultSurvivesOnlyMatchingDiscovery() async throws {
            var available = true
            var probes = 0
            let model = ToolSetup(
                scan: { [.claude: available ? .init(.installed, source: .standalone) : .init(.missing)] },
                probe: { _ in
                    probes += 1
                    return .init(.signedIn, source: .standalone)
                })
            model.rescan()
            while model.scanning { await Task.yield() }
            XCTAssertNil(model.lastChecks[.claude])
            model.check(.claude)
            while model.checking != nil { await Task.yield() }
            let result = try XCTUnwrap(model.lastChecks[.claude])
            XCTAssertEqual(result.report.status, .signedIn)
            model.rescan()
            while model.scanning { await Task.yield() }
            XCTAssertEqual(model.states[.claude]?.status, .installed)
            XCTAssertEqual(model.lastChecks[.claude]?.at, result.at)
            available = false
            model.rescan()
            while model.scanning { await Task.yield() }
            XCTAssertNil(model.lastChecks[.claude])
            XCTAssertEqual(probes, 1)
        }

        func testReturnFromSetupKeepsSelectedPassageAndDraftWithoutSending() async throws {
            _ = NSApplication.shared
            let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
            let assistant = try XCTUnwrap(
                ReviewAssistant(
                    document: URL(fileURLWithPath: "/sample.md"), markdown: "Footer and paragraph", diff: nil,
                    selection: "paragraph"))
            let codex = AssistantInstallation(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))
            assistant.services.defaults = defaults
            assistant.services.availability = { .unsupported }
            assistant.services.discover = { [] }
            assistant.services.answer = { _, _ in
                XCTFail("No message should be sent upon returning from setup")
                return ""
            }
            assistant.services.confirm = { _, _ in
                XCTFail("Setup cannot initiate a provider request")
                return .cancel
            }
            let host = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                styleMask: [.titled], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            defer {
                assistant.close()
                host.close()
            }
            assistant.present(in: host)
            while !assistant.panel.ready { await Task.yield() }
            assistant.preferSelection()
            XCTAssertTrue(assistant.prepareDraft("What should I do?"))
            let settings = ReaderSettings(preferences: ReadingPreferences(defaults: defaults))
            settings.scan = { (.unsupported, [codex]) }
            settings.toolSetup = ToolSetup(scan: { [:] })
            settings.showSetup(returningTo: assistant)
            XCTAssertFalse(assistant.panel.submit.isEnabled)
            assistant.services.discover = { [codex] }
            let resume = try XCTUnwrap(settings.toolSetup.returnToAssistant)
            resume()
            while !assistant.panel.ready { await Task.yield() }
            XCTAssertEqual(assistant.panel.question.string, "What should I do?")
            XCTAssertTrue(assistant.sharedContent.contains("paragraph"))
            XCTAssertFalse(assistant.sharedContent.contains("Footer"))
            XCTAssertNil(settings.toolSetup.returnToAssistant)
            XCTAssertTrue(assistant.panel.submit.isEnabled)
        }

        func testToolsRescanUpdatesAssistantAvailabilityWithoutCheckingAccountsOrSharing() async throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = ReaderSettings(preferences: ReadingPreferences(defaults: defaults))
            var installed = false
            var discoveries = 0
            let codex = AssistantInstallation(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))
            settings.scan = {
                discoveries += 1
                return (.available, installed ? [codex] : [])
            }
            settings.toolSetup = ToolSetup(
                scan: {
                    [
                        .git: .init(.installed), .github: .init(.installed),
                        .codex: installed ? .init(.installed, source: .standalone) : .init(.missing),
                        .claude: .init(.missing, source: .desktopOnly),
                    ]
                },
                probe: { _ in
                    XCTFail("Opening and rescanning must not check any account")
                    return .init(.unavailable)
                })
            settings.showSetup()
            let window = settings.window
            defer { window.close() }
            for _ in 0..<150 where settings.toolSetup.scanning || discoveries == 0 {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(settings.toolSetup.states[.codex]?.status, .missing)
            XCTAssertEqual(settings.navigation.selected, .setup)
            try await captureExploreWindow(window, named: "settings-tools")
            for state in [true, false] {
                let previous = discoveries
                installed = state
                settings.toolSetup.rescan()
                for _ in 0..<150 where settings.toolSetup.scanning || discoveries == previous {
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertGreaterThan(discoveries, previous)
                XCTAssertNil(settings.toolSetup.checking)
                XCTAssertEqual(settings.toolSetup.states[.codex]?.status, state ? .installed : .missing)
            }
            settings.navigation.visit(.assistant)
            try await captureExploreWindow(window, named: "settings-assistant")
            XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        }

        func testCancelledLocalScanIgnoresLateResultsAndCanRestart() async {
            var continuation: CheckedContinuation<[SetupTool: SetupTool.Report], Never>?
            var retry = false
            let model = ToolSetup(
                scan: {
                    if retry { return [.github: .init(.installed)] }
                    return await withCheckedContinuation { continuation = $0 }
                },
                probe: { _ in
                    XCTFail("No sign-in check during a scan")
                    return .init(.unavailable)
                })
            model.rescan()
            while continuation == nil { await Task.yield() }
            model.cancel()
            XCTAssertFalse(model.scanning)
            retry = true
            model.rescan()
            while model.scanning { await Task.yield() }
            continuation?.resume(returning: [.github: .init(.missing)])
            await Task.yield()
            XCTAssertEqual(model.states[.github]?.status, .installed)
        }

        func testScanDoesNotCheckAccountsOrLaunchRejectedTools() async throws {
            var checks: [SetupTool] = []
            let model = ToolSetup(
                scan: {
                    [
                        .git: .init(.missing), .github: .init(.unverified),
                        .claude: .init(.unsupported, source: .desktopOnly),
                        .codex: .init(.installed, source: .standalone),
                    ]
                },
                probe: {
                    checks.append($0)
                    return .init(.signedIn, source: .bundled("ChatGPT"))
                })
            model.rescan()
            while model.scanning { await Task.yield() }
            for tool in [SetupTool.git, .github, .claude] { model.check(tool) }
            XCTAssertNil(model.checking)
            XCTAssertTrue(checks.isEmpty)
            model.check(.codex)
            while model.checking != nil { await Task.yield() }
            XCTAssertEqual(checks, [.codex])
            XCTAssertEqual(model.states[.codex], SetupTool.Report(.signedIn, source: .bundled("ChatGPT")))
            model.check(.codex)
            model.cancel()
            XCTAssertEqual(model.states[.codex], SetupTool.Report(.installed, source: .bundled("ChatGPT")))
            model.rescan()
            while model.scanning { await Task.yield() }
            XCTAssertEqual(model.states[.codex], SetupTool.Report(.installed, source: .standalone))
            XCTAssertEqual(checks, [.codex])
        }

        func testCancelledResultCannotOverwriteNewScanOrRetry() async {
            var retry = false
            var continuation: CheckedContinuation<SetupTool.Report, Never>?
            let model = ToolSetup(
                scan: { [.github: .init(.installed)] },
                probe: { _ in
                    if retry { return .init(.signedOut) }
                    return await withCheckedContinuation { continuation = $0 }
                })
            model.rescan()
            while model.scanning { await Task.yield() }
            model.check(.github)
            while continuation == nil { await Task.yield() }
            model.cancel()
            XCTAssertNil(model.checking)
            retry = true
            model.check(.github)
            while model.checking != nil { await Task.yield() }
            continuation?.resume(returning: .init(.signedIn))
            await Task.yield()
            XCTAssertEqual(model.states[.github]?.status, .signedOut)
        }

        func testAllSetupStatesHaveLocalizedExplanations() {
            XCTAssertEqual(SetupTool.git.explanation(for: .unavailable), localized("gitUnavailable", table: "Settings"))
            XCTAssertNotEqual(
                SetupTool.git.explanation(for: .unavailable), SetupTool.github.explanation(for: .unavailable))
            let statuses: [SetupTool.Status] = [
                .installed, .signedOut, .signedIn, .missing, .unsupported, .unverified, .insufficientAccess,
                .ready, .unavailable,
            ]
            for key in statuses.map({ "state." + $0.rawValue })
                + SetupTool.allCases.map({ "purpose." + $0.rawValue }) + [
                    "standalone", "bundled", "desktopOnly", "cliHelp",
                ]
            {
                XCTAssertNotEqual(localized(key, table: "Settings"), key)
            }
        }
    #endif
}
