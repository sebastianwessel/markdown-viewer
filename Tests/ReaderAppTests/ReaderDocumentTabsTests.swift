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
        try await waitForAppKit { window.tab.accessoryView?.window === window }
        let close = try XCTUnwrap(window.tab.accessoryView as? NSButton)
        XCTAssertEqual(close.toolTip, localized("Close Tab"))
        XCTAssertTrue(close.window === window)
        one.openSidebarFile(second)
        let two = try visibleTab(in: root)
        XCTAssertEqual(two.documentURL, second)
        XCTAssertEqual(one.documentURL, first)
        XCTAssertEqual(window.tabGroup?.windows.count, 2)
        try await captureExploreWindow(try XCTUnwrap(two.window), named: "two-files")
        try await waitForAppKit { window.tab.accessoryView == nil && two.window?.tab.accessoryView == nil }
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
        try await waitForAppKit { window.tab.accessoryView?.window === window }
        try XCTUnwrap(window.tab.accessoryView as? NSButton).performClick(nil)
        let folder = try visibleTab(in: root)
        XCTAssertNil(folder.documentURL)
        XCTAssertNil(folder.window?.tab.accessoryView)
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

    func testFailedOpenLeavesStartScreenUsable() throws {
        let folder = try project()
        let reader = try ReaderWindow()
        defer { reader.close() }
        reader.showWindow(nil)
        let window = try XCTUnwrap(reader.window)
        XCTAssertThrowsError(
            try reader.openInEmptyReader(
                root: folder, document: folder.appendingPathComponent("Missing.md"), explicitFolder: false))
        XCTAssertTrue(reader.isWelcome)
        XCTAssertNil(reader.treeRoot)
        XCTAssertNil(reader.openedProjectRoot)
        XCTAssertTrue(reader.canReplaceEmptyWindow)
        let file = folder.appendingPathComponent("First.md")
        XCTAssertTrue(try reader.openInEmptyReader(root: folder, document: file, explicitFolder: false))
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(window === reader.window)
        XCTAssertEqual(reader.documentURL, file)
        XCTAssertEqual(reader.treeRoot, folder)
        XCTAssertNil(reader.openedProjectRoot)
        XCTAssertFalse(try reader.openInEmptyReader(root: folder, document: nil, explicitFolder: true))
        XCTAssertEqual(reader.documentURL, file)
    }

    func testWelcomeReusesItsWindowAcrossFolderAndFileOpens() async throws {
        let first = try project()
        let second = try project()
        let third = try project()
        let app = Application()
        let reader = try XCTUnwrap(app.openFolder(first))
        let host = try XCTUnwrap(reader.window)
        let frame = host.frame
        XCTAssertTrue(app.openFolder(second, replacing: reader) === reader)
        XCTAssertTrue(reader.window === host)
        XCTAssertEqual(reader.treeRoot, second)
        XCTAssertEqual(reader.openedProjectRoot, second)
        let file = third.appendingPathComponent("Second.md")
        XCTAssertTrue(app.open(file, replacing: reader) === reader)
        XCTAssertTrue(reader.window === host)
        XCTAssertEqual(reader.documentURL, file)
        XCTAssertEqual(reader.treeRoot, third)
        XCTAssertNil(reader.openedProjectRoot)
        XCTAssertEqual(host.frame, frame)
        XCTAssertEqual(host.tabGroup?.windows.count, 1)
        try await waitForAppKit { host.tab.accessoryView?.window === host }
        try XCTUnwrap(host.tab.accessoryView as? NSButton).performClick(nil)
        let empty = try visibleTab(in: third)
        let welcome = try XCTUnwrap(empty.window)
        let landing = first.appendingPathComponent("README.md")
        try Data("# Start".utf8).write(to: landing)
        XCTAssertTrue(app.openFolder(first, replacing: empty) === empty)
        XCTAssertTrue(empty.window === welcome)
        XCTAssertEqual(empty.documentURL, landing)
        XCTAssertEqual(empty.openedProjectRoot, first)
        XCTAssertEqual(welcome.tabGroup?.windows.count, 1)
        let sibling = try XCTUnwrap(app.openFolder(second, replacing: empty))
        XCTAssertTrue(welcome.tabGroup?.selectedWindow === sibling.window)
        XCTAssertEqual(welcome.tabGroup?.windows.count, 2)
        XCTAssertEqual(sibling.openedProjectRoot, second)
        XCTAssertEqual(empty.documentURL, landing)
    }

    func testMatchingFilenamesKeepTheirFolderWhenReturningToADraft() async throws {
        let root = try project().appendingPathComponent("Guest services", isDirectory: true)
        let app = Application()
        defer { withExtendedLifetime(app) {} }
        let pages = ["North", "South"].map { root.appendingPathComponent("Staff/" + $0 + "/Reception/Checklist.md") }
        defer {
            for window in NSApp.windows where (window.windowController as? ReaderWindow)?.treeRoot == root {
                window.close()
            }
        }
        for page in pages {
            try FileManager.default.createDirectory(
                at: page.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# Welcome guests\n\nCheck the booking and print a visitor badge.\n".utf8).write(to: page)
        }
        app.application(NSApp, open: [root])
        let first = try visibleTab(in: root)
        first.openSidebarFile(pages[0])
        let firstWindow = try XCTUnwrap(first.window)
        let writing = WritingSessions()
        let writer = try writing.show(MarkdownDraft(contentsOf: pages[0]), owner: first)
        let insertion = NSRange(location: writer.editor.string.utf16.count - 1, length: 0)
        XCTAssertTrue(writer.editor.insertLiteral(" Use the north desk.", replacing: insertion))
        first.openSidebarFile(pages[1])
        let second = try visibleTab(in: root)
        let secondWindow = try XCTUnwrap(second.window)
        func checkFolders() throws {
            let north = try XCTUnwrap(firstWindow.tab.attributedTitle?.string)
            let south = try XCTUnwrap(secondWindow.tab.attributedTitle?.string)
            XCTAssertTrue(north.contains("North"))
            XCTAssertTrue(south.contains("South"))
            XCTAssertFalse(north.contains("Staff"))
            XCTAssertFalse(north.contains("Reception"))
            XCTAssertTrue(north.contains(writingString("edited")))
            XCTAssertFalse(south.contains(writingString("edited")))
            XCTAssertEqual(firstWindow.title, secondWindow.title)
            XCTAssertEqual(firstWindow.tab.toolTip, pages[0].path)
            XCTAssertEqual(secondWindow.tab.toolTip, pages[1].path)
        }
        try checkFolders()
        try await captureExploreWindow(secondWindow, named: "same-filename")
        second.goBack(nil)
        XCTAssertTrue(firstWindow.tabGroup?.selectedWindow === firstWindow)
        try await captureExploreWindow(firstWindow, named: "same-filename-draft")
        first.showWorkspace(.comments)
        try checkFolders()
        XCTAssertTrue(
            firstWindow.tab.attributedTitle?.string.contains(ReaderWorkspaceDestination.comments.title) == true)
        firstWindow.setFrame(
            NSRect(origin: firstWindow.frame.origin, size: NSSize(width: 780, height: 540)), display: true)
        try await captureExploreWindow(firstWindow, named: "same-filename-comments")
        first.showWorkspace(.work)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertTrue(writer.editor.string.contains("north desk"))
        try checkFolders()
        try await captureExploreWindow(firstWindow, named: "same-filename-narrow")
        secondWindow.close()
        try await waitForAppKit { firstWindow.tab.attributedTitle?.string.contains("North") == false }
        try await captureExploreWindow(firstWindow, named: "single-draft")
        writer.editor.undoManager?.undo()
        XCTAssertFalse(writer.hasChanges)
        XCTAssertNil(firstWindow.tab.attributedTitle)
        XCTAssertEqual(firstWindow.title, "Checklist.md")
    }

    func testMixedProjectsOmitUnrelatedAncestorsFromTabLabels() {
        let files = [
            "/Users/author/Project/North/Docs/Guide.md",
            "/Users/author/Project/South/Docs/Guide.md",
            "/Volumes/Backup/Mirror/South/Docs/Guide.md",
        ].map { URL(fileURLWithPath: $0) }
        let labels = WorkspaceFiles.distinguishingFolders(files, compact: true)
        XCTAssertEqual(labels[files[0]], "North")
        XCTAssertEqual(labels[files[1]], "Project")
        XCTAssertEqual(labels[files[2]], "Mirror")

        let personal = URL(fileURLWithPath: "/Users/author/Documents/Guide.md")
        let mixed = WorkspaceFiles.distinguishingFolders(files + [personal], compact: true)
        XCTAssertEqual(mixed[personal], "Documents")
        XCTAssertEqual(mixed.filter { $0.key != personal }, labels)
    }

    func testLabelsFollowTheActualGroupWhenDetachingAndRenaming() async throws {
        let root = try project()
        let app = Application()
        defer { withExtendedLifetime(app) {} }
        let otherFolder = root.appendingPathComponent("Training")
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("First.md")
        let copy = otherFolder.appendingPathComponent("First.md")
        try FileManager.default.copyItem(at: url, to: copy)
        let first = try XCTUnwrap(app.open(url))
        first.openSidebarFile(copy)
        let other = try visibleTab(in: root)
        let host = try XCTUnwrap(first.window)
        let second = try XCTUnwrap(other.window)
        let group = try XCTUnwrap(host.tabGroup)
        XCTAssertTrue(second.tab.attributedTitle?.string.contains("Training") == true)
        group.removeWindow(second)
        second.makeKeyAndOrderFront(nil)
        try await waitForAppKit { host.tab.attributedTitle == nil && second.tab.attributedTitle == nil }
        XCTAssertFalse(host.tabGroup === second.tabGroup)
        host.addTabbedWindow(second, ordered: .above)
        try await waitForAppKit { host.tab.attributedTitle != nil && second.tab.attributedTitle != nil }
        let renamed = otherFolder.appendingPathComponent("Schedule.md")
        try FileManager.default.moveItem(at: copy, to: renamed)
        other.fileMoved(from: copy, to: renamed)
        XCTAssertEqual(second.title, "Schedule.md")
        XCTAssertEqual(second.tab.toolTip, renamed.path)
        XCTAssertNil(host.tab.attributedTitle)
        XCTAssertNil(second.tab.attributedTitle)
        XCTAssertEqual(first.documentURL, url)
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
