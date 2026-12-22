import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class ReaderLaunchWorkspaceTests: XCTestCase {
    private func fixture() throws -> (ReaderLaunchWorkspace, URL) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        return (ReaderLaunchWorkspace(defaults: defaults), root)
    }

    func testStartupUsesOnlyAccessibleExplicitFoldersAndForgetRemovesTheRoot() throws {
        let (workspace, root) = try fixture()
        XCTAssertNil(workspace.restore(recentDocuments: []))
        workspace.remember(FileManager.default.homeDirectoryForCurrentUser)
        workspace.remember(URL(fileURLWithPath: "/", isDirectory: true))
        workspace.remember(root.appendingPathComponent("missing"))
        XCTAssertFalse(workspace.hasSavedRoot)
        workspace.remember(root)
        let reopened = ReaderLaunchWorkspace(defaults: workspace.defaults)
        XCTAssertEqual(reopened.restore(recentDocuments: [])?.path, root.path)
        reopened.clear()
        XCTAssertNil(workspace.restore(recentDocuments: []))
    }

    func testDeletedOrReplacedWorkspaceFallsBackToAnAccessibleRecentMarkdownProject() throws {
        let (workspace, root) = try fixture()
        let files = FileManager.default
        let old = root.appendingPathComponent("old", isDirectory: true)
        try files.createDirectory(at: old, withIntermediateDirectories: true)
        workspace.remember(old)
        try files.removeItem(at: old)
        try files.createSymbolicLink(at: old, withDestinationURL: root)
        XCTAssertNil(workspace.restore(recentDocuments: []))
        XCTAssertFalse(workspace.hasSavedRoot)
        let docs = root.appendingPathComponent("docs", isDirectory: true)
        try files.createDirectory(at: docs, withIntermediateDirectories: true)
        try files.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: false)
        let guide = docs.appendingPathComponent("Guide.md")
        let ignored = root.appendingPathComponent("other.png")
        try Data("Hello".utf8).write(to: guide)
        try Data().write(to: ignored)
        let recents = [ignored, root.appendingPathComponent("gone.md"), guide]
        #if !APP_STORE
            XCTAssertEqual(workspace.restore(recentDocuments: recents)?.path, root.path)
            XCTAssertEqual(ReaderLaunchWorkspace.repositoryRoot(for: docs)?.path, root.path)
            XCTAssertNil(ReaderLaunchWorkspace.repositoryRoot(for: guide))
            try files.removeItem(at: root.appendingPathComponent(".git"))
            XCTAssertNil(ReaderLaunchWorkspace.repositoryRoot(for: docs))
        #endif
        XCTAssertEqual(workspace.restore(recentDocuments: recents)?.path, docs.path)
    }

    func testBrowsingAFolderKeepsOpenDocumentsAndReusesAnEmptyReader() throws {
        _ = NSApplication.shared
        let (_, root) = try fixture()
        let document = root.appendingPathComponent("README.md")
        try Data("# Welcome".utf8).write(to: document)
        let reading = try ReaderWindow(root: root, document: document)
        defer { reading.close() }
        XCTAssertFalse(reading.canReplaceEmptyWindow)
        XCTAssertNil(Application.readerForFolder(root, among: [reading], openLandingDocument: false))
        XCTAssertTrue(Application.readerForFolder(root, among: [reading], openLandingDocument: true) === reading)

        let browsing = try ReaderWindow(root: root)
        defer { browsing.close() }
        XCTAssertNil(browsing.documentURL)
        XCTAssertTrue(browsing.canReplaceEmptyWindow)
        let windows = [reading, browsing]
        XCTAssertTrue(Application.readerForFolder(root, among: windows, openLandingDocument: false) === browsing)
        XCTAssertNil(
            Application.readerForFolder(root.deletingLastPathComponent(), among: windows, openLandingDocument: false))
        browsing.navigate(to: document)
        XCTAssertEqual(browsing.documentURL, document)
        XCTAssertFalse(browsing.canReplaceEmptyWindow)
        XCTAssertNil(Application.readerForFolder(root, among: windows, openLandingDocument: false))
    }

    func testSidebarKeepsTheVisibleProjectAcrossLinksSubfoldersAndHistory() throws {
        _ = NSApplication.shared
        let (_, base) = try fixture()
        let first = base.appendingPathComponent("Project", isDirectory: true)
        let second = base.appendingPathComponent("Project Notes", isDirectory: true)
        let nested = second.appendingPathComponent("docs/runbooks", isDirectory: true)
        let third = base.appendingPathComponent("Archive", isDirectory: true)
        for folder in [first, nested, third] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let pages = [first, second, nested, third].map { $0.appendingPathComponent("README.md") }
        for file in pages { try Data("# Page".utf8).write(to: file) }
        let reader = try ReaderWindow(root: first, document: pages[0])
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window?.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(window.splitViewItems.first?.viewController as? ReviewSidebar)
        reader.navigate(to: pages[1])
        XCTAssertEqual(reader.treeRoot, second)
        XCTAssertNil(Application.readerForFolder(first, among: [reader], openLandingDocument: true))
        sidebar.onOpenFile?(pages[2])
        XCTAssertEqual(reader.documentURL, pages[2])
        XCTAssertEqual(reader.treeRoot, second)
        XCTAssertEqual(sidebar.locations.menu.toolTip, second.path)
        reader.navigate(to: pages[3])
        XCTAssertEqual(reader.treeRoot, third)
        reader.goBack(nil)
        XCTAssertEqual(reader.documentURL, pages[2])
        XCTAssertEqual(reader.treeRoot, second)
        reader.goBack(nil)
        reader.goBack(nil)
        XCTAssertEqual(reader.treeRoot, first)
        reader.goForward(nil)
        reader.goForward(nil)
        XCTAssertEqual(reader.treeRoot, second)
        XCTAssertTrue(Application.readerForFolder(second, among: [reader], openLandingDocument: true) === reader)
        let appendix = first.appendingPathComponent("notes/appendix.md")
        try FileManager.default.createDirectory(
            at: appendix.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# Appendix".utf8).write(to: appendix)
        reader.navigate(to: appendix)
        XCTAssertEqual(reader.treeRoot, first)
    }

    func testWelcomeOffersPullRequestWithoutOpeningAPickerUntilRequested() throws {
        _ = NSApplication.shared
        let reader = try ReaderWindow(textSize: .standard)
        defer { reader.close() }
        XCTAssertTrue(reader.isWelcome)
        XCTAssertTrue(reader.canReplaceEmptyWindow)
        XCTAssertNil(reader.root)
        XCTAssertNil(reader.documentURL)
        XCTAssertNil(reader.window?.attachedSheet)
        let menu = NSMenu()
        #if !APP_STORE
            var requested = 0
            reader.onChoosePullRepository = { requested += 1 }
            reader.populateReviewMenu(menu)
            let item = try XCTUnwrap(menu.item(withTitle: PullRequestWorkspace.Action.open.title))
            XCTAssertTrue(reader.validateMenuItem(item))
            XCTAssertEqual(requested, 0)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            XCTAssertEqual(requested, 1)
        #else
            reader.populateReviewMenu(menu)
            XCTAssertNil(reader.window?.toolbar?.items.first { $0.itemIdentifier.rawValue == "openPullRequest" })
        #endif
    }

    #if !APP_STORE
        func testFolderWithoutDocumentOffersRepositorySelectionThroughToolbarAndReviewMenu() throws {
            _ = NSApplication.shared
            let (_, root) = try fixture()
            let reader = try ReaderWindow(root: root)
            defer { reader.close() }
            var requests = 0
            reader.onChoosePullRepository = { requests += 1 }
            XCTAssertFalse(reader.isWelcome)
            XCTAssertNil(reader.documentURL)
            let menu = NSMenu()
            reader.populateReviewMenu(menu)
            let action = try XCTUnwrap(menu.item(withTitle: PullRequestWorkspace.Action.open.title))
            let toolbar = try XCTUnwrap(reader.window?.toolbar)
            let pull = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "openPullRequest" })
            XCTAssertEqual(pull.action, action.action)
            XCTAssertTrue(reader.validateMenuItem(action))
            XCTAssertTrue(reader.validateToolbarItem(pull))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(pull.action), to: pull.target, from: pull))
            XCTAssertEqual(requests, 1)
            XCTAssertNil(reader.documentURL)
        }
    #endif
}
