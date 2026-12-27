import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ThreePaneReaderTests: XCTestCase {
    func testIndependentSidebarTogglesKeepPathInToolbar() throws {
        _ = NSApplication.shared
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("another-long-directory-name/A Very Long Document Name.md")
        let browser = try ReaderWindow(root: root, document: file)
        defer { browser.close() }
        let window = try XCTUnwrap(browser.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        XCTAssertEqual(split.splitViewItems.count, 3)
        let files = split.splitViewItems[0]
        let document = split.splitViewItems[1]
        let outline = split.splitViewItems[2]
        if #available(macOS 26.1, *) {
            let history = try XCTUnwrap(document.bottomAlignedAccessoryViewControllers.first)
            XCTAssertEqual(history.preferredScrollEdgeEffectStyle, .soft)
            XCTAssertEqual(
                document.topAlignedAccessoryViewControllers.first?.preferredScrollEdgeEffectStyle, .soft)
        }
        let path = try XCTUnwrap(window.toolbar?.items.compactMap { $0.view as? ReaderBreadcrumb }.first)

        for width in [CGFloat(1200), 940] {
            window.setContentSize(NSSize(width: width, height: 760))
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(window.contentView?.bounds.width ?? 0, width, accuracy: 1)
            XCTAssertGreaterThan(document.viewController.view.frame.width, files.viewController.view.frame.width)
            XCTAssertGreaterThan(document.viewController.view.frame.width, outline.viewController.view.frame.width)
            XCTAssertTrue(window.toolbar?.items.contains { $0.view === path } == true)
            XCTAssertEqual(path.componentNames.last, file.lastPathComponent)
        }

        browser.toggleOutline(nil)
        XCTAssertTrue(outline.isCollapsed)
        XCTAssertFalse(files.isCollapsed)
        browser.toggleSidebar(nil)
        XCTAssertTrue(outline.isCollapsed)
        XCTAssertTrue(files.isCollapsed)
        browser.toggleOutline(nil)
        XCTAssertFalse(outline.isCollapsed)
        XCTAssertTrue(files.isCollapsed)
        browser.toggleOutline(nil)
        XCTAssertTrue(outline.isCollapsed)
        XCTAssertTrue(files.isCollapsed)

        window.setContentSize(NSSize(width: 520, height: 760))
        window.contentView?.layoutSubtreeIfNeeded()
        // AppKit may enforce a wider minimum for the native toolbar on some
        // macOS releases. Test the effective width, not an assumed frame.
        let effectiveWidth = try XCTUnwrap(window.contentView?.bounds.width)
        XCTAssertGreaterThanOrEqual(effectiveWidth, 520)
        XCTAssertTrue(outline.isCollapsed)
        XCTAssertGreaterThanOrEqual(document.viewController.view.frame.width, document.minimumThickness)
        XCTAssertLessThanOrEqual(document.viewController.view.frame.width, effectiveWidth)
        XCTAssertTrue(window.toolbar?.items.contains { $0.view === path } == true)
    }

    func testRepeatedHeadingSelectionScrollsAndParticipatesInHistory() throws {
        _ = NSApplication.shared
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("another-long-directory-name/A Very Long Document Name.md")
        let browser = try ReaderWindow(root: root, document: file)
        defer { browser.close() }
        let window = try XCTUnwrap(browser.window)
        window.setContentSize(NSSize(width: 940, height: 760))
        window.contentView?.layoutSubtreeIfNeeded()
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let outline = try XCTUnwrap(split.splitViewItems[2].viewController as? ContentsSidebar)
        let table = try XCTUnwrap(
            descendants(outline.view).compactMap { $0 as? NSTableView }.first { $0.delegate === outline })
        XCTAssertEqual(table.numberOfRows, 3)
        XCTAssertEqual(browser.reader.headings.map(\.title), ["First", "Repeat", "Repeat"])
        let initialPosition = browser.reader.contentView.bounds.origin.y

        func activateHeading(_ row: Int) throws -> CGFloat {
            // A click sends the table action. Selection notifications alone
            // deliberately skip navigation during a mouse-down event.
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(table.action), to: table.target, from: table))
            XCTAssertEqual(table.selectedRow, row)
            let reader = browser.reader
            let y = try XCTUnwrap(reader.verticalPosition(forHeading: reader.headings[row].id))
            let viewport = reader.documentVisibleRect
            XCTAssertTrue((viewport.minY...viewport.maxY).contains(y), "Heading at \(y) outside \(viewport)")
            return reader.contentView.bounds.origin.y
        }

        let first = try activateHeading(1)
        XCTAssertGreaterThan(first, initialPosition)
        let second = try activateHeading(2)
        XCTAssertGreaterThan(second, first)
        browser.goBack(nil)
        XCTAssertEqual(table.selectedRow, 1)
        XCTAssertEqual(browser.reader.contentView.bounds.origin.y, first, accuracy: 1)
        browser.goForward(nil)
        XCTAssertEqual(table.selectedRow, 2)
        XCTAssertEqual(browser.reader.contentView.bounds.origin.y, second, accuracy: 1)
    }

    func testOpeningMarkedFileActivatesComparisonFromOrdinaryFilesTree() async throws {
        _ = NSApplication.shared
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let clean = root.appendingPathComponent("Start.md")
        let changed = root.appendingPathComponent("Changed.md")
        try Data("# Start".utf8).write(to: clean)
        try Data("# Guide\n\nPrevious wording".utf8).write(to: changed)
        try git("init", "-q", in: root)
        try git("add", ".", in: root)
        try git("commit", "-qm", "base", in: root)
        try Data("# Guide\n\nCurrent wording".utf8).write(to: changed)

        let browser = try ReaderWindow(root: root, document: clean)
        defer { browser.close() }
        let window = try XCTUnwrap(browser.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        let sidebar = split.splitViewItems[0].viewController.view
        let table = try XCTUnwrap(
            descendants(sidebar).compactMap { $0 as? NSOutlineView }.first { $0.delegate is RepoFilesSidebar })
        let scope = try XCTUnwrap(descendants(sidebar).compactMap { $0 as? NSPopUpButton }.first)
        func markedRow() -> Int? {
            (0..<table.numberOfRows).first { row in
                guard let item = table.item(atRow: row),
                    let cell = table.delegate?.outlineView?(
                        table, viewFor: table.outlineTableColumn,
                        item: item) as? NSTableCellView
                else { return false }
                return cell.textField?.stringValue == changed.lastPathComponent
                    && cell.toolTip?.components(separatedBy: "\n").contains(localized("comparison.modified")) == true
            }
        }
        for _ in 0..<150 where markedRow() == nil { try await Task.sleep(for: .milliseconds(20)) }
        let row = try XCTUnwrap(markedRow())
        XCTAssertFalse(try XCTUnwrap(scope.item(at: 1)).isHidden)
        XCTAssertEqual(scope.indexOfSelectedItem, 0)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(browser.documentURL, clean)

        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let open = try XCTUnwrap(table.action)
        XCTAssertTrue(NSApp.sendAction(open, to: table.target, from: table))
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(browser.documentURL, changed)
        for _ in 0..<150 where session.focusedReader === browser.reader {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.displayMode, .sideBySide)
        let earlier = try XCTUnwrap(
            descendants(session.view).compactMap { $0 as? ReaderView }
                .first { $0 !== browser.reader && $0 !== session.focusedReader })
        XCTAssertTrue(earlier.textView.string.contains("Previous"))
        XCTAssertFalse(session.focusedReader.textView.string.contains("Previous"))
        XCTAssertTrue(session.focusedReader.textView.string.contains("Current"))
        XCTAssertEqual(scope.indexOfSelectedItem, 0)
        XCTAssertEqual(table.selectedRow, markedRow())

        browser.toggleChanges(nil)
        XCTAssertFalse(session.isActive)
        XCTAssertTrue(browser.reader.textView.string.contains("Current"))
        browser.goBack(nil)
        XCTAssertEqual(browser.documentURL, clean)
        XCTAssertFalse(session.isActive)
    }

    private func fileList(of reader: ReaderWindow) throws -> NSOutlineView {
        let split = try XCTUnwrap(reader.window?.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        return sidebar.fileList
    }

    private func names(in list: NSOutlineView) -> [String] {
        (0..<list.numberOfRows).compactMap { row in
            list.item(atRow: row).flatMap {
                list.delegate?.outlineView?(list, typeSelectStringFor: nil, item: $0)
            }
        }
    }

    private func settle(_ ready: () -> Bool) async throws {
        for _ in 0..<200 where !ready() { try await Task.sleep(for: .milliseconds(10)) }
    }

    func testPlainFolderShowsOutsideChangesOnReturnWithoutLosingItsPlace() async throws {
        _ = NSApplication.shared
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let guides = root.appendingPathComponent("Guides", isDirectory: true)
        try FileManager.default.createDirectory(at: guides, withIntermediateDirectories: false)
        let current = guides.appendingPathComponent("Welcome.md")
        let removed = guides.appendingPathComponent("Archive.md")
        let old = root.appendingPathComponent("Rota.md")
        for file in [current, removed, old] { try Data("# Page".utf8).write(to: file) }
        for index in 10..<60 { try Data().write(to: root.appendingPathComponent("Page \(index).md")) }
        let reader = try ReaderWindow(root: root, document: current)
        defer { reader.close() }
        reader.window?.setContentSize(NSSize(width: 1000, height: 500))
        let list = try fileList(of: reader)
        try await settle { names(in: list).contains("Rota.md") && list.selectedRow >= 0 }
        reader.window?.contentView?.layoutSubtreeIfNeeded()
        let folder = try XCTUnwrap(list.parent(forItem: list.item(atRow: list.selectedRow)) as? NSObject)
        let selection = try XCTUnwrap(list.item(atRow: list.selectedRow) as? NSObject)
        let clip = try XCTUnwrap(list.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 300))
        let place = clip.bounds.origin
        XCTAssertGreaterThan(place.y, 200)

        try Data("# New".utf8).write(to: guides.appendingPathComponent("Arrivals.md"))
        try FileManager.default.removeItem(at: removed)
        try FileManager.default.moveItem(at: old, to: root.appendingPathComponent("Schedule.md"))
        reader.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: reader.window))
        try await settle { names(in: list).contains("Arrivals.md") }
        let visible = names(in: list)
        XCTAssertTrue(visible.contains("Arrivals.md"))
        XCTAssertTrue(visible.contains("Schedule.md"))
        XCTAssertFalse(visible.contains("Archive.md"))
        XCTAssertFalse(visible.contains("Rota.md"))
        XCTAssertIdentical(list.item(atRow: list.selectedRow) as? NSObject, selection)
        XCTAssertIdentical(list.parent(forItem: selection) as? NSObject, folder)
        XCTAssertTrue(list.isItemExpanded(folder))
        XCTAssertEqual(clip.bounds.origin, place)
        let refresh = NSMenuItem(title: "", action: #selector(ReaderWindow.refreshChanges(_:)), keyEquivalent: "")
        XCTAssertTrue(reader.validateMenuItem(refresh))
    }

    func testSavingAListedFileKeepsTheTreeAndANewFileJoinsIt() async throws {
        _ = NSApplication.shared
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("Welcome.md")
        let other = root.appendingPathComponent("Rota.md")
        for file in [current, other] { try Data("# Page".utf8).write(to: file) }
        let reader = try ReaderWindow(root: root, document: current)
        defer { reader.close() }
        let list = try fileList(of: reader)
        try await settle { list.selectedRow >= 0 }
        func rows() -> [NSObject] { (0..<list.numberOfRows).compactMap { list.item(atRow: $0) as? NSObject } }
        let original = rows()
        let selected = list.selectedRow
        XCTAssertEqual(original.count, 3)

        try Data("# Changed".utf8).write(to: other)
        reader.markdownSaved(at: other)
        XCTAssertEqual(rows().map(ObjectIdentifier.init), original.map(ObjectIdentifier.init))
        XCTAssertEqual(list.selectedRow, selected)
        try Data("# Changed".utf8).write(to: current)
        reader.markdownSaved(at: current)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(rows().map(ObjectIdentifier.init), original.map(ObjectIdentifier.init))
        XCTAssertEqual(list.selectedRow, selected)

        let added = root.appendingPathComponent("Agenda.md")
        try Data("# Agenda".utf8).write(to: added)
        reader.markdownSaved(at: added)
        try await settle { list.numberOfRows == 4 }
        XCTAssertTrue(names(in: list).contains("Agenda.md"))
        XCTAssertTrue(original.allSatisfy { old in rows().contains { $0 === old } })
        XCTAssertIdentical(list.item(atRow: list.selectedRow) as? NSObject, original[selected])
    }

    func testReturningKeepsAFolderTheReaderCollapsed() async throws {
        _ = NSApplication.shared
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let guides = root.appendingPathComponent("Guides", isDirectory: true)
        try FileManager.default.createDirectory(at: guides, withIntermediateDirectories: false)
        let current = guides.appendingPathComponent("Welcome.md")
        try Data("# Page".utf8).write(to: current)
        let reader = try ReaderWindow(root: root, document: current)
        defer { reader.close() }
        let list = try fileList(of: reader)
        try await settle { list.selectedRow >= 0 }
        let folder = try XCTUnwrap(list.parent(forItem: list.item(atRow: list.selectedRow)))
        list.collapseItem(folder)
        try Data("# Rota".utf8).write(to: root.appendingPathComponent("Rota.md"))
        reader.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: reader.window))
        try await settle { names(in: list).contains("Rota.md") }
        XCTAssertTrue(names(in: list).contains("Rota.md"))
        XCTAssertFalse(list.isItemExpanded(folder))
    }

    func testToolbarInspectorChoiceSurvivesLeavingAnotherSurface() throws {
        _ = NSApplication.shared
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("another-long-directory-name/A Very Long Document Name.md")
        let reader = try ReaderWindow(root: root, document: file)
        defer { reader.close() }
        let split = try XCTUnwrap(reader.window?.contentViewController as? NSSplitViewController)
        let outline = try XCTUnwrap(split.splitViewItems.last)
        outline.isCollapsed = false
        reader.coverDocumentInspector(true)
        XCTAssertTrue(outline.isCollapsed)
        // The system toolbar item addresses the split view, not the window.
        for _ in 0..<2 { split.toggleInspector(nil) }
        XCTAssertTrue(outline.isCollapsed)
        reader.coverDocumentInspector(false)
        XCTAssertTrue(outline.isCollapsed)
    }

    func testExternalLinesAboveTheViewportKeepThePassageInPlace() throws {
        _ = NSApplication.shared
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("another-long-directory-name/A Very Long Document Name.md")
        let reader = try ReaderWindow(root: root, document: file)
        defer { reader.close() }
        reader.showWindow(nil)
        reader.window?.contentView?.layoutSubtreeIfNeeded()
        let surface = reader.reader
        let heading = try XCTUnwrap(surface.headings.dropFirst().first)
        let start = try XCTUnwrap(surface.verticalPosition(forHeading: heading.id))
        surface.restoreScrollPosition(NSPoint(x: 0, y: start - 40))
        func offset() throws -> CGFloat {
            try XCTUnwrap(surface.verticalPosition(forHeading: heading.id)) - surface.contentView.bounds.minY
        }
        let before = try offset()
        XCTAssertEqual(before, 40, accuracy: 1)
        let text = try String(contentsOf: file, encoding: .utf8)
        let added = (1...20).map { "Inserted paragraph \($0).\n\n" }.joined()
        try Data((added + text).utf8).write(to: file)
        reader.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: reader.window))
        XCTAssertTrue(surface.textView.string.contains("Inserted paragraph 20"))
        XCTAssertEqual(try offset(), before, accuracy: 2)
    }

    #if !APP_STORE
        func testFolderOnlyWindowTracksCheckoutChangesWhenRefocused() throws {
            _ = NSApplication.shared
            let project = try makeFixture()
            defer { try? FileManager.default.removeItem(at: project) }
            let reader = try ReaderWindow(root: project)
            defer { reader.close() }
            let window = try XCTUnwrap(reader.window?.contentViewController as? NSSplitViewController)
            let sidebar = try XCTUnwrap(window.splitViewItems.first?.viewController as? ReviewSidebar)
            let focus = Notification(name: NSWindow.didBecomeKeyNotification, object: reader.window)
            XCTAssertFalse(sidebar.repositoryNavigation.isPresent)
            try git("init", "-q", in: project)
            reader.windowDidBecomeKey(focus)
            XCTAssertTrue(sidebar.repositoryNavigation.isPresent)
            try FileManager.default.moveItem(
                at: project.appendingPathComponent(".git"), to: project.appendingPathComponent(".old-git"))
            reader.windowDidBecomeKey(focus)
            XCTAssertFalse(sidebar.repositoryNavigation.isPresent)
            XCTAssertEqual(reader.treeRoot?.path, project.path)
            XCTAssertNil(reader.documentURL)
        }

        func testSidebarFollowsNestedCheckoutWithoutReplacingTheFolder() async throws {
            _ = NSApplication.shared
            let project = try makeFixture()
            defer { try? FileManager.default.removeItem(at: project) }
            let start = project.appendingPathComponent("Start.md")
            try Data("# Start".utf8).write(to: start)
            let checkout = project.appendingPathComponent("Atlas", isDirectory: true)
            let docs = checkout.appendingPathComponent("docs/runbooks", isDirectory: true)
            try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            let rollout = docs.appendingPathComponent("rollout.md")
            try Data("# Deploy".utf8).write(to: rollout)
            try git("init", "-q", in: checkout)
            try git("add", ".", in: checkout)
            try git("commit", "-qm", "base", in: checkout)
            try Data("# Deploy safely".utf8).write(to: rollout)

            let reader = try ReaderWindow(root: project, document: start)
            defer { reader.close() }
            let window = try XCTUnwrap(reader.window?.contentViewController as? NSSplitViewController)
            let sidebar = try XCTUnwrap(window.splitViewItems.first?.viewController as? ReviewSidebar)
            let session = try XCTUnwrap(window.splitViewItems[1].viewController as? DocumentReviewSession)
            let navigation = sidebar.repositoryNavigation
            XCTAssertFalse(navigation.isPresent)
            XCTAssertEqual(reader.relatedDocumentRoot?.path, project.path)
            sidebar.onOpenFile?(rollout)
            XCTAssertEqual(reader.treeRoot?.path, project.path)
            XCTAssertEqual(reader.relatedDocumentRoot, checkout)
            XCTAssertEqual(reader.documentURL, rollout)
            XCTAssertTrue(navigation.isPresent)
            XCTAssertEqual(navigation.sections.count, 2)
            XCTAssertEqual(ReaderWindow.inferredRoot(for: rollout), checkout)
            while reader.repositoryStatus.isBusy { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertNotNil(reader.changedFiles[rollout.path])
            XCTAssertFalse(session.isActive)
            sidebar.showChangedFiles()
            sidebar.onOpenFile?(rollout)
            XCTAssertTrue(session.isActive)
            XCTAssertFalse(reader.canReviewGitHub)
            reader.goBack(nil)
            XCTAssertFalse(navigation.isPresent)
            XCTAssertFalse(session.isActive)
            XCTAssertEqual(reader.documentURL, start)
            XCTAssertEqual(reader.treeRoot?.path, project.path)
            XCTAssertEqual(reader.relatedDocumentRoot?.path, project.path)

            try git("remote", "add", "origin", "git@github.com:example/Atlas.git", in: checkout)
            reader.goForward(nil)
            for _ in 0..<150 where !reader.canReviewGitHub { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(navigation.sections.count, 3)
            XCTAssertEqual(reader.gitHubOrigin, "example/Atlas")
            XCTAssertEqual(reader.treeRoot?.path, project.path)
            XCTAssertEqual(reader.documentURL, rollout)
            let scoped = try ReaderWindow(root: docs, document: rollout)
            defer { scoped.close() }
            XCTAssertEqual(scoped.relatedDocumentRoot?.path, docs.path)
            for _ in 0..<150 where !scoped.canReviewGitHub { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(scoped.gitHubOrigin, "example/Atlas")
        }
    #endif

    private func git(_ arguments: String..., in root: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = root
        process.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testFilesDragOpensJustTheDroppedDocumentInAnotherTab() throws {
        _ = NSApplication.shared
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("another-long-directory-name/A Very Long Document Name.md")
        let file = root.appendingPathComponent("Pilot ü.md")
        let other = root.appendingPathComponent("Pilot.txt")
        for url in [file, other] { try Data("# Pilot".utf8).write(to: url) }
        let browser = try ReaderWindow(root: root, document: current)
        defer { browser.close() }
        let split = try XCTUnwrap(browser.window?.contentViewController as? NSSplitViewController)
        let drop = try XCTUnwrap(split.splitViewItems[1].viewController.view as? DocumentDropView)
        XCTAssertTrue(drop.registeredDraggedTypes.contains(.fileURL))
        let files = RepoFilesSidebar()
        _ = files.setRoot(root, changes: [file.path: .modified], changedOnly: true)
        let outline = files.keyboardTarget
        let item = try XCTUnwrap(outline.item(atRow: 0))
        let drag = try XCTUnwrap(files.outlineView(outline, pasteboardWriterForItem: item))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(pasteboard.writeObjects([drag]))
        XCTAssertEqual(drop.preview(pasteboard, actions: .copy), [])

        var opened = [URL]()
        browser.onOpenSourceTab = { [weak browser] url in
            opened.append(url)
            return browser
        }
        let initialCount = drop.subviews.count
        XCTAssertEqual(drop.preview(pasteboard, actions: .move), [])
        XCTAssertEqual(drop.preview(pasteboard, actions: [.copy, .link]), .link)
        XCTAssertEqual(drop.subviews.count, initialCount + 1)
        drop.draggingExited(nil)
        XCTAssertEqual(drop.subviews.count, initialCount)
        XCTAssertFalse(drop.open(pasteboard))
        XCTAssertEqual(drop.preview(pasteboard, actions: .copy), .copy)
        XCTAssertTrue(drop.open(pasteboard))
        XCTAssertEqual(drop.subviews.count, initialCount)
        XCTAssertEqual(opened, [file])
        XCTAssertEqual(browser.documentURL, current)
        XCTAssertEqual(try Data(contentsOf: file), Data("# Pilot".utf8))

        files.setHistoricalFile(file)
        XCTAssertNil(files.outlineView(outline, pasteboardWriterForItem: item))
        for urls in [[other], [root], [current, file]] {
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.writeObjects(urls.map { $0 as NSURL }))
            XCTAssertEqual(drop.preview(pasteboard, actions: .copy), [])
        }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([drag]))
        XCTAssertEqual(drop.preview(pasteboard, actions: .copy), .copy)
        try FileManager.default.removeItem(at: file)
        XCTAssertFalse(drop.open(pasteboard))
        XCTAssertEqual(opened, [file])
    }

    private func makeFixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        let folder = root.appendingPathComponent("another-long-directory-name", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("A Very Long Document Name.md")
        let paragraphs = (1...35).map { "Reference paragraph \($0) with a distinctive phrase.\n\n" }.joined()
        try ("# First\n\n" + paragraphs + "## Repeat\n\n" + paragraphs + "## Repeat\n\n" + paragraphs)
            .write(to: file, atomically: true, encoding: .utf8)
        return root
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
}
