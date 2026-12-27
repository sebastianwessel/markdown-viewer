import AppKit
import SwiftUI
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class ExploreWorkspaceTests: XCTestCase {
    private let phrase = "Reserve a room for the monthly choir rehearsal."
    private let evidence = "The monthly choir rehearsal takes place in Studio Birch."
    private let draft = "Does the caretaker need to unlock Studio Birch?"

    private func reader(link: String = "[Studio bookings](bookings.md)") throws -> ReaderWindow {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a macOS desktop")
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let document = folder.appendingPathComponent("rehearsal.md")
        try Data(
            """
            # Choir rehearsal

            \(phrase)

            Arrange the music stands before the singers arrive.

            \(link)
            """.utf8
        ).write(to: document)
        try Data(
            """
            # Studio bookings

            \(evidence)

            Instrument repairs are by appointment only.
            """.utf8
        ).write(to: folder.appendingPathComponent("bookings.md"))
        let owner = try ReaderWindow(root: folder, document: document)
        #if APP_STORE
            let suite = UUID().uuidString
            owner.relatedPassages.chatServices.defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
            owner.relatedPassages.chatServices.availability = { .available }
            owner.relatedPassages.chatServices.localAnswer = { _ in
                XCTFail("Opening Explore must not initiate an answer")
                return ""
            }
        #else
            try prepareExploreProvider(owner)
        #endif
        owner.localReview.cancel()
        owner.localReview.ready = { false }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        // AppKit can constrain this frame to the screen on first presentation.
        owner.showWindow(nil)
        window.setContentSize(NSSize(width: 1490, height: 820))
        window.contentView?.layoutSubtreeIfNeeded()
        return owner
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private func click(_ key: String, in list: RelatedPassageList) throws {
        let title = passageString(key)
        let button = try XCTUnwrap(
            descendants(list.view).compactMap { $0 as? NSButton }.first {
                $0.title == title || $0.toolTip == title
            }, title)
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor, title)
        XCTAssertTrue(button.isEnabled, title)
        button.performClick(nil)
    }

    private func sources(in list: RelatedPassageList) throws -> NSButton {
        let button = try XCTUnwrap(
            descendants(list.view).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "ExploreSources" })
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(button.isEnabled)
        return button
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }

    private func startExploring(_ owner: ReaderWindow) throws -> RelatedPassageList {
        let reader = owner.reader
        let text = reader.textView.string
        let range = NSRange(try XCTUnwrap(text.range(of: phrase)), in: text)
        reader.textView.setSelectedRange(range)
        reader.revealRange(range)
        XCTAssertTrue(owner.window?.makeFirstResponder(reader.textView) == true)
        reader.finishSelection()
        // Open the sources for inspection without requesting a generated answer.
        try toggleExplore(owner)
        return try XCTUnwrap(owner.relatedPassages.list)
    }

    private func explore(_ owner: ReaderWindow) async throws -> RelatedPassageList {
        let list = try startExploring(owner)
        try await waitFor { !list.rows.isEmpty }
        XCTAssertTrue(list.view.window === owner.window)
        XCTAssertTrue(owner.relatedPassages.isPinned)
        XCTAssertEqual(list.rows.first?.quote, phrase)
        try await waitFor { owner.relatedPassages.chat?.assistant.panel.ready == true }
        XCTAssertFalse(owner.relatedPassages.chat?.hasConversation == true)
        XCTAssertNil(owner.activeAssistant)
        return list
    }

    private func capture(_ view: NSView, named name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["MD_EXPLORE_CAPTURE"], !directory.isEmpty else {
            return
        }
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        view.window?.contentView?.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        try png.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
    }

    func testLocalSelectionChecksOnlyDisplayedEvidenceAndRestoresWithoutAnotherRequest() async throws {
        let owner = try reader()
        defer { owner.close() }
        let controller = owner.relatedPassages
        #if !APP_STORE
            controller.chatServices.defaults.set(AssistantModel.onDevice.preference, forKey: AssistantModel.defaultKey)
        #endif
        var requests = 0
        controller.chatServices.localAnswer = { [phrase, evidence] prompt in
            requests += 1
            XCTAssertTrue(prompt.contains(phrase))
            XCTAssertTrue(prompt.contains(evidence))
            XCTAssertFalse(prompt.contains("Instrument repairs"))
            return "Use Studio Birch. [[cite:\(evidence)]]"
        }
        let list = try await explore(owner)
        let assistant = try XCTUnwrap(controller.chat?.assistant)
        XCTAssertEqual(assistant.explorationProvider, .onDevice)
        XCTAssertEqual(requests, 0)
        XCTAssertTrue(list.selected.contains(try XCTUnwrap(list.rows.firstIndex { $0.quote == evidence })))
        list.onExplain?()
        try await waitFor { assistant.lastExplorationTurn != nil }
        XCTAssertEqual(assistant.lastExplorationTurn?.evidence.first?.quote, evidence)
        XCTAssertEqual(requests, 1)
        list.dismiss?()
        controller.resumeWorkspace()
        try await waitFor { controller.list?.sourcesReady == true && assistant.panel.ready }
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(assistant.lastExplorationTurn?.evidence.first?.quote, evidence)
    }

    func testResumeReusesSavedPagesButNeverTheOriginAndDropsThemWithTheGrant() async throws {
        let owner = try reader()
        defer { owner.close() }
        let controller = owner.relatedPassages
        let list = try await explore(owner)
        let file = try XCTUnwrap(list.rows.first { $0.quote == evidence }?.url)
        func words() -> PassageQuery.Prepared? { controller.savedPages?.pages[file]?.lines.first?.prepared }
        let parsed = try XCTUnwrap(words())
        XCTAssertNil(controller.savedPages?.pages[try XCTUnwrap(owner.documentURL)])
        controller.cancel()
        XCTAssertTrue(words() === parsed)
        controller.resumeWorkspace()
        try await waitFor { controller.list?.sourcesReady == true }
        XCTAssertTrue(words() === parsed, "Resuming must not read an unchanged file again.")
        controller.cancel()
        try Data("The monthly choir rehearsal moved to Studio Maple.".utf8).write(to: file)
        controller.resumeWorkspace()
        try await waitFor { controller.list?.sourcesReady == true }
        XCTAssertTrue(controller.list?.rows.contains { $0.quote.contains("Studio Maple") } == true)
        XCTAssertFalse(controller.list?.rows.contains { $0.quote == evidence } == true)
        owner.openedProjectRoot = nil
        XCTAssertNil(controller.savedPages)
    }

    func testExpandFollowsAvailableSpaceWhenFilesAreHiddenAndShown() async throws {
        let owner = try reader()
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let files = try XCTUnwrap(split.splitViewItems.first)
        window.setContentSize(NSSize(width: 1024, height: 700))
        files.isCollapsed = false
        split.view.layoutSubtreeIfNeeded()
        let list = try await explore(owner)
        let original = list.bookmark()
        let compactWidth = window.frame.width
        XCTAssertFalse(owner.canExpandExplore)
        XCTAssertFalse(list.allowsExpansion)
        _ = try sources(in: list)
        let workspace = try XCTUnwrap(
            window.toolbar?.items.first { $0.itemIdentifier == ReaderToolbar.workspaceID } as? NSToolbarItemGroup)
        let initialPresentation = workspace.controlRepresentation
        try await captureExploreWindow(window, named: "explore-compact-files")

        files.isCollapsed = true
        split.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(owner.canExpandExplore)
        try click("expand", in: list)
        split.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(list.expanded)
        try await captureExploreWindow(window, named: "explore-expanded-without-files")

        files.isCollapsed = false
        split.view.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(window.frame.width, compactWidth)
        XCTAssertFalse(list.expanded)
        XCTAssertFalse(list.allowsExpansion)
        XCTAssertTrue(owner.relatedPassages.list === list)
        XCTAssertEqual(list.bookmark().rows, original.rows)
        _ = try sources(in: list)
        try await captureExploreWindow(window, named: "explore-files-restored")
        XCTAssertEqual(workspace.controlRepresentation, initialPresentation)

        files.isCollapsed = true
        split.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(list.expanded, "A temporary space constraint must not discard the preferred layout.")
        try click("collapse", in: list)
        files.isCollapsed = false
        split.view.layoutSubtreeIfNeeded()
        files.isCollapsed = true
        split.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(list.allowsExpansion)
        XCTAssertFalse(list.expanded, "An explicit collapse should stick.")
    }

    func testEscapeCollapsesThenHidesAndResumeKeepsOriginalSelection() async throws {
        let owner = try reader()
        defer { owner.close() }
        let controller = owner.relatedPassages
        let list = try await explore(owner)
        let original = list.bookmark()
        let text = owner.reader.textView
        let range = text.selectedRange()
        let other = NSRange(try XCTUnwrap(text.string.range(of: "music stands")), in: text.string)
        try capture(list.view, named: "explore")
        let width = list.view.bounds.width
        try click("expand", in: list)
        owner.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(list.expanded)
        XCTAssertGreaterThan(list.view.bounds.width, width)
        list.dismiss?()
        XCTAssertFalse(list.expanded)
        XCTAssertTrue(controller.list === list)
        list.dismiss?()
        XCTAssertNil(controller.list)
        XCTAssertTrue(controller.hasWorkspace)
        text.setSelectedRange(other)
        controller.resumeWorkspace()
        let resumed = try XCTUnwrap(controller.list)
        try await waitFor { !resumed.rows.isEmpty }
        XCTAssertEqual(resumed.bookmark().rows, original.rows)
        XCTAssertEqual(text.selectedRange(), other)
        try await waitFor { controller.chat?.assistant.panel.ready == true }
        try sources(in: resumed).performClick(nil)
        resumed.view.layoutSubtreeIfNeeded()
        try click("pin", in: resumed)
        XCTAssertEqual(text.selectedRange(), range)
        resumed.end?()
        XCTAssertFalse(controller.hasWorkspace)
        XCTAssertNil(controller.list)
    }

    func testWholeDocumentSourcesStayInteractiveAndKeepChecksAfterBackAndRefresh() async throws {
        let owner = try reader()
        defer { owner.close() }
        let host = try XCTUnwrap(owner.window)
        try toggleExplore(owner)
        let list = try XCTUnwrap(owner.relatedPassages.list)
        try await waitFor { list.sourcesReady }
        try sources(in: list).performClick(nil)
        let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
        let row = try XCTUnwrap(list.rows.firstIndex { $0.url.lastPathComponent == "bookings.md" })
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.toggleSelection?()
        XCTAssertEqual(list.selected, [row])
        let folder = try XCTUnwrap(owner.openedProjectRoot)
        let sibling = try ReaderWindow(root: folder, document: list.rows[row].url)
        defer { sibling.close() }
        let tab = try XCTUnwrap(sibling.window)
        owner.onOpenSourceTab = { _ in
            host.addTabbedWindow(tab, ordered: .above)
            sibling.showWindow(nil)
            return sibling
        }
        defer { owner.onOpenSourceTab = nil }
        table.activateSelection?()
        try await waitFor { host.tabGroup?.selectedWindow === tab }
        sibling.goBack(nil)
        try await waitFor { host.tabGroup?.selectedWindow === host }
        XCTAssertTrue(owner.relatedPassages.list === list)
        XCTAssertTrue(list.sourcesReady)
        XCTAssertEqual(list.selected, [row])
        list.reload?()
        try await waitFor { list.sourcesReady }
        XCTAssertEqual(list.selected, [row])
        XCTAssertEqual(table.selectedRow, row)
    }

    func testReviewImpactReturnsToUsableResultsAndUnsavedDraft() async throws {
        try await reviewImpact(narrow: false)
    }

    func testNarrowImpactRestoresPopoverAndRejectsChangedDraft() async throws {
        try await reviewImpact(narrow: true)
    }

    func testNarrowPaperDecisionResumesTheSameSourcesBeforeApplying() async throws {
        let owner = try reader()
        let host = try XCTUnwrap(owner.window)
        let file = try XCTUnwrap(owner.documentURL)
        let folder = try XCTUnwrap(owner.openedProjectRoot)
        let sessions = WritingSessions()
        owner.writingSessions = sessions
        var sibling: ReaderWindow?
        var expectedChecks = Set<Int>()
        defer {
            owner.onOpenSourceTab = nil
            sibling?.close()
            owner.close()
        }
        owner.onOpenSourceTab = { [weak owner] url in
            XCTAssertTrue(owner?.relatedPassages.list?.sourcesReady == true)
            XCTAssertEqual(owner?.relatedPassages.list?.selected, expectedChecks)
            guard sibling == nil, let target = try? ReaderWindow(root: folder, document: url),
                let tab = target.window
            else { return nil }
            target.writingSessions = sessions
            target.onEditMarkdown = { _, _, _ in }
            sibling = target
            host.addTabbedWindow(tab, ordered: .above)
            target.showWindow(nil)
            return target
        }
        host.setContentSize(NSSize(width: 640, height: 700))
        host.contentView?.layoutSubtreeIfNeeded()
        let list = try startExploring(owner)
        try await waitFor { list.sourcesReady && list.primaryAction != nil && list.view.window != nil }
        XCTAssertFalse(list.view.window === host)
        expectedChecks = list.selected
        let present = try XCTUnwrap(list.presentCanvas)
        let pages = EvidencePages(
            source: try XCTUnwrap(list.rows.first), related: expectedChecks.sorted().map { list.rows[$0] },
            next: try XCTUnwrap(list.primaryAction), widget: true, presentCanvas: present,
            onOpen: { _ in XCTFail("Editing must use the decision action") })
        XCTAssertTrue(present(pages))
        let papers = try XCTUnwrap(owner.evidenceContent)
        func editButton() -> NSButton? {
            descendants(papers).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "EvidenceNext" }
        }
        try await waitFor { editButton()?.isEnabled == true }
        let edit = try XCTUnwrap(editButton())
        XCTAssertEqual(edit.title, knowledgeFixString("edit"))
        edit.performClick(nil)
        try await waitFor { sibling?.writer != nil }
        XCTAssertEqual(sibling?.documentURL, file)
        XCTAssertEqual(sibling?.writer?.editor.string, owner.readingSource)
        XCTAssertNil(owner.evidenceContent)
        XCTAssertNil(host.attachedSheet)
    }

    private func reviewImpact(narrow: Bool) async throws {
        let owner = try reader()
        let host = try XCTUnwrap(owner.window)
        let file = try XCTUnwrap(owner.documentURL)
        let folder = try XCTUnwrap(owner.openedProjectRoot)
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), owner: owner)
        let original = writer.editor.string
        let edit = "Reserve Studio Birch for the monthly choir rehearsal."
        writer.editor.insertText(edit, replacementRange: (original as NSString).range(of: phrase))
        let caret = writer.editor.selectedRange()
        var sibling: ReaderWindow?
        defer {
            owner.onOpenSourceTab = nil
            sibling?.close()
            owner.close()
        }
        owner.onOpenSourceTab = { url in
            guard sibling == nil, let reader = try? ReaderWindow(root: folder, document: url),
                let tab = reader.window
            else { return nil }
            sibling = reader
            host.addTabbedWindow(tab, ordered: .above)
            reader.showWindow(nil)
            return reader
        }

        if narrow {
            host.setContentSize(NSSize(width: 640, height: 700))
            host.contentView?.layoutSubtreeIfNeeded()
        }
        owner.reviewImpact(nil)
        let list = try XCTUnwrap(owner.relatedPassages.list)
        try await waitFor { list.sourcesReady }
        if narrow { XCTAssertFalse(list.view.window === host) }
        let row = try XCTUnwrap(list.rows.firstIndex { $0.url.lastPathComponent == "bookings.md" })
        let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        for _ in 0..<2 {
            table.activateSelection?()
            try await waitFor { sibling != nil && host.tabGroup?.selectedWindow === sibling?.window }
            let target = try XCTUnwrap(sibling)
            XCTAssertEqual(target.documentURL, list.rows[row].url)
            target.goBack(nil)
            try await waitFor { host.tabGroup?.selectedWindow === host && list.sourcesReady && list.view.window != nil }
            XCTAssertTrue(owner.relatedPassages.list === list)
            XCTAssertTrue(list.sourcesReady)
            XCTAssertEqual(table.selectedRow, row)
            XCTAssertTrue(owner.writer === writer)
            XCTAssertEqual(writer.editor.selectedRange(), caret)
            XCTAssertTrue(writer.editor.string.contains(edit))
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), original)
        }
        if narrow {
            table.activateSelection?()
            try await waitFor { host.tabGroup?.selectedWindow === sibling?.window }
            writer.editor.insertText("Also ", replacementRange: NSRange(location: 0, length: 0))
            let target = try XCTUnwrap(sibling)
            let back = NSMenuItem(title: "", action: #selector(ReaderWindow.goBack(_:)), keyEquivalent: "[")
            XCTAssertFalse(target.validateMenuItem(back))
            target.goBack(nil)
            XCTAssertTrue(host.tabGroup?.selectedWindow === target.window)
            owner.openedProjectRoot = nil
            XCTAssertNil(owner.relatedPassages.list)
            XCTAssertFalse(target.validateMenuItem(back))
            host.tabGroup?.selectedWindow = host
            writer.editor.undoManager?.undo()
        }
        writer.editor.undoManager?.undo()
        XCTAssertEqual(writer.editor.string, original)
    }

    func testFailedSourceVisitRestoresOnlyUnchangedUniqueChecks() async throws {
        let owner = try reader()
        defer { owner.close() }
        let root = try XCTUnwrap(owner.openedProjectRoot)
        let other = root.appendingPathComponent("schedule.md")
        try Data("[Choir](rehearsal.md) rehearses every month.".utf8).write(to: other)
        try toggleExplore(owner)
        let list = try XCTUnwrap(owner.relatedPassages.list)
        try await waitFor { list.sourcesReady }
        try sources(in: list).performClick(nil)
        let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
        let unchanged = try XCTUnwrap(list.rows.firstIndex { $0.url.lastPathComponent == "bookings.md" })
        let changed = try XCTUnwrap(list.rows.firstIndex { $0.url == other })
        for index in [unchanged, changed] {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.toggleSelection?()
        }
        let bookmark = list.bookmark()
        XCTAssertEqual(bookmark.included, [unchanged, changed])
        try Data("[Choir](rehearsal.md) rehearses on Thursdays.".utf8).write(to: other)
        table.activateSelection?()
        try await waitFor { list.rows.isEmpty }
        list.reload?()
        try await waitFor { list.sourcesReady }
        XCTAssertEqual(list.selected.map { list.rows[$0].url.lastPathComponent }, ["bookings.md"])
        XCTAssertTrue(list.rows.contains { $0.url == other })
        let ambiguous = RelatedPassageList.Bookmark(
            rows: bookmark.rows + [bookmark.rows[unchanged]], map: false,
            position: .zero, row: unchanged, included: [unchanged])
        XCTAssertFalse(list.restore(ambiguous))
        XCTAssertTrue(list.selected.isEmpty)
    }

    #if !APP_STORE
        func testProviderDiscoveryAndResumeDoNotFlashSourcesOrStealTheActiveTab() async throws {
            let owner = try reader()
            defer { owner.close() }
            let split = try XCTUnwrap(owner.window?.contentViewController as? NSSplitViewController)
            let sidebar = try XCTUnwrap(split.splitViewItems.last?.viewController as? ContentsSidebar)
            let controller = owner.relatedPassages
            let installed = controller.chatServices.discover
            let release = DispatchSemaphore(value: 0)
            defer { release.signal() }
            controller.chatServices.discover = {
                release.wait()
                return installed()
            }
            let list = try startExploring(owner)
            let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
            XCTAssertTrue(table.isHiddenOrHasHiddenAncestor)
            try await waitFor { controller.chat != nil }
            let chat = try XCTUnwrap(controller.chat)
            XCTAssertFalse(list.rows.isEmpty)
            XCTAssertFalse(chat.assistant.panel.ready)
            XCTAssertTrue(table.isHiddenOrHasHiddenAncestor)
            XCTAssertFalse(owner.window?.firstResponder === table)

            sidebar.showOutline()
            release.signal()
            try await waitFor { chat.assistant.panel.ready }
            XCTAssertFalse(sidebar.discoveryVisible)
            XCTAssertNil(chat.view.window)
            sidebar.revealDiscovery()
            XCTAssertTrue(chat.view.window === owner.window)
            XCTAssertFalse(chat.view.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(table.isHiddenOrHasHiddenAncestor)

            controller.cancel()
            controller.resumeWorkspace()
            let resumed = try XCTUnwrap(controller.list)
            let rows = try XCTUnwrap(descendants(resumed.view).compactMap { $0 as? SidebarTableView }.first)
            XCTAssertTrue(rows.isHiddenOrHasHiddenAncestor)
            try await waitFor { chat.view.window === owner.window }
            XCTAssertFalse(chat.view.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(rows.isHiddenOrHasHiddenAncestor)
        }

        func testNewIgnoreRuleDuringApprovalBlocksDelivery() async throws {
            let owner = try reader()
            defer { owner.close() }
            let root = try XCTUnwrap(owner.openedProjectRoot)
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.currentDirectoryURL = root
            git.arguments = ["init", "-q"]
            try git.run()
            git.waitUntilExit()
            XCTAssertEqual(git.terminationStatus, 0)
            let controller = owner.relatedPassages
            var confirmed = false
            controller.chatServices.confirm = { _, _ in
                do { try Data("bookings.md\n".utf8).write(to: root.appendingPathComponent(".gitignore")) } catch {
                    XCTFail(error.localizedDescription)
                }
                confirmed = true
                return .alertFirstButtonReturn
            }
            let list = try await explore(owner)
            let chat = try XCTUnwrap(controller.chat)
            XCTAssertTrue(list.selected.contains(try XCTUnwrap(list.rows.firstIndex { $0.quote == evidence })))
            list.onExplain?()
            try await waitFor { confirmed && chat.assistant.panel.ready }
            XCTAssertFalse(chat.hasConversation)
            XCTAssertFalse(chat.assistant.explorationIsCurrent)
        }

        func testCheckAgainDetectsNewProviderWithoutSending() async throws {
            let owner = try reader()
            defer { owner.close() }
            let controller = owner.relatedPassages
            let installed = controller.chatServices.discover
            controller.chatServices.discover = { [] }
            controller.chatServices.availability = { .disabled }
            let list = try await explore(owner)
            let chat = try XCTUnwrap(controller.chat)
            XCTAssertFalse(list.canDiscuss)
            XCTAssertNil(list.explainTitle)
            XCTAssertNil(chat.view.window)
            chat.assistant.services.discover = installed
            list.reload?()
            try await waitFor { list.explainTitle != nil }
            XCTAssertTrue(list.canDiscuss)
            XCTAssertFalse(chat.hasConversation)
            XCTAssertFalse(chat.view.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(list.selected.contains(try XCTUnwrap(list.rows.firstIndex { $0.quote == evidence })))
        }

        func testRefreshAfterSavingOpensOnlyTheUpdatedExcerptsInAnotherTab() async throws {
            try await checkSavedPassages(changesOrigin: false)
        }

        func testRefreshAfterSavingBothTheSelectionAndItsSource() async throws {
            try await checkSavedPassages(changesOrigin: true)
        }

        private func checkSavedPassages(changesOrigin: Bool) async throws {
            let owner = try reader()
            let host = try XCTUnwrap(owner.window)
            let folder = try XCTUnwrap(owner.openedProjectRoot)
            let list = try await explore(owner)
            let original = try XCTUnwrap(owner.relatedPassages.chat)
            let file = try XCTUnwrap(list.rows.first { $0.quote == evidence }?.url)
            let old = try String(contentsOf: file, encoding: .utf8)
            let revised = old.replacingOccurrences(of: "Studio Birch", with: "Studio Maple")
            var target: ReaderWindow?
            defer {
                owner.onOpenSourceTab = nil
                target?.close()
                owner.close()
            }
            owner.onOpenSourceTab = { [weak self] url in
                guard let sibling = try? ReaderWindow(root: folder, document: url), let tab = sibling.window else {
                    return nil
                }
                target = sibling
                try? self?.prepareExploreProvider(sibling)
                sibling.localReview.cancel()
                sibling.localReview.ready = { false }
                tab.setFrameAutosaveName("")
                host.addTabbedWindow(tab, ordered: .above)
                sibling.showWindow(nil)
                return sibling
            }
            let updated = changesOrigin ? phrase.replacingOccurrences(of: "a room", with: "Studio Maple") : phrase
            if changesOrigin {
                XCTAssertTrue(original.assistant.prepareDraft(draft))
                let origin = try XCTUnwrap(owner.documentURL)
                let text = try String(contentsOf: origin, encoding: .utf8)
                try Data(text.replacingOccurrences(of: phrase, with: updated).utf8).write(to: origin)
                owner.markdownSaved(at: origin)
            }
            try Data(revised.utf8).write(to: file)
            owner.markdownSaved(at: file)
            XCTAssertFalse(original.assistant.explorationIsCurrent)
            guard owner.relatedPassages.list === list, list.view.window === host else {
                return XCTFail("Saving detached Explore from the original tab")
            }
            XCTAssertTrue(list.needsRecheck)
            XCTAssertFalse(list.sourcesReady)
            XCTAssertNil(list.currentFix)
            XCTAssertNil(list.primaryAction)
            XCTAssertNil(list.fixAction)
            if changesOrigin {
                owner.relatedPassages.cancel()
                owner.relatedPassages.resumeWorkspace()
            }
            let visible = try XCTUnwrap(owner.relatedPassages.list)
            XCTAssertTrue(visible.needsRecheck)
            XCTAssertTrue(visible.view.window === host)
            XCTAssertFalse(original.view.isHiddenOrHasHiddenAncestor)
            XCTAssertFalse(original.assistant.panel.submit.isEnabled)
            XCTAssertEqual(original.assistant.panel.status.stringValue, passageString("updated"))
            try await captureExploreWindow(host, named: changesOrigin ? "reopen-saved" : "reference-saved")
            try click("refresh", in: visible)
            try await waitFor { target?.relatedPassages.chat?.assistant.panel.ready == true }
            let next = try XCTUnwrap(target?.relatedPassages.chat)
            XCTAssertTrue(owner.relatedPassages.chat === original)
            XCTAssertEqual(original.assistant.panel.question.string, changesOrigin ? draft : "")
            XCTAssertTrue(next.assistant.panel.question.string.isEmpty)
            XCTAssertFalse(next.hasConversation)
            XCTAssertTrue(next.assistant.explorationIsCurrent)
            let approved = try XCTUnwrap(next.assistant.project)
            XCTAssertTrue(approved.excerptsOnly)
            XCTAssertEqual(approved.files.count, 2)
            XCTAssertTrue(approved.source.contains("Studio Maple"))
            XCTAssertTrue(approved.source.contains(updated))
            XCTAssertFalse(approved.source.contains("Instrument repairs"))
            XCTAssertFalse(approved.source.contains("music stands"))
        }

        func testRefreshKeepsDraftWhenCheckedFileChanges() async throws {
            let owner = try reader()
            defer { owner.close() }
            let controller = owner.relatedPassages
            let list = try await explore(owner)
            let chat = try XCTUnwrap(controller.chat)
            XCTAssertFalse(chat.view.isHiddenOrHasHiddenAncestor)
            let editor = chat.assistant.panel.question
            editor.string = draft
            chat.assistant.textDidChange(Notification(name: NSText.didChangeNotification, object: editor))
            try sources(in: list).performClick(nil)
            XCTAssertTrue(chat.view.isHiddenOrHasHiddenAncestor)
            try click("backToChat", in: list)
            XCTAssertEqual(editor.string, draft)
            try sources(in: list).performClick(nil)
            let file = try XCTUnwrap(list.rows.first { $0.quote == evidence }?.url)
            try Data("Revised hours".utf8).write(to: file)
            list.reload?()
            try await waitFor { !list.rows.contains(where: { $0.quote == self.evidence }) }
            XCTAssertTrue(controller.chat === chat)
            XCTAssertEqual(editor.string, draft)
            XCTAssertNil(list.explainTitle)
            XCTAssertNil(chat.view.window)
        }

        func testWideDefaultCanNarrowRestoreAndExcludeBeforeApproval() async throws {
            let owner = try reader()
            defer { owner.close() }
            let controller = owner.relatedPassages
            let root = try XCTUnwrap(owner.openedProjectRoot)
            for number in 1...14 {
                try Data("The monthly choir rehearsal requires key number \(number).".utf8)
                    .write(to: root.appendingPathComponent("keys-\(number).md"))
            }
            var approvals = 0
            var shared = ""
            controller.chatServices.confirm = { [weak controller] _, _ in
                approvals += 1
                shared = controller?.chat?.assistant.sharedContent ?? ""
                return .cancel
            }
            controller.chatServices.answer = { _, _ in
                XCTFail("Checking passages or cancelling must never send a request")
                throw CancellationError()
            }
            let list = try await explore(owner)
            try sources(in: list).performClick(nil)
            list.view.layoutSubtreeIfNeeded()
            let scope = try XCTUnwrap(
                descendants(list.view).first { $0.identifier?.rawValue == "ExploreNarrowScope" } as? NSButton)
            let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
            XCTAssertFalse(scope.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(scope.title, passageString("selectionOnly"))
            let initial = list.selected
            XCTAssertEqual(
                Set(initial.map { list.rows[$0].quote }),
                Set((1...14).map { "The monthly choir rehearsal requires key number \($0)." } + [evidence]))
            XCTAssertFalse(initial.contains(0))
            XCTAssertEqual(controller.chat?.assistant.project?.files.count, initial.count + 1)
            let window = try XCTUnwrap(owner.window)
            try await captureExploreWindow(window, named: "explore-wide-default")
            let excluded = try XCTUnwrap(initial.min())
            let quote = list.rows[excluded].quote
            table.selectRowIndexes(IndexSet(integer: excluded), byExtendingSelection: false)
            table.toggleSelection?()
            let chosen = initial.subtracting([excluded])
            XCTAssertEqual(list.selected, chosen)
            scope.performClick(nil)
            XCTAssertTrue(list.selected.isEmpty)
            XCTAssertEqual(controller.chat?.assistant.project?.files.count, 1)
            XCTAssertEqual(scope.title, passageString("restoreSources"))
            window.setContentSize(NSSize(width: 1024, height: 700))
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertFalse(scope.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(scope.visibleRect.contains(scope.bounds))
            try await captureExploreWindow(window, named: "explore-restore-narrow")
            scope.performClick(nil)
            XCTAssertEqual(list.selected, chosen)
            try click("refresh", in: list)
            try await waitFor { list.sourcesReady && list.explainTitle != nil }
            XCTAssertEqual(list.selected, chosen)
            XCTAssertEqual(approvals, 0)
            let chat = try XCTUnwrap(controller.chat)
            let project = try XCTUnwrap(chat.assistant.project)
            XCTAssertEqual(project.files.count, chosen.count + 1)
            XCTAssertFalse(project.source.contains(quote))
            XCTAssertTrue(chosen.allSatisfy { project.source.contains(list.rows[$0].quote) })
            try click("backToChat", in: list)
            let explain = try XCTUnwrap(chat.assistant.panel.suggestions.arrangedSubviews.first as? NSButton)
            explain.performClick(nil)
            try await waitFor { approvals == 1 && chat.assistant.panel.ready }
            XCTAssertTrue(shared.hasSuffix(project.source))
            XCTAssertFalse(chat.hasConversation)
        }

        private func scopeButton(in list: RelatedPassageList) throws -> NSButton {
            try XCTUnwrap(
                descendants(list.view).first { $0.identifier?.rawValue == "ExploreNarrowScope" } as? NSButton)
        }

        private func shows(_ text: String, in list: RelatedPassageList) -> Bool {
            descendants(list.view).compactMap { $0 as? NSTextField }.contains {
                $0.stringValue == text && !$0.isHiddenOrHasHiddenAncestor
            }
        }

        private func toggle(_ row: Int, in list: RelatedPassageList) throws {
            let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.toggleSelection?()
        }

        func testNarrowingStaysAvailableWhenTheChecksExceedTheCapacity() async throws {
            let owner = try reader()
            defer { owner.close() }
            let root = try XCTUnwrap(owner.openedProjectRoot)
            let filler = String(repeating: "Unrelated background wording. ", count: 10_000)
            for name in ["keys", "lights"] {
                try Data(("The monthly choir rehearsal requires \(name).\n\n" + filler).utf8)
                    .write(to: root.appendingPathComponent(name + ".md"))
            }
            let list = try await explore(owner)
            try sources(in: list).performClick(nil)
            let row = try XCTUnwrap(
                list.rows.indices.first {
                    ["keys.md", "lights.md"].contains(list.rows[$0].url.lastPathComponent)
                        && !list.selected.contains($0)
                })
            try toggle(row, in: list)
            XCTAssertTrue(shows(passageString("capacity"), in: list))
            let chat = try XCTUnwrap(owner.relatedPassages.chat)
            XCTAssertNil(chat.view.window, "An oversized scope must not leave a send button in place.")
            let scope = try scopeButton(in: list)
            XCTAssertFalse(scope.isHiddenOrHasHiddenAncestor)
            scope.performClick(nil)
            XCTAssertTrue(list.selected.isEmpty)
            XCTAssertTrue(chat.view.window === owner.window)
            XCTAssertEqual(chat.assistant.project?.files.count, 1)
        }

        func testRefreshThatDropsASourceKeepsAnUnusedComposerOnTheRemainingChecks() async throws {
            let owner = try reader(link: "[[bookings]]")
            defer { owner.close() }
            let root = try XCTUnwrap(owner.openedProjectRoot)
            try Data("The monthly choir rehearsal requires a key.".utf8)
                .write(to: root.appendingPathComponent("keys.md"))
            let list = try await explore(owner)
            let chat = try XCTUnwrap(owner.relatedPassages.chat)
            XCTAssertEqual(list.selected.count, 2)
            // A second page with the same name makes the wiki link ambiguous
            // without changing the bytes of a checked file.
            let folder = root.appendingPathComponent("archive", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("Unrelated.".utf8).write(to: folder.appendingPathComponent("bookings.md"))
            list.reload?()
            try await waitFor { list.sourcesReady }
            XCTAssertEqual(list.selected.map { list.rows[$0].url.lastPathComponent }, ["keys.md"])
            try await waitFor { chat.assistant.panel.ready }
            XCTAssertTrue(chat.view.window === owner.window)
            XCTAssertNotNil(list.explainTitle)
            XCTAssertEqual(
                chat.assistant.project?.files.map(\.url.lastPathComponent), ["rehearsal.md", "keys.md"])
            XCTAssertFalse(chat.hasConversation)
        }

        func testRestoreSourcesSurvivesRefreshAndResumeOnlyForTheSameEvidence() async throws {
            let owner = try reader()
            defer { owner.close() }
            let controller = owner.relatedPassages
            let list = try await explore(owner)
            try sources(in: list).performClick(nil)
            let initial = list.selected
            XCTAssertFalse(initial.isEmpty)
            try scopeButton(in: list).performClick(nil)
            XCTAssertTrue(list.selected.isEmpty)
            list.reload?()
            try await waitFor { list.sourcesReady && list.explainTitle != nil }
            XCTAssertFalse(try scopeButton(in: list).isHiddenOrHasHiddenAncestor)
            controller.cancel()
            controller.resumeWorkspace()
            let resumed = try XCTUnwrap(controller.list)
            try await waitFor { resumed.sourcesReady && resumed.explainTitle != nil }
            let scope = try scopeButton(in: resumed)
            XCTAssertEqual(scope.title, passageString("restoreSources"))
            scope.performClick(nil)
            XCTAssertEqual(resumed.selected, initial)
            scope.performClick(nil)
            XCTAssertTrue(resumed.selected.isEmpty)

            let root = try XCTUnwrap(owner.openedProjectRoot)
            try Data("The monthly choir rehearsal requires a key.".utf8)
                .write(to: root.appendingPathComponent("keys.md"))
            resumed.reload?()
            try await waitFor { resumed.rows.contains { $0.url.lastPathComponent == "keys.md" } }
            XCTAssertTrue(try scopeButton(in: resumed).isHidden)
        }

        func testClearingEveryCheckReadsTheSameByHandAndByButton() async throws {
            let owner = try reader()
            defer { owner.close() }
            let list = try await explore(owner)
            try sources(in: list).performClick(nil)
            try scopeButton(in: list).performClick(nil)
            XCTAssertTrue(shows(passageString("selection"), in: list))
            try scopeButton(in: list).performClick(nil)
            for row in list.selected { try toggle(row, in: list) }
            XCTAssertTrue(list.selected.isEmpty)
            XCTAssertTrue(shows(passageString("selection"), in: list))
            XCTAssertFalse(shows(passageString("local"), in: list))
        }

        func testChangingAnUnusedScopeKeepsTheComposerInPlace() async throws {
            let owner = try reader()
            defer { owner.close() }
            let list = try await explore(owner)
            try click("expand", in: list)
            let chat = try XCTUnwrap(owner.relatedPassages.chat)
            try await waitFor { chat.view.window === owner.window }
            let window = try XCTUnwrap(owner.window)
            let question = chat.assistant.panel.question
            XCTAssertTrue(window.makeFirstResponder(question))
            let row = try XCTUnwrap(list.selected.first)
            try toggle(row, in: list)
            XCTAssertTrue(window.firstResponder === question, "Changing a check must not take focus from the draft.")
            XCTAssertFalse(chat.view.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(chat.assistant.project?.files.count, 1)
            try toggle(row, in: list)
            XCTAssertTrue(window.firstResponder === question)
            XCTAssertEqual(chat.assistant.project?.files.count, 2)
            XCTAssertFalse(chat.hasConversation)
        }

        func testCompareFocusesTheCurrentMatchAndShowsALonePairTogether() async throws {
            let owner = try reader()
            defer { owner.close() }
            let list = try await explore(owner)
            try sources(in: list).performClick(nil)
            let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
            let host = try XCTUnwrap(
                descendants(list.view).first { $0.identifier?.rawValue == "ExploreEvidence" }
                    as? NSHostingView<EvidencePages?>)
            XCTAssertEqual(list.rows.count, 2)
            XCTAssertEqual(table.selectedRow, 1)
            XCTAssertNil(host.rootView?.initialIndex)
            let root = try XCTUnwrap(owner.openedProjectRoot)
            try Data("The monthly choir rehearsal requires a key.".utf8)
                .write(to: root.appendingPathComponent("keys.md"))
            list.reload?()
            try await waitFor { list.sourcesReady && list.rows.count == 3 }
            for (row, focus) in [(0, nil), (1, 0), (2, 1)] as [(Int, Int?)] {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                XCTAssertEqual(host.rootView?.initialIndex, focus)
            }
        }

        func testDiscussUsesChecksChangedWhileTheSourcesAreRevalidated() async throws {
            let owner = try reader()
            defer { owner.close() }
            let root = try XCTUnwrap(owner.openedProjectRoot)
            try Data("The monthly choir rehearsal requires a key.".utf8)
                .write(to: root.appendingPathComponent("keys.md"))
            let list = try await explore(owner)
            let chat = try XCTUnwrap(owner.relatedPassages.chat)
            defer { chat.assistant.panel.question.string = "" }
            XCTAssertTrue(chat.assistant.prepareDraft(draft))
            let checked = list.selected.sorted()
            XCTAssertEqual(checked.count, 2)
            try sources(in: list).performClick(nil)
            try toggle(checked[0], in: list)
            XCTAssertNil(chat.view.window)
            list.include?([list.rows[checked[1]]])
            try toggle(checked[1], in: list)
            // The unsent question belongs to the earlier checks, so opening the
            // requested chat has to ask before replacing it.
            try await waitFor { owner.window?.attachedSheet != nil }
            let sheet = try XCTUnwrap(owner.window?.attachedSheet)
            owner.window?.endSheet(sheet, returnCode: .alertFirstButtonReturn)
            XCTAssertTrue(owner.relatedPassages.chat === chat)
            XCTAssertEqual(chat.assistant.panel.question.string, draft)
        }

        func testCompactExplanationSuggestsEvidenceAndWaitsForConsent() async throws {
            let owner = try reader()
            defer { owner.close() }
            let controller = owner.relatedPassages
            let quote = evidence
            var approvals = 0
            var calls = 0
            controller.chatServices.confirm = { [weak controller] alert, _ in
                approvals += 1
                XCTAssertTrue(alert.messageText.contains("OpenAI"))
                let content = controller?.chat?.assistant.sharedContent ?? ""
                XCTAssertTrue(content.contains(quote))
                XCTAssertFalse(content.contains("Instrument repairs"))
                return approvals == 1 ? .cancel : .alertFirstButtonReturn
            }
            controller.chatServices.answer = { prompt, provider in
                calls += 1
                XCTAssertEqual(provider.provider, .codex)
                XCTAssertTrue(prompt.contains(quote))
                return "Use Studio Birch. [[cite:\(quote)]]"
            }
            let list = try await explore(owner)
            let row = try XCTUnwrap(list.rows.firstIndex { $0.quote == quote })
            XCTAssertEqual(list.selected, [row])
            let chat = try XCTUnwrap(controller.chat)
            let panel = chat.assistant.panel
            let action = try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton)
            XCTAssertEqual(action.title, passageString("explainPassages"))
            XCTAssertFalse(action.isHiddenOrHasHiddenAncestor)
            XCTAssertFalse(panel.question.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(chat.assistant.explorationProvider, .external(.codex))
            list.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(chat.view.bounds.width, list.view.bounds.width, accuracy: 1)
            let scope = try sources(in: list)
            XCTAssertTrue(scope.title.contains("bookings.md"))
            XCTAssertTrue(scope.title.contains(passageString("sources")))
            XCTAssertTrue(scope.toolTip?.contains("bookings.md") == true)
            let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
            XCTAssertTrue(table.isHiddenOrHasHiddenAncestor)
            scope.performClick(nil)
            XCTAssertFalse(table.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(chat.view.isHiddenOrHasHiddenAncestor)
            try click("backToChat", in: list)
            XCTAssertFalse(panel.question.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(list.selected, [row])
            XCTAssertEqual(approvals, 0)
            XCTAssertEqual(calls, 0)
            action.performClick(nil)
            try await waitFor { approvals == 1 && chat.assistant.panel.ready }
            XCTAssertEqual(calls, 0)
            XCTAssertFalse(chat.hasConversation)
            let primary = try XCTUnwrap(chat.assistant.panel.suggestions.arrangedSubviews.first as? NSButton)
            primary.performClick(nil)
            try await waitFor { chat.assistant.lastExplorationTurn != nil }
            XCTAssertEqual(approvals, 2)
            XCTAssertEqual(calls, 1)
            XCTAssertEqual(chat.assistant.lastExplorationTurn?.evidence.first?.quote, quote)
        }

        func testReviewRegressionExploreRejectsNewlyIgnoredCitation() async throws {
            let owner = try reader()
            let folder = try XCTUnwrap(owner.openedProjectRoot)
            defer {
                owner.onOpenSourceTab = nil
                owner.close()
            }
            owner.onOpenSourceTab = { _ in
                XCTFail("A newly ignored source must not open from the previous chat")
                return nil
            }

            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.currentDirectoryURL = folder
            git.arguments = ["init", "-q"]
            try git.run()
            git.waitUntilExit()
            XCTAssertEqual(git.terminationStatus, 0)
            let list = try await explore(owner)
            let row = try XCTUnwrap(list.rows.firstIndex { $0.quote == evidence })
            let passage = list.rows[row]
            let citation = "Studio Birch"
            let source = try XCTUnwrap(String(data: passage.bytes, encoding: .utf8))
            let range = NSRange(try XCTUnwrap(source.range(of: citation)), in: source)
            let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            XCTAssertTrue(list.selected.contains(row))
            XCTAssertEqual(list.exploreCitation(at: passage.url, range: range)?.quote, citation)
            try await waitFor { owner.relatedPassages.chat != nil }
            let chat = try XCTUnwrap(owner.relatedPassages.chat)

            try Data((passage.url.lastPathComponent + "\n").utf8).write(to: folder.appendingPathComponent(".gitignore"))
            let admitted = await passage.admitted(in: folder)
            XCTAssertFalse(admitted)
            chat.onSource?(passage.url, range)
            try await waitFor { !list.isChecking }
            XCTAssertTrue(owner.relatedPassages.chat === chat)
            XCTAssertTrue(list.selected.contains(row))
            XCTAssertTrue(
                descendants(list.view).compactMap { $0 as? NSTextField }.contains {
                    !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains(passageString("changed"))
                })
        }

        func testNativeSourceTabsReuseAndReturnToPinnedChat() async throws {
            let owner = try reader()
            let host = try XCTUnwrap(owner.window)
            let folder = try XCTUnwrap(owner.openedProjectRoot)
            let original = try XCTUnwrap(owner.documentURL)
            let schedule = folder.appendingPathComponent("schedule.md")
            try Data("The next [monthly choir rehearsal](rehearsal.md) starts at 5 pm.".utf8).write(to: schedule)
            var siblings = [ReaderWindow]()
            defer {
                owner.onOpenSourceTab = nil
                for sibling in siblings { sibling.close() }
                owner.close()
            }
            owner.onOpenSourceTab = { url in
                guard let sibling = try? ReaderWindow(root: folder, document: url), let tab = sibling.window else {
                    XCTFail("Could not open source tab")
                    return nil
                }
                siblings.append(sibling)
                sibling.localReview.cancel()
                sibling.localReview.ready = { false }
                tab.setFrameAutosaveName("")
                host.addTabbedWindow(tab, ordered: .above)
                sibling.showWindow(nil)
                return sibling
            }

            let list = try await explore(owner)
            XCTAssertTrue(host.tab.attributedTitle?.string.contains(passageString("related")) == true)
            let row = try XCTUnwrap(list.rows.firstIndex { $0.quote == evidence })
            let passage = list.rows[row]
            let suggested = list.selected
            let other = try XCTUnwrap(list.rows.first { $0.url == schedule })
            let citation = "Studio Birch"
            let source = try XCTUnwrap(String(data: passage.bytes, encoding: .utf8))
            let range = NSRange(try XCTUnwrap(source.range(of: citation)), in: source)
            let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            XCTAssertTrue(list.selected.contains(row))
            XCTAssertEqual(list.exploreCitation(at: passage.url, range: range)?.quote, citation)
            XCTAssertNil(list.exploreCitation(at: passage.url, range: NSRange(location: 0, length: 1)))
            XCTAssertNil(list.exploreCitation(at: passage.url, range: NSRange(location: NSNotFound, length: 1)))
            try await waitFor { owner.relatedPassages.chat != nil }
            let chat = try XCTUnwrap(owner.relatedPassages.chat)
            defer { chat.assistant.panel.question.string = "" }
            chat.assistant.panel.question.string = draft

            chat.onSource?(passage.url, range)
            try await waitFor { !list.isChecking }
            let first = try XCTUnwrap(siblings.first)
            let tabs = try XCTUnwrap(host.tabGroup)
            try await waitFor { tabs.selectedWindow === first.window }
            XCTAssertEqual(first.documentURL, passage.url)
            let text = first.reader.textView
            XCTAssertEqual((text.string as NSString).substring(with: text.selectedRange()), citation)
            XCTAssertFalse(first.relatedPassages.hasWorkspace)
            XCTAssertNil(first.activeAssistant)
            XCTAssertEqual(owner.documentURL, original)

            // Returning by clicking the tab must not cause another visit to duplicate it.
            tabs.selectedWindow = host
            try await waitFor { tabs.selectedWindow === host }
            owner.relatedPassages.open(passage)
            XCTAssertEqual(siblings.count, 1)
            try await waitFor { tabs.selectedWindow === first.window }
            first.goBack(nil)
            try await waitFor { tabs.selectedWindow === host }
            owner.relatedPassages.open(other)
            XCTAssertEqual(siblings.count, 2)
            let second = try XCTUnwrap(siblings.last)
            try await waitFor { tabs.selectedWindow === second.window }
            XCTAssertEqual(second.documentURL, schedule)
            try await captureExploreWindow(try XCTUnwrap(second.window), named: "explore-source-tab")
            second.goBack(nil)
            try await waitFor { tabs.selectedWindow === host }
            try await captureExploreWindow(host, named: "explore-returned-tabs")
            XCTAssertTrue(owner.relatedPassages.list === list)
            XCTAssertTrue(owner.relatedPassages.chat === chat)
            XCTAssertEqual(list.bookmark().included, suggested)
            XCTAssertEqual(chat.assistant.panel.question.string, draft)
            XCTAssertEqual(try Data(contentsOf: passage.url), passage.bytes)
            XCTAssertEqual(try Data(contentsOf: schedule), other.bytes)

            let split = try XCTUnwrap(host.contentViewController as? NSSplitViewController)
            let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
            sidebar.onOpenFile?(schedule)
            try await waitFor { tabs.selectedWindow === second.window }
            XCTAssertEqual(siblings.count, 2)
            second.goBack(nil)
            try await waitFor { tabs.selectedWindow === host }
            XCTAssertEqual(owner.documentURL, original)
            XCTAssertEqual(chat.assistant.panel.question.string, draft)

            // A tab which lost its folder grant remains independent. Reopening its
            // source must not silently restore that grant or repurpose the old tab.
            first.openedProjectRoot = nil
            owner.relatedPassages.open(passage)
            XCTAssertEqual(siblings.count, 3)
            let fresh = try XCTUnwrap(siblings.last)
            try await waitFor { tabs.selectedWindow === fresh.window }
            XCTAssertNil(first.openedProjectRoot)
            XCTAssertEqual(fresh.openedProjectRoot, folder)
            fresh.goBack(nil)
            try await waitFor { tabs.selectedWindow === host }

            try Data("Revised schedule".utf8).write(to: schedule)
            XCTAssertNil(owner.exploreSourceTab(for: other))
            XCTAssertTrue(tabs.selectedWindow === host)
            owner.relatedPassages.discardWorkspace()
            XCTAssertNil(host.tab.attributedTitle)
        }

        func testExpandedChatCitationsSurviveScopeRestorationAndResume() async throws {
            let owner = try reader()
            defer { owner.close() }
            let controller = owner.relatedPassages
            controller.chatServices.confirm = { _, _ in .alertFirstButtonReturn }
            var requests = 0
            let quote = evidence
            controller.chatServices.answer = { _, _ in
                requests += 1
                return "Use Studio Birch. [[cite:\(quote)]]"
            }

            let list = try await explore(owner)
            let row = try XCTUnwrap(list.rows.firstIndex { $0.quote == quote })
            let passage = list.rows[row]
            let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            XCTAssertEqual(list.selected, [row])
            try click("expand", in: list)
            try await waitFor { controller.chat?.assistant.panel.ready == true }
            let chat = try XCTUnwrap(controller.chat)
            let panel = chat.assistant.panel
            let explain = try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton)
            explain.performClick(nil)
            try await waitFor { panel.ready && chat.assistant.lastExplorationTurn != nil }
            var targets = [NSRange]()
            chat.onSource = { url, range in
                XCTAssertEqual(url, passage.url)
                targets.append(range)
            }
            defer { chat.onSource = nil }
            func checkCitation() {
                XCTAssertTrue(controller.chat === chat)
                XCTAssertTrue(chat.view.window === owner.window)
                XCTAssertFalse(chat.view.isHiddenOrHasHiddenAncestor)
                targets.removeAll()
                panel.transcript.onCitation?(0, 1)
                XCTAssertEqual(targets, [passage.range])
                XCTAssertEqual(requests, 1)
            }
            checkCitation()
            table.toggleSelection?()
            XCTAssertNil(chat.view.window)
            table.toggleSelection?()
            XCTAssertEqual(list.bookmark().included, [row])
            checkCitation()

            controller.cancel()
            controller.resumeWorkspace()
            try await waitFor { chat.view.window === owner.window }
            checkCitation()

            let resumed = try XCTUnwrap(controller.list)
            try click("collapse", in: resumed)
            XCTAssertFalse(chat.view.isHiddenOrHasHiddenAncestor)
            controller.cancel()
            controller.resumeWorkspace()
            try await waitFor { chat.view.window === owner.window }
            try click("expand", in: XCTUnwrap(controller.list))
            checkCitation()
        }

        func testCheckedExcerptsAndUnsentQuestionSurviveTabsAndResume() async throws {
            let owner = try reader()
            defer { owner.close() }
            let controller = owner.relatedPassages
            let list = try await explore(owner)
            let row = try XCTUnwrap(list.rows.firstIndex { $0.quote == evidence })
            let passage = list.rows[row]
            let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            XCTAssertEqual(list.bookmark().included, [row])
            try click("expand", in: list)
            try await waitFor { controller.chat != nil }
            let chat = try XCTUnwrap(controller.chat)
            defer { chat.assistant.panel.question.string = "" }
            let project = try XCTUnwrap(chat.assistant.project)
            XCTAssertTrue(project.excerptsOnly)
            XCTAssertEqual(project.files.compactMap(\.excerpt), [list.rows[0].range, passage.range])
            XCTAssertTrue(project.source.contains(phrase))
            XCTAssertTrue(project.source.contains(evidence))
            XCTAssertFalse(project.source.contains("music stands"))
            XCTAssertFalse(project.source.contains("Instrument repairs"))
            XCTAssertNil(owner.activeAssistant)
            XCTAssertEqual(chat.assistant.panel.heading.stringValue, assistantString("Ask about this passage"))
            XCTAssertTrue(chat.assistant.panel.detail.stringValue.contains(phrase))
            XCTAssertTrue(chat.assistant.prepareDraft(draft))
            XCTAssertTrue(chat.assistant.panel.suggestions.isHidden)
            let window = try XCTUnwrap(owner.window)
            window.contentView?.layoutSubtreeIfNeeded()
            let originalSize = window.contentRect(forFrameRect: window.frame).size
            XCTAssertTrue(chat.view.window === window)
            XCTAssertFalse(chat.view.isHiddenOrHasHiddenAncestor)
            XCTAssertFalse(table.isHiddenOrHasHiddenAncestor)
            XCTAssertFalse(chat.assistant.panel.question.visibleRect.isEmpty)
            XCTAssertGreaterThan(table.rows(in: table.visibleRect).length, 0)
            XCTAssertFalse(
                chat.view.convert(chat.view.bounds, to: nil).intersects(
                    table.convert(table.visibleRect, to: nil)))
            XCTAssertLessThanOrEqual(table.bounds.width, (table.enclosingScrollView?.contentSize.width ?? 0) + 1)
            try capture(list.view, named: "explore-chat")

            let sibling = try ReaderWindow(root: passage.url.deletingLastPathComponent(), document: passage.url)
            defer { sibling.close() }
            sibling.localReview.cancel()
            sibling.localReview.ready = { false }
            let other = try XCTUnwrap(sibling.window)
            other.setFrameAutosaveName("")
            window.addTabbedWindow(other, ordered: .above)
            sibling.showWindow(nil)
            let tabs = try XCTUnwrap(window.tabGroup)
            tabs.selectedWindow = other
            try await waitFor { tabs.selectedWindow === other }
            XCTAssertFalse(sibling.relatedPassages.hasWorkspace)
            XCTAssertNil(sibling.relatedPassages.chat)
            tabs.selectedWindow = window
            try await waitFor { tabs.selectedWindow === window }
            XCTAssertTrue(controller.chat === chat)
            XCTAssertEqual(chat.assistant.panel.question.string, draft)

            // AppKit can fit a native tab group to a smaller display. Restore
            // the space in which the user chose to see both columns.
            window.setContentSize(originalSize)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(owner.canExpandExplore)
            XCTAssertTrue(list.expanded)
            controller.cancel()
            XCTAssertNil(chat.view.window)
            controller.resumeWorkspace()
            let resumed = try XCTUnwrap(controller.list)
            try await waitFor { chat.view.window === window }
            XCTAssertTrue(resumed.expanded)
            XCTAssertEqual(resumed.bookmark().included, [row])
            XCTAssertTrue(controller.chat === chat)
            XCTAssertEqual(chat.assistant.panel.question.string, draft)
            XCTAssertTrue(chat.assistant.explorationIsCurrent)
        }

        func testAskLimitsScopeToPinAndRejectsChangedSourceAndRevokedFolder() async throws {
            let owner = try reader()
            defer { owner.close() }
            let controller = owner.relatedPassages
            let list = try await explore(owner)
            let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
            try sources(in: list).performClick(nil)
            for row in list.selected {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                table.toggleSelection?()
            }
            XCTAssertTrue(list.selected.isEmpty)
            controller.cancel()
            controller.resumeWorkspace()
            try await waitFor { controller.list?.rows.isEmpty == false }
            XCTAssertTrue(controller.list?.selected.isEmpty == true)
            try await waitFor { controller.chat != nil }
            let chat = try XCTUnwrap(controller.chat)
            let project = try XCTUnwrap(chat.assistant.project)
            XCTAssertEqual(project.files.count, 1)
            XCTAssertEqual(project.files.first?.excerpt, list.rows.first?.range)
            XCTAssertFalse(project.source.contains(evidence))
            controller.cancel()
            let url = try XCTUnwrap(owner.documentURL)
            try Data("# Rehearsal cancelled".utf8).write(to: url)
            XCTAssertFalse(chat.assistant.explorationIsCurrent)
            controller.resumeWorkspace()
            let stale = try XCTUnwrap(controller.list)
            try await waitFor {
                self.descendants(stale.view).compactMap { $0 as? NSTextField }.contains {
                    $0.stringValue == passageString("stale")
                }
            }
            XCTAssertTrue(stale.rows.isEmpty)
            XCTAssertNil(chat.view.window)
            owner.openedProjectRoot = nil
            XCTAssertFalse(controller.hasWorkspace)
            XCTAssertNil(controller.chat)
            XCTAssertNil(controller.list)
            controller.resumeWorkspace()
            XCTAssertNil(controller.list)
        }
    #endif
}

#if !APP_STORE
    extension XCTestCase {
        @MainActor
        func prepareExploreProvider(_ owner: ReaderWindow) throws {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
            defaults.set(AssistantModel.external(.codex).preference, forKey: AssistantModel.defaultKey)
            let controller = owner.relatedPassages
            controller.chatServices.defaults = defaults
            controller.chatServices.availability = { .available }
            controller.chatServices.discover = {
                [.init(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))]
            }
            controller.chatServices.confirm = { _, _ in
                XCTFail("Unexpected sharing")
                return .cancel
            }
            controller.chatServices.answer = { _, _ in
                XCTFail("Unexpected request")
                return ""
            }
            controller.chatServices.localAnswer = { _ in
                XCTFail("Unexpected on-device reasoning")
                return ""
            }
        }
    }
#endif
