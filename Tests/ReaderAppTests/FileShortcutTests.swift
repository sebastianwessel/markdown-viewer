import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class FileShortcutTests: XCTestCase {
    func testProjectAndChildWithTheSameNameHaveDistinctShortcuts() async throws {
        _ = NSApplication.shared
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = temporary.appendingPathComponent("Library")
        let nested = root.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let pages = [root, nested].map { $0.appendingPathComponent("Index.md") }
        for page in pages { try Data("# Index".utf8).write(to: page) }

        let sidebar = RepoFilesSidebar()
        sidebar.showShortcuts(
            pages, in: root, changes: [:], title: sidebarString("Favorites"), emptyText: "", forceReload: false)
        let outline = sidebar.keyboardTarget
        await sidebar.shortcutTask?.value
        XCTAssertEqual(outline.numberOfRows, pages.count)
        let labels = try pages.indices.map { row in
            try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true)?.accessibilityLabel())
        }
        XCTAssertNotEqual(labels.first, labels.last)
        XCTAssertTrue(labels[1].contains("Library / Library"))
    }

    func testRepeatedFilenamesStayDistinctAcrossFavoriteAndRecentViews() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite, isDirectory: true)
        let root = temporary.appendingPathComponent("Harbor", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: temporary)
        }
        let workspace = WorkspaceFiles(root: root, defaults: defaults)
        let folder = root.appendingPathComponent("Operations and training/Visitors", isDirectory: true)
        let documents = ["North", "South"].map { folder.appendingPathComponent($0 + "/Reception/Checklist.md") }
        for file in documents {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# Checklist".utf8).write(to: file)
            workspace.record(file)
            workspace.toggleFavorite(file)
        }

        let sidebar = ReviewSidebar(defaults: defaults)
        let window = NSWindow(contentViewController: sidebar)
        defer { window.close() }
        window.setContentSize(NSSize(width: 205, height: 330))
        sidebar.setRepositoryRoot(root)
        var opened = [URL]()
        var drafts = [URL]()
        sidebar.onNewDocument = { drafts.append($0) }
        sidebar.onOpenFile = { [weak sidebar] url in
            opened.append(url)
            sidebar?.revealFile(url)
        }
        window.makeKeyAndOrderFront(nil)
        let files = try XCTUnwrap(sidebar.children.compactMap { $0 as? RepoFilesSidebar }.first)
        let outline = files.keyboardTarget
        let controls = sidebar.view.subviews
        let scope = try XCTUnwrap(controls.first { $0.identifier?.rawValue == "fileScope" } as? NSPopUpButton)
        let create = try XCTUnwrap(controls.first { $0.identifier?.rawValue == "newDocument" } as? NSButton)
        func show(_ title: String) async throws {
            scope.selectItem(withTitle: sidebarString(title))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(scope.action), to: scope.target, from: scope))
            await files.shortcutTask?.value
            XCTAssertEqual(outline.numberOfRows, documents.count)
            window.contentView?.layoutSubtreeIfNeeded()
        }
        func down() throws {
            let arrow = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.function], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "\u{f701}",
                    charactersIgnoringModifiers: "\u{f701}",
                    isARepeat: false, keyCode: 125))
            outline.keyDown(with: arrow)
        }
        func checkLabels(_ expected: [URL]) throws {
            for (index, url) in expected.enumerated() {
                let cell = try XCTUnwrap(outline.view(atColumn: 0, row: index, makeIfNecessary: true) as? FileCell)
                let label = url.pathComponents.dropLast().suffix(2).joined(separator: " / ")
                XCTAssertTrue(try XCTUnwrap(cell.accessibilityLabel()).contains(label))
                XCTAssertFalse(try XCTUnwrap(cell.accessibilityLabel()).contains("Operations and training"))
                XCTAssertTrue(try XCTUnwrap(cell.toolTip).contains(url.path))
            }
        }
        try await show("Favorites")
        try checkLabels(documents)
        XCTAssertTrue(window.makeFirstResponder(outline))
        try await captureExploreWindow(window, named: "file-favorites")
        try down()
        XCTAssertEqual(opened, [documents[0]])
        try down()
        XCTAssertEqual(opened, documents)
        try await captureExploreWindow(window, named: "file-selected")
        create.performClick(nil)
        XCTAssertEqual(drafts, [documents[1].deletingLastPathComponent()])
        try await show("Recents")
        try checkLabels(documents.reversed())
        XCTAssertEqual(outline.selectedRow, 0)
        try down()
        XCTAssertEqual(opened.last, documents[0])
        try await captureExploreWindow(window, named: "file-recents")
        window.setContentSize(NSSize(width: 345, height: 430))
        try await captureExploreWindow(window, named: "file-recents-wide")
        window.setContentSize(NSSize(width: 205, height: 330))
        for file in documents { try FileManager.default.removeItem(at: file) }
        scope.selectItem(withTitle: sidebarString("Favorites"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(scope.action), to: scope.target, from: scope))
        await files.shortcutTask?.value
        let status = try XCTUnwrap(files.view.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden })
        XCTAssertEqual(outline.numberOfRows, 0)
        XCTAssertEqual(status.stringValue, localized("shortcutsUnavailable", table: "Files"))
        XCTAssertEqual(workspace.favorites, documents)
        try await captureExploreWindow(window, named: "file-favorites-missing")

        let navigation = files.repositoryNavigation
        navigation.update(root: root, gitHubOrigin: nil, baseline: .workingTree, pullNumber: nil)
        sidebar.view.layoutSubtreeIfNeeded()
        try await captureExploreWindow(window, named: "file-favorites-group")
        let position = outline.row(forItem: navigation.fileStatus)
        let message = try XCTUnwrap(outline.view(atColumn: 0, row: position, makeIfNecessary: true) as? NSTextField)
        XCTAssertEqual(message.stringValue, status.stringValue)
        func checkWrapping() throws {
            let bounds = outline.frameOfCell(atColumn: 0, row: position)
            let needed = try XCTUnwrap(message.cell).cellSize(
                forBounds: NSRect(x: 0, y: 0, width: bounds.width, height: .greatestFiniteMagnitude))
            XCTAssertEqual(message.lineBreakMode, .byWordWrapping)
            XCTAssertLessThanOrEqual(needed.height, bounds.height)
        }
        try checkWrapping()
        window.setContentSize(NSSize(width: 350, height: 330))
        sidebar.view.layoutSubtreeIfNeeded()
        try checkWrapping()
    }
}
