import AppKit
import ReaderRendering
import XCTest
@testable import ReaderApp

@MainActor
final class ReviewSidebarTests: XCTestCase {
    private func controls(_ sidebar: ReviewSidebar) throws -> (NSSegmentedControl, NSPopUpButton, NSOutlineView) {
        let view = sidebar.view
        view.frame = NSRect(x: 0, y: 0, width: 205, height: 420)
        let tabs = try XCTUnwrap(view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        let scope = try XCTUnwrap(view.subviews.compactMap { $0 as? NSPopUpButton }.first)
        let files = try XCTUnwrap(sidebar.children.first { $0 is RepoFilesSidebar })
        let outline = try XCTUnwrap(files.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSOutlineView }.first)
        return (tabs, scope, outline)
    }

    private func activate(_ control: NSControl) throws {
        let action = try XCTUnwrap(control.action)
        XCTAssertTrue(NSApp.sendAction(action, to: control.target, from: control))
    }

    private func row(_ index: Int, in outline: NSOutlineView) throws -> NSTableCellView {
        let item = try XCTUnwrap(outline.item(atRow: index))
        return try XCTUnwrap(outline.delegate?.outlineView?(outline, viewFor: outline.outlineTableColumn,
                                                          item: item) as? NSTableCellView)
    }

    func testChangedFilesUseRepositoryFoldersAndKeepSelectionAfterRefresh() throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (tabs, scope, outline) = try controls(sidebar)
        let root = URL(fileURLWithPath: "/sample-docs", isDirectory: true)
        let removed = root.appendingPathComponent("guides/archive/Notes.md")
        let renamed = root.appendingPathComponent("guides/Notes.md")
        let current = root.appendingPathComponent("Start.md")
        sidebar.setRepositoryRoot(root.appendingPathComponent("guides", isDirectory: true))
        XCTAssertEqual(tabs.segmentCount, 2)
        XCTAssertEqual(tabs.label(forSegment: 0), localized("repository.files"))
        XCTAssertEqual(tabs.label(forSegment: 1), sidebarString("Notes"))
        XCTAssertTrue(scope.isHidden)

        let changes = [(current, "Changed"), (renamed, "Renamed"), (removed, "Removed")]
        sidebar.setChangedFiles(changes, root: root)
        XCTAssertFalse(scope.isHidden)
        XCTAssertEqual(scope.selectedItem?.title, sidebarString("All files"))
        sidebar.revealFile(removed)
        scope.selectItem(withTitle: sidebarString("Changed files"))
        try activate(scope)
        XCTAssertEqual(outline.numberOfRows, 5)
        XCTAssertEqual((0..<outline.numberOfRows).map { outline.level(forRow: $0) }, [0, 1, 2, 1, 0])
        XCTAssertEqual(try (0..<outline.numberOfRows).map { try row($0, in: outline).textField?.stringValue },
                       ["guides", "archive", "Notes.md", "Notes.md", "Start.md"])
        XCTAssertEqual(outline.selectedRow, 2)
        XCTAssertTrue(try row(2, in: outline).toolTip?.contains("Removed") == true)
        XCTAssertTrue(try row(3, in: outline).toolTip?.contains("Renamed") == true)

        var opened: [URL] = []
        sidebar.onOpenFile = { opened.append($0) }
        try activate(outline)
        outline.selectRowIndexes(IndexSet(integer: 3), byExtendingSelection: false)
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: 0, context: nil, characters: "\r",
                                                   charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        outline.keyDown(with: enter)
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        try activate(outline)
        XCTAssertEqual(opened, [removed, renamed])

