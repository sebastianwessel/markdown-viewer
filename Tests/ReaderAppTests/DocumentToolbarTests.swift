import AppKit
import ReaderRendering
import XCTest
@testable import ReaderApp

@MainActor
final class DocumentToolbarTests: XCTestCase {
    func testCompactModeKeepsSelectionAndRestoresLabel() throws {
        _ = NSApplication.shared
        let modes = CommentModePicker()
        let item = modes.makeItem(.init("mode"))
        let picker = try XCTUnwrap(item.view as? NSPopUpButton)
        modes.refresh(mode: .question, enabled: true, compact: true)
        let compactWidth = picker.intrinsicContentSize.width
        XCTAssertEqual(picker.item(at: 0)?.title, "")
        XCTAssertNotNil(picker.item(at: 0)?.image)
        XCTAssertTrue(picker.toolTip?.contains(ReviewIntent.question.reviewTitle) == true)
        XCTAssertEqual(
            item.menuFormRepresentation?.submenu?.item(withTitle: ReviewIntent.question.modeTitle)?.state, .on)
        modes.refresh(mode: .question, enabled: true, compact: false)
        XCTAssertEqual(picker.item(at: 0)?.title, ReviewIntent.question.reviewTitle)
        XCTAssertGreaterThan(picker.intrinsicContentSize.width, compactWidth)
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
        XCTAssertEqual(Array(ids.prefix(3)), ["filesSidebar", "history", "commentMode"])
        XCTAssertTrue(toolbar.items[2].isNavigational)
        XCTAssertEqual(ids.contains("askAssistant"), ReaderDistribution.current.supportsExternalTools)
        XCTAssertTrue(Set(ids).isDisjoint(with: ["shareDocument", "editDocument", "readingAppearance", "properties"]))
        let more = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "more" } as? NSMenuToolbarItem)
        XCTAssertFalse(more.showsIndicator)
        XCTAssertNotNil(more.image)
        XCTAssertEqual(more.label, localized("More"))
        let comment = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "addComment" }?.image)
        if ReaderDistribution.current.supportsExternalTools {
            let chat = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "askAssistant" }?.image)
            XCTAssertNotEqual(chat.tiffRepresentation, comment.tiffRepresentation)
        }
        XCTAssertEqual(more.menu.numberOfItems, 5)
        let overflow = try XCTUnwrap(more.menuFormRepresentation?.submenu)
        func check(_ menu: NSMenu, original: Bool, properties: Bool) throws {
            menu.delegate?.menuNeedsUpdate?(menu)
            let actions = menu.items.filter { !$0.isSeparatorItem }
            XCTAssertEqual(actions.count, 4)
            let edit = try XCTUnwrap(menu.item(withTitle: localized("Open in Editor")))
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
