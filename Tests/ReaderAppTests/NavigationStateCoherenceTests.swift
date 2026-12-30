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

    func testExploreSourceBackSurvivesAnotherLinkCompareAndUnsavedEdit() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil && ReaderDistribution.current.supportsExternalTools)
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let bytes = try Data(contentsOf: files.edited)
        let origin = try ReaderWindow(root: files.root, document: files.clean)
        let source = try ReaderWindow(root: files.root, document: files.edited)
        defer {
            source.close()
            origin.close()
        }
        for reader in [origin, source] {
            reader.window?.setFrameAutosaveName("")
        }
        let host = try XCTUnwrap(origin.window)
        host.setContentSize(NSSize(width: 1490, height: 820))
        origin.showWindow(nil)
        let text = origin.reader.textView
        text.setSelectedRange((text.string as NSString).range(of: "Start"))
        XCTAssertTrue(host.makeFirstResponder(text))
        origin.enterExploreMode(nil)
        try await waitUntil { origin.relatedPassages.isPinned }
        let list = try XCTUnwrap(origin.relatedPassages.list)
        let tab = try XCTUnwrap(source.window)
        host.addTabbedWindow(tab, ordered: .above)
        source.showWindow(nil)
        let tabs = try XCTUnwrap(host.tabGroup)
        try await waitUntil { tabs.selectedWindow === tab }
        var returned = false
        source.rememberPassageReturn(to: origin) { returned = true }
        let back = menuItem(#selector(ReaderWindow.goBack(_:)))
        let phrase = "Section 17"
        let excerpt = source.reader.textView
        let range = (excerpt.string as NSString).range(of: phrase)
        excerpt.setSelectedRange(range)
        source.reader.revealRange(range)
        source.navigate(to: files.clean)
        XCTAssertEqual(source.documentURL, files.clean)
        source.goBack(nil)
        XCTAssertFalse(returned)
        XCTAssertEqual(source.documentURL, files.edited)
        XCTAssertEqual(excerpt.selectedRange(), range)
        source.goForward(nil)
        XCTAssertEqual(source.documentURL, files.clean)
        source.goBack(nil)
        XCTAssertEqual(excerpt.selectedRange(), range)
        XCTAssertTrue(source.validateMenuItem(back))
        source.toggleChanges(nil)
        try await waitUntil { source.comparison.isReady }
        XCTAssertTrue(source.validateMenuItem(back))
        let writers = WritingSessions()
        source.onEditMarkdown = { [weak source] url, range, markdown in
            guard let source else { return }
            writers.edit(url, selection: range, source: markdown, owner: source)
        }
        source.editMarkdown(nil)
        try await waitUntil { source.writer != nil }
        let editor = try XCTUnwrap(source.writer?.editor)
        let location = (editor.string as NSString).range(of: phrase)
        XCTAssertTrue(editor.insertLiteral("Revised rehearsal", replacing: location))
        let selection = editor.selectedRange()
        let group = try XCTUnwrap(
            tab.toolbar?.items.first { $0.itemIdentifier.rawValue == "history" }
                as? NSToolbarItemGroup)
        XCTAssertEqual(group.subitems.first?.label, localized("Back") + " · " + passageString("related"))
        XCTAssertTrue(source.validateMenuItem(back))
        source.goBack(nil)
        try await waitUntil { tabs.selectedWindow === host }
        XCTAssertTrue(returned)
        XCTAssertTrue(origin.relatedPassages.list === list)
        XCTAssertFalse(source.validateMenuItem(back))
        XCTAssertNil(tab.attachedSheet)
        XCTAssertTrue(source.writer?.editor === editor)
        XCTAssertTrue(editor.string.contains("Revised rehearsal"))
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertTrue(source.writer?.hasChanges == true)
        XCTAssertEqual(try Data(contentsOf: files.edited), bytes)
    }

    func testExploreReturnsToEachComparisonSideWithoutChangingRevisions() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil && ReaderDistribution.current.supportsExternalTools)
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let controller = try ReaderWindow(root: files.root, document: files.edited)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1490, height: 820))
        controller.showWindow(nil)
        controller.toggleChanges(nil)
        let session = controller.comparison
        try await waitUntil { session.isReady }
        let revision = try XCTUnwrap(session.summaryInput?.id)
        let modes = controller.fileBar.modes
        func toggle() throws {
            try toggleExplore(controller)
            XCTAssertEqual(modes.selectedSegment, 2)
            XCTAssertEqual(session.summaryInput?.id, revision)
        }
        let panes = session.reviewContexts
        XCTAssertEqual(panes.count, 2)
        for pane in panes { pane.reader.textView.setSelectedRange(NSRange()) }
        try toggle()
        XCTAssertTrue(controller.exploreActive)
        XCTAssertFalse(controller.relatedPassages.hasWorkspace)
        XCTAssertNil(window.attachedSheet)
        let comparisonChat = controller.activeAssistant
        for layout in [DocumentChangesView.DisplayMode.inline, .sideBySide] {
            session.setDisplayMode(layout)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(session.displayMode, layout)
            XCTAssertTrue(controller.exploreActive)
            XCTAssertEqual(modes.selectedSegment, 2)
            XCTAssertTrue(controller.activeAssistant === comparisonChat)
        }
        try toggle()
        let investigation = controller.relatedPassages
        #if !APP_STORE
            try prepareExploreProvider(controller)
            let question = "Which wording applies after the change?"
            var originalChat: ExploreChat?
        #endif
        var original: AnyObject?
        for pane in panes {
            let text = pane.reader.textView
            let phrase = pane.side == "previous" ? "Before" : "After"
            let range = (text.string as NSString).range(of: phrase)
            XCTAssertNotEqual(range.location, NSNotFound)
            text.setSelectedRange(range)
            XCTAssertTrue(window.makeFirstResponder(text))
            pane.reader.finishSelection()
            try toggle()
            XCTAssertNil(window.attachedSheet)
            XCTAssertTrue(investigation.isPinned)
            if let original {
                XCTAssertTrue(investigation.investigationIdentity === original)
            } else {
                original = try XCTUnwrap(investigation.investigationIdentity)
            }
            #if !APP_STORE
                try await waitUntil {
                    investigation.chat?.assistant.panel.ready == true && investigation.list?.rows.isEmpty == false
                }
                let chat = try XCTUnwrap(investigation.chat)
                if let originalChat {
                    XCTAssertTrue(chat === originalChat)
                    XCTAssertEqual(chat.assistant.panel.question.string, question)
                    XCTAssertTrue(chat.assistant.explorationIsCurrent)
                } else {
                    XCTAssertTrue(chat.assistant.prepareDraft(question))
                    originalChat = chat
                }
            #endif
            try toggle()
            XCTAssertFalse(controller.exploreActive)
            XCTAssertEqual(text.selectedRange(), range)
            XCTAssertTrue(investigation.hasWorkspace)
        }
    }

    #if !APP_STORE
        func testFileOnlyPermissionAsksForHistoricalAndDraftPassages() async throws {
            try await checkSensitiveSelection(standalone: false)
        }

        func testStandaloneExploreStillRequiresApprovalForHistoricalAndDraftSelections() async throws {
            try await checkSensitiveSelection(standalone: true)
        }

        private func checkSensitiveSelection(standalone: Bool) async throws {
            try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil)
            _ = NSApplication.shared
            let files = try Fixture()
            defer { try? FileManager.default.removeItem(at: files.root) }
            let saved = try Data(contentsOf: files.edited)
            let owner = try ReaderWindow(root: standalone ? nil : files.root, document: files.edited)
            defer { owner.close() }
            try prepareExploreProvider(owner)
            let controller = owner.relatedPassages
            AssistantPermission(provider: .codex, defaults: controller.chatServices.defaults).mode = .always
            var previews = [String]()
            controller.chatServices.confirm = { [weak controller] alert, _ in
                XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                let project = controller?.chat?.assistant.project
                XCTAssertEqual(project?.files.first?.snapshot, true)
                if standalone { XCTAssertEqual(project?.files.count, 1) }
                previews.append(project?.firstPassage ?? "")
                return .cancel
            }
            let window = try XCTUnwrap(owner.window)
            window.setContentSize(NSSize(width: 1490, height: 820))
            owner.showWindow(nil)
            owner.toggleChanges(nil)
            try await waitUntil { owner.comparison.isReady }
            window.contentView?.layoutSubtreeIfNeeded()
            let pane = try XCTUnwrap(owner.comparison.reviewContexts.first { $0.side == "previous" }?.reader)
            pane.textView.setSelectedRange((pane.textView.string as NSString).range(of: "Before"))
            XCTAssertTrue(window.makeFirstResponder(pane.textView))
            pane.finishSelection()
            try XCTUnwrap(pane.selectionToolbar?.buttons.first { $0.title == passageString("related") }).performClick(
                nil)
            try await waitUntil { previews.count == 1 && controller.chat?.assistant.panel.ready == true }
            XCTAssertEqual(previews, ["Before"])
            controller.discardWorkspace()
            owner.toggleChanges(nil)
            let sessions = WritingSessions()
            owner.onEditMarkdown = { [weak owner] url, range, source in
                if let owner { sessions.edit(url, selection: range, source: source, owner: owner) }
            }
            owner.editMarkdown(nil)
            try await waitUntil { owner.writer != nil }
            let editor = try XCTUnwrap(owner.writer?.editor)
            XCTAssertTrue(window.makeFirstResponder(editor))
            editor.insertText("Draft", replacementRange: (editor.string as NSString).range(of: "After"))
            let selection = (editor.string as NSString).range(of: "Draft")
            editor.setSelectedRange(selection)
            editor.scrollRangeToVisible(selection)
            editor.showSelectionBar()
            func button(_ view: NSView) -> NSButton? {
                if let action = view as? NSButton, action.toolTip == owner.relatedPassages.selectionHelp {
                    return action
                }
                return view.subviews.compactMap(button).first
            }
            let control = try XCTUnwrap(button(try XCTUnwrap(editor.selectionBar)))
            XCTAssertEqual(control.toolTip, passageString(standalone ? "selectionOnlyHelp" : "selectionHelp"))
            control.performClick(nil)
            try await waitUntil { previews.count == 2 && controller.chat?.assistant.panel.ready == true }
            XCTAssertEqual(previews, ["Before", "Draft"])
            XCTAssertEqual(editor.selectedRange(), selection)
            XCTAssertTrue(owner.writer?.hasChanges == true)
            XCTAssertEqual(try Data(contentsOf: files.edited), saved)
        }
    #endif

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
            XCTAssertTrue(bar.buttons.contains { $0.title == passageString("related") })
            let anchor = try XCTUnwrap(controller.captureExploreAnchor())
            XCTAssertTrue(anchor.isComparison)
            XCTAssertNil(anchor.saved)
            XCTAssertEqual(anchor.previous, pane === previous)
            XCTAssertEqual(anchor.historical, pane === previous)
            XCTAssertEqual((anchor.source as NSString).substring(with: anchor.range), expected)
            try XCTUnwrap(bar.buttons.first { $0.title == assistantString("Ask Assistant") }).performClick(nil)
            let assistant = try XCTUnwrap(controller.activeAssistant)
            XCTAssertTrue(assistant.sharedContent.hasSuffix(expected), assistant.sharedContent)
            XCTAssertTrue(assistant.canReplaceDraft)
            pane.textView.setSelectedRange(NSRange())
            XCTAssertTrue(controller.exploreAnchorIsCurrent(anchor))
            XCTAssertTrue(controller.restoreExploreAnchor(anchor))
            XCTAssertEqual((pane.textView.string as NSString).substring(with: pane.textView.selectedRange()), expected)
        }
    }

    func testFindFlashOnlyReachesTheStillVisibleSelection() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
        _ = NSApplication.shared
        final class MatchView: NSTextView {
            var indicated = [NSRange]()
            override func showFindIndicator(for range: NSRange) { indicated.append(range) }
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 140), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let text = MatchView(frame: window.contentLayoutRect)
        window.contentView = text
        window.orderFront(nil)
        text.string = "One page. Another page."
        let first = (text.string as NSString).range(of: "One")
        let second = (text.string as NSString).range(of: "Another")
        for match in [first, second] {
            text.setSelectedRange(match)
            text.indicateCurrentSelection(match)
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(text.indicated, [second])
        text.indicateCurrentSelection(second)
        text.string = ""
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(text.indicated, [second])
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
        try await waitUntil { field.currentEditor() != nil }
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
        XCTAssertEqual(controller.documentURL, files.edited)
        try await waitUntil { controller.changedFiles[files.edited.path] != nil }
        XCTAssertFalse(session.isActive)
        sidebar.showChangedFiles()
        sidebar.onOpenFile?(files.edited)
        try await waitUntil { session.isReady }
        XCTAssertEqual(controller.documentURL, files.edited)
        let toolbar = try XCTUnwrap(controller.window?.toolbar)
        let identifiers = toolbar.items.map(\.itemIdentifier)
        XCTAssertEqual(identifiers.first, toggle.itemIdentifier)
        let button = controller.fileBar.modes
        XCTAssertTrue(button.isEnabled)
        XCTAssertEqual(button.selectedSegment, 2)
        XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ReaderWindow.goBack(_:)))))
        controller.navigate(to: external)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(controller.availableOriginalURL, external)
        XCTAssertEqual(button.selectedSegment, 0)
        XCTAssertTrue(button.isEnabled)
        XCTAssertFalse(button.isEnabled(forSegment: 2))
        XCTAssertTrue(button.isEnabled(forSegment: 1))
        XCTAssertEqual(controller.window?.toolbar?.items.map(\.itemIdentifier), identifiers)
        controller.goBack(nil)
        try await waitUntil { session.isReady }
        XCTAssertTrue(button.isEnabled)
        XCTAssertEqual(controller.documentURL, files.edited)
        XCTAssertEqual(controller.window?.toolbar?.items.map(\.itemIdentifier), identifiers)
    }

    func testWorkspaceToolbarStaysAnchoredAcrossDocumentsAndDiscussions() async throws {
        _ = NSApplication.shared
        let files = try Fixture()
        defer { try? FileManager.default.removeItem(at: files.root) }
        try files.git("remote", "add", "origin", "git@github.com:reader/docs.git")
        let owner = try ReaderWindow(root: files.root, document: files.clean)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1490, height: 720))
        owner.showWindow(nil)
        owner.showDocumentTabs()
        try await waitUntil { owner.canReviewGitHub }
        let toolbar = try XCTUnwrap(window.toolbar)
        let history = try XCTUnwrap(
            toolbar.items.first { $0.itemIdentifier.rawValue == "history" } as? NSToolbarItemGroup)
        let path = try XCTUnwrap(toolbar.items.compactMap { $0.view as? ReaderBreadcrumb }.first)
        let titlebar = try XCTUnwrap(window.standardWindowButton(.closeButton)?.superview)

        func mountedPicker(in view: NSView) -> NSSegmentedControl? {
            if let picker = view as? NSSegmentedControl, picker.segmentCount == 3 { return picker }
            return view.subviews.lazy.compactMap(mountedPicker).first
        }

        func frame() throws -> NSRect {
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            let picker = try XCTUnwrap(mountedPicker(in: titlebar))
            return picker.convert(picker.bounds, to: titlebar)
        }
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let inspector = try XCTUnwrap(split.splitViewItems.last)
        inspector.isCollapsed = false
        let initial = try frame()
        for destination in [ReaderWorkspaceDestination.comments, .reviews, .work] {
            owner.showWorkspace(destination)
            try await captureExploreWindow(window, named: "workspace-\(destination.rawValue)")
            XCTAssertEqual(owner.workspaceDestination, destination)
            XCTAssertTrue(window.toolbar === toolbar)
            let current = try frame()
            XCTAssertEqual(current, initial)
            XCTAssertFalse(path.visibleRect.isEmpty)
            XCTAssertFalse(history.isHidden)
            XCTAssertEqual(history.subitems[0].isEnabled, destination != .work)
            XCTAssertFalse(history.subitems[1].isEnabled)
        }
        inspector.isCollapsed = true
        XCTAssertEqual(try frame(), initial)
        inspector.isCollapsed = false
        XCTAssertEqual(try frame(), initial)
        owner.showWorkspace(.comments)
        history.selectedIndex = 0
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(history.action), to: history.target, from: history))
        XCTAssertEqual(owner.workspaceDestination, .work)
        XCTAssertFalse(inspector.isCollapsed)
        XCTAssertEqual(owner.documentURL, files.clean)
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
        let destinations = try XCTUnwrap(
            toolbar.items.first { $0.itemIdentifier == ReaderToolbar.workspaceID } as? NSToolbarItemGroup)
        XCTAssertEqual(destinations.subitems.last?.label, ReaderWorkspaceDestination.reviews.title)
        XCTAssertTrue(destinations.isEnabled)
        destinations.selectedIndex = 2
        let navigate = try XCTUnwrap(destinations.action)
        XCTAssertTrue(NSApp.sendAction(navigate, to: destinations.target, from: destinations))
        XCTAssertEqual(controller.workspaceDestination, .reviews)
        XCTAssertEqual(destinations.selectedIndex, 2)
        XCTAssertNil(window.attachedSheet)
        destinations.selectedIndex = 1
        XCTAssertTrue(NSApp.sendAction(navigate, to: destinations.target, from: destinations))
        XCTAssertEqual(controller.workspaceDestination, .comments)
        XCTAssertEqual(destinations.selectedIndex, 1)
        destinations.selectedIndex = 0
        XCTAssertTrue(NSApp.sendAction(navigate, to: destinations.target, from: destinations))
        XCTAssertEqual(controller.workspaceDestination, .work)
        XCTAssertNil(controller.documentURL)
        let menu = NSMenu()
        controller.populateReviewMenu(menu)
        let open = try XCTUnwrap(menu.item(withTitle: PullRequestWorkspace.Action.open.title))
        XCTAssertEqual(open.action, #selector(ReaderWindow.reviewPullRequest))
        XCTAssertTrue(controller.validateMenuItem(open))
        XCTAssertTrue(controller.fileBar.isHidden)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        controller.navigate(to: files.clean)
        let mode = controller.fileBar.modes
        mode.selectedSegment = 2
        controller.toggleChanges(mode)
        try await waitUntil { session.isReady }
        XCTAssertEqual(mode.selectedSegment, 2)
        XCTAssertTrue(sidebar.isShowingChangedFiles)
        XCTAssertNil(controller.activeCommentIntent)
        controller.toggleChanges(mode)
        XCTAssertTrue(session.isActive)
        mode.selectedSegment = 0
        controller.toggleChanges(mode)
        XCTAssertFalse(sidebar.isShowingChangedFiles)
        sidebar.onOpenFile?(files.edited)
        XCTAssertEqual(controller.documentURL, files.edited)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(mode.selectedSegment, 0)
        sidebar.showChangedFiles()
        sidebar.onOpenFile?(files.edited)
        try await waitUntil { session.isReady }
        XCTAssertEqual(mode.selectedSegment, 2)
    }

    #if !APP_STORE
        func testPinnedCorrectionPreparesReviewOrOpensVerifiedAuthorsDraft() async throws {
            try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil)
            _ = NSApplication.shared
            let files = try Fixture()
            defer { try? FileManager.default.removeItem(at: files.root) }
            func commit() throws -> String {
                try files.git("commit", "-qam", "Edit wording")
                return String(decoding: try GitInspection().run(["rev-parse", "HEAD"], in: files.root), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            try Data("The upload timeout is measured in minutes.".utf8).write(to: files.clean)
            let base = try commit()
            try files.git("switch", "-qc", "review-instructions")
            let text = "[Limits](Clean.md)\n\nSet the upload timeout to 1.\n"
            try Data(text.utf8).write(to: files.edited)
            let head = try commit()
            let repo = "reader/docs"
            let pull = GitHubReviewClient.Pull(
                number: 31, title: "Check wording", state: "open",
                head: .init(ref: "review-instructions", sha: head, repo: .init(name: repo)),
                base: .init(ref: "main", sha: base, repo: .init(name: repo)), user: .init(login: "editor"))
            let branch = GitComparisonBranch(
                ref: "refs/remotes/origin/main", name: "origin/main", isRemote: true, pinnedCommit: base)
            let target = try PullRequestTarget(input: "31", repository: repo)
            let writing = WritingSessions()
            for author in [false, true] {
                let owner = try ReaderWindow(root: files.root, document: files.edited)
                var opened: ReaderWindow?
                defer {
                    owner.onOpenSourceTab = nil
                    opened?.close()
                    owner.close()
                }
                owner.writingSessions = writing
                owner.showWindow(nil)
                owner.beginPullReview(in: files.root, target: branch, pull: pull)
                try await waitUntil { owner.reviewContent != nil && owner.comparison.isReady }
                owner.closeReviewBrief()
                owner.acceptPullComments(
                    .init(
                        target: target, pull: pull, canCompare: true, isCheckedOut: true, items: [],
                        login: author ? "editor" : "reviewer"), for: pull)
                XCTAssertEqual(owner.reviewDestination, author ? .author(pull) : .reviewer)
                let snapshot = try XCTUnwrap(owner.comparison.summaryInput?.snapshot)
                let fix = try XCTUnwrap(KnowledgeIndex.scan(root: files.root).corrections(for: snapshot).first)
                owner.onOpenSourceTab = { url in
                    XCTAssertTrue(author)
                    guard let tab = try? ReaderWindow(root: files.root, document: url) else { return nil }
                    tab.writingSessions = writing
                    tab.onEditMarkdown = { _, _, _ in }
                    tab.showWindow(nil)
                    opened = tab
                    return tab
                }
                var verified = false
                owner.verifyReviewAuthor = { root, candidate in
                    XCTAssertEqual(candidate, pull)
                    XCTAssertEqual(root, files.root)
                    verified = true
                }
                owner.inspectKnowledgeFix(fix, passage: nil, previewed: true, stillActive: { true })
                if author {
                    try await waitUntil { opened?.writer != nil }
                    let editor = try XCTUnwrap(opened?.writer)
                    XCTAssertEqual(editor.reviewPull, pull)
                    XCTAssertTrue(editor.hasChanges)
                    XCTAssertTrue(editor.editor.string.contains("1 minute."))
                    editor.editor.undoManager?.undo()
                } else {
                    func proposed(in view: NSView) -> Bool {
                        if let editor = view as? NSTextView, editor.string == fix.proposedComment { return true }
                        return view.subviews.contains { proposed(in: $0) }
                    }
                    try await waitUntil {
                        NSApp.windows.filter(\.isVisible).compactMap(\.contentView).contains { proposed(in: $0) }
                    }
                    XCTAssertNil(opened)
                    XCTAssertNil(writing.existing(for: files.edited))
                    NSApp.keyWindow?.firstResponder?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
                }
                XCTAssertEqual(verified, author)
                XCTAssertEqual(try Data(contentsOf: files.edited), Data(text.utf8))
            }
        }

        func testAtlasPullSummarizesCommittedValuesWithoutWorkingChanges() async throws {
            let project = try Fixture()
            defer { try? FileManager.default.removeItem(at: project.root) }
            let git = GitInspection()
            func commit(_ subject: String) throws -> String {
                try project.git("add", ".")
                try project.git("commit", "-qm", subject)
                return String(decoding: try git.run(["rev-parse", "HEAD"], in: project.root), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let (files, originals) = try AtlasPilot.copy(to: project.root)
            let base = try commit("Atlas pilot")
            let updated = originals[0].replacingOccurrences(
                of: "Set the export timeout to 10 seconds.", with: "Set the export timeout to 20 seconds.")
            try Data(updated.utf8).write(to: files[0])
            try Data((originals[1] + "\n\n## Contact the duty lead\n").utf8).write(to: files[1])
            let head = try commit("Update instructions")
            let draft = Data("Do not include this local change: 300.".utf8)
            try draft.write(to: files[0])
            let change = GitChange(
                root: project.root, path: files[0].lastPathComponent, oldPath: nil, status: .modified)
            let values = try await git.branchValueChanges(change, base: base, head: head)
            XCTAssertEqual(values, ["Set the export timeout to 10 → 20 seconds."])
            let pull = GitHubReviewClient.Pull(
                number: 42, title: "Atlas pilot", state: "open",
                head: .init(ref: "pilot", sha: head, repo: nil),
                base: .init(ref: "main", sha: base, repo: .init(name: "reader/docs")))
            let controller = try ReaderWindow(root: project.root, document: files[1])
            defer { controller.close() }
            let window = try XCTUnwrap(controller.window)
            window.setFrameAutosaveName("")
            window.setContentSize(NSSize(width: 1320, height: 800))
            let target = GitComparisonBranch(
                ref: "refs/remotes/origin/main", name: "origin/main", isRemote: true, pinnedCommit: base)
            controller.beginPullReview(in: project.root, target: target, pull: pull)
            try await waitUntil { controller.reviewContent?.identifier?.rawValue == "PullReviewReport" }
            let host = try XCTUnwrap(controller.reviewContent as? InspectorHost<PullReviewReportView>)
            let report = host.rootView.report
            XCTAssertEqual(report.input.snapshot.currentCommit, head)
            XCTAssertEqual(report.input.snapshot.targetCommit, base)
            let targetPR = try PullRequestTarget(input: "#42", repository: "reader/docs")
            func comment(_ id: Int, _ body: String, reply: Int?) -> PullRequestComment {
                PullRequestComment(
                    id: id, path: change.path, body: body, user: .init(login: id == 1 ? "desk" : "operations"),
                    line: 30, originalLine: nil,
                    side: "RIGHT", commit: head, startLine: nil, startSide: nil, kind: nil, inReplyTo: reply)
            }
            let question = comment(1, "Does this apply to every branch?", reply: nil)
            let interim = comment(2, "I’ll check with the team.", reply: 1)
            let answer = comment(3, "Only to the pilot.", reply: 1)
            var list = PullRequestComments(
                target: targetPR, pull: pull, canCompare: true, isCheckedOut: false,
                items: [question, interim, answer], login: "desk")
            report.update(list, failed: false)
            XCTAssertEqual(report.counts[change.path], 1)
            XCTAssertEqual(report.latestReplies[question.id]?.body, answer.body)
            XCTAssertEqual(report.replies(to: question).map(\.id), [2, 3])
            report.drafts.text[question.id] = "Does the weekend shift follow the same rule?"
            try await captureExploreWindow(window, named: "atlas-pull")
            list.setThreads([
                1: .init(
                    comments: .init(nodes: [.init(databaseId: 1)]), id: "discussion",
                    isResolved: true, viewerCanResolve: false, viewerCanUnresolve: true)
            ])
            report.update(list, failed: false)
            XCTAssertTrue(report.conversations.isEmpty)
            XCTAssertTrue(report.latestReplies.isEmpty)
            let sibling = try ReaderWindow(root: project.root)
            defer {
                controller.onOpenEmptyTab = nil
                sibling.close()
            }
            let targetWindow = try XCTUnwrap(sibling.window)
            targetWindow.setFrameAutosaveName("")
            window.makeKeyAndOrderFront(nil)
            var requests = 0
            controller.onOpenEmptyTab = {
                requests += 1
                window.addTabbedWindow(targetWindow, ordered: .above)
                sibling.showWindow(nil)
                return sibling
            }
            controller.acceptPullComments(list, for: pull)
            host.rootView.openFile(files[0])
            try await waitUntil { sibling.comparison.isReady && window.tabGroup?.selectedWindow === targetWindow }
            XCTAssertTrue(controller.reviewContent === host)
            XCTAssertEqual(controller.documentURL, files[1])
            XCTAssertEqual(sibling.activePull?.number, pull.number)
            XCTAssertEqual(sibling.pullCommentsCache?.login, list.login)
            XCTAssertEqual(sibling.comparison.summaryInput?.snapshot.new, Data(updated.utf8))
            XCTAssertEqual(sibling.comparison.summaryInput?.snapshot.currentCommit, head)
            XCTAssertEqual(sibling.comparison.summaryInput?.snapshot.targetCommit, base)
            sibling.goBack(nil)
            try await waitUntil { window.tabGroup?.selectedWindow === window }
            host.rootView.openFile(files[0])
            try await waitUntil { window.tabGroup?.selectedWindow === targetWindow }
            XCTAssertEqual(requests, 1)
            sibling.goBack(nil)
            try await waitUntil { window.tabGroup?.selectedWindow === window }
            controller.onOpenEmptyTab = nil
            // A standalone controller can still open the comparison in place.
            host.rootView.openFile(files[0])
            try await waitUntil { controller.comparison.isReady && controller.documentURL == files[0] }
            XCTAssertNil(controller.reviewContent)
            XCTAssertEqual(controller.comparison.summaryInput?.snapshot.new, Data(updated.utf8))
            XCTAssertEqual(try Data(contentsOf: files[0]), draft)
            let menu = NSMenu()
            controller.populateReviewMenu(menu)
            let item = try XCTUnwrap(menu.item(withTitle: String(format: summaryString("prFiles"), pull.number)))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            let reopened = try XCTUnwrap(controller.reviewContent as? InspectorHost<PullReviewReportView>)
            XCTAssertEqual(reopened.rootView.report.input.id, controller.comparison.summaryInput?.id)
            reopened.rootView.report.update(list, failed: false)
            XCTAssertEqual(reopened.rootView.report.drafts.text[1], "Does the weekend shift follow the same rule?")
        }

    #endif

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
            try await waitUntil { controller.reviewContent?.identifier?.rawValue == "PullReviewReport" }
            let host = try XCTUnwrap(controller.window)
            host.setContentSize(NSSize(width: 1280, height: 760))
            try await captureExploreWindow(host, named: "pull-overview")
            controller.closeReviewBrief()
            XCTAssertNil(controller.reviewContent)
            if file == nil {
                let working = try ReaderWindow(url: files.edited)
                let localWindow = try XCTUnwrap(working.window)
                host.makeKeyAndOrderFront(nil)
                host.addTabbedWindow(localWindow, ordered: .above)
                working.showWindow(nil)
                XCTAssertTrue(host.tab.attributedTitle?.string.contains("#5") == true)
                XCTAssertNil(localWindow.tab.attributedTitle)
                try await captureExploreWindow(localWindow, named: "pull-beside-local")
                working.close()
                try await waitUntil { host.tab.attributedTitle == nil }
                XCTAssertEqual(session.summaryInput?.id, pinned.id)
            }
            controller.presentPullReport(UUID())
            XCTAssertNil(controller.reviewContent, "A stale report may not cover the active comparison")
            controller.presentPullReport(pinned.id)
            XCTAssertNotNil(controller.reviewContent)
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
        let modes = controller.fileBar.modes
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
        XCTAssertTrue(modes.isEnabled(forSegment: 1))
        XCTAssertTrue(controller.validateMenuItem(menu))
        session.timeline.bar.onSelect?(0)
        try await waitUntil { session.timeline.selectedIndex == 0 }
        XCTAssertFalse(modes.isEnabled(forSegment: 1))
        XCTAssertFalse(controller.validateMenuItem(menu))
        controller.editMarkdown(nil)
        XCTAssertNil(controller.writer)
        XCTAssertTrue(session.isActive)
        session.timeline.bar.onSelect?(1)
        try await waitUntil { session.timeline.selectedIndex == 1 }
        XCTAssertTrue(modes.isEnabled(forSegment: 1))
        let text = session.focusedReader.textView
        window.makeFirstResponder(text)
        text.setSelectedRange((text.string as NSString).range(of: "Section 17"))
        try Data("# External save".utf8).write(to: files.edited, options: .atomic)
        modes.selectedSegment = 1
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
        try await waitUntil { controller.repositoryStatus.phase == .ready && scope.item(at: 1)?.isHidden == false }
        XCTAssertEqual(controller.documentURL, files.clean)
        XCTAssertFalse(session.isActive)
        sidebar.showChangedFiles()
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
        try await waitUntil { controller.repositoryStatus.phase == .ready }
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
        func testClosingDocumentWhileComparisonLoadsCancelsThePendingDestination() throws {
            _ = NSApplication.shared
            let files = try Fixture()
            defer { try? FileManager.default.removeItem(at: files.root) }
            let controller = try ReaderWindow(url: files.edited)
            controller.showWindow(nil)
            let session = controller.comparison
            controller.toggleChanges(nil)
            XCTAssertTrue(session.isLoading)
            session.onChangedFiles = { _ in XCTFail("Closing must not initiate another working copy scan") }
            session.onModeChanged = { XCTFail("Closing must not switch to a new review") }
            controller.close()
            XCTAssertFalse(session.isLoading)
            XCTAssertFalse(session.isActive)
            XCTAssertNil(session.summaryInput)
            XCTAssertTrue(session.reviewContexts.isEmpty)
            XCTAssertNil(session.timeline.readingURL)
        }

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
            try await captureExploreWindow(window, named: "history-passage-slim")
            controller.showParagraphHistory()
            try await waitUntil { session.timeline.focused && session.timeline.bar.intrinsicContentSize.height > 32 }
            session.timeline.bar.onSelect?(0)
            try await waitUntil { session.isPreviewingHistory }
            XCTAssertFalse(session.isActive)
            XCTAssertTrue(session.focusedReader.textView.string.contains("20 seconds"))
            XCTAssertTrue(text.string.contains("30 seconds"))
            try await captureExploreWindow(window, named: "history-passage-expanded")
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
            XCTAssertEqual(controller.activeAssistant?.unsentQuestion?.text, question)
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