        sidebar.setChangedFiles([(root.appendingPathComponent("drafts/Draft.md"), "Added")] + changes,
                                root: root)
        XCTAssertEqual(outline.selectedRow, 4)
        XCTAssertEqual(opened, [removed, renamed])
        sidebar.setChangedFiles([], root: root)
        XCTAssertEqual(outline.numberOfRows, 0)
        XCTAssertEqual(outline.selectedRow, -1)
        XCTAssertEqual(scope.selectedItem?.title, sidebarString("Changed files"))
        sidebar.setChangedFiles(nil)
        XCTAssertTrue(scope.isHidden)
        XCTAssertEqual(scope.selectedItem?.title, sidebarString("All files"))
    }

    func testAllFilesMergesDiskAndGitAndRespectsScopeAndNotes() async throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (tabs, scope, outline) = try controls(sidebar)
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("Guide.md")
        let clean = root.appendingPathComponent("Start.md")
        let removed = root.appendingPathComponent("old/docs/Guide.md")
        for file in [current, clean] {
            try "# Guide".write(to: file, atomically: true, encoding: .utf8)
        }
        let changes = [(current, "Changed"), (removed, "Removed")]
        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(current)
        sidebar.setChangedFiles(changes, root: root)
        for _ in 0..<100 where outline.selectedRow < 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(outline.numberOfRows, 3)
        XCTAssertEqual(outline.selectedRow, 1)
        XCTAssertTrue(try row(1, in: outline).toolTip?.contains("Changed") == true)
        XCTAssertEqual(try row(2, in: outline).textField?.stringValue, "Start.md")
        sidebar.revealFile(removed)
        XCTAssertEqual(outline.selectedRow, 2)
        var opened: URL?
        sidebar.onOpenFile = { opened = $0 }
        try activate(outline)
        XCTAssertEqual(opened, removed)

        tabs.selectedSegment = 1
        try activate(tabs)
        sidebar.setChangedFiles(changes, root: root)
        XCTAssertEqual(tabs.selectedSegment, 1)
        XCTAssertTrue(scope.isHidden)
        sidebar.setChangedFiles(changes, root: root, showChanges: true)
        XCTAssertEqual(tabs.selectedSegment, 0)
        XCTAssertEqual(scope.selectedItem?.title, sidebarString("Changed files"))
        XCTAssertEqual(outline.numberOfRows, 4)
        XCTAssertEqual(outline.selectedRow, 2)
        scope.selectItem(withTitle: sidebarString("All files"))
        try activate(scope)
        sidebar.setChangedFiles(changes, root: root)
        XCTAssertEqual(scope.selectedItem?.title, sidebarString("All files"))
        for _ in 0..<100 where outline.selectedRow < 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(outline.selectedRow, 2)
        XCTAssertEqual(outline.numberOfRows, 5)
    }

    func testStatusTransitionsDoNotResetChangedFilterOrKeepStaleBadges() throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (_, scope, outline) = try controls(sidebar)
        let root = URL(fileURLWithPath: "/sample-docs", isDirectory: true)
        let file = root.appendingPathComponent("Guide.md")
        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(file)
        sidebar.setChangedFiles([(file, "Changed")], root: root, showChanges: true)
        XCTAssertEqual(outline.selectedRow, 0)
        let files = try XCTUnwrap(sidebar.children.first { $0 is RepoFilesSidebar })
        let labels = files.view.subviews.compactMap { $0 as? NSTextField }

        sidebar.setChangedFiles(nil, root: root, loading: true)
        XCTAssertEqual(scope.indexOfSelectedItem, 1)
        XCTAssertFalse(scope.isHidden)
        XCTAssertEqual(outline.numberOfRows, 0)
        XCTAssertTrue(labels.contains { !$0.isHidden && $0.stringValue == localized("comparison.loading") })
        sidebar.setChangedFiles(nil, root: root)
        XCTAssertEqual(scope.indexOfSelectedItem, 1)
        XCTAssertTrue(labels.contains { !$0.isHidden && $0.stringValue == localized("comparison.unavailable") })
        sidebar.setChangedFiles([(file, "Added")], root: root)
        XCTAssertEqual(outline.selectedRow, 0)
        XCTAssertTrue(try row(0, in: outline).toolTip?.contains("Added") == true)
    }

    func testChangedTreeKeepsExplicitlyCollapsedBranchOnRefresh() throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (_, _, outline) = try controls(sidebar)
        let root = URL(fileURLWithPath: "/sample-docs", isDirectory: true)
        let current = root.appendingPathComponent("Start.md")
        let nested = root.appendingPathComponent("guides/Guide.md")
        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(current)
        sidebar.setChangedFiles([(current, "Changed"), (nested, "Changed")], root: root, showChanges: true)
        XCTAssertEqual(outline.numberOfRows, 3)
        let folder = try XCTUnwrap(outline.item(atRow: 0))
        outline.collapseItem(folder)
        XCTAssertEqual(outline.numberOfRows, 2)

        sidebar.setChangedFiles([(current, "Added"), (nested, "Changed")], root: root)
        XCTAssertEqual(outline.numberOfRows, 2)
        XCTAssertEqual(outline.selectedRow, 1)
        XCTAssertFalse(outline.isItemExpanded(try XCTUnwrap(outline.item(atRow: 0))))
    }

    func testRefreshRescansDiskAndKeepsBreadcrumbFolderSelected() async throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (_, _, outline) = try controls(sidebar)
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("guides", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = folder.appendingPathComponent("Guide.md")
        try "# Guide".write(to: file, atomically: true, encoding: .utf8)

        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(file)
        for _ in 0..<100 where outline.selectedRow < 0 { try await Task.sleep(for: .milliseconds(10)) }
        sidebar.revealFolder(folder)
        XCTAssertEqual(outline.selectedRow, 0)
        XCTAssertTrue(outline.isItemExpanded(try XCTUnwrap(outline.item(atRow: 0))))

        let added = folder.appendingPathComponent("Another.md")
        try "# Another".write(to: added, atomically: true, encoding: .utf8)
        sidebar.refreshFiles()
        for _ in 0..<100 where outline.numberOfRows != 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(outline.numberOfRows, 3)
        XCTAssertEqual(outline.selectedRow, 0)
        XCTAssertEqual(try row(1, in: outline).textField?.stringValue, "Another.md")

        sidebar.setChangedFiles([(file, "Changed")], root: root)
        for _ in 0..<100 where outline.numberOfRows != 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(outline.selectedRow, 0)
        XCTAssertTrue(try row(2, in: outline).toolTip?.contains("Changed") == true)
    }

    func testExpandingUnloadedDirectoryRevealsItsChildrenAndKeepsExpansion() async throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (_, _, outline) = try controls(sidebar)
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("guides", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "# Guide".write(to: folder.appendingPathComponent("Guide.md"), atomically: true, encoding: .utf8)

        sidebar.setRepositoryRoot(root)
        for _ in 0..<100 where outline.numberOfRows == 0 { try await Task.sleep(for: .milliseconds(10)) }
        let item = try XCTUnwrap(outline.item(atRow: 0))
        XCTAssertTrue(outline.isExpandable(item))
        XCTAssertTrue(outline.delegate?.outlineView?(outline, shouldExpandItem: item) == true)
        outline.expandItem(item)
        for _ in 0..<100 where outline.numberOfRows < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(outline.numberOfRows, 2)
        XCTAssertTrue(outline.isItemExpanded(item))
        XCTAssertEqual(try row(1, in: outline).textField?.stringValue, "Guide.md")

        sidebar.refreshFiles()
        for _ in 0..<100 where outline.numberOfRows < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(outline.numberOfRows, 2)
        XCTAssertTrue(outline.isItemExpanded(try XCTUnwrap(outline.item(atRow: 0))))
    }

    func testGitStatusUpdatePreservesLoadedDiskRowsAndRemovesOldGitOnlyPaths() async throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (_, _, outline) = try controls(sidebar)
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("guides", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = folder.appendingPathComponent("Guide.md")
        let removed = root.appendingPathComponent("old/Archived.md")
        try "# Guide".write(to: file, atomically: true, encoding: .utf8)

        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(file)
        for _ in 0..<100 where outline.selectedRow < 0 { try await Task.sleep(for: .milliseconds(10)) }
        sidebar.setChangedFiles([(file, "Changed"), (removed, "Removed")], root: root)
        XCTAssertEqual(outline.numberOfRows, 3)
        let directory = try XCTUnwrap(outline.item(atRow: 0) as? NSObject)
        let marked = try row(1, in: outline)
        XCTAssertTrue(marked.toolTip?.contains("Changed") == true)

        sidebar.setChangedFiles(nil, root: root, loading: true)
        XCTAssertEqual(outline.numberOfRows, 2)
        XCTAssertTrue((outline.item(atRow: 0) as? NSObject) === directory)
        XCTAssertEqual(outline.selectedRow, 1)
        XCTAssertFalse(try row(1, in: outline).toolTip?.contains("Changed") == true)

        sidebar.setChangedFiles([(file, "Added")], root: root)
        XCTAssertEqual(outline.numberOfRows, 2)
        XCTAssertEqual(outline.selectedRow, 1)
        XCTAssertTrue(try row(1, in: outline).toolTip?.contains("Added") == true)
    }

    func testNotesRestoreSelectionByIdentityWithoutSelectingAnotherPassage() throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (tabs, _, _) = try controls(sidebar)
        let anchor = try XCTUnwrap(PassageAnchor(text: "Word", selection: NSRange(location: 0, length: 4),
                                                sourceRange: nil, digest: "fixture"))
        let first = ReviewNote(anchor: anchor, comment: "First")
        let second = ReviewNote(anchor: anchor, comment: "Second")
        var selected: [UUID] = []
        sidebar.selectNote = { selected.append($0.id) }

        sidebar.display([first, second], ranges: [:], reveal: second.id)
        XCTAssertEqual(selected, [second.id])
        sidebar.display([second, first], ranges: [:])
        XCTAssertEqual(sidebar.selectedNote?.id, second.id)
        XCTAssertEqual(selected, [second.id])

        tabs.selectedSegment = 0
        try activate(tabs)
        sidebar.display([first], ranges: [:])
        tabs.selectedSegment = 1
        try activate(tabs)
        XCTAssertNil(sidebar.selectedNote)
        XCTAssertEqual(selected, [second.id])
    }
}
