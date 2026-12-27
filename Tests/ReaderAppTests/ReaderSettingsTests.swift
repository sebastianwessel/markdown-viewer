import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ReaderSettingsTests: XCTestCase {
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private func mountAtMinimumSize(_ window: NSWindow) throws {
        window.setFrameAutosaveName("")
        window.orderBack(nil)
        try XCTUnwrap(window.contentView).layoutSubtreeIfNeeded()
        let size = window.contentMinSize
        XCTAssertGreaterThan(size.width, 0)
        XCTAssertGreaterThan(size.height, 0)
        window.setContentSize(size)
        window.center()
    }

    private func controls(_ settings: ReaderSettings, _ pane: SettingsNavigation.Pane = .reading) throws -> [NSButton] {
        let window = settings.window
        settings.navigation.visit(pane)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let buttons = descendants(content).compactMap { $0 as? NSButton }.filter { !$0.isHiddenOrHasHiddenAncestor }
        for button in buttons {
            // A restored window can be shorter than the grouped form. Controls
            // must still fit horizontally and scroll fully into view.
            let initial = button.convert(button.bounds, to: content)
            XCTAssertGreaterThanOrEqual(initial.minX, content.bounds.minX, button.title)
            XCTAssertLessThanOrEqual(initial.maxX, content.bounds.maxX, button.title)
            if !content.bounds.contains(initial) {
                button.scrollToVisible(button.bounds)
                content.layoutSubtreeIfNeeded()
            }
            let frame = button.convert(button.bounds, to: content)
            XCTAssertTrue(content.bounds.contains(frame), "\(button.title) \(frame) in \(content.bounds)")
            XCTAssertGreaterThan(button.frame.width, 0)
        }
        return buttons
    }

    func testSettingsHandlesTheReadersGoMenuCommands() throws {
        _ = NSApplication.shared
        let settings = ReaderSettings()
        settings.scan = { (.available, []) }
        let panel = settings.window
        defer { panel.close() }
        let back = NSMenuItem(title: "Back", action: #selector(ReaderWindow.goBack(_:)), keyEquivalent: "[")
        let forward = NSMenuItem(title: "Forward", action: #selector(ReaderWindow.goForward(_:)), keyEquivalent: "]")
        settings.navigation.visit(.assistant)
        XCTAssertTrue(settings.validateMenuItem(back))
        XCTAssertFalse(settings.validateMenuItem(forward))
        XCTAssertTrue(panel.tryToPerform(try XCTUnwrap(back.action), with: back))
        XCTAssertEqual(settings.navigation.selected, .reading)
        XCTAssertFalse(settings.validateMenuItem(back))
        XCTAssertTrue(settings.validateMenuItem(forward))
        XCTAssertTrue(panel.tryToPerform(try XCTUnwrap(forward.action), with: forward))
        XCTAssertEqual(settings.navigation.selected, .assistant)
    }

    func testSettingsNavigationPreservesHistoryAndDiscardsAnAbandonedPath() {
        let navigation = SettingsNavigation()
        XCTAssertEqual(navigation.selected, .reading)
        navigation.visit(.assistant)
        navigation.visit(.assistant)
        navigation.back()
        XCTAssertFalse(navigation.canGoBack)
        XCTAssertTrue(navigation.canGoForward)
        navigation.forward()
        XCTAssertEqual(navigation.selected, .assistant)
        navigation.back()
        #if !APP_STORE
            navigation.visit(.updates)
            XCTAssertFalse(navigation.canGoForward)
            navigation.back()
            XCTAssertEqual(navigation.selected, .reading)
        #endif
    }

    func testRescanReportsLocalReadinessAndOnlyVerifiedTools() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ReaderSettings(preferences: ReadingPreferences(defaults: defaults))
        defer { settings.window.close() }
        let tool = AssistantInstallation(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))
        var state = AppleAssistant.Availability.disabled
        settings.scan = { (state, state == .available ? [tool] : []) }
        let buttons = try controls(settings, .assistant)
        let rescan = try XCTUnwrap(buttons.first { $0.title == assistantString("Rescan") })
        let fields = descendants(try XCTUnwrap(settings.window.contentView)).compactMap { $0 as? NSTextField }
        let local = try XCTUnwrap(fields.first { $0.accessibilityLabel() == AssistantModel.onDevice.title })
        for availability in [AppleAssistant.Availability.disabled, .preparing, .available, .unsupported] {
            state = availability
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(rescan.action), to: rescan.target, from: rescan))
            XCTAssertTrue(rescan.isEnabled)
            XCTAssertEqual(rescan.title, localized("cancelCheck", table: "Settings"))
            XCTAssertEqual(rescan.keyEquivalent, "\u{1b}")
            let discovery = try XCTUnwrap(settings.discovery)
            await discovery.value
            XCTAssertTrue(rescan.isEnabled)
            XCTAssertEqual(rescan.title, assistantString("Rescan"))
            XCTAssertTrue(rescan.keyEquivalent.isEmpty)
            XCTAssertEqual(local.stringValue, availability.hint)
            let prepare = try XCTUnwrap(buttons.first { $0.title == localized("prepareLocal", table: "Settings") })
            XCTAssertTrue(prepare.isEnabled)
            XCTAssertEqual(prepare.state, .on)
            _ = try controls(settings, .assistant)
            XCTAssertGreaterThanOrEqual(local.bounds.height, local.intrinsicContentSize.height)
            #if APP_STORE
                XCTAssertFalse(buttons.contains { $0.title == localized("checkTools", table: "Settings") })
            #else
                if availability != .available {
                    let status = try XCTUnwrap(
                        fields.first { $0.accessibilityLabel() == localized("newChat", table: "Settings") })
                    XCTAssertEqual(status.stringValue, localized("noAssistants", table: "Settings"))
                }
                for provider in AssistantProvider.allCases {
                    let status = try XCTUnwrap(fields.first { $0.accessibilityLabel() == provider.title })
                    let found = provider == .codex && availability == .available
                    let source = AssistantInstallation.source(of: provider, executable: found ? tool.executable : nil)
                    let missing =
                        provider == .opencode ? openCodeString("missing") : localized("notFound", table: "Settings")
                    XCTAssertEqual(status.stringValue, source?.label ?? missing)
                    XCTAssertEqual(status.toolTip, found ? tool.executable?.path : nil)
                    XCTAssertGreaterThanOrEqual(status.frame.width, status.intrinsicContentSize.width)
                }
            #endif
        }
        XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
    }

    func testSummaryPreferenceCanBeDisabledBeforeLocalModelBecomesAvailable() throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ReadingPreferences(defaults: defaults)
        let settings = ReaderSettings(preferences: preferences)
        defer { settings.window.close() }
        let title = localized("prepareLocal", table: "Settings")
        let toggle = try XCTUnwrap(controls(settings, .assistant).first { $0.title == title })
        XCTAssertEqual(toggle.state, .on)
        toggle.performClick(nil)
        XCTAssertFalse(LocalDocumentReview.preferred(in: defaults))
        let reopened = ReaderSettings(preferences: preferences)
        defer { reopened.window.close() }
        let restored = try XCTUnwrap(controls(reopened, .assistant).first { $0.title == title })
        XCTAssertEqual(restored.state, .off)
        restored.performClick(nil)
        XCTAssertTrue(LocalDocumentReview.preferred(in: defaults))
    }

    #if !APP_STORE
        func testSessionKeyActionIsReachableAtMinimumSizeWithoutConnecting() async throws {
            _ = NSApplication.shared
            let settings = ReaderSettings()
            defer { settings.window.close() }
            settings.scan = { (.unsupported, []) }
            try mountAtMinimumSize(settings.window)
            settings.navigation.visit(.assistant)
            await settings.discovery?.value
            let buttons = try controls(settings, .assistant)
            let access = try XCTUnwrap(buttons.compactMap { $0 as? OpenCodeAccessButton }.first)
            XCTAssertEqual(access.title, openCodeString("add"))
            XCTAssertEqual(access.accessibilityHelp(), openCodeString("cost"))
            XCTAssertNil(OpenCodeSession.shared.installation)
        }

        func testSessionChangesOnlyScanWhileAssistantIsShown() async throws {
            _ = NSApplication.shared
            let settings = ReaderSettings()
            defer { settings.window.close() }
            var scans = 0
            settings.scan = { @MainActor in
                scans += 1
                return (.unsupported, [])
            }
            settings.navigation.visit(.assistant)
            let change = { NotificationCenter.default.post(name: .openCodeSessionChanged, object: nil) }
            XCTAssertFalse(settings.window.isVisible)
            change()
            await settings.discovery?.value
            XCTAssertEqual(scans, 0)
            settings.window.orderBack(nil)
            change()
            await settings.discovery?.value
            XCTAssertEqual(scans, 1)
            settings.navigation.visit(.reading)
            change()
            await settings.discovery?.value
            XCTAssertEqual(scans, 1)
        }

        func testNewChatStatusRespectsMissingAndBlockedProviders() async throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(AssistantModel.external(.codex).preference, forKey: AssistantModel.lastUsedKey)
            defaults.set(AssistantModel.external(.claude).preference, forKey: AssistantModel.defaultKey)
            let settings = ReaderSettings(preferences: ReadingPreferences(defaults: defaults))
            defer { settings.window.close() }
            let tool = AssistantInstallation(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))
            settings.scan = { (.available, [tool]) }
            let buttons = try controls(settings, .assistant)
            let rescan = try XCTUnwrap(buttons.first { $0.title == assistantString("Rescan") })
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(rescan.action), to: rescan.target, from: rescan))
            let discovery = try XCTUnwrap(settings.discovery)
            await discovery.value
            XCTAssertTrue(rescan.isEnabled)
            let fields = descendants(try XCTUnwrap(settings.window.contentView)).compactMap { $0 as? NSTextField }
            let status = try XCTUnwrap(
                fields.first { $0.accessibilityLabel() == localized("newChat", table: "Settings") })
            XCTAssertEqual(
                status.stringValue,
                String(format: localized("noDestination", table: "Settings"), AssistantProvider.claude.title))
            let picker = try XCTUnwrap(
                buttons.compactMap { $0 as? NSPopUpButton }.first {
                    $0.accessibilityLabel() == localized("defaultAssistant", table: "Settings")
                })
            let codex = AssistantProvider.codex.title
            let last = try XCTUnwrap(picker.item(at: 0))
            let unavailable = try XCTUnwrap(picker.item(withTitle: AssistantProvider.claude.title))
            let installed = try XCTUnwrap(picker.item(withTitle: codex))
            XCTAssertEqual(last.subtitle, codex)
            XCTAssertEqual(unavailable.subtitle, localized("notFound", table: "Settings"))
            XCTAssertEqual(installed.subtitle, AssistantPermission.Mode.ask.title)
            picker.selectItem(at: 0)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
            XCTAssertEqual(
                status.stringValue, String(format: localized("newChatDestination", table: "Settings"), codex))
            AssistantPermission(provider: .codex, defaults: defaults).mode = .never
            XCTAssertEqual(
                status.stringValue, String(format: localized("blockedDestination", table: "Settings"), codex))
            XCTAssertEqual(installed.subtitle, AssistantPermission.Mode.never.title)
            XCTAssertNil(defaults.string(forKey: AssistantModel.defaultKey))
            try await captureExploreWindow(settings.window, named: "settings-blocked")
            settings.scan = { (.available, []) }
            rescan.performClick(nil)
            await (try XCTUnwrap(settings.discovery)).value
            XCTAssertEqual(last.subtitle, codex)
            XCTAssertEqual(installed.subtitle, localized("notFound", table: "Settings"))
            XCTAssertEqual(status.stringValue, String(format: localized("noDestination", table: "Settings"), codex))
            XCTAssertEqual(defaults.string(forKey: AssistantModel.lastUsedKey), AssistantProvider.codex.rawValue)
            try await captureExploreWindow(settings.window, named: "settings-last-missing")
        }
    #endif

    func testReadingSettingsUseTheSameActionsAsTheViewMenu() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let appearance = NSApp.appearance
        defer {
            defaults.removePersistentDomain(forName: suite)
            NSApp.appearance = appearance
        }
        let preferences = ReadingPreferences(defaults: defaults)
        var sizes: [ReaderTextSize] = []
        preferences.sizeChanged = { sizes.append($0) }
        let settings = ReaderSettings(preferences: preferences)
        #if !APP_STORE
            settings.updates = UpdateController(
                defaults: defaults, installed: "1.0", lookup: { _ in .current },
                canPresent: { false }, present: { _, _ in })
        #endif
        let app = NSMenu()
        settings.addItem(to: app)
        let command = try XCTUnwrap(app.items.first)
        XCTAssertEqual(command.keyEquivalent, ",")
        XCTAssertEqual(command.keyEquivalentModifierMask, [.command])
        XCTAssertTrue(command.target === settings)
        XCTAssertEqual(settings.window.tabbingMode, .disallowed)
        defer { settings.window.close() }
        try mountAtMinimumSize(settings.window)
        XCTAssertTrue(settings.window.styleMask.contains([.fullSizeContentView, .resizable]))
        let root = try XCTUnwrap(settings.window.contentView)
        root.layoutSubtreeIfNeeded()
        let pickers = descendants(root).compactMap { $0 as? NSSegmentedControl }
        let sample = try XCTUnwrap(
            descendants(root).compactMap { $0 as? NSTextField }.first {
                $0.accessibilityLabel() == localized("sampleTitle", table: "Settings")
            })
        XCTAssertEqual(sample.font?.pointSize, CGFloat(ReaderTextSize.standard.rawValue))
        let theme = try XCTUnwrap(pickers.first { $0.accessibilityLabel() == localized("Appearance") })
        let size = try XCTUnwrap(pickers.first { $0.accessibilityLabel() == localized("Text Size") })
        func select(_ index: Int, in control: NSSegmentedControl) {
            control.selectedSegment = index
            XCTAssertTrue(control.sendAction(control.action, to: control.target))
        }
        XCTAssertEqual(theme.label(forSegment: theme.selectedSegment), localized("System"))
        XCTAssertEqual(size.selectedSegment, ReaderTextSize.allCases.firstIndex(of: .standard))
        XCTAssertEqual(
            (0..<size.segmentCount).map { size.label(forSegment: $0) },
            preferences.makeSizeMenu().items.map(\.title))
        for control in [theme, size] {
            XCTAssertGreaterThanOrEqual(control.frame.width, control.intrinsicContentSize.width)
            XCTAssertTrue(root.bounds.contains(control.convert(control.bounds, to: root)))
        }
        try await captureExploreWindow(settings.window, named: "reading-automatic")
        select(2, in: theme)
        XCTAssertEqual(NSApp.appearance?.name, .darkAqua)
        select(2, in: size)
        XCTAssertEqual(sizes, [.large])
        try await captureExploreWindow(settings.window, named: "reading-dark")
        let view = NSMenu()
        preferences.addItems(to: view)
        view.items.first?.submenu?.performActionForItem(at: 1)
        XCTAssertEqual(theme.label(forSegment: theme.selectedSegment), localized("Light"))
        view.items.last?.submenu?.performActionForItem(at: 0)
        try await captureExploreWindow(settings.window, named: "reading-light-largest")
        view.items.first?.submenu?.performActionForItem(at: 0)
        XCTAssertEqual(theme.label(forSegment: theme.selectedSegment), localized("System"))
        XCTAssertEqual(size.selectedSegment, ReaderTextSize.allCases.firstIndex(of: .extraLarge))
        XCTAssertEqual(sizes, [.large, .extraLarge])
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(sample.font?.pointSize, CGFloat(ReaderTextSize.extraLarge.rawValue))
        XCTAssertGreaterThanOrEqual(sample.frame.height, sample.intrinsicContentSize.height)
        select(0, in: size)
        XCTAssertEqual(preferences.textSize, .compact)
        try await captureExploreWindow(settings.window, named: "reading-smallest")
        view.items.last?.submenu?.performActionForItem(at: 2)
        XCTAssertEqual(size.selectedSegment, ReaderTextSize.allCases.firstIndex(of: .standard))
        XCTAssertEqual(sample.font?.pointSize, CGFloat(ReaderTextSize.standard.rawValue))
    }

    #if !APP_STORE
        func testDefaultAndModelPickersNeverGrantSharingOrLaunchATool() throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = ReaderSettings(preferences: ReadingPreferences(defaults: defaults))
            let buttons = try controls(settings, .assistant)
            let picker = try XCTUnwrap(
                buttons.first {
                    $0.accessibilityLabel() == localized("defaultAssistant", table: "Settings")
                } as? NSPopUpButton)
            XCTAssertEqual(picker.titleOfSelectedItem, localized("lastUsed", table: "Settings"))
            XCTAssertEqual(picker.numberOfItems, AssistantProvider.allCases.count + 2)
            for provider in AssistantProvider.allCases {
                picker.selectItem(withTitle: provider.title)
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
                XCTAssertEqual(defaults.string(forKey: AssistantModel.defaultKey), provider.rawValue)
                XCTAssertFalse(buttons.contains { $0.identifier?.rawValue == provider.rawValue })
                XCTAssertEqual(AssistantModelOptions.load(for: provider, defaults: defaults), .init())
                XCTAssertEqual(AssistantPermission(provider: provider, defaults: defaults).mode, .ask)
            }
            picker.selectItem(at: 0)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
            XCTAssertNil(defaults.string(forKey: AssistantModel.defaultKey))
            XCTAssertNil(defaults.string(forKey: AssistantModel.lastUsedKey))
        }

        private func select(_ mode: AssistantPermission.Mode, in picker: NSPopUpButton) throws {
            let item = try XCTUnwrap(picker.item(withTitle: mode.title))
            XCTAssertTrue(item.isEnabled)
            XCTAssertFalse(item.isHidden)
            picker.select(item)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
            XCTAssertEqual(picker.titleOfSelectedItem, mode.title)
        }

        func testSharingPickerShowsCurrentPolicyAndOnlyAllowsVerifiedProviders() async throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = ReaderSettings(preferences: ReadingPreferences(defaults: defaults))
            defer { settings.window.close() }
            let installed = AssistantProvider.allCases.map {
                AssistantInstallation(provider: $0, executable: URL(fileURLWithPath: "/stub/" + $0.rawValue))
            }
            settings.scan = { (.unsupported, installed) }
            let controls = try controls(settings, .assistant)
            let content = try XCTUnwrap(settings.window.contentView)
            let buttons = controls.compactMap { $0 as? NSPopUpButton }
            let rescan = try XCTUnwrap(controls.first { $0.title == assistantString("Rescan") })
            for provider in AssistantProvider.allCases {
                let button = try XCTUnwrap(buttons.first { $0.identifier?.rawValue == "sharing." + provider.rawValue })
                let allow = try XCTUnwrap(button.item(withTitle: AssistantPermission.Mode.connected.title))
                XCTAssertFalse(allow.isEnabled)
                button.select(allow)
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(button.action), to: button.target, from: button))
                XCTAssertEqual(button.titleOfSelectedItem, AssistantPermission.Mode.ask.title)
            }
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(rescan.action), to: rescan.target, from: rescan))
            let scan = try XCTUnwrap(settings.discovery)
            await scan.value
            content.layoutSubtreeIfNeeded()
            let modelButtons = descendants(content).compactMap { $0 as? AssistantModelPicker }
            for provider in AssistantProvider.allCases {
                let button = try XCTUnwrap(buttons.first { $0.identifier?.rawValue == "sharing." + provider.rawValue })
                let model = try XCTUnwrap(modelButtons.first { $0.identifier?.rawValue == provider.rawValue })
                let permission = AssistantPermission(provider: provider, defaults: defaults)
                XCTAssertTrue(model.isEnabled)
                XCTAssertEqual(model.options, .init())
                XCTAssertEqual(permission.mode, .ask)
                XCTAssertEqual(button.titleOfSelectedItem, permission.mode.title)
                XCTAssertEqual(button.accessibilityLabel(), permission.menuTitle)
                XCTAssertEqual(button.accessibilityHelp(), localized("sharingHelp", table: "Settings"))
                try select(.connected, in: button)
                XCTAssertEqual(permission.mode, .connected)
                let panel = settings.window
                panel.setContentSize(NSSize(width: panel.contentMinSize.width, height: content.bounds.height))
                content.layoutSubtreeIfNeeded()
                button.scrollToVisible(button.bounds)
                content.layoutSubtreeIfNeeded()
                let frame = button.convert(button.bounds, to: content)
                XCTAssertTrue(content.bounds.contains(frame), "\(frame) outside \(content.bounds)")
                XCTAssertGreaterThanOrEqual(button.bounds.width, button.intrinsicContentSize.width)
                XCTAssertFalse(frame.intersects(model.convert(model.bounds, to: content)))
                for other in AssistantProvider.allCases where other != provider {
                    XCTAssertEqual(AssistantPermission(provider: other, defaults: defaults).mode, .ask)
                }
                try select(.never, in: button)
                XCTAssertEqual(permission.mode, .never)
                XCTAssertFalse(model.isEnabled)
                try select(.ask, in: button)
                XCTAssertEqual(permission.mode, .ask)
                XCTAssertTrue(model.isEnabled)
            }
        }

        func testSharingRevocationAndUpdateChangesSynchronizeWithoutAReaderWindow() async throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = ReaderSettings(preferences: ReadingPreferences(defaults: defaults))
            var lookup: CheckedContinuation<ReleaseCheck.Result, Never>?
            defer { lookup?.resume(returning: .current) }
            let updates = UpdateController(
                defaults: defaults, installed: "1.0",
                lookup: { _ in await withCheckedContinuation { lookup = $0 } }, canPresent: { true },
                present: { _, _ in })
            settings.updates = updates
            let menu = NSMenu()
            updates.addItem(to: menu)
            _ = try controls(settings, .assistant)
            let buttons = descendants(try XCTUnwrap(settings.window.contentView)).compactMap { $0 as? NSPopUpButton }
            for provider in AssistantProvider.allCases {
                let grant = AssistantPermission(provider: provider, defaults: defaults)
                let picker = try XCTUnwrap(
                    buttons.first { $0.identifier?.rawValue == "sharing." + provider.rawValue })
                XCTAssertEqual(picker.titleOfSelectedItem, AssistantPermission.Mode.ask.title)
                let legacy = try XCTUnwrap(picker.item(withTitle: AssistantPermission.Mode.always.title))
                XCTAssertTrue(legacy.isHidden)
                grant.mode = .always
                XCTAssertEqual(picker.titleOfSelectedItem, grant.mode.title)
                XCTAssertFalse(legacy.isHidden)
                XCTAssertTrue(legacy.isEnabled)
                XCTAssertTrue(picker.selectedItem === legacy)
                grant.mode = .connected
                XCTAssertTrue(legacy.isHidden)
                XCTAssertFalse(legacy.isEnabled)
                XCTAssertEqual(picker.titleOfSelectedItem, grant.mode.title)
                try select(.ask, in: picker)
                XCTAssertEqual(grant.mode, .ask, "Revocation must work even when the tool is missing")
                try select(.never, in: picker)
                XCTAssertEqual(grant.mode, .never)
            }
            defer { settings.window.close() }
            settings.navigation.visit(.updates)
            try mountAtMinimumSize(settings.window)
            let updateButtons = try controls(settings, .updates)
            try await captureExploreWindow(settings.window, named: "settings-updates")
            let toggle = try XCTUnwrap(updateButtons.first { $0.title == updateString("automatic") })
            XCTAssertEqual(toggle.state, .on)
            XCTAssertEqual(toggle.accessibilityHelp(), updateString("schedule"))
            toggle.performClick(nil)
            XCTAssertFalse(updates.automatic)
            XCTAssertNil(toggle.accessibilityHelp())
            try await captureExploreWindow(settings.window, named: "updates-manual")
            XCTAssertEqual(menu.items.count, 1)
            updates.toggleAutomatic()
            XCTAssertEqual(toggle.state, .on)
            XCTAssertEqual(toggle.accessibilityHelp(), updateString("schedule"))
            let manual = try XCTUnwrap(updateButtons.first { $0.title == updateString("check") })
            let indicator = try XCTUnwrap(
                descendants(try XCTUnwrap(settings.window.contentView)).compactMap { $0 as? NSProgressIndicator }
                    .first { $0.style == .spinning })
            XCTAssertTrue(indicator.isHidden)
            manual.performClick(nil)
            XCTAssertFalse(indicator.isHidden)
            XCTAssertEqual(indicator.accessibilityLabel(), updateString("checking"))
            // While checking, the progress row replaces the button. The menu
            // command must also block a second request.
            XCTAssertFalse(updates.validateMenuItem(try XCTUnwrap(menu.items.first)))
            XCTAssertEqual(manual.title, menu.items.first?.title)
            while lookup == nil { await Task.yield() }
            try await captureExploreWindow(settings.window, named: "updates-checking")
            XCTAssertFalse(try controls(settings, .updates).contains(manual))
            lookup?.resume(returning: .current)
            lookup = nil
            while updates.checking { await Task.yield() }
            XCTAssertTrue(manual.isEnabled)
            XCTAssertTrue(indicator.isHidden)
            XCTAssertTrue(try controls(settings, .updates).contains(manual))
        }
    #endif
}
