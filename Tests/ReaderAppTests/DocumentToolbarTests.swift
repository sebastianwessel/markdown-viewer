import AppKit
import ReaderRendering
import XCTest
@testable import ReaderApp

@MainActor
final class DocumentToolbarTests: XCTestCase {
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
