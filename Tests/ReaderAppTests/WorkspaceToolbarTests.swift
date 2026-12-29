import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class WorkspaceToolbarTests: XCTestCase {
    private func picker(_ toolbar: NSToolbar, _ id: NSToolbarItem.Identifier) throws -> NSToolbarItemGroup {
        try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == id } as? NSToolbarItemGroup)
    }

    private func select(_ destination: ReaderWorkspaceDestination, in toolbar: NSToolbar) throws {
        let picker = try picker(toolbar, ReaderToolbar.workspaceID)
        XCTAssertFalse(picker.isHidden)
        picker.selectedIndex = try XCTUnwrap(picker.subitems.firstIndex { $0.label == destination.title })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
    }

    func testVisitingCommentsKeepsAnUnsavedEditAndRestoresItsControls() async throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        let original = "# Opening the store"
        try Data(original.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let owner = try ReaderWindow(url: file)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        let writer = try WritingSessions().show(MarkdownDraft(contentsOf: file), owner: owner)
        let toolbar = try XCTUnwrap(window.toolbar)
        let fileMode = try picker(toolbar, ReaderToolbar.compareID)
        let workspace = try picker(toolbar, ReaderToolbar.workspaceID)
        let save = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "saveMarkdown" })
        XCTAssertTrue(
            writer.editor.insertLiteral(" early", replacing: NSRange(location: original.utf16.count, length: 0)))
        let expected = writer.editor.string
        let selection = writer.editor.selectedRange()
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(fileMode.selectedIndex, 1)
        XCTAssertEqual(workspace.selectedIndex, 0)
        try select(.comments, in: toolbar)
        XCTAssertEqual(owner.workspaceDestination, .comments)
        XCTAssertEqual(workspace.selectedIndex, 1)
        XCTAssertTrue(fileMode.isHidden)
        XCTAssertTrue(save.isHidden)
        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), original)
        try select(.work, in: toolbar)
        XCTAssertEqual(owner.workspaceDestination, .work)
        XCTAssertEqual(workspace.selectedIndex, 0)
        XCTAssertTrue(owner.writer === writer)
        XCTAssertEqual(fileMode.selectedIndex, 1)
        XCTAssertFalse(fileMode.isHidden)
        XCTAssertFalse(save.isHidden)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(writer.editor.string, expected)
        XCTAssertEqual(writer.editor.selectedRange(), selection)
        writer.undoMarkdown(nil)
        XCTAssertEqual(writer.editor.string, original)
    }

    func testSearchSelectionOpensSavedPageAndRetainsResultsAndDiscussionAcrossDestinations() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Counter.md")
        let reference = root.appendingPathComponent("Courier.md")
        try Data("# Dispatch\n\nDeliver parcels within 4 hours.".utf8).write(to: source)
        try Data("# Deliveries\n\nDeliver parcels within 6 hours.".utf8).write(to: reference)
        let index = try KnowledgeIndex.scan(root: root)
        let issue = try XCTUnwrap(index.issues.first { $0.kind == .changedCopy })
        var draft = try XCTUnwrap(TeamQuestion(issue: issue, root: root))
        draft.owner = "Dispatch"
        let question = try XCTUnwrap(
            draft.proposal(author: "Eli", text: draft.suggestedQuestion, action: .reply, checked: false))
        try question.save(grant: XCTUnwrap(ProjectFolderIdentity(root)), checkout: nil)
        let owner = try ReaderWindow(root: root, document: source)
        let results = try ReaderWindow(root: root)
        let visit = try ReaderWindow(root: root, document: reference)
        defer {
            visit.close()
            results.close()
            owner.close()
        }
        for reader in [owner, results, visit] {
            reader.inheritProjectAccess(from: owner)
            reader.window?.setFrameAutosaveName("")
            reader.window?.setContentSize(NSSize(width: 940, height: 610))
        }
        owner.showWindow(nil)
        owner.onFolderReviewTab = {
            results.showWindow(nil)
            return results
        }
        results.onOpenSourceTab = { file in
            guard file == reference else { return nil }
            visit.showWindow(nil)
            return visit
        }
        let body = owner.reader.textView
        let selection = (body.string as NSString).range(of: "Deliver parcels")
        body.setSelectedRange(selection)
        owner.findInFolder(nil)
        let find = try XCTUnwrap(results.folderFind)
        XCTAssertEqual(find.text, "Deliver parcels")
        find.search()
        while find.loading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(Set(find.results.map(\.passage.url)), [source, reference])
        let target = try XCTUnwrap(find.results.first(where: { $0.passage.url == reference }))
        try await captureExploreWindow(try XCTUnwrap(results.window), named: "folder-search")
        find.visit(target)
        while find.loading { try await Task.sleep(for: .milliseconds(10)) }
        let visited = visit.reader.textView
        XCTAssertEqual((visited.string as NSString).substring(with: visited.selectedRange()), "Deliver parcels")
        XCTAssertEqual(body.selectedRange(), selection)
        results.showWindow(nil)
        results.showWorkspace(.comments)
        while results.commentsWorkspace.loadingQuestions { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(results.commentsWorkspace.questions.map(\.id), [question.id])
        try await captureExploreWindow(try XCTUnwrap(results.window), named: "folder-comments")
        results.showWorkspace(.work)
        XCTAssertTrue(results.folderFind === find)
        XCTAssertEqual(find.text, "Deliver parcels")
        XCTAssertNil(owner.activeAssistant)
    }

    func testFolderCommentsAndFilePresentationHaveIndependentNavigation() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Safety.md")
        try Data("# Safety\n\nCheck all exits before opening.".utf8).write(to: file)
        let owner = try ReaderWindow(root: root)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        owner.showWindow(nil)
        let folderBar = try XCTUnwrap(window.toolbar)
        try select(.comments, in: folderBar)
        XCTAssertEqual(owner.workspaceDestination, .comments)
        XCTAssertNil(owner.documentURL)
        try select(.work, in: folderBar)
        XCTAssertNil(owner.documentURL)
        owner.navigate(to: file)
        let fileBar = try XCTUnwrap(window.toolbar)
        XCTAssertFalse(folderBar === fileBar)
        let text = owner.reader.textView
        let range = (text.string as NSString).range(of: "all exits")
        XCTAssertNotEqual(range.location, NSNotFound)
        text.setSelectedRange(range)
        let mode = try picker(fileBar, ReaderToolbar.compareID)
        try await captureExploreWindow(window, named: "workspace-reading")
        try select(.comments, in: fileBar)
        XCTAssertEqual(owner.workspaceDestination, .comments)
        XCTAssertTrue(mode.isHidden)
        try await captureExploreWindow(window, named: "workspace-comments")
        // A late document refresh must not expose a control whose document
        // is currently covered by Comments.
        mode.isHidden = false
        owner.refreshModePicker()
        XCTAssertTrue(mode.isHidden)
        try select(.work, in: fileBar)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        split.splitViewItems.first?.isCollapsed = true
        split.splitViewItems.last?.isCollapsed = true
        window.setContentSize(NSSize(width: window.contentMinSize.width, height: 480))
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.frame.width, window.contentMinSize.width, accuracy: 1)
        let visible = try XCTUnwrap(fileBar.visibleItems)
        XCTAssertTrue(visible.contains { $0 === mode })
        XCTAssertTrue(visible.contains { $0.itemIdentifier == ReaderToolbar.workspaceID })
        XCTAssertFalse(mode.isHidden)
        XCTAssertEqual(mode.selectedIndex, 0)
        XCTAssertEqual(text.selectedRange(), range)
        XCTAssertEqual(owner.workspaceDestination, .work)
        try await captureExploreWindow(window, named: "workspace-compact")
    }
}
