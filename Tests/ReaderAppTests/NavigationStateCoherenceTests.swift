import AppKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class NavigationStateCoherenceTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let clean: URL
        let edited: URL
        let removed: URL

        init() throws {
            let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            root = folder
            clean = folder.appendingPathComponent("Clean.md")
            edited = folder.appendingPathComponent("Edited.md")
            removed = folder.appendingPathComponent("Removed.md")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try Data("# Start\n\n[Original guide](Edited.md)\n".utf8).write(to: clean)
            try Data("# Before\n\n[Old link](Removed.md)\n".utf8).write(to: edited)
            try Data("# Removed\n".utf8).write(to: removed)
            try git("init", "-q")
            try git("add", ".")
            try git("commit", "-qm", "base")
            let paragraphs = (0..<40).map { "Section \($0)\n\n" }.joined()
            try Data("# After\n\n\(paragraphs)## End\n\n\(paragraphs)".utf8).write(to: edited)
            try FileManager.default.removeItem(at: removed)
        }

        func git(_ arguments: String...) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.currentDirectoryURL = root
            process.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + arguments
            process.environment = [
                "PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
            ]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
        }
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<250 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Window did not reach expected state", file: file, line: line)
    }

    private func menuItem(_ selector: Selector) -> NSMenuItem {
        NSMenuItem(title: "", action: selector, keyEquivalent: "")
    }

    func testAskFromSelectionUsesTheOriginatingComparisonPane() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit requires a desktop session.")
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let controller = try ReaderWindow(root: files.root, document: files.edited)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1270, height: 680))
        controller.showWindow(nil)
        controller.toggleChanges(nil)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        try await waitUntil { session.isReady }
        window.contentView?.layoutSubtreeIfNeeded()
        func panes(_ view: NSView) -> [ReaderView] {
            if view.isHidden { return [] }
            if let reader = view as? ReaderView { return [reader] }
            return view.subviews.flatMap(panes)
        }
        let visible = panes(session.view)
        let previous = try XCTUnwrap(visible.first { $0.textView.string.contains("Before") })
        let current = try XCTUnwrap(visible.first { $0.textView.string.contains("After") })
        previous.textView.setSelectedRange((previous.textView.string as NSString).range(of: "Before"))
        current.textView.setSelectedRange((current.textView.string as NSString).range(of: "After"))
        for (pane, expected) in [(previous, "Before"), (current, "After")] {
            XCTAssertTrue(window.makeFirstResponder(pane.textView))
            pane.finishSelection()
            let bar = try XCTUnwrap(pane.selectionToolbar)
            XCTAssertFalse(bar.buttons.contains { $0.title == passageString("related") })
            try XCTUnwrap(bar.buttons.first { $0.title == assistantString("Ask Assistant") }).performClick(nil)
            let assistant = try XCTUnwrap(controller.activeAssistant)
            XCTAssertTrue(assistant.sharedContent.hasSuffix(expected), assistant.sharedContent)
            XCTAssertTrue(assistant.canReplaceDraft)
        }
    }

    func testToolbarFindTracksActiveRevisionAndForgetsHiddenPanes() async throws {
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let controller = try ReaderWindow(root: files.root)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let command = menuItem(#selector(ReaderWindow.findInDocument(_:)))
        command.tag = NSTextFinder.Action.nextMatch.rawValue
        XCTAssertFalse(controller.validateMenuItem(command))
        XCTAssertNil(window.toolbar?.items.first { $0 is NSSearchToolbarItem })
        controller.navigate(to: files.edited)
        let toolbar = try XCTUnwrap(window.toolbar)
        let item = try XCTUnwrap(toolbar.items.compactMap { $0 as? NSSearchToolbarItem }.first)
        let field = item.searchField
        XCTAssertTrue(field.isEnabled)
        func find(_ query: String, in reader: ReaderView) {
            field.stringValue = query
            controller.findInDocument(command)
            XCTAssertEqual(
                (reader.textView.string as NSString).substring(with: reader.textView.selectedRange()), query
            )
        }
        window.setContentSize(NSSize(width: 520, height: 480))
        window.contentView?.layoutSubtreeIfNeeded()
        command.tag = NSTextFinder.Action.showFindInterface.rawValue
        controller.findInDocument(command)
        XCTAssertTrue(try XCTUnwrap(field.currentEditor()) === window.firstResponder)
        command.tag = NSTextFinder.Action.nextMatch.rawValue
        find("After", in: controller.reader)
        controller.toggleChanges(nil)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        try await waitUntil { session.isReady }
        func panes(_ view: NSView) -> [ReaderView] {
            if view.isHidden { return [] }
            if let reader = view as? ReaderView { return [reader] }
            return view.subviews.flatMap(panes)
        }
        let previous = try XCTUnwrap(panes(session.view).first { $0 !== session.focusedReader })
        XCTAssertTrue(window.makeFirstResponder(previous.textView))
        XCTAssertTrue(window.makeFirstResponder(nil))
        find("Before", in: previous)
        controller.showInlineComparison(nil)
        find("Section", in: session.focusedReader)
        controller.navigate(to: files.clean, fromSidebar: true)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(field.stringValue, "")
        find("Start", in: controller.reader)
    }

    func testFolderFirstClickBeforeGitLoadsAndNavigationOutsideRepositoryKeepToolbarOrder() async throws {
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let external = files.root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".md")
        try Data("# Outside".utf8).write(to: external)
        defer { try? FileManager.default.removeItem(at: external) }
        let controller = try ReaderWindow(root: files.root)
        defer { controller.close() }
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        let project = try XCTUnwrap(controller.window?.toolbar)
        XCTAssertTrue(controller.window?.initialFirstResponder === sidebar.fileList)
        let toggle = try XCTUnwrap(project.items.first)
        XCTAssertTrue(toggle.isNavigational)
        XCTAssertEqual(toggle.action, #selector(ReaderWindow.toggleSidebar(_:)))
        let initiallyCollapsed = split.splitViewItems[0].isCollapsed
        for collapsed in [!initiallyCollapsed, initiallyCollapsed] {
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(toggle.action), to: toggle.target, from: toggle))
            XCTAssertEqual(split.splitViewItems[0].isCollapsed, collapsed)
            XCTAssertTrue(controller.validateToolbarItem(toggle))
            XCTAssertEqual(toggle.toolTip, localized(collapsed ? "Show Sidebar" : "Hide Sidebar"))
        }
        XCTAssertNil(project.items.first { $0.action == #selector(ReaderWindow.toggleChanges(_:)) })
        XCTAssertNil(controller.documentURL)
        XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ReaderWindow.printMarkdown(_:)))))
        sidebar.onOpenFile?(files.edited)
        try await waitUntil { session.isReady }
        XCTAssertEqual(controller.documentURL, files.edited)
        let toolbar = try XCTUnwrap(controller.window?.toolbar)
        let identifiers = toolbar.items.map(\.itemIdentifier)
        XCTAssertEqual(identifiers.first, toggle.itemIdentifier)
        let button = try XCTUnwrap(
            toolbar.items.first { $0.action == #selector(ReaderWindow.toggleChanges(_:)) }
                as? NSToolbarItemGroup)
        XCTAssertTrue(button.isEnabled)
        XCTAssertEqual(button.selectedIndex, 2)
        XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ReaderWindow.goBack(_:)))))
        controller.navigate(to: external)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(controller.availableOriginalURL, external)
        XCTAssertEqual(button.selectedIndex, 0)
        XCTAssertTrue(button.isEnabled)
        XCTAssertFalse(button.subitems[2].isEnabled)
        XCTAssertTrue(button.subitems[1].isEnabled)
        XCTAssertEqual(controller.window?.toolbar?.items.map(\.itemIdentifier), identifiers)
        controller.goBack(nil)
        try await waitUntil { session.isReady }
        XCTAssertTrue(button.isEnabled)
        XCTAssertEqual(controller.documentURL, files.edited)
        XCTAssertEqual(controller.window?.toolbar?.items.map(\.itemIdentifier), identifiers)
    }

    func testReadingChoiceKeepsChangedFilesReadableAndPRIsDirectFromFolder() async throws {
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        try files.git("remote", "add", "origin", "git@github.com:reader/docs.git")
        let controller = try ReaderWindow(root: files.root)
        defer { controller.close() }
        try await waitUntil { controller.canReviewGitHub }
        let window = try XCTUnwrap(controller.window)
        let toolbar = try XCTUnwrap(window.toolbar)
        let pull = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "openPullRequest" })
        XCTAssertTrue(controller.validateToolbarItem(pull))
        let menu = NSMenu()
        controller.populateReviewMenu(menu)
        let open = try XCTUnwrap(menu.item(withTitle: PullRequestWorkspace.Action.open.title))
        XCTAssertEqual(open.action, pull.action)
        XCTAssertTrue(controller.validateMenuItem(open))
        XCTAssertNil(toolbar.items.first { $0.itemIdentifier.rawValue == "compareDocument" })
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        controller.navigate(to: files.clean)
        let mode = try XCTUnwrap(
            window.toolbar?.items.first { $0.itemIdentifier.rawValue == "compareDocument" } as? NSToolbarItemGroup)
        mode.selectedIndex = 2
        controller.toggleChanges(mode)
        try await waitUntil { session.isReady }
        XCTAssertEqual(mode.selectedIndex, 2)
        XCTAssertTrue(sidebar.isShowingChangedFiles)
        XCTAssertNil(controller.activeCommentIntent)
        controller.toggleChanges(mode)
        XCTAssertTrue(session.isActive)
        mode.selectedIndex = 0
        controller.toggleChanges(mode)
        XCTAssertFalse(sidebar.isShowingChangedFiles)
        sidebar.onOpenFile?(files.edited)
        XCTAssertEqual(controller.documentURL, files.edited)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(mode.selectedIndex, 0)
        sidebar.showChangedFiles()
        sidebar.onOpenFile?(files.edited)
        try await waitUntil { session.isReady }
        XCTAssertEqual(mode.selectedIndex, 2)
    }

    func testOpeningPullFromFolderOrFilePinsBothSidesWithoutDisturbingLocalEdits() async throws {
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        func revision(_ ref: String) throws -> String {
            String(decoding: try GitInspection().run(["rev-parse", ref], in: files.root), as: UTF8.self)
                .trimmingCharacters(in: .newlines)
        }
        let base = try revision("HEAD")
        try files.git("switch", "-qc", "feature")
        try files.git("commit", "-qam", "Proposed edits")
        let head = try revision("HEAD")
        try files.git("switch", "-qc", "unrelated", base)
        let target = GitComparisonBranch(
            ref: "refs/remotes/origin/main", name: "origin/main", isRemote: true, pinnedCommit: base)
        let pull = GitHubReviewClient.Pull(
            number: 5, title: "Test", state: "open",
            head: .init(ref: "feature", sha: head, repo: nil),
            base: .init(ref: "main", sha: base, repo: .init(name: "reader/docs")))
        for file in [nil, files.clean] {
            let local = Data("# Local draft".utf8)
            try local.write(to: files.edited)
            let controller = try ReaderWindow(root: files.root, document: file)
            defer { controller.close() }
            let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
            let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
            let sidebar = try XCTUnwrap(split.splitViewItems[0].viewController as? ReviewSidebar)
            let inspector = try XCTUnwrap(split.splitViewItems.last?.viewController as? ContentsSidebar)
            controller.beginPullReview(in: files.root, target: target, pull: pull)
            // AppKit restores focus to the parent as the PR sheet dismisses.
            controller.windowDidBecomeKey(
                Notification(name: NSWindow.didBecomeKeyNotification, object: controller.window))
            try await waitUntil { session.isReady && controller.documentURL == files.edited }
            XCTAssertEqual(session.summaryInput?.snapshot.currentCommit, head)
            XCTAssertFalse(controller.canBeginEditing(files.edited))
            XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ReaderWindow.editMarkdown(_:)))))
            XCTAssertEqual(session.summaryInput?.snapshot.targetCommit, base)
            let pinned = try XCTUnwrap(session.summaryInput)
            WritingSessions().refreshPullStatuses(in: files.root, submitting: controller, branchesChanged: true)
            XCTAssertEqual(session.summaryInput?.id, pinned.id)
            XCTAssertEqual(session.branchReviewScope?.isReady, true)
            XCTAssertEqual(inspector.summary.pullNumber, 5)
            XCTAssertTrue(sidebar.isShowingChangedFiles)
            XCTAssertTrue(session.focusedReader.textView.string.contains("After"))
            XCTAssertNil(controller.activeCommentIntent)
            XCTAssertEqual(try Data(contentsOf: files.edited), local)

            // In-app saves refresh every other reader, including an open PR.
            let sibling = try ReaderWindow(url: files.edited)
            defer { sibling.close() }
            let writers = WritingSessions()
            writers.onSave = { controller.markdownSaved(at: $0) }
            let writer = writers.show(try MarkdownDraft(contentsOf: files.edited), owner: sibling)
            writer.editor.insertText(
                " revised", replacementRange: NSRange(location: writer.draft.text.utf16.count, length: 0))
            let saved = await withCheckedContinuation { result in
                writer.save(asCopy: false) { result.resume(returning: $0) }
            }
            XCTAssertTrue(saved)
            let current = try XCTUnwrap(session.summaryInput)
            XCTAssertEqual(current.id, pinned.id)
            XCTAssertEqual(current.snapshot.currentCommit, head)
            XCTAssertEqual(current.snapshot.targetCommit, base)
            XCTAssertEqual(current.snapshot.old, pinned.snapshot.old)
            XCTAssertEqual(current.snapshot.new, pinned.snapshot.new)
            XCTAssertTrue(session.focusedReader.textView.string.contains("After"))

            sidebar.onOpenFile?(files.removed)
            try await waitUntil { session.isReady && session.showsBefore }
            XCTAssertEqual(inspector.summary.pullNumber, 5)
            controller.goBack(nil)
            try await waitUntil { session.isReady && controller.documentURL == files.edited }
            XCTAssertEqual(session.summaryInput?.snapshot.currentCommit, head)
            controller.toggleChanges(nil)
            XCTAssertEqual(
                controller.reader.textView.string.trimmingCharacters(in: .whitespacesAndNewlines),
                "Local draft revised")
            XCTAssertNil(inspector.summary.pullNumber)
            XCTAssertEqual(try revision("HEAD"), base)
            XCTAssertEqual(try Data(contentsOf: files.edited), Data("# Local draft revised".utf8))
        }
    }

    func testLocalCommitRefreshesWorkingCopyInAnotherTabAfterItsSheetCloses() async throws {
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let controller = try ReaderWindow(url: files.edited)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        controller.toggleChanges(nil)
        try await waitUntil { session.isReady }
        let before = try XCTUnwrap(session.summaryInput)
        XCTAssertEqual(before.snapshot.change.status, .modified)
        let panel = NSPanel()
        window.beginSheet(panel, completionHandler: nil)
        try files.git("commit", "-qm", "Selected edits", "--", "Edited.md")
        let writers = WritingSessions()
        writers.openReaders = { [controller] }
        writers.refreshPullStatuses(in: files.root, submitting: nil, branchesChanged: false)
        XCTAssertEqual(session.summaryInput?.id, before.id)
        window.endSheet(panel)
        try await waitUntil { session.isHistorical && session.summaryInput?.id != before.id }
        XCTAssertEqual(session.summaryInput?.snapshot.old, before.snapshot.old)
        XCTAssertEqual(session.summaryInput?.snapshot.new, before.snapshot.new)
        XCTAssertEqual(controller.changedFiles.values.map(\.path), ["Removed.md"])
        XCTAssertEqual(session.baseline, .workingTree)
        XCTAssertEqual(controller.documentURL, files.edited)
    }

    func testEditFromWorkingCopyUsesCurrentPassageAndReturnsToComparison() async throws {
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let controller = try ReaderWindow(url: files.edited)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        let writers = WritingSessions()
        controller.onEditMarkdown = { [weak controller] url, range, source in
            guard let controller else { return }
            writers.edit(url, selection: range, source: source, owner: controller)
        }
        controller.toggleChanges(nil)
        try await waitUntil { session.isReady }
        let text = session.focusedReader.textView
        let phrase = "Section 17"
        window.makeFirstResponder(text)
        text.setSelectedRange((text.string as NSString).range(of: phrase))
        controller.editMarkdown(nil)
        try await waitUntil { controller.writer != nil }
        let editor = try XCTUnwrap(controller.writer?.editor)
        XCTAssertEqual(editor.selectedRange(), (editor.string as NSString).range(of: phrase))
        controller.toggleChanges(nil)
        try await waitUntil { session.isReady }
        XCTAssertNil(controller.writer)
        XCTAssertEqual(session.baseline, .workingTree)
        XCTAssertEqual(controller.documentURL, files.edited)
    }

    func testEditFromCleanComparisonFollowsLatestFileAndRefreshesAnExternalSave() async throws {
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        try files.git("commit", "-qm", "Documentation update", "--", "Edited.md")
        try files.git("commit", "-qam", "Unrelated deletion")
        let controller = try ReaderWindow(url: files.edited)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        let modes = try XCTUnwrap(
            window.toolbar?.items.first { $0.itemIdentifier.rawValue == "compareDocument" } as? NSToolbarItemGroup)
        let menu = menuItem(#selector(ReaderWindow.editMarkdown(_:)))
        let writers = WritingSessions()
        var receivedSelection: NSRange?
        controller.onEditMarkdown = { [weak controller] url, range, source in
            guard let controller else { return }
            receivedSelection = range
            writers.edit(url, selection: range, source: source, owner: controller)
        }
        controller.toggleChanges(nil)
        try await waitUntil { session.isReady && session.isHistorical }
        XCTAssertTrue(modes.subitems[1].isEnabled)
        XCTAssertTrue(controller.validateMenuItem(menu))
        session.timeline.bar.onSelect?(0)
        try await waitUntil { session.timeline.selectedIndex == 0 }
        XCTAssertFalse(modes.subitems[1].isEnabled)
        XCTAssertFalse(controller.validateMenuItem(menu))
        controller.editMarkdown(nil)
        XCTAssertNil(controller.writer)
        XCTAssertTrue(session.isActive)
        session.timeline.bar.onSelect?(1)
        try await waitUntil { session.timeline.selectedIndex == 1 }
        XCTAssertTrue(modes.subitems[1].isEnabled)
        let text = session.focusedReader.textView
        window.makeFirstResponder(text)
        text.setSelectedRange((text.string as NSString).range(of: "Section 17"))
        try Data("# External save".utf8).write(to: files.edited, options: .atomic)
        modes.selectedIndex = 1
        controller.toggleChanges(modes)
        try await waitUntil { controller.writer != nil }
        XCTAssertFalse(session.isActive)
        XCTAssertNil(receivedSelection)
        XCTAssertEqual(controller.writer?.editor.string, "# External save")
        XCTAssertEqual(controller.writer?.draft.fileURL, files.edited)
    }

    func testLatestSidebarActivationAndHistoryRestoreReadingAndReview() async throws {
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let controller = try ReaderWindow(url: files.clean)
        defer { controller.close() }
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        let open = try XCTUnwrap(sidebar.onOpenFile)
        let scope = try XCTUnwrap(sidebar.view.subviews.compactMap { $0 as? NSPopUpButton }.first)
        // The disk tree can be interactive before the initial asynchronous Git request finishes.
        open(files.edited)
        open(files.clean)
        try await waitUntil { scope.toolTip == nil && scope.item(at: 1)?.isHidden == false }
        XCTAssertEqual(controller.documentURL, files.clean)
        XCTAssertFalse(session.isActive)
        open(files.edited)
        XCTAssertTrue(session.isActive)
        controller.navigate(to: files.edited, fragment: "end")
        try await waitUntil { session.isReady }
        XCTAssertGreaterThan(session.focusedReader.contentView.bounds.origin.y, 100)
        XCTAssertEqual(controller.reader.contentView.bounds.origin.y, -controller.reader.contentInsets.top, accuracy: 1)
        let viewport = session.focusedReader.contentView.bounds.origin.y
        open(files.clean)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(controller.documentURL, files.clean)
        controller.goBack(nil)
        try await waitUntil { session.isReady }
        XCTAssertEqual(controller.documentURL, files.edited)
        XCTAssertEqual(session.focusedReader.contentView.bounds.origin.y, viewport, accuracy: 2)
        controller.goForward(nil)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(controller.documentURL, files.clean)
        XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ReaderWindow.goForward(_:)))))
    }

    func testBranchRenameAndMissingFilesSurviveHistoryAfterReturningToReading() async throws {
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let renamed = files.root.appendingPathComponent("Renamed.md")
        try files.git("branch", "-M", "base")
        try files.git("checkout", "-qb", "feature")
        try files.git("restore", "Edited.md")
        try files.git("mv", "Edited.md", "Renamed.md")
        try files.git("add", ".")
        try files.git("commit", "-qm", "Rename and remove")
        let controller = try ReaderWindow(url: files.clean)
        defer { controller.close() }
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        let scope = try XCTUnwrap(sidebar.view.subviews.compactMap { $0 as? NSPopUpButton }.first)
        controller.toggleChanges(nil)
        XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ReaderWindow.printMarkdown(_:)))))
        try await waitUntil { session.isReady }
        let base = GitComparisonBaseline.branch("refs/heads/base")
        let menu = try XCTUnwrap(controller.comparisonBaselineMenu())
        let branch = try XCTUnwrap(menu.items.first { $0.representedObject as? GitComparisonBaseline == base })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(branch.action), to: branch.target, from: branch))
        try await waitUntil { session.isReady && session.baseline == base }
        scope.selectItem(at: 1)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(scope.action), to: scope.target, from: scope))
        func follow(_ label: String) throws {
            let surface = session.focusedReader
            let text = try XCTUnwrap(surface.textView.textStorage)
            let range = text.mutableString.range(of: label)
            let position = try XCTUnwrap(range.location == NSNotFound ? nil : range.location)
            let url = try XCTUnwrap(text.attribute(.link, at: position, effectiveRange: nil) as? URL)
            XCTAssertTrue(surface.textView(surface.textView, clickedOnLink: url, at: position))
        }
        try follow("Original guide")
        try await waitUntil { session.isReady && controller.documentURL == renamed }
        XCTAssertEqual(session.focusedReader.headings.first?.title, "Before")
        try follow("Old link")
        try await waitUntil { session.isReady && session.showsBefore }
        XCTAssertEqual(session.focusedReader.headings.first?.title, "Removed")
        XCTAssertNil(controller.availableOriginalURL)
        XCTAssertEqual(scope.indexOfSelectedItem, 1)
        scope.selectItem(at: 0)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(scope.action), to: scope.target, from: scope))
        sidebar.onOpenFile?(files.clean)
        XCTAssertFalse(session.isActive)
        try await waitUntil { scope.toolTip == nil }
        controller.goBack(nil)
        try await waitUntil { session.isReady && session.showsBefore }
        XCTAssertEqual(controller.documentURL, files.removed)
        XCTAssertEqual(session.baseline, base)
        XCTAssertNil(controller.availableOriginalURL)
        XCTAssertEqual(session.focusedReader.headings.first?.title, "Removed")
        controller.goForward(nil)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(controller.availableOriginalURL, files.clean)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.removed.path))
    }

    func testUnreadableWorkingCopyNeverTrapsUserInReview() async throws {
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let controller = try ReaderWindow(url: files.edited)
        defer { controller.close() }
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        controller.toggleChanges(nil)
        try await waitUntil { session.isReady }
        try Data([0xFF, 0xFE, 0xFF]).write(to: files.edited)
        controller.toggleChanges(nil)
        XCTAssertFalse(session.isActive)
        XCTAssertNil(controller.window?.attachedSheet)
        XCTAssertNil(controller.availableOriginalURL)
        XCTAssertNil(controller.editor)
        XCTAssertNil(controller.sharingPicker)
        XCTAssertTrue(controller.reader.textView.string.contains(localized("reader.unsupportedFile")))
        XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ReaderWindow.printMarkdown(_:)))))
        try Data("# Valid again".utf8).write(to: files.edited)
        controller.refreshChanges(nil)
        XCTAssertEqual(controller.reader.headings.first?.title, "Valid again")
        XCTAssertEqual(controller.availableOriginalURL, files.edited)
    }

    func testReadTimelineIsAbsentOutsideGit() throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try Data("# Outside".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let controller = try ReaderWindow(url: file)
        defer { controller.close() }
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        XCTAssertNil(session.timeline.discovery)
        XCTAssertNil(session.timeline.bar.superview)
        XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ReaderWindow.showFileHistory))))
        let text = controller.reader.textView
        text.setSelectedRange(NSRange(location: 0, length: 1))
        XCTAssertNil(controller.reader.selectionHistory?())
        XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ReaderWindow.showParagraphHistory))))
    }

    #if !APP_STORE
        func testReadTimelineOnlyOffersDistinctVersionsAndDiscardsStaleHistory() async throws {
            _ = NSApplication.shared
            let files = try Fixture()
            defer { try? FileManager.default.removeItem(at: files.root) }
            let controller = try ReaderWindow(url: files.clean)
            defer { controller.close() }
            let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
            let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
            let timeline = session.timeline
            let command = menuItem(#selector(ReaderWindow.showFileHistory))
            await timeline.discovery?.value
            XCTAssertFalse(controller.validateMenuItem(command))
            XCTAssertNil(timeline.bar.superview)
            let untracked = files.root.appendingPathComponent("New.md")
            try Data("Untracked".utf8).write(to: untracked)
            controller.navigate(to: files.edited)
            controller.navigate(to: untracked)
            await timeline.discovery?.value
            XCTAssertFalse(timeline.available)
            XCTAssertNil(timeline.bar.superview)
            controller.navigate(to: files.edited)
            await timeline.discovery?.value
            XCTAssertTrue(controller.validateMenuItem(command))
            XCTAssertEqual(timeline.count, 2)
            timeline.bar.onSelect?(0)
            try await waitUntil { session.isPreviewingHistory }
            XCTAssertTrue(session.focusedReader.textView.string.contains("Before"))
            timeline.bar.onSelect?(timeline.count - 1)
            try await waitUntil { !session.isPreviewingHistory }
            XCTAssertNotNil(timeline.bar.superview)
            controller.showFileHistory()
            XCTAssertEqual(timeline.bar.intrinsicContentSize.height, 96)
            timeline.bar.setExpanded(false)
            XCTAssertEqual(timeline.bar.intrinsicContentSize.height, 32)
            XCTAssertNotNil(timeline.bar.superview)
            try Data("# Replacement".utf8).write(to: files.edited)
            timeline.bar.onSelect?(0)
            try await waitUntil { controller.reader.textView.string.contains("Replacement") }
            XCTAssertFalse(session.isPreviewingHistory)
            await timeline.discovery?.value
            XCTAssertTrue(timeline.available)
            XCTAssertTrue(timeline.canChange?() == true)
            XCTAssertFalse(session.isActive)
            XCTAssertNil(controller.window?.attachedSheet)
            XCTAssertNotNil(timeline.bar.superview)
            timeline.bar.onSelect?(0)
            try await waitUntil { session.isPreviewingHistory }
            controller.toggleChanges(nil)
            try await waitUntil { session.isReady }
            XCTAssertTrue(session.isHistorical)
            XCTAssertFalse(session.isPreviewingHistory)
            XCTAssertEqual(session.summaryInput?.snapshot.new, Data("# Before\n\n[Old link](Removed.md)\n".utf8))
            XCTAssertEqual(try Data(contentsOf: files.edited), Data("# Replacement".utf8))
        }

        func testTimelineFollowsOnlyTheSelectedParagraphAndRebindsAssistantToEachRevision() async throws {
            _ = NSApplication.shared
            let files = try Fixture()
            defer { try? FileManager.default.removeItem(at: files.root) }
            let older =
                try String(contentsOf: files.clean, encoding: .utf8)
                + "\n# Pilot\n\nSet the request timeout to 20 seconds.\n\n## End\n"
            let current = older.replacingOccurrences(of: "20 seconds", with: "30 seconds")
            for (index, version) in [older, current, current + "\nOther edits.\n"].enumerated() {
                try Data(version.utf8).write(to: files.clean)
                try files.git("commit", "-qm", "Step \(index)", "--", "Clean.md")
            }
            try files.git("commit", "-qm", "Unrelated", "--", "Edited.md")
            let controller = try ReaderWindow(url: files.clean)
            defer { controller.close() }
            let window = try XCTUnwrap(controller.window)
            window.setContentSize(NSSize(width: 1280, height: 735))
            let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
            split.view.layoutSubtreeIfNeeded()
            let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
            let inspector = try XCTUnwrap(split.splitViewItems[2].viewController as? ContentsSidebar)
            split.splitViewItems[2].isCollapsed = true
            let text = controller.reader.textView
            text.setSelectedRange((text.string as NSString).range(of: "request timeout"))
            let originalSelection = text.selectedRange()
            try await waitUntil { session.timeline.focused }
            XCTAssertFalse(session.isActive)
            XCTAssertTrue(session.timeline.available)
            XCTAssertTrue(session.timeline.hasPassage)
            XCTAssertEqual(session.timeline.bar.intrinsicContentSize.height, 32)
            XCTAssertNotNil(session.timeline.bar.superview)
            XCTAssertEqual(session.timeline.count, 2)
            controller.showParagraphHistory()
            try await waitUntil { session.timeline.focused && session.timeline.bar.intrinsicContentSize.height > 32 }
            session.timeline.bar.onSelect?(0)
            try await waitUntil { session.isPreviewingHistory }
            XCTAssertFalse(session.isActive)
            XCTAssertTrue(session.focusedReader.textView.string.contains("20 seconds"))
            XCTAssertTrue(text.string.contains("30 seconds"))
            XCTAssertTrue(window.title.contains(timelineString("earlier")))
            XCTAssertNil(window.representedURL)
            XCTAssertNil(controller.availableOriginalURL)
            XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ReaderWindow.editMarkdown(_:)))))
            XCTAssertFalse(controller.validateMenuItem(menuItem(NSSelectorFromString("askAssistant"))))
            session.timeline.bar.onSelect?(1)
            try await waitUntil { !session.isPreviewingHistory }
            XCTAssertEqual(text.selectedRange(), originalSelection)
            XCTAssertEqual(controller.availableOriginalURL, files.clean)
            XCTAssertEqual(window.representedURL, files.clean)
            XCTAssertTrue(text.string.contains("Other edits."))
            session.timeline.bar.onFocus?(false)
            try await waitUntil { !session.timeline.focused }
            session.timeline.bar.onSelect?(2)
            try await waitUntil { session.isPreviewingHistory }
            XCTAssertTrue(session.focusedReader.textView.string.contains("30 seconds"))
            XCTAssertFalse(session.focusedReader.textView.string.contains("Other edits."))
            session.timeline.bar.onFocus?(true)
            try await waitUntil { session.timeline.focused && !session.isPreviewingHistory }
            controller.toggleChanges(nil)
            try await waitUntil { session.isReady }
            XCTAssertTrue(session.timeline.focused)
            XCTAssertEqual(session.timeline.count, 2)
            XCTAssertEqual(session.timeline.selectedIndex, 1)
            XCTAssertTrue(session.isHistorical)
            XCTAssertEqual(session.summaryInput?.snapshot.old, Data(older.utf8))
            XCTAssertEqual(session.summaryInput?.snapshot.new, Data(current.utf8))
            XCTAssertTrue(inspector.showsChat)
            XCTAssertFalse(split.splitViewItems[2].isCollapsed)
            let id = try XCTUnwrap(session.summaryInput?.id)
            let first = try XCTUnwrap(controller.activeAssistant)
            XCTAssertTrue(first.isDocked)
            XCTAssertTrue(first.canReplaceDraft)
            XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ReaderWindow.editMarkdown(_:)))))
            session.timeline.bar.onSelect?(0)
            try await waitUntil { session.summaryInput?.id != id }
            XCTAssertEqual(session.summaryInput?.snapshot.new, Data(older.utf8))
            XCTAssertTrue(inspector.showsChat)
            XCTAssertFalse(controller.activeAssistant === first)
            session.timeline.bar.onFocus?(false)
            try await waitUntil { !session.timeline.focused }
            XCTAssertEqual(session.timeline.count, 4)
            XCTAssertEqual(session.timeline.selectedIndex, 3)
            XCTAssertEqual(session.summaryInput?.snapshot.old, Data(current.utf8))
            XCTAssertEqual(session.summaryInput?.snapshot.new, try Data(contentsOf: files.clean))
            session.timeline.bar.setExpanded(false)
            XCTAssertTrue(session.isActive)
            XCTAssertEqual(session.timeline.bar.intrinsicContentSize.height, 48)
            XCTAssertNotNil(session.timeline.bar.superview)
            controller.toggleChanges(nil)
            XCTAssertFalse(session.isActive)
            XCTAssertTrue(split.splitViewItems[2].isCollapsed)
            XCTAssertNil(controller.activeAssistant)
            await session.timeline.discovery?.value
            XCTAssertNotNil(session.timeline.bar.superview)
            XCTAssertEqual(session.timeline.bar.intrinsicContentSize.height, 32)
            controller.toggleChanges(nil)
            try await waitUntil { session.isReady }
            let question = "Who changed the timeout?"
            XCTAssertTrue(try XCTUnwrap(controller.activeAssistant).prepareDraft(question))
            XCTAssertEqual(session.timeline.canChange?(), false)
            controller.toggleChanges(nil)
            inspector.onOpenAssistant?()
            XCTAssertNil(controller.activeAssistant?.unsentQuestion)
            controller.toggleChanges(nil)
            try await waitUntil { session.isReady }
            XCTAssertEqual(controller.activeAssistant?.unsentQuestion, question)
            let menu = try XCTUnwrap(controller.comparisonBaselineMenu())
            XCTAssertTrue(menu.items.contains { $0.state == .on && $0.representedObject == nil })
            XCTAssertFalse(
                menu.items.contains {
                    $0.state == .on && $0.representedObject as? GitComparisonBaseline == .workingTree
                })
        }

        func testTimelineFromCitedQuestionAndDirtyComparisonWithManualInspectorChoice() async throws {
            _ = NSApplication.shared
            let files = try Fixture()
            defer { try? FileManager.default.removeItem(at: files.root) }
            let question = "Set the request timeout to 30."
            let source = try String(contentsOf: files.clean, encoding: .utf8) + "\n# Pilot\n\n" + question + "\n"
            try Data(source.replacingOccurrences(of: "30.", with: "20.").utf8).write(to: files.clean)
            try files.git("commit", "-qm", "Old timeout", "--", "Clean.md")
            try Data(source.utf8).write(to: files.clean)
            let controller = try ReaderWindow(url: files.clean)
            defer { controller.close() }
            let window = try XCTUnwrap(controller.window)
            window.setContentSize(NSSize(width: 1280, height: 735))
            let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
            split.view.layoutSubtreeIfNeeded()
            let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
            let inspector = try XCTUnwrap(split.splitViewItems[2].viewController as? ContentsSidebar)
            inspector.onOpenAssistant?()
            let model = try XCTUnwrap(controller.activeAssistant?.analysis)
            let answer = AssistantEvidence.parse(
                "[question] Which unit? [[cite:\(question)]]\n[question] Which guide? [[cite:Original guide]]",
                in: source)
            model.load(
                source: source, turn: .init(question: "Review", answer: answer.answer, evidence: answer.evidence))
            let finding = try XCTUnwrap(model.findings.items.first)
            try await waitUntil { model.hasHistory(finding) }
            XCTAssertEqual(model.findings.items.count, 2)
            XCTAssertFalse(model.hasHistory(try XCTUnwrap(model.findings.items.last)))
            model.stale = true
            XCTAssertFalse(model.hasHistory(finding))
            model.stale = false
            try await waitUntil { model.hasHistory(finding) }
            model.perform(.history, at: 0, revision: UUID())
            XCTAssertFalse(session.isActive)
            model.perform(.history, at: 0, revision: model.revision)
            try await waitUntil { session.timeline.focused }
            XCTAssertFalse(session.isActive)
            XCTAssertTrue(session.timeline.readFocus?.question == true)
            controller.toggleChanges(nil)
            try await waitUntil { session.isReady }
            XCTAssertTrue(session.timeline.focused)
            XCTAssertFalse(session.isHistorical)
            XCTAssertTrue(inspector.showsChat)
            let tabs = try XCTUnwrap(inspector.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
            tabs.selectedSegment = 0
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(tabs.action), to: tabs.target, from: tabs))
            session.timeline.bar.onFocus?(false)
            try await waitUntil { !session.timeline.focused }
            session.timeline.bar.onSelect?(0)
            try await waitUntil { session.isHistorical }
            XCTAssertFalse(inspector.showsChat)
            controller.toggleChanges(nil)
            XCTAssertTrue(inspector.showsChat)
            XCTAssertFalse(session.isActive)
        }

        func testCompareOpensAssistantAndRestoresNotesAndHiddenFileSidebar() async throws {
            _ = NSApplication.shared
            let files = try Fixture()
            defer { try? FileManager.default.removeItem(at: files.root) }
            let controller = try ReaderWindow(url: files.edited)
            defer { controller.close() }
            // Docking depends on available space. Another reader may have saved a compact frame.
            let window = try XCTUnwrap(controller.window)
            window.setContentSize(NSSize(width: 1200, height: 700))
            window.contentView?.layoutSubtreeIfNeeded()
            let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
            let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
            let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
            let inspector = try XCTUnwrap(split.splitViewItems.last?.viewController as? ContentsSidebar)
            XCTAssertTrue(sidebar.notesView.isDescendant(of: inspector.view))
            XCTAssertFalse(sidebar.notesView.isDescendant(of: sidebar.view))
            let tabs = try XCTUnwrap(inspector.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
            tabs.selectedSegment = 1
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(tabs.action), to: tabs.target, from: tabs))
            split.splitViewItems[0].isCollapsed = true
            let change = menuItem(#selector(ReaderWindow.toggleChanges(_:)))
            let finder = menuItem(#selector(ReaderWindow.showInFinder(_:)))
            let printItem = menuItem(#selector(ReaderWindow.printMarkdown(_:)))
            controller.toggleChanges(nil)
            try await waitUntil { session.isReady }
            XCTAssertEqual(tabs.selectedSegment, 2)
            XCTAssertTrue(inspector.showsChat)
            XCTAssertTrue(split.splitViewItems[0].isCollapsed)
            XCTAssertTrue(controller.validateMenuItem(change))
            XCTAssertEqual(change.state, .on)
            XCTAssertEqual(change.title, localized("toolbar.hideChanges"))
            try FileManager.default.removeItem(at: files.edited)
            controller.refreshChanges(nil)
            try await waitUntil { session.isReady && session.showsBefore }
            XCTAssertNil(controller.editor)
            XCTAssertNil(controller.sharingPicker)
            XCTAssertFalse(controller.validateMenuItem(finder))
            XCTAssertTrue(controller.validateMenuItem(printItem))
            XCTAssertEqual(session.focusedReader.headings.first?.title, "Before")
            try Data("# Restored\n".utf8).write(to: files.edited)
            controller.refreshChanges(nil)
            try await waitUntil { session.isReady && !session.showsBefore }
            XCTAssertTrue(controller.validateMenuItem(finder))
            XCTAssertNotNil(controller.editor)
            XCTAssertNotNil(controller.sharingPicker)
            controller.toggleChanges(nil)
            XCTAssertEqual(controller.reader.headings.first?.title, "Restored")
            XCTAssertTrue(controller.validateMenuItem(change))
            XCTAssertEqual(change.state, .off)
            XCTAssertEqual(tabs.selectedSegment, 1)
            XCTAssertTrue(split.splitViewItems[0].isCollapsed)
        }
    #endif
}
