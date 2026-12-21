import AppKit
import ReaderRendering
import XCTest
@testable import ReaderApp

@MainActor
final class DocumentToolbarTests: XCTestCase {
    func testMainMenuFollowsTheWriterAndUsesTheToolbarPreviewAction() throws {
        _ = NSApplication.shared
        let services = NSApp.servicesMenu
        let windows = NSApp.windowsMenu
        let help = NSApp.helpMenu
        defer {
            NSApp.servicesMenu = services
            NSApp.windowsMenu = windows
            NSApp.helpMenu = help
        }
        let app = Application()
        let menu = app.makeMenu()
        let file = try XCTUnwrap(menu.item(withTitle: localized("File"))?.submenu)
        let view = try XCTUnwrap(menu.item(withTitle: localized("View"))?.submenu)
        let save = try XCTUnwrap(file.items.first { $0.action == #selector(WritingWindow.saveMarkdown(_:)) })
        let preview = try XCTUnwrap(view.items.first { $0.action == #selector(WritingWindow.togglePreview(_:)) })
        let format = try XCTUnwrap(menu.item(withTitle: writingString("format")))
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Field-Notes.md")
        let owner = try ReaderWindow(url: url)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        app.updateDocumentMenus(for: owner)
        XCTAssertTrue(save.isHidden && preview.isHidden && format.isHidden)
        XCTAssertEqual(save.keyEquivalent, "s")
        XCTAssertEqual(preview.keyEquivalent, "p")
        XCTAssertEqual(preview.keyEquivalentModifierMask, [.shift, .command])
        #if !APP_STORE
            let raw = try XCTUnwrap(view.items.first { $0.action == #selector(ReaderWindow.showRawComparison(_:)) })
            XCTAssertTrue(raw.isHidden)
            XCTAssertFalse(
                try XCTUnwrap(view.items.first { $0.action == #selector(ReaderWindow.toggleChanges(_:)) }).isHidden)
        #endif
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: url), owner: owner)
        app.updateDocumentMenus(for: owner)
        XCTAssertFalse(save.isHidden || preview.isHidden || format.isHidden)
        XCTAssertTrue(save.target === writer)
        XCTAssertTrue(preview.target === writer)
        let button = try XCTUnwrap(window.toolbar?.items.first { $0.itemIdentifier.rawValue == "previewMarkdown" })
        for opened in [false, true, false] {
            if opened != writer.showsPreview {
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(preview.action), to: preview.target, from: preview))
            }
            XCTAssertTrue(writer.validateMenuItem(preview))
            XCTAssertEqual(preview.title, writingString(opened ? "hidePreview" : "preview"))
            XCTAssertEqual(button.label, preview.title)
            XCTAssertEqual(button.toolTip, preview.title + " (⇧⌘P)")
        }
        owner.editMarkdown(nil)
        app.updateDocumentMenus(for: owner)
        XCTAssertTrue(save.isHidden && preview.isHidden && format.isHidden)
        XCTAssertNil(save.target)
    }

    func testFindFieldUsesOnlySpaceLeftByTheQueryAndResetsPendingStatus() async throws {
        _ = NSApplication.shared
        let text = NSTextView()
        text.string = "Presentation release management team, Presentation release management team"
        let toolbar = DocumentFindToolbar { text }
        let item = toolbar.makeItem(identifier: .init("find"))
        let field = item.searchField
        let cell = try XCTUnwrap(field.cell as? NSSearchFieldCell)
        let bounds = NSRect(x: 0, y: 0, width: 208, height: 36)
        func search(_ query: String, matching: Bool) async throws -> CGFloat {
            field.stringValue = query
            toolbar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            XCTAssertNil(field.toolTip)
            XCTAssertNil(field.accessibilityHelp())
            let available = cell.searchTextRect(forBounds: bounds).width
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(field.action), to: field.target, from: field))
            for _ in 0..<100 where field.toolTip == nil { try await Task.sleep(for: .milliseconds(10)) }
            let status = matching ? String(format: localized("toolbar.findCount"), 1, 2) : localized("toolbar.noMatch")
            XCTAssertEqual(field.toolTip, status)
            XCTAssertEqual(field.accessibilityHelp(), status)
            return available - cell.searchTextRect(forBounds: bounds).width
        }
        let short = try await search("Pre", matching: true)
        XCTAssertGreaterThan(short, 0)
        XCTAssertLessThan(short, bounds.width / 4)
        let long = try await search("Presentation release management team", matching: true)
        XCTAssertEqual(long, 0)
        let miss = try await search("Missing", matching: false)
        XCTAssertEqual(miss, 0)
        XCTAssertEqual(
            text.selectedRange(), (text.string as NSString).range(of: "Presentation release management team"))
    }

    func testDocumentPropertiesFitsShortValuesAndCapsLongMetadataWithoutToolbar() async throws {
        _ = NSApplication.shared
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 480), styleMask: [.titled],
            backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.makeKeyAndOrderFront(nil)
        defer { host.close() }
        let popover = NSPopover()
        popover.animates = false
        let properties = DocumentPropertiesToolbar(popover: popover)
        properties.hostWindow = host
        XCTAssertNil(DocumentActionToolbar.moreItem(in: host))
        func size(_ header: String, expectCompact: Bool) async throws -> NSSize {
            properties.update(ReaderDocumentProperties(markdown: "---\n" + header + "\n---\n# Content"))
            properties.show()
            XCTAssertTrue(popover.isShown)
            let view = try XCTUnwrap(popover.contentViewController?.view)
            view.layoutSubtreeIfNeeded()
            for _ in 0..<100 where expectCompact && view.bounds.height > 200 {
                try await Task.sleep(for: .milliseconds(10))
            }
            let size = view.bounds.size
            properties.update(nil)
            return size
        }
        let brief = try await size("title: Release notes", expectCompact: true)
        let long = try await size(
            (1...40).map { "property_\($0): value" }.joined(separator: "\n"), expectCompact: false)
        XCTAssertLessThan(brief.height, long.height)
        XCTAssertLessThan(long.height, host.contentLayoutRect.height)
        XCTAssertEqual(brief.width, long.width)
        XCTAssertLessThan(long.width, host.contentLayoutRect.width)
    }

    func testAppearanceMenuTracksAllWindowsAndDefault() throws {
        _ = NSApplication.shared
        let preferences = ReadingPreferences()
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "ReaderTheme")
        let appearance = NSApp.appearance
        defer {
            defaults.set(saved, forKey: "ReaderTheme")
            NSApp.appearance = appearance
        }
        defaults.removeObject(forKey: "ReaderTheme")
        let view = NSMenu()
        preferences.addItems(to: view)
        let menu = try XCTUnwrap(view.items.first?.submenu)
        XCTAssertEqual(menu.items.first?.title, localized("System"))
        XCTAssertEqual(menu.items.first?.state, .on)
        for (index, name) in [(2, NSAppearance.Name.darkAqua), (1, .aqua), (0, nil)]
            as [(Int, NSAppearance.Name?)]
        {
            let more = preferences.makeAppearanceMenu()
            let item = (index == 2 ? menu : more).items[index]
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            XCTAssertEqual(NSApp.appearance?.name, name)
            for choices in [menu, more, preferences.makeAppearanceMenu()] {
                for option in choices.items { XCTAssertTrue(preferences.validateMenuItem(option)) }
                XCTAssertEqual(choices.items.filter { $0.state == .on }.map(\.title), [item.title])
            }
        }
    }

    func testFindFieldAndCommandsWrapAndRefineInUTF16Coordinates() throws {
        _ = NSApplication.shared
        let text = NSTextView()
        text.string = "🏔️ Café then CAFE"
        let toolbar = DocumentFindToolbar { text }
        let item = toolbar.makeItem(identifier: .init("find"))
        let field = item.searchField
        func search(_ query: String) throws {
            field.stringValue = query
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(field.action), to: field.target, from: field))
        }
        let source = text.string as NSString
        let first = source.range(of: "Café")
        let last = source.range(of: "CAFE")
        try search("ca")
        XCTAssertEqual(text.selectedRange().location, first.location)
        try search("cafe")
        XCTAssertEqual(text.selectedRange(), first)
        XCTAssertTrue(
            toolbar.control(field, textView: text, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(text.selectedRange(), last)
        toolbar.perform(.nextMatch)
        XCTAssertEqual(text.selectedRange(), first)
        toolbar.perform(.previousMatch)
        XCTAssertEqual(text.selectedRange(), last)
        try search("missing")
        XCTAssertEqual(field.toolTip, localized("toolbar.noMatch"))
        XCTAssertTrue(
            toolbar.control(
                field, textView: text, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(field.stringValue, "")
        XCTAssertNil(field.toolTip)
    }

    func testToolbarGroupsModeAndDocumentActions() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("First.md")
        let second = folder.appendingPathComponent("Second.md")
        try Data("---\ntitle: First\n---\n# Start".utf8).write(to: first)
        try Data("# Next".utf8).write(to: second)
        let reader = try ReaderWindow(url: first)
        defer { reader.close() }
        let toolbar = try XCTUnwrap(reader.window?.toolbar)
        let ids = toolbar.items.map { $0.itemIdentifier.rawValue }
        #if APP_STORE
            XCTAssertEqual(Array(ids.prefix(3)), ["filesSidebar", "history", "documentPath"])
            XCTAssertFalse(ids.contains("openPullRequest"))
            XCTAssertEqual((toolbar.items[4] as? NSToolbarItemGroup)?.subitems.count, 2)
        #else
            XCTAssertEqual(Array(ids.prefix(3)), ["filesSidebar", "history", "documentPath"])
            XCTAssertEqual(ids[4], "compareDocument")
            XCTAssertEqual(ids[6], "openPullRequest")
            let modes = try XCTUnwrap(toolbar.items[4] as? NSToolbarItemGroup)
            XCTAssertFalse(modes.isNavigational)
            XCTAssertEqual(modes.subitems.count, 3)
            XCTAssertEqual(modes.selectedIndex, 0)
            XCTAssertFalse(reader.validateToolbarItem(toolbar.items[6]))
        #endif
        XCTAssertTrue(ids.contains("askAssistant"))
        XCTAssertTrue(Set(ids).isDisjoint(with: ["shareDocument", "editDocument", "readingAppearance", "properties"]))
        let more = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "more" } as? NSMenuToolbarItem)
        XCTAssertTrue(DocumentActionToolbar.moreItem(in: try XCTUnwrap(reader.window)) === more)
        XCTAssertFalse(more.showsIndicator)
        XCTAssertNotNil(more.image)
        XCTAssertEqual(more.label, localized("More"))
        let comment = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "addComment" }?.image)
        let chat = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "askAssistant" }?.image)
        XCTAssertNotEqual(chat.tiffRepresentation, comment.tiffRepresentation)
        XCTAssertEqual(more.menu.numberOfItems, 5)
        let overflow = try XCTUnwrap(more.menuFormRepresentation?.submenu)
        func check(_ menu: NSMenu, original: Bool, properties: Bool) throws {
            menu.delegate?.menuNeedsUpdate?(menu)
            let actions = menu.items.filter { !$0.isSeparatorItem }
            XCTAssertEqual(actions.count, 4)
            let edit = try XCTUnwrap(menu.item(withTitle: localized("Open in Editor")))
            XCTAssertFalse(edit.isHidden)
            XCTAssertEqual(edit.isEnabled, original)
            if original { XCTAssertTrue(edit.submenu?.delegate === reader.editor) }
            XCTAssertEqual(actions[1].isEnabled, original)
            let appearance = try XCTUnwrap(menu.item(withTitle: localized("Appearance"))?.submenu)
            XCTAssertEqual(appearance.items.filter { $0.state == .on }.count, 1)
            let info = try XCTUnwrap(menu.item(withTitle: localized("Document properties")))
            XCTAssertEqual(info.action, #selector(ReaderWindow.showDocumentProperties(_:)))
            XCTAssertEqual(info.isEnabled, properties)
        }
        try check(more.menu, original: true, properties: true)
        reader.navigate(to: second)
        try check(overflow, original: true, properties: false)
        try FileManager.default.removeItem(at: second)
        try check(more.menu, original: false, properties: false)
    }

    func testPropertiesFollowRevisionAvailability() {
        let properties = DocumentPropertiesToolbar()
        XCTAssertFalse(properties.hasProperties)
        let previous = ReaderDocumentProperties(markdown: "---\ntitle: Previous\n---\n# Content")
        properties.update(nil, baseline: previous, comparesVersions: true, showsBefore: true)
        XCTAssertTrue(properties.hasProperties)
        properties.update(nil)
        XCTAssertFalse(properties.hasProperties)
    }

    func testTextSizeCommandsUseTheSamePreferenceAndStopAtLimits() throws {
        _ = NSApplication.shared
        let preferences = ReadingPreferences()
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "ReaderTextSize")
        defer { defaults.set(saved, forKey: "ReaderTextSize") }
        defaults.removeObject(forKey: "ReaderTextSize")
        let view = NSMenu()
        preferences.addItems(to: view)
        let sizes = try XCTUnwrap(view.items.last?.submenu)
        var changes: [ReaderTextSize] = []
        preferences.sizeChanged = { changes.append($0) }
        func invoke(_ key: String, enabled: Bool = true) throws {
            let item = try XCTUnwrap(sizes.items.first { $0.keyEquivalent == key })
            XCTAssertEqual(preferences.validateMenuItem(item), enabled)
            if enabled { XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item)) }
        }
        try invoke("-")
        try invoke("-", enabled: false)
        try invoke("0")
        try invoke("+")
        try invoke("+")
        try invoke("+", enabled: false)
        XCTAssertEqual(changes, [.compact, .standard, .large, .extraLarge])
        XCTAssertEqual(ReadingPreferences().textSize, .extraLarge)
    }

    func testReaderTabIdentityFollowsTheProjectAndNewTabKeepsCurrentDocument() throws {
        _ = NSApplication.shared
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/Field-Notes.md")
        let root = file.deletingLastPathComponent()
        let original = try ReaderWindow(root: root, document: file)
        let sibling = try ReaderWindow(root: root)
        let other = try ReaderWindow(root: root.deletingLastPathComponent())
        defer {
            original.close()
            sibling.close()
            other.close()
        }
        let window = try XCTUnwrap(original.window)
        XCTAssertEqual(window.tabbingMode, .automatic)
        XCTAssertEqual(window.tabbingIdentifier, sibling.window?.tabbingIdentifier)
        XCTAssertNotEqual(window.tabbingIdentifier, other.window?.tabbingIdentifier)
        XCTAssertEqual(window.tab.toolTip, file.path)
        var requested = false
        original.onNewTab = { requested = true }
        original.newWindowForTab(nil)
        XCTAssertTrue(requested)
        XCTAssertEqual(original.documentURL, file)
    }

    func testReadingPreferenceMenusKeepSingleCurrentChoice() throws {
        _ = NSApplication.shared
        let preferences = ReadingPreferences()
        let viewMenu = NSMenu()
        preferences.addItems(to: viewMenu)
        let menus = viewMenu.items.compactMap(\.submenu)
        XCTAssertEqual(menus.count, 2)
        for menu in menus {
            for item in menu.items {
                item.state = .off
                XCTAssertTrue(preferences.validateMenuItem(item))
            }
            XCTAssertEqual(menu.items.filter { $0.state == .on }.count, 1)
        }
        let sizeMenu = try XCTUnwrap(menus.last)
        let size = try XCTUnwrap(sizeMenu.items.first { $0.tag == preferences.textSize.rawValue })
        XCTAssertEqual(size.state, .on)
        var changed = false
        preferences.sizeChanged = { _ in changed = true }
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(size.action), to: size.target, from: size))
        XCTAssertFalse(changed)
    }
}
