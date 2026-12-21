import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class WorkspaceLocationsTests: XCTestCase {
    func testRepeatedNamesKeepExactDestinationsAndOnlyShowPathsForDuplicates() throws {
        _ = NSApplication.shared
        let locations = WorkspaceLocations()
        let folder = URL(fileURLWithPath: "/sample-docs/Atlas/reference/Atlas/Guides", isDirectory: true)
        var chosen: URL?
        locations.browse = { chosen = $0 }
        locations.display(folder)
        let menu = try XCTUnwrap(locations.menu.menu)
        let rows = menu.items.filter { ($0.representedObject as? URL)?.lastPathComponent == "Atlas" }
        XCTAssertEqual(rows.count, 2)
        for item in rows {
            let destination = try XCTUnwrap(item.representedObject as? URL)
            XCTAssertNotNil(item.image)
            XCTAssertEqual(item.toolTip, destination.path)
            if #available(macOS 14.4, *) {
                XCTAssertEqual(item.title, "Atlas")
                XCTAssertEqual(item.subtitle, destination.deletingLastPathComponent().path)
            } else {
                XCTAssertTrue(item.title.contains(destination.deletingLastPathComponent().path))
            }
            menu.performActionForItem(at: menu.index(of: item))
            XCTAssertEqual(chosen, destination)
        }
        let unique = try XCTUnwrap(menu.item(withTitle: "reference"))
        if #available(macOS 14.4, *) { XCTAssertTrue(unique.subtitle?.isEmpty ?? true) }
    }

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
        var opens = 0
        reader.onBrowseFolder = { chosen = $0 }
        reader.onOpenFolder = { requested = true }
        reader.onOpenDocument = { opens += 1 }
        let favorites = try XCTUnwrap(buttons.first { $0.title == sidebarString("Finder Favorites…") })
        sidebar.view.setFrameSize(NSSize(width: 205, height: 360))
        sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(favorites.intrinsicContentSize.width, favorites.bounds.width)
        let center = NSPoint(x: favorites.bounds.midX, y: favorites.bounds.midY)
        XCTAssertTrue(sidebar.view.hitTest(favorites.convert(center, to: sidebar.view.superview)) === favorites)
        XCTAssertNotNil(favorites.image)
        XCTAssertEqual(favorites.toolTip, sidebarString("finderFavoritesHelp"))
        XCTAssertEqual(opens, 0)
        favorites.performClick(nil)
        XCTAssertEqual(opens, 1)
        XCTAssertNil(chosen)
        XCTAssertFalse(requested)
        try XCTUnwrap(buttons.first { $0.title == localized("Open Folder…") }).performClick(nil)
        XCTAssertTrue(requested)
        if ReaderDistribution.current.supportsExternalTools {
            try XCTUnwrap(buttons.first { $0.title == sidebarString("Home") }).performClick(nil)
            XCTAssertEqual(chosen, FileManager.default.homeDirectoryForCurrentUser)
        } else {
            XCTAssertEqual(buttons.count, 2)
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
        let open = try XCTUnwrap(menu.item(withTitle: localized("welcome.open")))
        XCTAssertEqual(open.toolTip, sidebarString("finderFavoritesHelp"))
        if #available(macOS 14.4, *) {
            XCTAssertEqual(open.subtitle, sidebarString("Includes Finder Favorites"))
        }
        menu.performActionForItem(at: menu.index(of: open))
        XCTAssertEqual(opens, 1)
        locations.display(folder.deletingLastPathComponent())
        XCTAssertFalse(menu.items.contains { $0.representedObject is URL })
    }
}
