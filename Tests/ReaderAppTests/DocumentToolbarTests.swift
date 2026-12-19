import AppKit
import ReaderRendering
import XCTest
@testable import ReaderApp

@MainActor
final class DocumentToolbarTests: XCTestCase {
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
        let first = preferences.makeAppearanceItem(identifier: .init("first"))
        let second = preferences.makeAppearanceItem(identifier: .init("second"))
        let view = NSMenu()
        preferences.addItems(to: view)
        let menu = try XCTUnwrap(view.items.first?.submenu)
        XCTAssertEqual(first.menu.items.first?.title, localized("System"))
        XCTAssertEqual(first.menu.items.first?.state, .on)
        for (index, name) in [(2, NSAppearance.Name.darkAqua), (1, .aqua), (0, nil)]
            as [(Int, NSAppearance.Name?)]
        {
            let item = (index == 2 ? menu : second.menu).items[index]
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            XCTAssertEqual(NSApp.appearance?.name, name)
            for toolbar in [first, second] {
                XCTAssertEqual(toolbar.menu.items.filter { $0.state == .on }.map(\.title), [item.title])
                XCTAssertTrue(toolbar.toolTip?.contains(item.title) == true)
                XCTAssertNotNil(toolbar.image)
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

    func testDocumentActionsFollowCurrentOriginalAndEditor() throws {
        _ = NSApplication.shared
        var original: URL?
        var editor: EditorMenu?
        let toolbar = DocumentActionToolbar(documentURL: { original }, editor: { editor })
        let editorItem = try XCTUnwrap(toolbar.makeEditorItem(identifier: .init("editor")) as? NSMenuToolbarItem)
        let shareItem = try XCTUnwrap(toolbar.makeShareItem(identifier: .init("share")) as? NSSharingServicePickerToolbarItem)
        XCTAssertFalse(editorItem.isEnabled)
        XCTAssertTrue(editorItem.showsIndicator)
        XCTAssertEqual(editorItem.toolTip, localized("toolbar.originalUnavailable"))
        XCTAssertFalse(shareItem.isEnabled)
        XCTAssertTrue(toolbar.items(for: shareItem).isEmpty)

        let first = URL(fileURLWithPath: "/tmp/first.md")
        original = first
        editor = EditorMenu(file: first)
        toolbar.refresh()
        XCTAssertTrue(editorItem.isEnabled)
        XCTAssertTrue(shareItem.isEnabled)
        XCTAssertEqual(shareItem.toolTip, localized("Share"))
        XCTAssertTrue(editorItem.menu.delegate === editor)
        XCTAssertEqual(toolbar.items(for: shareItem) as? [URL], [first])

        let second = URL(fileURLWithPath: "/tmp/second.md")
        original = second
        editor = EditorMenu(file: second)
        NotificationCenter.default.post(name: EditorMenu.preferredApplicationDidChange, object: nil)
        XCTAssertTrue(editorItem.menu.delegate === editor)
        XCTAssertEqual(toolbar.items(for: shareItem) as? [URL], [second])

        original = nil
        editor = nil
        toolbar.refresh()
        XCTAssertFalse(editorItem.isEnabled)
        XCTAssertFalse(shareItem.isEnabled)
        XCTAssertNil(editorItem.menu.delegate)
        XCTAssertTrue(toolbar.items(for: shareItem).isEmpty)
    }

    func testPropertiesCommandAndOverflowFollowRevisionAvailability() throws {
        _ = NSApplication.shared
        let properties = DocumentPropertiesToolbar()
        let item = properties.makeItem(identifier: .init("properties"))
        let button = try XCTUnwrap(item.view as? NSButton)
        let overflow = try XCTUnwrap(item.menuFormRepresentation)
        XCTAssertFalse(item.isEnabled)
        XCTAssertEqual(item.toolTip, localized("properties.unavailable"))
        XCTAssertFalse(button.isEnabled)
        XCTAssertFalse(overflow.isEnabled)

        let previous = ReaderDocumentProperties(markdown: "---\ntitle: Previous\n---\n# Content")
        XCTAssertNotNil(previous)
        properties.update(nil, baseline: previous, comparesVersions: true, showsBefore: true)
        XCTAssertTrue(properties.hasProperties)
        XCTAssertTrue(item.isEnabled)
        XCTAssertEqual(item.toolTip, localized("Document properties"))
        XCTAssertTrue(button.isEnabled)
        XCTAssertTrue(overflow.isEnabled)

        properties.update(nil)
        XCTAssertFalse(properties.hasProperties)
        XCTAssertFalse(item.isEnabled)
        XCTAssertFalse(button.isEnabled)
        XCTAssertFalse(overflow.isEnabled)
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
