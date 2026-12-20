import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ReaderSettingsTests: XCTestCase {
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private func controls(_ settings: ReaderSettings) throws -> [NSButton] {
        let content = try XCTUnwrap(settings.window.contentView)
        content.layoutSubtreeIfNeeded()
        let buttons = descendants(content).compactMap { $0 as? NSButton }
        for button in buttons {
            XCTAssertTrue(content.bounds.contains(button.convert(button.bounds, to: content)), button.title)
            XCTAssertGreaterThan(button.frame.width, 0)
        }
        return buttons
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
        let buttons = try controls(settings)
        let rescan = try XCTUnwrap(buttons.first { $0.title == assistantString("Rescan") })
        let fields = descendants(try XCTUnwrap(settings.window.contentView)).compactMap { $0 as? NSTextField }
        let local = try XCTUnwrap(fields.first { $0.accessibilityLabel() == AssistantModel.onDevice.title })
        for availability in [AppleAssistant.Availability.disabled, .preparing, .available, .unsupported] {
            state = availability
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(rescan.action), to: rescan.target, from: rescan))
            XCTAssertFalse(rescan.isEnabled)
            for _ in 0..<100 where !rescan.isEnabled { await Task.yield() }
            XCTAssertTrue(rescan.isEnabled)
            XCTAssertEqual(local.stringValue, availability.hint)
            _ = try controls(settings)
            XCTAssertGreaterThanOrEqual(local.bounds.height, local.intrinsicContentSize.height)
            #if APP_STORE
                XCTAssertFalse(buttons.contains { $0.title == localized("guide", table: "Settings") })
            #else
                for provider in AssistantProvider.allCases {
                    let status = try XCTUnwrap(fields.first { $0.accessibilityLabel() == provider.title })
                    let found = provider == .codex && availability == .available
                    XCTAssertEqual(status.stringValue, localized(found ? "verified" : "notFound", table: "Settings"))
                    XCTAssertEqual(status.toolTip, found ? tool.executable.path : nil)
                    XCTAssertGreaterThanOrEqual(status.frame.width, status.intrinsicContentSize.width)
                }
            #endif
        }
        XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
    }

    func testReadingSettingsUseTheSameActionsAsTheViewMenu() throws {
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
        let app = NSMenu()
        settings.addItem(to: app)
        let command = try XCTUnwrap(app.items.first)
        XCTAssertEqual(command.keyEquivalent, ",")
        XCTAssertEqual(command.keyEquivalentModifierMask, [.command])
        XCTAssertTrue(command.target === settings)
        XCTAssertEqual(settings.window.tabbingMode, .disallowed)
        let pickers = try controls(settings).compactMap { $0 as? NSPopUpButton }
        let theme = try XCTUnwrap(pickers.first { $0.accessibilityLabel() == localized("Appearance") })
        let size = try XCTUnwrap(pickers.first { $0.accessibilityLabel() == localized("Text Size") })
        XCTAssertEqual(theme.titleOfSelectedItem, localized("System"))
        XCTAssertEqual(size.selectedTag(), ReaderTextSize.standard.rawValue)
        XCTAssertEqual(size.itemArray.map(\.tag), ReaderTextSize.allCases.map(\.rawValue))
        theme.menu?.performActionForItem(at: 2)
        XCTAssertEqual(NSApp.appearance?.name, .darkAqua)
        size.menu?.performActionForItem(at: 2)
        XCTAssertEqual(sizes, [.large])
        let view = NSMenu()
        preferences.addItems(to: view)
        view.items.first?.submenu?.performActionForItem(at: 0)
        view.items.last?.submenu?.performActionForItem(at: 0)
        XCTAssertEqual(theme.titleOfSelectedItem, localized("System"))
        XCTAssertEqual(size.selectedTag(), ReaderTextSize.extraLarge.rawValue)
        XCTAssertEqual(sizes, [.large, .extraLarge])
    }

    #if !APP_STORE
        func testDefaultAndSetupGuidesNeverGrantSharingOrLaunchATool() throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = ReaderSettings(preferences: ReadingPreferences(defaults: defaults))
            let buttons = try controls(settings)
            let picker = try XCTUnwrap(
                buttons.first {
                    $0.accessibilityLabel() == localized("defaultAssistant", table: "Settings")
                } as? NSPopUpButton)
            XCTAssertEqual(picker.titleOfSelectedItem, localized("lastUsed", table: "Settings"))
            XCTAssertEqual(picker.numberOfItems, 4)
            var opened = [URL]()
            settings.openGuide = {
                opened.append($0)
                return true
            }
            for provider in AssistantProvider.allCases {
                picker.selectItem(withTitle: provider.title)
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
                XCTAssertEqual(defaults.string(forKey: AssistantModel.defaultKey), provider.rawValue)
                let guide = try XCTUnwrap(buttons.first { $0.identifier?.rawValue == provider.rawValue })
                guide.performClick(nil)
                XCTAssertEqual(opened.last?.scheme, "https")
                XCTAssertEqual(opened.last?.host, provider == .claude ? "code.claude.com" : "developers.openai.com")
                XCTAssertEqual(AssistantPermission(provider: provider, defaults: defaults).mode, .ask)
            }
            picker.selectItem(at: 0)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
            XCTAssertNil(defaults.string(forKey: AssistantModel.defaultKey))
            XCTAssertNil(defaults.string(forKey: AssistantModel.lastUsedKey))
        }

        func testSharingRevocationAndUpdateChangesSynchronizeWithoutAReaderWindow() async throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = ReaderSettings(preferences: ReadingPreferences(defaults: defaults))
            let updates = UpdateController(
                defaults: defaults, installed: "1.0", lookup: { _ in .current }, canPresent: { true },
                present: { _, _ in })
            settings.updates = updates
            let menu = NSMenu()
            updates.addItem(to: menu)
            let buttons = try controls(settings)
            for provider in AssistantProvider.allCases {
                let grant = AssistantPermission(provider: provider, defaults: defaults)
                let picker = try XCTUnwrap(
                    buttons.first { $0.accessibilityLabel() == grant.menuTitle } as? NSPopUpButton)
                XCTAssertEqual(picker.accessibilityHelp(), assistantString("All documents"))
                XCTAssertEqual(picker.titleOfSelectedItem, AssistantPermission.Mode.ask.title)
                grant.mode = .always
                XCTAssertEqual(picker.titleOfSelectedItem, AssistantPermission.Mode.always.title)
                picker.menu?.performActionForItem(
                    at: picker.indexOfItem(withTitle: AssistantPermission.Mode.never.title))
                XCTAssertEqual(grant.mode, .never)
            }
            let toggle = try XCTUnwrap(buttons.first { $0.title == updateString("automatic") })
            XCTAssertEqual(toggle.state, .on)
            toggle.performClick(nil)
            XCTAssertFalse(updates.automatic)
            XCTAssertEqual(menu.items.count, 1)
            updates.toggleAutomatic()
            XCTAssertEqual(toggle.state, .on)
            let manual = try XCTUnwrap(buttons.first { $0.title == updateString("check") })
            manual.performClick(nil)
            XCTAssertFalse(manual.isEnabled)
            XCTAssertEqual(manual.title, menu.items.first?.title)
            for _ in 0..<100 where !manual.isEnabled { await Task.yield() }
            XCTAssertTrue(manual.isEnabled)
        }
    #endif
}
