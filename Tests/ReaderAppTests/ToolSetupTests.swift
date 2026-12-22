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
