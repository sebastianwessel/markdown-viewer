import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ReviewSidebarTests: XCTestCase {
    private func controls(_ sidebar: ReviewSidebar) throws -> (NSPopUpButton, NSOutlineView) {
        let view = sidebar.view
        view.frame = NSRect(x: 0, y: 0, width: 205, height: 420)
        let scope = try XCTUnwrap(view.subviews.compactMap { $0 as? NSPopUpButton }.first)
        let files = try XCTUnwrap(sidebar.children.first { $0 is RepoFilesSidebar })
        let outline = try XCTUnwrap(
            files.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSOutlineView }.first)
        return (scope, outline)
    }

    private func activate(_ control: NSControl) throws {
        let action = try XCTUnwrap(control.action)
        XCTAssertTrue(NSApp.sendAction(action, to: control.target, from: control))
    }

    private func menu(at index: Int, in outline: NSOutlineView) throws -> NSMenu {
        let window = try XCTUnwrap(outline.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let rect = outline.rect(ofRow: index)
        let point = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let event = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        return try XCTUnwrap(outline.menu(for: event))
    }

    private func row(_ index: Int, in outline: NSOutlineView) throws -> NSTableCellView {
        let item = try XCTUnwrap(outline.item(atRow: index))
        return try XCTUnwrap(
            outline.delegate?.outlineView?(
                outline, viewFor: outline.outlineTableColumn,
                item: item) as? NSTableCellView)
    }

    func testCompactStatusAndNestedFoldersStayInSyncWithFilters() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = [
            "Code/Job.swift", "Docs/Archive/Notes.md", "Flows/Core/Map.mmd", "Plan.md", "Script.ts", "View.mermaid",
        ]
        for path in paths {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let sidebar = ReviewSidebar()
        let (scope, outline) = try controls(sidebar)
        let window = NSWindow(contentViewController: sidebar)
        defer { window.close() }
        var previews: [URL] = []
        sidebar.onOpenFile = { _ in XCTFail("Only Markdown should reach the reader") }
        sidebar.onPreviewDiagram = { previews.append($0) }
        sidebar.setRepositoryRoot(root)
        let notes = root.appendingPathComponent(paths[1])
        let script = root.appendingPathComponent(paths[0])
        sidebar.setChangedFiles([(notes, .modified)], root: root, other: [script.path: .added])
        let documents = sidebarString("containsDocuments")
        let changes = sidebarString("containsChanges")
        for _ in 0..<200 {
            if outline.numberOfRows == 6, try row(2, in: outline).toolTip?.contains(documents) == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(outline.numberOfRows, 6)
        try await captureExploreWindow(window, named: "files-status")
        let code = try row(0, in: outline)
        XCTAssertEqual(code.textField?.textColor, .secondaryLabelColor)
        XCTAssertTrue(code.toolTip?.contains(changes) == true)
        XCTAssertFalse(code.toolTip?.contains(documents) == true)
        let docs = try row(1, in: outline)
        XCTAssertTrue(docs.toolTip?.contains(documents) == true)
        XCTAssertTrue(docs.accessibilityLabel()?.contains(changes) == true)
        XCTAssertTrue(try row(2, in: outline).toolTip?.contains(documents) == true)
        XCTAssertEqual(try row(4, in: outline).textField?.textColor, .secondaryLabelColor)
        XCTAssertEqual(outline.rect(ofRow: 0).height, outline.rect(ofRow: 3).height)
        let codeMenu = try menu(at: 4, in: outline)
        XCTAssertEqual(
            codeMenu.items.map(\.title), [localized("Show in Finder"), localized("copyPath", table: "Files")])
        outline.selectRowIndexes([4], byExtendingSelection: false)
        try activate(outline)
        let down = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{f701}",
                charactersIgnoringModifiers: "\u{f701}", isARepeat: false, keyCode: 125))
        outline.keyDown(with: down)
        XCTAssertEqual(outline.selectedRow, 5)
        XCTAssertTrue(previews.isEmpty)
        try activate(outline)
        XCTAssertEqual(previews, [root.appendingPathComponent("View.mermaid")])
        sidebar.setChangedFiles([], root: root)
        XCTAssertFalse(try row(0, in: outline).toolTip?.contains(changes) == true)
        XCTAssertFalse(try row(1, in: outline).toolTip?.contains(changes) == true)
        XCTAssertTrue(try row(1, in: outline).toolTip?.contains(documents) == true)
        sidebar.setHistoricalFile(notes)
        let history = sidebarString("containsHistoricalFile")
        XCTAssertTrue(try row(1, in: outline).toolTip?.contains(history) == true)
        XCTAssertFalse(try row(1, in: outline).toolTip?.contains(changes) == true)
        XCTAssertFalse(try row(2, in: outline).toolTip?.contains(history) == true)
        sidebar.showChangedFiles()
        XCTAssertEqual(outline.numberOfRows, 0)
        sidebar.setChangedFiles([(notes, .deleted)], root: root, other: [script.path: .modified], showChanges: true)
        XCTAssertEqual(scope.selectedItem?.title, sidebarString("Changed files"))
        XCTAssertEqual(outline.numberOfRows, 3)
        try await captureExploreWindow(window, named: "files-changes")
        for i in [0, 1] {
            XCTAssertTrue(try row(i, in: outline).toolTip?.contains(changes) == true)
            XCTAssertTrue(try row(i, in: outline).toolTip?.contains(history) == true)
        }
        XCTAssertTrue(try row(2, in: outline).accessibilityLabel()?.contains(sidebarString("historicalFile")) == true)
        sidebar.setHistoricalFile(nil)
        XCTAssertFalse(try row(1, in: outline).toolTip?.contains(history) == true)
        XCTAssertTrue(try row(1, in: outline).toolTip?.contains(changes) == true)
        XCTAssertEqual(try row(2, in: outline).textField?.stringValue, "Notes.md")
        XCTAssertTrue(try row(2, in: outline).toolTip?.contains(localized("comparison.removed")) == true)
        XCTAssertEqual(outline.rect(ofRow: 2).height, outline.rect(ofRow: 0).height)
    }

    func testFileCellReusePreservesStatusShapeAndSelectionContrast() throws {
        _ = NSApplication.shared
        let cell = FileCell()
        cell.frame = NSRect(x: 0, y: 0, width: 124, height: 28)
        let url = URL(fileURLWithPath: "/sample-docs/An exceptionally long name.md")
        func find(_ view: NSView, id: String = "fileChange") -> NSImageView? {
            if view.identifier?.rawValue == id { return view as? NSImageView }
            return view.subviews.lazy.compactMap { find($0, id: id) }.first
        }
        var shapes = Set<Data>()
        let colors: [(GitChange.Status, NSColor)] = [
            (.modified, .systemOrange), (.added, .systemGreen), (.untracked, .systemGreen),
            (.deleted, .systemRed), (.renamed, .systemPurple),
        ]
        for (status, color) in colors {
            cell.configure(
                url: url, folder: false, document: true, subdued: false,
                favorite: false, status: status, subtitle: nil)
            cell.layoutSubtreeIfNeeded()
            let badge = try XCTUnwrap(find(cell))
            XCTAssertGreaterThan(badge.frame.width, 6)
            let rect = badge.convert(badge.bounds, to: cell)
            XCTAssertLessThanOrEqual(rect.maxX, cell.bounds.maxX)
            let label = try XCTUnwrap(cell.textField)
            XCTAssertFalse(rect.intersects(label.convert(label.bounds, to: cell)))
            XCTAssertEqual(cell.textField?.accessibilityLabel(), cell.accessibilityLabel())
            XCTAssertEqual(cell.textField?.stringValue, url.lastPathComponent)
            shapes.insert(try XCTUnwrap(badge.image?.tiffRepresentation))
            cell.backgroundStyle = .emphasized
            XCTAssertEqual(cell.textField?.textColor, .alternateSelectedControlTextColor)
            XCTAssertEqual(badge.contentTintColor, color)
            XCTAssertEqual(badge.cell?.backgroundStyle, .normal)
            cell.backgroundStyle = .normal
            XCTAssertEqual(badge.contentTintColor, color)
        }
        XCTAssertEqual(shapes.count, 5)
        cell.configure(
            url: url, folder: false, document: true, subdued: false,
            favorite: false, status: .modified, subtitle: nil, historical: true)
        cell.layoutSubtreeIfNeeded()
        let clock = try XCTUnwrap(find(cell, id: "fileHistory"))
        let badge = try XCTUnwrap(find(cell))
        XCTAssertNotNil(clock.image)
        XCTAssertEqual(clock.contentTintColor, .systemTeal)
        XCTAssertEqual(badge.contentTintColor, .systemOrange)
        XCTAssertFalse(clock.convert(clock.bounds, to: cell).intersects(badge.convert(badge.bounds, to: cell)))
        XCTAssertTrue(cell.accessibilityLabel()?.contains(sidebarString("historicalFile")) == true)
        XCTAssertTrue(cell.accessibilityLabel()?.contains(localized("comparison.modified")) == true)
        cell.configure(
            url: url, folder: false, document: true, subdued: false, favorite: true, status: nil, subtitle: nil)
        XCTAssertTrue(find(cell)?.image == nil)
        XCTAssertTrue(find(cell, id: "fileHistory")?.isHidden ?? true)
        XCTAssertFalse(cell.accessibilityLabel()?.contains(sidebarString("historicalFile")) == true)
        XCTAssertTrue(cell.toolTip?.contains(sidebarString("Favorite")) == true)
        XCTAssertFalse(cell.toolTip?.contains(localized("comparison.renamed")) == true)
    }

    func testChangedFilesUseRepositoryFoldersAndKeepSelectionAfterRefresh() throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (scope, outline) = try controls(sidebar)
        let root = URL(fileURLWithPath: "/sample-docs", isDirectory: true)
        let removed = root.appendingPathComponent("guides/archive/Notes.md")
        let renamed = root.appendingPathComponent("guides/Notes.md")
        let current = root.appendingPathComponent("Start.md")
        sidebar.setRepositoryRoot(root.appendingPathComponent("guides", isDirectory: true))
        XCTAssertFalse(sidebar.view.subviews.contains { $0 is NSSegmentedControl })
        XCTAssertFalse(sidebar.notesView.isDescendant(of: sidebar.view))
        XCTAssertFalse(scope.isHidden)
        XCTAssertTrue(scope.item(at: 1)?.isHidden == true)

        let changes: [(URL, GitChange.Status)] = [(current, .modified), (renamed, .renamed), (removed, .deleted)]
        sidebar.setChangedFiles(changes, root: root)
        XCTAssertFalse(scope.isHidden)
        XCTAssertEqual(scope.selectedItem?.title, sidebarString("All files"))
        sidebar.revealFile(removed)
        scope.selectItem(withTitle: sidebarString("Changed files"))
        try activate(scope)
        XCTAssertEqual(outline.numberOfRows, 5)
        XCTAssertEqual((0..<outline.numberOfRows).map { outline.level(forRow: $0) }, [0, 1, 2, 1, 0])
        XCTAssertEqual(
            try (0..<outline.numberOfRows).map { try row($0, in: outline).textField?.stringValue },
            ["guides", "archive", "Notes.md", "Notes.md", "Start.md"])
        XCTAssertEqual(outline.selectedRow, 2)
        XCTAssertTrue(try row(2, in: outline).toolTip?.contains(localized("comparison.removed")) == true)
        XCTAssertTrue(try row(3, in: outline).toolTip?.contains(localized("comparison.renamed")) == true)

        var opened: [URL] = []
        sidebar.onOpenFile = { opened.append($0) }
        try activate(outline)
        outline.selectRowIndexes(IndexSet(integer: 3), byExtendingSelection: false)
        let enter = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        outline.keyDown(with: enter)
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        try activate(outline)
        XCTAssertEqual(opened, [removed, renamed])

        sidebar.setChangedFiles(
            [(root.appendingPathComponent("drafts/Draft.md"), .added)] + changes,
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

    func testFileDisclosureRestoresSelectionAndRespectsBackgroundRefresh() throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (_, outline) = try controls(sidebar)
        let root = URL(fileURLWithPath: "/sample-docs", isDirectory: true)
        let guide = root.appendingPathComponent("Guide.md")
        sidebar.setRepositoryRoot(root)
        sidebar.setChangedFiles([(guide, .modified)], root: root, showChanges: true)
        sidebar.repositoryNavigation.update(
            root: root, gitHubOrigin: "org/docs", baseline: .workingTree, pullNumber: nil)
        let files = sidebar.repositoryNavigation.files
        sidebar.revealFile(guide)
        XCTAssertEqual(outline.selectedRow, 3)
        outline.collapseItem(files)
        sidebar.setChangedFiles([(guide, .added)], root: root)
        XCTAssertFalse(outline.isItemExpanded(files))
        outline.expandItem(files)
        XCTAssertEqual(outline.selectedRow, 3)
        outline.collapseItem(files)
        sidebar.revealFile(guide)
        XCTAssertTrue(outline.isItemExpanded(files))
        XCTAssertEqual(outline.selectedRow, 3)
    }

    func testComparisonFooterKeepsTheEntireSelectedRowVisible() throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (_, outline) = try controls(sidebar)
        let root = URL(fileURLWithPath: "/sample-docs", isDirectory: true)
        let files = (1...24).map { root.appendingPathComponent("Guide-\($0).md") }
        sidebar.setRepositoryRoot(root)
        sidebar.setChangedFiles(files.map { ($0, .modified) }, root: root, showChanges: true)
        sidebar.repositoryNavigation.update(
            root: root, gitHubOrigin: "org/docs", baseline: .workingTree, pullNumber: nil)
        sidebar.view.layoutSubtreeIfNeeded()
        sidebar.revealFile(try XCTUnwrap(files.last))
        XCTAssertGreaterThan(outline.selectedRow, 0)
        sidebar.isComparisonActive = true
        sidebar.view.layoutSubtreeIfNeeded()
        let row = outline.rect(ofRow: outline.selectedRow)
        XCTAssertLessThanOrEqual(row.maxY, outline.visibleRect.maxY + 1)
        XCTAssertGreaterThanOrEqual(row.minY, outline.visibleRect.minY - 1)
        for index in 0..<3 {
            let disclosure = outline.frameOfOutlineCell(atRow: index)
            XCTAssertFalse(disclosure.isEmpty)
            XCTAssertEqual(disclosure.midY, outline.rect(ofRow: index).midY, accuracy: 1)
        }
    }

    func testDelayedFolderLayoutKeepsTheNewSelectionAboveTheFooter() async throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (_, outline) = try controls(sidebar)
        let root = URL(fileURLWithPath: "/sample-docs", isDirectory: true)
        let files = (1...24).map { root.appendingPathComponent("Guide-\($0).md") }
        sidebar.setRepositoryRoot(root)
        sidebar.repositoryNavigation.update(
            root: root, gitHubOrigin: "org/docs", baseline: .workingTree, pullNumber: nil)
        sidebar.isComparisonActive = true
        sidebar.setChangedFiles(nil, root: root, showChanges: true, loading: true)
        sidebar.view.layoutSubtreeIfNeeded()
        sidebar.setChangedFiles(files.map { ($0, .modified) }, root: root)
        sidebar.revealFile(files[20])
        sidebar.revealFile(files[17])
        sidebar.view.setFrameSize(NSSize(width: 205, height: 360))
        sidebar.view.layoutSubtreeIfNeeded()
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(try row(outline.selectedRow, in: outline).textField?.stringValue, files[17].lastPathComponent)
        let row = outline.rect(ofRow: outline.selectedRow)
        XCTAssertLessThanOrEqual(row.maxY, outline.visibleRect.maxY + 1)
        XCTAssertGreaterThanOrEqual(row.minY, outline.visibleRect.minY - 1)
    }

    func testFolderTitleReclaimsSpaceWithoutMovingFilterOrNewDocument() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = directory.appendingPathComponent("Gallery", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = root.appendingPathComponent("Exhibits.md")
        try Data().write(to: document)
        let sidebar = ReviewSidebar()
        sidebar.onNewDocument = { _ in }
        sidebar.checkFolder = {}
        sidebar.findFolder = {}
        let (filter, _) = try controls(sidebar)
        let window = NSWindow(contentViewController: sidebar)
        defer { window.close() }
        sidebar.setRepositoryRoot(root)
        sidebar.view.layoutSubtreeIfNeeded()
        let title = sidebar.locations.menu
        let favorite = try XCTUnwrap(
            sidebar.view.subviews.first { $0.identifier?.rawValue == "favoriteDocument" } as? NSButton)
        let create = try XCTUnwrap(sidebar.view.subviews.first { $0.identifier?.rawValue == "newDocument" })
        let initialTitle = title.frame
        let originalFilter = filter.frame
        let originalCreate = create.frame
        XCTAssertTrue(favorite.isHidden)
        XCTAssertGreaterThanOrEqual(title.frame.width, title.intrinsicContentSize.width)
        try await captureExploreWindow(window, named: "files-folder")
        sidebar.revealFile(document)
        sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(favorite.isHidden)
        XCTAssertFalse(title.frame.intersects(favorite.frame))
        XCTAssertFalse(create.frame.intersects(filter.frame))
        XCTAssertGreaterThanOrEqual(title.frame.width, title.intrinsicContentSize.width)
        XCTAssertFalse(filter.frame.intersects(favorite.frame))
        XCTAssertLessThan(title.frame.width, initialTitle.width)
        XCTAssertEqual(filter.frame, originalFilter)
        XCTAssertEqual(create.frame, originalCreate)
        try await captureExploreWindow(window, named: "files-document")
        sidebar.fileMoved(from: document, to: nil)
        sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(favorite.isHidden)
        XCTAssertEqual(title.frame, initialTitle)
    }

    func testFileFilterStaysInPlaceWhenWindowHeightChanges() throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (menu, outline) = try controls(sidebar)
        let root = URL(fileURLWithPath: "/sample-docs", isDirectory: true)
        sidebar.setRepositoryRoot(root)
        sidebar.setChangedFiles([(root.appendingPathComponent("Notes.md"), .modified)], root: root)
        XCTAssertEqual(menu.numberOfItems, 4)
        XCTAssertEqual(menu.toolTip, sidebarString("All files"))
        menu.selectItem(at: 1)
        try activate(menu)
        for height: CGFloat in [720, 420] {
            sidebar.view.setFrameSize(NSSize(width: 205, height: height))
            sidebar.view.layoutSubtreeIfNeeded()
            XCTAssertFalse(menu.isHidden)
            XCTAssertTrue(sidebar.isShowingChangedFiles)
            XCTAssertEqual(menu.selectedItem?.toolTip, sidebarString("Changed files") + " (1)")
            XCTAssertEqual(menu.toolTip, menu.selectedItem?.toolTip)
            XCTAssertEqual(outline.numberOfRows, 1)
            let location = sidebar.locations.menu.frame
            if sidebar.view.userInterfaceLayoutDirection == .rightToLeft {
                XCTAssertLessThanOrEqual(menu.frame.maxX, location.minX)
            } else {
                XCTAssertLessThanOrEqual(location.maxX, menu.frame.minX)
            }
        }
        sidebar.setChangedFiles(nil, root: root, loading: true)
        XCTAssertEqual(menu.toolTip, localized("comparison.loading"))
        menu.selectItem(at: 3)
        try activate(menu)
        XCTAssertEqual(menu.toolTip, sidebarString("Favorites"))
        XCTAssertEqual(menu.accessibilityHelp(), sidebarString("Favorites"))
    }

    func testFolderSearchTracksItsAvailabilityWhileTheFolderStaysOpen() throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        sidebar.setRepositoryRoot(URL(fileURLWithPath: "/sample-docs", isDirectory: true))
        var requests = 0
        sidebar.findFolder = { requests += 1 }
        let find = try XCTUnwrap(
            sidebar.view.subviews.compactMap { $0 as? NSStackView }
                .flatMap(\.arrangedSubviews).compactMap { $0 as? NSButton }
                .first { $0.accessibilityLabel() == flowString("find") })
        XCTAssertFalse(find.isHidden)
        try activate(find)
        XCTAssertEqual(requests, 1)
        sidebar.findFolder = nil
        XCTAssertTrue(find.isHidden)
    }

    func testAllFilesMergesDiskAndGitAndRespectsScopeAndNotes() async throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (scope, outline) = try controls(sidebar)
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
        let changes: [(URL, GitChange.Status)] = [(current, .modified), (removed, .deleted)]
        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(current)
        sidebar.setChangedFiles(changes, root: root)
        for _ in 0..<100 where outline.selectedRow < 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(outline.numberOfRows, 3)
        XCTAssertEqual(outline.selectedRow, 1)
        XCTAssertTrue(try row(1, in: outline).toolTip?.contains(localized("comparison.modified")) == true)
        XCTAssertEqual(try row(2, in: outline).textField?.stringValue, "Start.md")
        sidebar.revealFile(removed)
        XCTAssertEqual(outline.selectedRow, 2)
        var opened: URL?
        sidebar.onOpenFile = { opened = $0 }
        try activate(outline)
        XCTAssertEqual(opened, removed)

        sidebar.showNotes()
        sidebar.setChangedFiles(changes, root: root)
        XCTAssertTrue(sidebar.isShowingNotes)
        XCTAssertFalse(scope.isHidden)
        XCTAssertFalse(outline.isHiddenOrHasHiddenAncestor)
        sidebar.setChangedFiles(changes, root: root, showChanges: true)
        XCTAssertTrue(sidebar.isShowingNotes)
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
        let (scope, outline) = try controls(sidebar)
        let root = URL(fileURLWithPath: "/sample-docs", isDirectory: true)
        let file = root.appendingPathComponent("Guide.md")
        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(file)
        sidebar.setChangedFiles([(file, .modified)], root: root, showChanges: true)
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
        sidebar.setChangedFiles([(file, .added)], root: root)
        XCTAssertEqual(outline.selectedRow, 0)
        XCTAssertTrue(try row(0, in: outline).toolTip?.contains(localized("comparison.added")) == true)
    }

    func testChangedTreeKeepsExplicitlyCollapsedBranchOnRefresh() throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (_, outline) = try controls(sidebar)
        let root = URL(fileURLWithPath: "/sample-docs", isDirectory: true)
        let current = root.appendingPathComponent("Start.md")
        let nested = root.appendingPathComponent("guides/Guide.md")
        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(current)
        sidebar.setChangedFiles([(current, .modified), (nested, .modified)], root: root, showChanges: true)
        XCTAssertEqual(outline.numberOfRows, 3)
        let folder = try XCTUnwrap(outline.item(atRow: 0))
        outline.collapseItem(folder)
        XCTAssertEqual(outline.numberOfRows, 2)

        sidebar.setChangedFiles([(current, .added), (nested, .modified)], root: root)
        XCTAssertEqual(outline.numberOfRows, 2)
        XCTAssertEqual(outline.selectedRow, 1)
        XCTAssertFalse(outline.isItemExpanded(try XCTUnwrap(outline.item(atRow: 0))))

        sidebar.revealFile(nested)
        XCTAssertEqual(outline.selectedRow, 1)
        outline.collapseItem(try XCTUnwrap(outline.item(atRow: 0)))
        sidebar.setChangedFiles([(current, .modified), (nested, .added)], root: root)
        XCTAssertEqual(outline.numberOfRows, 2)
        XCTAssertEqual(outline.selectedRow, -1)
        sidebar.revealFile(nested)
        XCTAssertEqual(outline.numberOfRows, 3)
        XCTAssertEqual(outline.selectedRow, 1)
    }

    func testReviewRegressionFolderLosesLastDocument() async throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (_, outline) = try controls(sidebar)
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

        XCTAssertTrue(try row(0, in: outline).toolTip?.contains(sidebarString("containsDocuments")) == true)
        try FileManager.default.removeItem(at: file)
        sidebar.refreshFiles()
        let files = try XCTUnwrap(sidebar.children.first { $0 is RepoFilesSidebar } as? RepoFilesSidebar)
        await files.relisting?.value
        XCTAssertEqual(outline.numberOfRows, 1)
        XCTAssertFalse(try row(0, in: outline).toolTip?.contains(sidebarString("containsDocuments")) == true)

        try "# Back".write(to: file, atomically: true, encoding: .utf8)
        sidebar.refreshFiles()
        await files.relisting?.value
        XCTAssertEqual(outline.selectedRow, 0)
        XCTAssertTrue(try row(0, in: outline).toolTip?.contains(sidebarString("containsDocuments")) == true)
    }

    func testRefreshRescansDiskAndKeepsBreadcrumbFolderSelected() async throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (_, outline) = try controls(sidebar)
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

        sidebar.setChangedFiles([(file, .modified)], root: root)
        for _ in 0..<100 where outline.numberOfRows != 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(outline.selectedRow, 0)
        XCTAssertTrue(try row(2, in: outline).toolTip?.contains(localized("comparison.modified")) == true)
    }

    func testExpandingUnloadedDirectoryRevealsItsChildrenAndKeepsExpansion() async throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let (_, outline) = try controls(sidebar)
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
        let (_, outline) = try controls(sidebar)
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
        sidebar.setChangedFiles([(file, .modified), (removed, .deleted)], root: root)
        XCTAssertEqual(outline.numberOfRows, 3)
        let directory = try XCTUnwrap(outline.item(atRow: 0) as? NSObject)
        let marked = try row(1, in: outline)
        XCTAssertTrue(marked.toolTip?.contains(localized("comparison.modified")) == true)

        sidebar.setChangedFiles(nil, root: root, loading: true)
        XCTAssertEqual(outline.numberOfRows, 2)
        XCTAssertTrue((outline.item(atRow: 0) as? NSObject) === directory)
        XCTAssertEqual(outline.selectedRow, 1)
        XCTAssertFalse(try row(1, in: outline).toolTip?.contains(localized("comparison.modified")) == true)

        sidebar.setChangedFiles([(file, .added)], root: root)
        XCTAssertEqual(outline.numberOfRows, 2)
        XCTAssertEqual(outline.selectedRow, 1)
        XCTAssertTrue(try row(1, in: outline).toolTip?.contains(localized("comparison.added")) == true)
    }

    func testNotesRestoreSelectionByIdentityWithoutSelectingAnotherPassage() throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        _ = try controls(sidebar)
        let anchor = try XCTUnwrap(
            PassageAnchor(
                text: "Word", selection: NSRange(location: 0, length: 4),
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

        sidebar.setNotesVisible(false)
        sidebar.display([first], ranges: [:])
        sidebar.showNotes()
        XCTAssertNil(sidebar.selectedNote)
        XCTAssertEqual(selected, [second.id])
    }

    func testNewDocumentUsesTheSelectedLocalFolderOrCurrentFileParent() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite, isDirectory: true)
        let target = root.appendingPathComponent("Articles", isDirectory: true)
        let parent = root.appendingPathComponent("Drafts", isDirectory: true)
        let current = parent.appendingPathComponent("Guide.md")
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in [target, parent] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("# Guide".utf8).write(to: current)
        let sidebar = ReviewSidebar(defaults: defaults)
        let (_, outline) = try controls(sidebar)
        let window = NSWindow(contentViewController: sidebar)
        defer { window.close() }
        window.setContentSize(NSSize(width: 205, height: 360))
        let create = try XCTUnwrap(
            sidebar.view.subviews.first { $0.identifier?.rawValue == "newDocument" } as? NSButton)
        XCTAssertTrue(create.isHidden)
        XCTAssertNil(sidebar.draftDirectory)
        var requests: [URL] = []
        sidebar.onNewDocument = { requests.append($0) }
        sidebar.setRepositoryRoot(root)
        sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(create.isHidden)
        XCTAssertNotNil(create.image)
        XCTAssertTrue(create.toolTip?.contains("⌘N") == true)
        let locations = sidebar.locations.menu
        XCTAssertFalse(locations.visibleRect.isEmpty)
        XCTAssertFalse(
            locations.convert(locations.bounds, to: sidebar.view).intersects(
                create.convert(create.bounds, to: sidebar.view)))
        let center = NSPoint(x: create.frame.midX, y: create.frame.midY)
        XCTAssertTrue(sidebar.view.hitTest(sidebar.view.convert(center, to: sidebar.view.superview)) === create)
        XCTAssertEqual(sidebar.draftDirectory?.path, root.path)
        sidebar.revealFile(current)
        for _ in 0..<100 where outline.selectedRow != 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(outline.selectedRow, 2)
        try activate(create)
        let folderMenu = try menu(at: 0, in: outline)
        let item = try XCTUnwrap(folderMenu.item(withTitle: writingString("newDocument")))
        XCTAssertNil(item.subtitle)
        folderMenu.performActionForItem(at: folderMenu.index(of: item))
        XCTAssertEqual(outline.selectedRow, 2)
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        try activate(outline)
        try activate(create)
        XCTAssertEqual(requests.map(\.path), [parent.path, target.path, target.path])
        sidebar.onOpenSeparately = { _, _ in XCTFail("New Document should create a sibling") }
        sidebar.onRenameFile = { _ in XCTFail("New Document should leave the original in place") }
        sidebar.onTrashFile = { _ in XCTFail("New Document should leave the original in place") }
        let fileMenu = try menu(at: 2, in: outline)
        let sibling = try XCTUnwrap(fileMenu.item(withTitle: writingString("newDocument")))
        XCTAssertEqual(fileMenu.items.first?.title, sidebarString("Open in New Tab"))
        XCTAssertEqual(fileMenu.items.last?.title, localized("trash", table: "Files"))
        let rename = try XCTUnwrap(fileMenu.item(withTitle: localized("rename", table: "Files")))
        XCTAssertLessThan(fileMenu.index(of: rename), fileMenu.index(of: sibling))
        XCTAssertEqual(sibling.subtitle, parent.lastPathComponent)
        XCTAssertEqual(sibling.toolTip, parent.path)
        fileMenu.performActionForItem(at: fileMenu.index(of: sibling))
        XCTAssertEqual(requests.map(\.path), [parent.path, target.path, target.path, parent.path])
        XCTAssertEqual(outline.selectedRow, 0)
        XCTAssertEqual(sidebar.draftDirectory?.path, target.path)
        try FileManager.default.removeItem(at: target)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: root.deletingLastPathComponent())
        folderMenu.performActionForItem(at: folderMenu.index(of: item))
        XCTAssertEqual(requests.count, 4)
        XCTAssertEqual(sidebar.draftDirectory?.path, parent.path)
        try FileManager.default.removeItem(at: current)
        XCTAssertEqual(sidebar.draftDirectory?.path, root.path)
    }

    func testFolderActionsFollowTheSelectedFolderThroughRefresh() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: temporary)
        }
        let root = temporary.appendingPathComponent("Library", isDirectory: true)
        let folder = root.appendingPathComponent("Workshops", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("Welcome.md")
        try Data("# Welcome".utf8).write(to: file)
        try Data("# Schedule".utf8).write(to: folder.appendingPathComponent("Schedule.md"))
        let sidebar = ReviewSidebar(defaults: defaults)
        let (_, outline) = try controls(sidebar)
        let window = NSWindow(contentViewController: sidebar)
        defer { window.close() }
        window.setContentSize(NSSize(width: 235, height: 320))
        var drafts = [URL]()
        sidebar.onNewDocument = { drafts.append($0) }
        sidebar.onRenameFile = { _ in XCTFail("Folders cannot be renamed as documents") }
        sidebar.onTrashFile = { _ in XCTFail("Folders cannot be trashed as documents") }
        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(file)
        for _ in 0..<100 where outline.selectedRow != 1 { try await Task.sleep(for: .milliseconds(10)) }
        let menu = try menu(at: 0, in: outline)
        let copy = try XCTUnwrap(menu.item(withTitle: localized("copyPath", table: "Files")))
        let reveal = try XCTUnwrap(menu.item(withTitle: localized("Show in Finder")))
        for item in [copy, reveal] {
            let target = try XCTUnwrap(item.representedObject as? URL)
            XCTAssertEqual(target.path, folder.path)
            XCTAssertTrue(target.hasDirectoryPath)
            XCTAssertNotNil(item.image)
        }
        XCTAssertNil(menu.item(withTitle: localized("rename", table: "Files")))
        XCTAssertNil(menu.item(withTitle: localized("trash", table: "Files")))
        XCTAssertEqual(outline.selectedRow, 1)
        outline.selectRowIndexes([0], byExtendingSelection: false)
        try activate(outline)
        sidebar.setChangedFiles([(file, .modified)], root: root)
        XCTAssertEqual(outline.selectedRow, 0)
        sidebar.refreshFiles()
        for _ in 0..<100 where outline.selectedRow < 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(outline.selectedRow, 0)
        let item = try XCTUnwrap(outline.item(atRow: 0))
        XCTAssertFalse(outline.isItemExpanded(item))
        let files = try XCTUnwrap(sidebar.children.compactMap { $0 as? RepoFilesSidebar }.first)
        XCTAssertNil(files.outlineView(outline, pasteboardWriterForItem: item))
        XCTAssertTrue(window.makeFirstResponder(outline))
        let create = try XCTUnwrap(
            sidebar.view.subviews.first { $0.identifier?.rawValue == "newDocument" } as? NSButton)
        try activate(create)
        XCTAssertEqual(drafts, [folder])

        // Check the actual shortcut without touching the user's clipboard.
        let shortcut = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: copy.keyEquivalentModifierMask, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: copy.keyEquivalent,
                charactersIgnoringModifiers: copy.keyEquivalent, isARepeat: false, keyCode: 8))
        var copied = [URL]()
        let dispatch = files.fileCommand
        files.fileCommand = { command, url in
            XCTAssertEqual(command, .copyPath)
            copied.append(url)
            return true
        }
        XCTAssertTrue(outline.performKeyEquivalent(with: shortcut))
        XCTAssertEqual(copied, [folder])
        files.fileCommand = dispatch
        // The native selection material requires a compositor. Capture the
        // refreshed, unselected tree for offline layout review.
        outline.deselectAll(nil)
        try await captureExploreWindow(window, named: "files-folder-refresh")
        outline.selectRowIndexes([0], byExtendingSelection: false)
        try FileManager.default.removeItem(at: folder)
        XCTAssertNil(outline.menu(for: shortcut))
        XCTAssertEqual(sidebar.draftDirectory?.path, root.path)
    }

    func testOpeningTheClickedFileSeparatelyKeepsTheCurrentSelection() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let clicked = root.appendingPathComponent("A.md")
        let current = root.appendingPathComponent("B.md")
        for file in [clicked, current] { try Data("# File".utf8).write(to: file) }
        let sidebar = ReviewSidebar(defaults: defaults)
        let (scope, outline) = try controls(sidebar)
        let window = NSWindow(contentViewController: sidebar)
        defer { window.close() }
        var opened = [ReaderOpenDestination]()
        sidebar.onOpenFile = { _ in XCTFail("Opening separately must preserve the current reader") }
        sidebar.onOpenSeparately = { url, destination in
            XCTAssertEqual(url.path, clicked.path)
            opened.append(destination)
        }
        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(clicked)
        sidebar.revealFile(current)
        for (name, count, index) in [("All files", 2, 0), ("Recents", 2, 1), ("Favorites", 1, 0)] {
            scope.selectItem(withTitle: sidebarString(name))
            try activate(scope)
            for _ in 0..<100 where outline.numberOfRows != count { try await Task.sleep(for: .milliseconds(10)) }
            let selected = outline.selectedRow
            let menu = try menu(at: index, in: outline)
            for title in ["Open in New Tab", "Open in New Window"] {
                let item = try XCTUnwrap(
                    menu.item(withTitle: sidebarString(title)), "\(name), \(title), \(menu.items.map(\.title))")
                XCTAssertNotNil(item.image)
                menu.performActionForItem(at: menu.index(of: item))
            }
            XCTAssertEqual(outline.selectedRow, selected)
            if name == "All files" {
                let star = try XCTUnwrap(menu.item(withTitle: sidebarString("Add to Favorites")))
                menu.performActionForItem(at: menu.index(of: star))
            }
        }
        let stale = try menu(at: 0, in: outline)
        try FileManager.default.removeItem(at: clicked)
        stale.performActionForItem(at: stale.indexOfItem(withTitle: sidebarString("Open in New Tab")))
        XCTAssertEqual(opened, [.tab, .window, .tab, .window, .tab, .window])
        let missing = try menu(at: 0, in: outline)
        XCTAssertNil(missing.item(withTitle: sidebarString("Open in New Tab")))
        XCTAssertNil(missing.item(withTitle: sidebarString("Open in New Window")))
        XCTAssertNotNil(missing.item(withTitle: sidebarString("Remove from Favorites")))
    }

    func testFileCommandsTargetTheClickedOrFocusedRowAndRevalidateBeforeDispatch() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let clicked = root.appendingPathComponent("A.md")
        let current = root.appendingPathComponent("B.md")
        for file in [clicked, current] { try Data("# File".utf8).write(to: file) }
        let sidebar = ReviewSidebar(defaults: defaults)
        let (_, outline) = try controls(sidebar)
        let window = NSWindow(contentViewController: sidebar)
        defer { window.close() }
        var new: [URL] = []
        var renamed: [URL] = []
        var trashed: [URL] = []
        sidebar.onNewDocument = { new.append($0) }
        sidebar.onRenameFile = { renamed.append($0) }
        sidebar.onTrashFile = { trashed.append($0) }
        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(current)
        for _ in 0..<100 where outline.selectedRow != 1 { try await Task.sleep(for: .milliseconds(10)) }
        let context = try menu(at: 0, in: outline)
        XCTAssertNotNil(context.item(withTitle: localized("Show in Finder")))
        XCTAssertNotNil(context.item(withTitle: localized("copyPath", table: "Files")))
        let create = try XCTUnwrap(context.item(withTitle: writingString("newDocument")))
        let rename = try XCTUnwrap(context.item(withTitle: localized("rename", table: "Files")))
        let trash = try XCTUnwrap(context.item(withTitle: localized("trash", table: "Files")))
        for item in [create, rename, trash] { context.performActionForItem(at: context.index(of: item)) }
        XCTAssertEqual(outline.selectedRow, 1)
        XCTAssertEqual(new.map(\.path), [root.path])
        XCTAssertTrue(window.makeFirstResponder(outline))
        func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags, repeating: Bool = false) throws
            -> NSEvent
        {
            try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: repeating, keyCode: code))
        }
        outline.keyDown(with: try key(36, "\r", []))
        XCTAssertTrue(try outline.performKeyEquivalent(with: key(51, "\u{7f}", .command)))
        outline.keyDown(with: try key(51, "\u{7f}", .command, repeating: true))
        try FileManager.default.removeItem(at: clicked)
        try FileManager.default.createSymbolicLink(at: clicked, withDestinationURL: current)
        for item in [rename, trash] { context.performActionForItem(at: context.index(of: item)) }
        XCTAssertEqual(renamed.map(\.path), [clicked.path, current.path])
        XCTAssertEqual(trashed.map(\.path), [clicked.path, current.path])
        let missing = root.appendingPathComponent("Missing.md")
        sidebar.setChangedFiles([(missing, .deleted)], root: root, showChanges: true)
        let virtual = try menu(at: 0, in: outline)
        XCTAssertNil(virtual.item(withTitle: rename.title))
        XCTAssertNil(virtual.item(withTitle: trash.title))
        XCTAssertNil(virtual.item(withTitle: create.title))
    }

    func testMovesPreserveFavoritesAndVisibleRecentOrderAcrossReaders() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("First.md")
        let second = root.appendingPathComponent("Second.md")
        let renamed = root.appendingPathComponent("Renamed.md")
        for file in [first, second] { try Data("# File".utf8).write(to: file) }
        let recent = ReviewSidebar(defaults: defaults)
        let favorites = ReviewSidebar(defaults: defaults)
        let (recentMenu, recentRows) = try controls(recent)
        let (favoriteMenu, favoriteRows) = try controls(favorites)
        for sidebar in [recent, favorites] { sidebar.setRepositoryRoot(root) }
        recent.revealFile(first)
        let star = try XCTUnwrap(recent.view.subviews.compactMap { $0 as? NSButton }.first { !($0 is NSPopUpButton) })
        try activate(star)
        recent.revealFile(second)
        recentMenu.selectItem(withTitle: sidebarString("Recents"))
        favoriteMenu.selectItem(withTitle: sidebarString("Favorites"))
        try activate(recentMenu)
        try activate(favoriteMenu)
        recent.revealFile(first)
        try FileManager.default.moveItem(at: first, to: renamed)
        for sidebar in [recent, favorites] { sidebar.fileMoved(from: first, to: renamed) }
        for _ in 0..<100 where recentRows.numberOfRows != 2 || favoriteRows.numberOfRows != 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(try row(1, in: recentRows).textField?.stringValue, renamed.lastPathComponent)
        XCTAssertEqual(recentRows.selectedRow, 1)
        XCTAssertEqual(try row(0, in: favoriteRows).textField?.stringValue, renamed.lastPathComponent)
        XCTAssertEqual(star.state, .on)
        try FileManager.default.removeItem(at: renamed)
        for sidebar in [recent, favorites] { sidebar.fileMoved(from: renamed, to: nil) }
        for _ in 0..<100 where recentRows.numberOfRows != 1 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(try row(0, in: recentRows).textField?.stringValue, second.lastPathComponent)
        XCTAssertEqual(favoriteRows.numberOfRows, 0)
        XCTAssertFalse(star.isEnabled)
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
        let (scope, outline) = try controls(sidebar)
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
        let (otherScope, otherOutline) = try controls(other)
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
            let (scope, outline) = try controls(sidebar)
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
        XCTAssertTrue(WorkspaceFiles.hasRecents(defaults: defaults))
        WorkspaceFiles.clearRecents(defaults: defaults)
        XCTAssertFalse(WorkspaceFiles.hasRecents(defaults: defaults))
        XCTAssertEqual(defaults.string(forKey: "ReaderRecentFilesPreference"), "keep")
        for sidebar in sidebars {
            let (scope, outline) = try controls(sidebar)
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
        let (scope, outline) = try controls(sidebar)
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
        XCTAssertFalse(scope.isHidden)
        scope.selectItem(withTitle: sidebarString("Recents"))
        try activate(scope)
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
