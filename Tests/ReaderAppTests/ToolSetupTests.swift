import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class ToolSetupTests: XCTestCase {
    func testWelcomeShortcutSelectsAnAvailablePaneAndBackRestoresReading() {
        _ = NSApplication.shared
        let settings = ReaderSettings()
        settings.scan = { (.available, []) }
        #if !APP_STORE
            settings.toolSetup = ToolSetup(scan: { [:] })
        #endif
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
            var executable = URL(fileURLWithPath: "/first/claude")
            var probes = 0
            let model = ToolSetup(
                scan: {
                    [
                        .claude: available
                            ? .init(.installed, source: .standalone, executable: executable) : .init(.missing)
                    ]
                },
                probe: { _ in
                    probes += 1
                    return .init(.signedIn, source: .standalone, executable: executable)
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
            executable = URL(fileURLWithPath: "/second/claude")
            model.rescan()
            while model.scanning { await Task.yield() }
            XCTAssertNil(model.lastChecks[.claude])
            XCTAssertEqual(probes, 1)
            model.check(.claude)
            while model.checking != nil { await Task.yield() }
            XCTAssertEqual(model.lastChecks[.claude]?.report.status, .signedIn)
            available = false
            model.rescan()
            while model.scanning { await Task.yield() }
            XCTAssertNil(model.lastChecks[.claude])
            XCTAssertEqual(probes, 2)
        }

        private func pressEscape(in window: NSWindow) throws {
            let escape = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            XCTAssertTrue(window.performKeyEquivalent(with: escape))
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
            var pending: CheckedContinuation<Void, Never>?
            var retry = false
            settings.toolSetup = ToolSetup(scan: {
                if !retry { await withCheckedContinuation { pending = $0 } }
                return [
                    .git: .init(.installed), .github: .init(.installed),
                    .codex: .init(.installed, source: .standalone), .claude: .init(.missing),
                ]
            })
            settings.showSetup(returningTo: assistant)
            XCTAssertFalse(assistant.panel.submit.isEnabled)
            let window = settings.window
            window.setFrameAutosaveName("")
            window.setContentSize(window.contentMinSize)
            while pending == nil { await Task.yield() }
            defer { pending?.resume() }
            window.contentView?.layoutSubtreeIfNeeded()
            try await captureExploreWindow(window, named: "settings-tools-scanning")
            try pressEscape(in: window)
            XCTAssertTrue(settings.toolSetup.scanStopped)
            XCTAssertTrue(settings.toolSetup.states.isEmpty)
            try await captureExploreWindow(window, named: "settings-tools-stopped")
            pending?.resume()
            pending = nil
            retry = true
            settings.toolSetup.rescan()
            while settings.toolSetup.scanning { await Task.yield() }
            XCTAssertFalse(settings.toolSetup.scanStopped)
            XCTAssertEqual(settings.toolSetup.states[.codex]?.status, .installed)
            try await captureExploreWindow(window, named: "settings-tools-return")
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

        func testAssistantDiscoversLatestInstallationsOnlyWhenShownWithoutCheckingAccountsOrSharing() async throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = ReaderSettings(preferences: ReadingPreferences(defaults: defaults))
            var installed = false
            var discoveries: [Bool] = []
            let codex = AssistantInstallation(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))
            settings.scan = {
                discoveries.append(installed)
                return (.available, installed ? [codex] : [])
            }
            settings.toolSetup = ToolSetup(
                scan: {
                    [
                        .git: .init(.installed), .github: .init(.installed),
                        .codex: installed
                            ? .init(.installed, source: .standalone)
                            : .init(.missing, source: AssistantInstallation.source(of: .codex, executable: nil)),
                        .claude: .init(.missing, source: AssistantInstallation.source(of: .claude, executable: nil)),
                    ]
                },
                probe: { _ in
                    XCTFail("Opening and rescanning must not check any account")
                    return .init(.unavailable)
                })
            settings.showSetup()
            let window = settings.window
            defer { window.close() }
            while settings.toolSetup.scanning { await Task.yield() }
            XCTAssertEqual(settings.toolSetup.states[.codex]?.status, .missing)
            XCTAssertEqual(settings.navigation.selected, .setup)
            XCTAssertTrue(discoveries.isEmpty)
            try await captureExploreWindow(window, named: "settings-tools")
            for state in [true, false] {
                settings.navigation.visit(.setup)
                while settings.toolSetup.scanning { await Task.yield() }
                let previous = discoveries
                installed = state
                settings.toolSetup.rescan()
                while settings.toolSetup.scanning { await Task.yield() }
                XCTAssertEqual(discoveries, previous)
                XCTAssertNil(settings.toolSetup.checking)
                XCTAssertEqual(settings.toolSetup.states[.codex]?.status, state ? .installed : .missing)
                settings.navigation.visit(.assistant)
                let scan = try XCTUnwrap(settings.discovery)
                await scan.value
                XCTAssertEqual(discoveries, previous + [state])
            }
            try await captureExploreWindow(window, named: "settings-assistant")
            settings.navigation.visit(.reading)
            try await captureExploreWindow(window, named: "settings-reading")
            XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        }

        func testSetupShowsChecksAndRecoversWithoutChangingOtherTools() async throws {
            _ = NSApplication.shared
            let settings = ReaderSettings()
            var pending: CheckedContinuation<SetupTool.Report, Never>?
            var probes: [SetupTool] = []
            let model = ToolSetup(
                scan: {
                    [
                        .git: .init(.missing), .github: .init(.installed),
                        .codex: .init(.installed, source: .standalone), .claude: .init(.unverified),
                    ]
                },
                probe: { tool in
                    probes.append(tool)
                    if tool == .codex { return .init(.signedOut, source: .standalone) }
                    if probes.count > 2 { return .init(.signedIn) }
                    return await withCheckedContinuation { pending = $0 }
                })
            settings.toolSetup = model
            settings.showSetup()
            let window = settings.window
            defer {
                window.close()
                pending?.resume(returning: .init(.unavailable))
            }
            while model.scanning { await Task.yield() }
            model.check(.codex)
            while model.checking != nil { await Task.yield() }
            let previous = try XCTUnwrap(model.lastChecks[.codex])
            model.check(.github)
            while pending == nil { await Task.yield() }
            XCTAssertEqual(model.checking, .github)
            try await captureExploreWindow(window, named: "settings-tools-checking")
            pending?.resume(returning: .init(.unavailable))
            pending = nil
            while model.checking != nil { await Task.yield() }
            XCTAssertEqual(model.states[.github]?.status, .unavailable)
            try await captureExploreWindow(window, named: "settings-tools-recovery")
            model.check(.github)
            while model.checking != nil { await Task.yield() }
            XCTAssertEqual(model.states[.github]?.status, .signedIn)
            window.setFrameAutosaveName("")
            window.setContentSize(window.contentMinSize)
            try await captureExploreWindow(window, named: "settings-tools-recovered-compact")
            XCTAssertEqual(model.lastChecks[.codex]?.at, previous.at)
            XCTAssertEqual(model.states[.claude]?.status, .unverified)
            XCTAssertEqual(probes, [.codex, .github, .github])
        }

        func testAssistantRescanRetiresUnrelatedSignInStatus() async throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = ReaderSettings(preferences: ReadingPreferences(defaults: defaults))
            let codex = AssistantInstallation(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))
            var checks = 0
            settings.toolSetup = ToolSetup(
                scan: { [.codex: .init(.installed, source: .standalone, executable: codex.executable)] },
                probe: { _ in
                    checks += 1
                    return .init(.signedIn, source: .standalone, executable: codex.executable)
                })
            settings.scan = { (.available, [codex]) }
            settings.showSetup()
            let window = settings.window
            defer { window.close() }
            while settings.toolSetup.scanning { await Task.yield() }
            settings.toolSetup.check(.codex)
            while settings.toolSetup.checking != nil { await Task.yield() }
            let checked = try XCTUnwrap(settings.toolSetup.lastChecks[.codex])
            settings.navigation.visit(.assistant)
            let initial = try XCTUnwrap(settings.discovery)
            await initial.value
            XCTAssertEqual(settings.toolSetup.lastChecks[.codex]?.at, checked.at)
            let content = try XCTUnwrap(window.contentView)
            func buttons(_ view: NSView) -> [NSButton] {
                [view as? NSButton].compactMap { $0 } + view.subviews.flatMap(buttons)
            }
            content.layoutSubtreeIfNeeded()
            try await captureExploreWindow(window, named: "settings-assistant-checked")
            let model = try XCTUnwrap(buttons(content).compactMap { $0 as? AssistantModelPicker }.first)
            XCTAssertTrue(model.isEnabled)
            var pending: CheckedContinuation<Void, Never>?
            settings.scan = {
                await withCheckedContinuation { pending = $0 }
                return (.available, [])
            }
            let rescan = try XCTUnwrap(buttons(content).first { $0.title == assistantString("Rescan") })
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(rescan.action), to: rescan.target, from: rescan))
            let scan = try XCTUnwrap(settings.discovery)
            while pending == nil { await Task.yield() }
            defer { pending?.resume() }
            XCTAssertTrue(rescan.isEnabled)
            XCTAssertEqual(rescan.title, localized("cancelCheck", table: "Settings"))
            XCTAssertFalse(model.isEnabled)
            try await captureExploreWindow(window, named: "settings-assistant-waiting")
            try pressEscape(in: window)
            XCTAssertNil(settings.discovery)
            XCTAssertFalse(model.isEnabled)
            XCTAssertEqual(rescan.title, assistantString("Rescan"))
            pending?.resume()
            pending = nil
            await scan.value
            XCTAssertEqual(settings.toolSetup.lastChecks[.codex]?.at, checked.at)
            XCTAssertFalse(model.isEnabled)
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            XCTAssertNil(settings.discovery, "Returning focus must not undo an explicit stop.")
            try await captureExploreWindow(window, named: "settings-assistant-stopped")
            settings.scan = { (.available, []) }
            rescan.performClick(nil)
            await (try XCTUnwrap(settings.discovery)).value
            content.layoutSubtreeIfNeeded()
            try await captureExploreWindow(window, named: "settings-assistant-removed")
            XCTAssertNil(settings.toolSetup.lastChecks[.codex])
            XCTAssertNil(settings.toolSetup.states[.codex])
            XCTAssertTrue(rescan.isEnabled)
            XCTAssertFalse(buttons(content).contains { $0 is AssistantModelPicker })
            XCTAssertEqual(checks, 1)
        }

        func testDiscoveryAllowsRevocationButNeverConnectsUsingThePreviousScan() async throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = ReaderSettings(preferences: ReadingPreferences(defaults: defaults))
            let provider = AssistantProvider.codex
            let permission = AssistantPermission(provider: provider, defaults: defaults)
            let codex = AssistantInstallation(provider: provider, executable: URL(fileURLWithPath: "/stub/codex"))
            settings.scan = { (.unsupported, [codex]) }
            settings.navigation.visit(.assistant)
            let window = settings.window
            defer { window.close() }
            let content = try XCTUnwrap(window.contentView)
            content.layoutSubtreeIfNeeded()
            func controls(_ view: NSView) -> [NSButton] {
                [view as? NSButton].compactMap { $0 } + view.subviews.flatMap(controls)
            }
            let buttons = controls(content)
            let rescan = try XCTUnwrap(buttons.first { $0.title == assistantString("Rescan") })
            let picker = try XCTUnwrap(
                buttons.first { $0.identifier?.rawValue == "sharing." + provider.rawValue } as? NSPopUpButton)
            let connect = try XCTUnwrap(picker.item(withTitle: AssistantPermission.Mode.connected.title))
            func send(_ button: NSButton) throws {
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(button.action), to: button.target, from: button))
            }
            try send(rescan)
            let first = try XCTUnwrap(settings.discovery)
            await first.value
            content.layoutSubtreeIfNeeded()
            let model = try XCTUnwrap(controls(content).first { $0.identifier?.rawValue == provider.rawValue })
            XCTAssertTrue(connect.isEnabled)
            XCTAssertTrue(model.isEnabled)
            picker.select(connect)
            try send(picker)
            XCTAssertEqual(permission.mode, .connected)

            settings.scan = { (.unsupported, []) }
            try send(rescan)
            let second = try XCTUnwrap(settings.discovery)
            // Exercise a menu action before the pending discovery can resume on the main actor.
            XCTAssertFalse(model.isEnabled)
            let deny = try XCTUnwrap(picker.item(withTitle: AssistantPermission.Mode.never.title))
            XCTAssertTrue(deny.isEnabled)
            picker.select(deny)
            try send(picker)
            XCTAssertEqual(permission.mode, .never)
            XCTAssertFalse(connect.isEnabled)
            picker.select(connect)
            try send(picker)
            XCTAssertEqual(permission.mode, .never)
            XCTAssertTrue(picker.selectedItem === deny)
            await second.value
            content.layoutSubtreeIfNeeded()
            XCTAssertFalse(connect.isEnabled)
            XCTAssertFalse(controls(content).contains { $0.identifier?.rawValue == provider.rawValue })

            // A reinstalled CLI must not restore the previous sharing grant.
            settings.scan = { (.unsupported, [codex]) }
            try send(rescan)
            let third = try XCTUnwrap(settings.discovery)
            await third.value
            content.layoutSubtreeIfNeeded()
            let restored = try XCTUnwrap(controls(content).first { $0.identifier?.rawValue == provider.rawValue })
            XCTAssertFalse(restored.isEnabled)
            XCTAssertTrue(picker.selectedItem === deny)
            XCTAssertEqual(permission.mode, .never)
        }

        func testCancellingRescanKeepsLastSnapshotAndBlocksConcurrentLoginChecks() async throws {
            var probes = 0
            var installed = true
            let model = ToolSetup(
                scan: { [.github: .init(installed ? .installed : .missing)] },
                probe: { _ in
                    probes += 1
                    return .init(.signedOut)
                })
            model.rescan()
            while model.scanning { await Task.yield() }
            model.check(.github)
            while model.checking != nil { await Task.yield() }
            let previous = try XCTUnwrap(model.lastChecks[.github])
            installed = false
            model.rescan()
            model.check(.github)
            XCTAssertNil(model.checking)
            XCTAssertEqual(model.states[.github]?.status, .signedOut)
            model.cancel()
            XCTAssertEqual(model.lastChecks[.github]?.at, previous.at)
            XCTAssertEqual(model.states[.github]?.status, .signedOut)
            model.rescan()
            while model.scanning { await Task.yield() }
            XCTAssertEqual(model.states[.github]?.status, .missing)
            XCTAssertNil(model.lastChecks[.github])
            XCTAssertEqual(probes, 1)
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

        func testRecoveryGuidanceSeparatesConnectionAndSignInProblems() {
            for tool in [SetupTool.github, .claude, .codex] {
                XCTAssertNil(tool.recoveryGuide(for: .unavailable))
                XCTAssertEqual(tool.recoveryGuide(for: .signedOut)?.url, tool.signInGuide)
                XCTAssertEqual(tool.recoveryGuide(for: .unverified)?.url, tool.setupGuide)
                XCTAssertNil(tool.recoveryGuide(for: .signedIn))
            }
            XCTAssertEqual(SetupTool.git.recoveryGuide(for: .unavailable)?.url, SetupTool.git.setupGuide)
        }

        func testAllSetupStatesHaveLocalizedExplanationsAndSystemSymbols() {
            XCTAssertEqual(SetupTool.git.explanation(for: .unavailable), localized("gitUnavailable", table: "Settings"))
            XCTAssertNotEqual(
                SetupTool.git.explanation(for: .unavailable), SetupTool.github.explanation(for: .unavailable))
            let statuses: [SetupTool.Status] = [
                .installed, .signedOut, .signedIn, .missing, .unsupported, .unverified, .insufficientAccess,
                .ready, .unavailable,
            ]
            for status in statuses {
                XCTAssertNotNil(NSImage(systemSymbolName: status.symbol, accessibilityDescription: nil), status.symbol)
            }
            XCTAssertNotEqual(SetupTool.Status.installed.symbol, SetupTool.Status.signedIn.symbol)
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
