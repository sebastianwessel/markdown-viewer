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
        XCTAssertFalse(scope.isHidden)
        XCTAssertTrue(scope.item(at: 1)?.isHidden == true)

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
        XCTAssertFalse(scope.isHidden)
        XCTAssertTrue(scope.item(at: 1)?.isHidden == true)
        XCTAssertEqual(scope.selectedItem?.title, sidebarString("All files"))
    }

    func testCompactAndTallFileSelectorsKeepOrderCountAndScope() throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (_, menu, _) = try controls(sidebar)
        let root = URL(fileURLWithPath: "/sample-docs", isDirectory: true)
        let file = root.appendingPathComponent("Notes.md")
        sidebar.setRepositoryRoot(root)
        sidebar.setChangedFiles([(file, "Changed")], root: root)
        sidebar.view.setFrameSize(NSSize(width: 205, height: 720))
        sidebar.view.layoutSubtreeIfNeeded()
        let stack = try XCTUnwrap(
            sidebar.view.subviews.compactMap { $0 as? NSStackView }
                .first { $0.accessibilityLabel() == sidebarString("Show files") })
        let buttons = stack.arrangedSubviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.map(\.tag), Array(0..<menu.numberOfItems))
        let changed = try XCTUnwrap(buttons.first { $0.tag == 1 })
        XCTAssertEqual(changed.title, sidebarString("Changed files") + " (1)")
        try activate(changed)
        XCTAssertEqual(changed.state, .on)
        XCTAssertEqual(menu.indexOfSelectedItem, changed.tag)
        sidebar.setChangedFiles(nil, root: root, loading: true)
        XCTAssertEqual(changed.title, sidebarString("Changed files"))
        XCTAssertEqual(changed.toolTip, localized("comparison.loading"))
        sidebar.setChangedFiles([], root: root)
        sidebar.view.setFrameSize(NSSize(width: 205, height: 420))
        sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(menu.isHidden)
        XCTAssertEqual(menu.selectedItem?.toolTip, sidebarString("Changed files") + " (0)")
        XCTAssertEqual(menu.indexOfSelectedItem, changed.tag)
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

        sidebar.revealFile(nested)
        XCTAssertEqual(outline.selectedRow, 1)
        outline.collapseItem(try XCTUnwrap(outline.item(atRow: 0)))
        sidebar.setChangedFiles([(current, "Changed"), (nested, "Added")], root: root)
        XCTAssertEqual(outline.numberOfRows, 2)
        XCTAssertEqual(outline.selectedRow, -1)
        sidebar.revealFile(nested)
        XCTAssertEqual(outline.numberOfRows, 3)
        XCTAssertEqual(outline.selectedRow, 1)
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

    func testWorkspaceShortcutsPersistInOrderAndKeepIdenticalNamesDistinct() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("API/Guide.md")
        let second = root.appendingPathComponent("Docs/Guide.md")
        for file in [first, second] {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "# Guide".write(to: file, atomically: true, encoding: .utf8)
        }
        let sidebar = ReviewSidebar(defaults: defaults)
        let (_, scope, outline) = try controls(sidebar)
        let star = try XCTUnwrap(
            sidebar.view.subviews.compactMap { $0 as? NSButton }.first { !($0 is NSPopUpButton) })
        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(first)
        try activate(star)
        XCTAssertEqual(star.state, .on)
        sidebar.revealFile(second)
        XCTAssertEqual(star.state, .off)
        scope.selectItem(withTitle: sidebarString("Recents"))
        try activate(scope)
        for _ in 0..<100 where outline.numberOfRows != 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(outline.numberOfRows, 2)
        XCTAssertEqual(outline.selectedRow, 0)
        XCTAssertTrue(try row(0, in: outline).toolTip?.contains(second.path) == true)
        XCTAssertTrue(try row(1, in: outline).toolTip?.contains(first.path) == true)

        let other = ReviewSidebar(defaults: defaults)
        let (_, otherScope, otherOutline) = try controls(other)
        other.setRepositoryRoot(root)
        otherScope.selectItem(withTitle: sidebarString("Favorites"))
        try activate(otherScope)
        for _ in 0..<100 where otherOutline.numberOfRows != 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(otherOutline.numberOfRows, 1)
        XCTAssertTrue(try row(0, in: otherOutline).toolTip?.contains(first.path) == true)
        sidebar.revealFile(first)
        try activate(star)
        for _ in 0..<100 where otherOutline.numberOfRows != 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(otherOutline.numberOfRows, 0)

        sidebar.setRepositoryRoot(second.deletingLastPathComponent())
        sidebar.revealFile(second)
        for _ in 0..<100 where outline.numberOfRows != 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(outline.numberOfRows, 1)
        XCTAssertTrue(try row(0, in: outline).toolTip?.contains(second.path) == true)
    }

    func testClearMenuClearsEveryWorkspaceWithoutChangingFavoritesOrDocument() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sidebars = [ReviewSidebar(defaults: defaults), ReviewSidebar(defaults: defaults)]
        for (index, sidebar) in sidebars.enumerated() {
            let folder = root.appendingPathComponent("Workspace-\(index)", isDirectory: true)
            let file = folder.appendingPathComponent("Guide.md")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("# Guide".utf8).write(to: file)
            let (_, scope, outline) = try controls(sidebar)
            sidebar.setRepositoryRoot(folder)
            sidebar.revealFile(file)
            let star = try XCTUnwrap(
                sidebar.view.subviews.compactMap { $0 as? NSButton }.first { !($0 is NSPopUpButton) })
            try activate(star)
            scope.selectItem(withTitle: sidebarString("Recents"))
            try activate(scope)
            for _ in 0..<100 where outline.numberOfRows != 1 { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(outline.numberOfRows, 1)
        }
        defaults.set("keep", forKey: "ReaderRecentFilesPreference")
        XCTAssertTrue(ReviewSidebar.hasRecents(defaults: defaults))
        ReviewSidebar.clearRecents(defaults: defaults)
        XCTAssertFalse(ReviewSidebar.hasRecents(defaults: defaults))
        XCTAssertEqual(defaults.string(forKey: "ReaderRecentFilesPreference"), "keep")
        for sidebar in sidebars {
            let (_, scope, outline) = try controls(sidebar)
            XCTAssertEqual(outline.numberOfRows, 0)
            XCTAssertEqual(scope.titleOfSelectedItem, sidebarString("Recents"))
            scope.selectItem(withTitle: sidebarString("Favorites"))
            try activate(scope)
            for _ in 0..<100 where outline.numberOfRows != 1 { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(outline.numberOfRows, 1)
            XCTAssertEqual(outline.selectedRow, 0)
        }
    }

    func testRecentsKeyboardTraversalKeepsOrderThroughStatusUpdatesAndResize() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sidebar = ReviewSidebar(defaults: defaults)
        let (_, scope, outline) = try controls(sidebar)
        let window = NSWindow(contentViewController: sidebar)
        defer { window.close() }
        window.setContentSize(NSSize(width: 205, height: 680))
        sidebar.setRepositoryRoot(root)
        for name in ["First.md", "Middle.md", "Last.md"] {
            let file = root.appendingPathComponent(name)
            try "# Guide".write(to: file, atomically: true, encoding: .utf8)
            sidebar.revealFile(file)
        }
        sidebar.view.layoutSubtreeIfNeeded()
        let buttons = sidebar.view.subviews.compactMap { $0 as? NSStackView }
            .flatMap(\.arrangedSubviews).compactMap { $0 as? NSButton }
        let recents = try XCTUnwrap(buttons.first { $0.title == sidebarString("Recents") })
        XCTAssertTrue(scope.isHidden)
        XCTAssertFalse(recents.isHiddenOrHasHiddenAncestor)
        try activate(recents)
        for _ in 0..<100 where outline.selectedRow != 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(outline.selectedRow, 0)
        var opened = [String]()
        sidebar.onOpenFile = { url in
            opened.append(url.lastPathComponent)
            sidebar.revealFile(url)
            sidebar.setChangedFiles([], root: root)
        }
        defer { sidebar.onOpenFile = nil }
        let down = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\u{f701}", charactersIgnoringModifiers: "\u{f701}",
                isARepeat: false, keyCode: 125))
        outline.keyDown(with: down)
        XCTAssertEqual(outline.selectedRow, 1)
        window.setContentSize(NSSize(width: 205, height: 420))
        sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(scope.isHidden)
        XCTAssertTrue(recents.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(scope.titleOfSelectedItem, sidebarString("Recents"))
        outline.keyDown(with: down)
        XCTAssertEqual(outline.selectedRow, 2)
        XCTAssertEqual(opened, ["Middle.md", "First.md"])
        scope.selectItem(withTitle: sidebarString("All files"))
        try activate(scope)
        scope.selectItem(withTitle: sidebarString("Recents"))
        try activate(scope)
        for _ in 0..<100 where outline.selectedRow != 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(outline.selectedRow, 0)
        XCTAssertEqual(try row(0, in: outline).textField?.stringValue, "First.md")
    }
}
