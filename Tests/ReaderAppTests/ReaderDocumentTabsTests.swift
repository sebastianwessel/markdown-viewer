import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class ReaderDocumentTabsTests: XCTestCase {
    private func project() throws -> URL {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for file in ["First.md", "Second.md", "Third.md"] {
            try Data("# Welcome\n\n\(file)\n\n## Details\n".utf8).write(to: root.appendingPathComponent(file))
        }
        addTeardownBlock { @MainActor in
            for window in NSApp.windows where (window.windowController as? ReaderWindow)?.treeRoot == root {
                window.close()
            }
            try FileManager.default.removeItem(at: root)
        }
        return root
    }

    private func visibleTab(in root: URL) throws -> ReaderWindow {
        let tabs = NSApp.windows.filter { $0.isVisible && ($0.tabGroup == nil || $0.tabGroup?.selectedWindow === $0) }
            .compactMap { $0.windowController as? ReaderWindow }
        return try XCTUnwrap(tabs.first { $0.treeRoot == root })
    }

    func testOpenRevisitAndCloseToEmptyFolder() async throws {
        let root = try project()
        let app = Application()
        defer { withExtendedLifetime(app) {} }
        let first = root.appendingPathComponent("First.md")
        let second = root.appendingPathComponent("Second.md")
        let one = try XCTUnwrap(app.open(first))
        let window = try XCTUnwrap(one.window)
        XCTAssertTrue(window.tabGroup?.isTabBarVisible == true)
        XCTAssertNil(one.openedProjectRoot)
        try await captureExploreWindow(window, named: "one-file")
        one.openSidebarFile(second)
        let two = try visibleTab(in: root)
        XCTAssertEqual(two.documentURL, second)
        XCTAssertEqual(one.documentURL, first)
        XCTAssertEqual(window.tabGroup?.windows.count, 2)
        try await captureExploreWindow(try XCTUnwrap(two.window), named: "two-files")
        two.goBack(nil)
        XCTAssertTrue(window.tabGroup?.selectedWindow === window)
        one.goForward(nil)
        XCTAssertTrue(window.tabGroup?.selectedWindow === two.window)
        two.openSidebarFile(first)
        XCTAssertTrue(window.tabGroup?.selectedWindow === window)
        XCTAssertTrue(app.open(second, replacing: one) === two)
        XCTAssertEqual(window.tabGroup?.windows.count, 2)
        two.window?.performClose(nil)
        XCTAssertTrue(window.tabGroup?.selectedWindow === window)
        window.performClose(nil)
        let folder = try visibleTab(in: root)
        XCTAssertNil(folder.documentURL)
        XCTAssertNil(folder.openedProjectRoot)
        XCTAssertNil(folder.writer)
        try await captureExploreWindow(try XCTUnwrap(folder.window), named: "empty-folder")
        let split = try XCTUnwrap(folder.window?.contentViewController as? NSSplitViewController)
        XCTAssertTrue(split.splitViewItems.last?.isCollapsed == true)
        folder.openSidebarFile(second)
        XCTAssertEqual(folder.documentURL, second)
        XCTAssertTrue(folder.window?.tabGroup?.isTabBarVisible == true)
        let button = try XCTUnwrap(folder.window?.standardWindowButton(.closeButton))
        button.performClick(nil)
        try await waitForAppKit { folder.window?.isVisible != true }
        XCTAssertFalse(
            NSApp.windows.contains { $0.isVisible && ($0.windowController as? ReaderWindow)?.treeRoot == root })
    }

    func testLinksAndEditingStayWithTheirTabs() async throws {
        let root = try project()
        let app = Application()
        defer { withExtendedLifetime(app) {} }
        let first = root.appendingPathComponent("First.md")
        let second = root.appendingPathComponent("Second.md")
        let owner = try XCTUnwrap(app.open(first))
        let host = try XCTUnwrap(owner.window)
        owner.navigate(to: second, fragment: "details")
        let other = try visibleTab(in: root)
        XCTAssertEqual(other.documentURL, second)
        XCTAssertEqual(owner.documentURL, first)
        other.goBack(nil)
        XCTAssertTrue(host.tabGroup?.selectedWindow === host)
        owner.goForward(nil)
        XCTAssertTrue(host.tabGroup?.selectedWindow === other.window)
        let writing = WritingSessions()
        let writer = try writing.show(MarkdownDraft(contentsOf: second), owner: other)
        other.openSidebarFile(first)
        XCTAssertTrue(host.tabGroup?.selectedWindow === host)
        XCTAssertTrue(other.writer === writer)
        owner.openSidebarFile(second)
        XCTAssertTrue(host.tabGroup?.selectedWindow === other.window)
        XCTAssertTrue(writer.editor.insertLiteral("Added", replacing: NSRange(location: 0, length: 0)))
        other.openSidebarFile(root.appendingPathComponent("Third.md"))
        XCTAssertEqual(host.tabGroup?.windows.count, 3)
        XCTAssertTrue(writer.editor.string.hasPrefix("Added"))
        XCTAssertTrue(writer.hasChanges)
        XCTAssertFalse(try String(contentsOf: second, encoding: .utf8).hasPrefix("Added"))
    }

    func testRepeatedVisitsHaveAFiniteBackPathAndCanBranch() throws {
        let root = try project()
        let app = Application()
        defer { withExtendedLifetime(app) {} }
        let first = root.appendingPathComponent("First.md")
        let second = root.appendingPathComponent("Second.md")
        let one = try XCTUnwrap(app.open(first))
        one.openSidebarFile(second)
        let two = try visibleTab(in: root)
        two.openSidebarFile(first)
        let back = NSMenuItem(title: "", action: #selector(ReaderWindow.goBack(_:)), keyEquivalent: "")
        XCTAssertTrue(one.validateMenuItem(back))
        one.goBack(nil)
        XCTAssertTrue(try visibleTab(in: root) === two)
        two.goBack(nil)
        XCTAssertFalse(one.validateMenuItem(back))
        one.openSidebarFile(root.appendingPathComponent("Third.md"))
        let three = try visibleTab(in: root)
        three.goBack(nil)
        one.goForward(nil)
        XCTAssertTrue(try visibleTab(in: root) === three)
    }

    func testEmptyFolderBecomesFirstTabAndKeepsItsOwnScope() throws {
        let root = try project()
        let outside = try project()
        let app = Application()
        app.application(NSApp, open: [root])
        let folder = try visibleTab(in: root)
        XCTAssertNil(folder.documentURL)
        XCTAssertEqual(folder.openedProjectRoot, root)
        let first = root.appendingPathComponent("First.md")
        folder.openSidebarFile(first)
        let window = try XCTUnwrap(folder.window)
        XCTAssertEqual(folder.documentURL, first)
        XCTAssertTrue(window.tabGroup?.isTabBarVisible == true)
        XCTAssertEqual(window.tabGroup?.windows.count, 1)
        let other = try XCTUnwrap(app.open(outside.appendingPathComponent("Third.md"), replacing: folder))
        XCTAssertTrue(window.tabGroup?.selectedWindow === other.window)
        XCTAssertEqual(other.treeRoot, outside)
        XCTAssertNil(other.openedProjectRoot)
        other.goBack(nil)
        XCTAssertTrue(window.tabGroup?.selectedWindow === window)
        other.window?.close()
        window.performClose(nil)
        let empty = try visibleTab(in: root)
        XCTAssertNil(empty.documentURL)
        XCTAssertEqual(empty.openedProjectRoot, root)
        empty.showWorkspace(.comments)
        XCTAssertEqual(empty.workspaceDestination, .comments)
        empty.showWorkspace(.work)
        XCTAssertNil(empty.documentURL)
    }

    func testCancellingThenDiscardingLastDraftLeavesFolder() async throws {
        let root = try project()
        let app = Application()
        defer { withExtendedLifetime(app) {} }
        let url = root.appendingPathComponent("First.md")
        let owner = try XCTUnwrap(app.open(url))
        let window = try XCTUnwrap(owner.window)
        let writing = WritingSessions()
        let writer = try writing.show(MarkdownDraft(contentsOf: url), owner: owner)
        XCTAssertTrue(writer.editor.insertLiteral("Added", replacing: NSRange(location: 0, length: 0)))
        window.performClose(nil)
        window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: .alertSecondButtonReturn)
        try await waitForAppKit { window.attachedSheet == nil }
        XCTAssertTrue(writer.hasChanges)
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(owner.writer === writer)
        window.performClose(nil)
        window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: .alertThirdButtonReturn)
        try await waitForAppKit { !window.isVisible }
        XCTAssertNil(try visibleTab(in: root).documentURL)
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).hasPrefix("Added"))
    }

    private func waitForAppKit(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !ready() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(ready())
    }
}
