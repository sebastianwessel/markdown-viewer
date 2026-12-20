import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class WorkspaceLocationsTests: XCTestCase {
    func testWelcomeOffersFolderNavigationWithoutChoosingADocument() throws {
        _ = NSApplication.shared
        let reader = try ReaderWindow(textSize: .standard)
        defer { reader.close() }
        let split = try XCTUnwrap(reader.window?.contentViewController as? NSSplitViewController)
        let item = try XCTUnwrap(split.splitViewItems.first)
        XCTAssertFalse(item.isCollapsed)
        let sidebar = try XCTUnwrap(item.viewController as? ReviewSidebar)
        XCTAssertTrue(sidebar.locations.menu.isHidden)
        XCTAssertFalse(sidebar.locations.places.isHidden)
        let buttons = sidebar.locations.places.arrangedSubviews.compactMap { $0 as? NSButton }
        var chosen: URL?
        var requested = false
        reader.onBrowseFolder = { chosen = $0 }
        reader.onOpenFolder = { requested = true }
        XCTAssertNil(chosen)
        XCTAssertFalse(requested)
        try XCTUnwrap(buttons.first { $0.title == localized("Open Folder…") }).performClick(nil)
        XCTAssertTrue(requested)
        if ReaderDistribution.current.supportsExternalTools {
            try XCTUnwrap(buttons.first { $0.title == sidebarString("Home") }).performClick(nil)
            XCTAssertEqual(chosen, FileManager.default.homeDirectoryForCurrentUser)
        } else {
            XCTAssertEqual(buttons.count, 1)
        }
    }

    func testFolderMenuTargetsTheActiveFolderAndItsParents() throws {
        _ = NSApplication.shared
        let locations = WorkspaceLocations()
        let folder = URL(fileURLWithPath: "/sample-docs/guides", isDirectory: true)
        var chosen: URL?
        var opens = 0
        locations.openDocument = { opens += 1 }
        locations.browse = { chosen = $0 }
        locations.display(folder)
        locations.display(folder)
        XCTAssertFalse(locations.menu.isHidden)
        XCTAssertTrue(locations.places.isHidden)
        let menu = try XCTUnwrap(locations.menu.menu)
        XCTAssertEqual(menu.items.first?.title, "guides")
        XCTAssertEqual(menu.items.filter { $0.representedObject is URL }.count, 1)
        let parent = try XCTUnwrap(menu.items.first { $0.title == "sample-docs" })
        menu.performActionForItem(at: menu.index(of: parent))
        XCTAssertEqual(chosen?.path, folder.deletingLastPathComponent().path)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: localized("welcome.open")))
        XCTAssertEqual(opens, 1)
        locations.display(folder.deletingLastPathComponent())
        XCTAssertFalse(menu.items.contains { $0.representedObject is URL })
    }
}
