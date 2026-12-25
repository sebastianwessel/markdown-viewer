import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class WritingToolbarTests: XCTestCase {
    private func item(_ identifier: String, _ writer: WritingWindow) throws -> NSToolbarItem {
        try XCTUnwrap(writer.host?.toolbar?.items.first { $0.itemIdentifier.rawValue == identifier })
    }

    private func perform(_ item: NSToolbarItem) throws {
        XCTAssertTrue(item.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    }

    func testModeSwitchPreservesBreadcrumbAndHistoryAndCancellingBackKeepsDraft() async throws {
        _ = NSApplication.shared
        let project = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = project.appendingPathComponent("operations")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }
        let home = project.appendingPathComponent("README.md")
        let file = folder.appendingPathComponent("rollout.md")
        for url in [home, file] { try Data("# Atlas".utf8).write(to: url) }
        let owner = try ReaderWindow(root: project, document: home)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        owner.navigate(to: file)
        let sessions = WritingSessions()
        func navigation() throws -> (ReaderBreadcrumb, NSToolbarItemGroup) {
            let toolbar = try XCTUnwrap(window.toolbar)
            let identifiers = toolbar.items.map(\.itemIdentifier.rawValue)
            XCTAssertEqual(Array(identifiers.prefix(3)), ["filesSidebar", "history", "documentPath"])
            XCTAssertEqual(identifiers[3], "compareDocument")
            XCTAssertTrue(toolbar.centeredItemIdentifiers.contains(ReaderToolbar.workspaceID))
            XCTAssertEqual(window.titleVisibility, .hidden)
            let path = try XCTUnwrap(toolbar.items[2].view as? ReaderBreadcrumb)
            return (path, try XCTUnwrap(toolbar.items[1] as? NSToolbarItemGroup))
        }
        let (original, navigationButtons) = try navigation()
        let writer = try sessions.show(MarkdownDraft(contentsOf: file), owner: owner)
        let (editing, history) = try navigation()
        XCTAssertFalse(original === editing)
        XCTAssertEqual(editing.componentNames, original.componentNames)
        XCTAssertEqual(Array(editing.componentNames.suffix(2)), ["operations", "rollout.md"])
        XCTAssertEqual(history.subitems.map(\.isEnabled), [true, false])
        XCTAssertTrue(writer.editor.insertLiteral(" review", replacing: NSRange(7..<7)))
        XCTAssertEqual(editing.editingStatus, writingString("edited"))
        history.selectedIndex = 0
        try perform(history)
        let warning = try XCTUnwrap(window.attachedSheet)
        try await captureExploreWindow(warning, named: "writing-leave-draft")
        window.endSheet(warning, returnCode: .alertSecondButtonReturn)
        for _ in 0..<100 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(owner.writer === writer)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(writer.editor.string, "# Atlas review")
        writer.undoMarkdown(nil)
        XCTAssertEqual(editing.editingStatus, "")
        history.selectedIndex = 0
        try perform(history)
        XCTAssertNil(owner.writer)
        XCTAssertTrue(try navigation().0 === original)
        XCTAssertEqual(owner.documentURL?.lastPathComponent, home.lastPathComponent)
        XCTAssertEqual(navigationButtons.subitems.map(\.isEnabled), [false, true])
        let nextWriter = try sessions.show(MarkdownDraft(contentsOf: home), owner: owner)
        let forward = try navigation().1
        XCTAssertTrue(owner.writer === nextWriter)
        forward.selectedIndex = 1
        try perform(forward)
        XCTAssertNil(owner.writer)
        XCTAssertEqual(owner.documentURL?.lastPathComponent, file.lastPathComponent)
    }

    func testMinimumWidthKeepsTheModeAndEditedStatusOnLongFileNames() async throws {
        _ = NSApplication.shared
        let project = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = project.appendingPathComponent("Regional rollout preparation and validation/pilot")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }
        let file = folder.appendingPathComponent("Atlas rollout and rollback instructions.md")
        try Data("# Atlas".utf8).write(to: file)
        let owner = try ReaderWindow(root: project, document: file)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        split.splitViewItems.first?.isCollapsed = true
        split.splitViewItems.last?.isCollapsed = true
        window.setContentSize(NSSize(width: 520, height: 480))
        window.contentView?.layoutSubtreeIfNeeded()
        let writer = try WritingSessions().show(MarkdownDraft(contentsOf: file), owner: owner)
        XCTAssertTrue(writer.editor.insertLiteral(" review", replacing: NSRange(7..<7)))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.frame.width, 520, accuracy: 1)
        let mode = try XCTUnwrap(item("compareDocument", writer) as? NSToolbarItemGroup)
        XCTAssertEqual(mode.controlRepresentation, .collapsed)
        let style = try XCTUnwrap(item("writingStyle", writer) as? NSToolbarItemGroup)
        XCTAssertEqual(style.controlRepresentation, .expanded)
        let history = try item("history", writer)
        XCTAssertGreaterThan(style.visibilityPriority.rawValue, history.visibilityPriority.rawValue)
        let save = try XCTUnwrap(item("saveMarkdown", writer) as? NSMenuToolbarItem)
        XCTAssertFalse(save.showsIndicator)
        XCTAssertEqual(save.action, #selector(WritingWindow.saveMarkdown(_:)))
        XCTAssertGreaterThan(save.visibilityPriority.rawValue, history.visibilityPriority.rawValue)
        let explore = try item("explorePassage", writer)
        XCTAssertGreaterThan(save.visibilityPriority.rawValue, explore.visibilityPriority.rawValue)
        XCTAssertGreaterThan(style.visibilityPriority.rawValue, save.visibilityPriority.rawValue)
        XCTAssertTrue(mode.subitems.allSatisfy { $0.image != nil && $0.title.isEmpty && !$0.label.isEmpty })
        XCTAssertTrue(style.subitems.allSatisfy { $0.image != nil && $0.title.isEmpty && !$0.label.isEmpty })
        XCTAssertEqual(style.menuFormRepresentation?.submenu?.items.map(\.title), style.subitems.map(\.label))
        let path = try XCTUnwrap(item("documentPath", writer).view as? ReaderBreadcrumb)
        let title = try XCTUnwrap(path.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertTrue(title.stringValue.hasPrefix("●"))
        XCTAssertTrue(title.accessibilityLabel()?.contains(file.lastPathComponent) == true)
        XCTAssertTrue(title.accessibilityLabel()?.contains(writingString("edited")) == true)
        XCTAssertEqual(path.componentNames.last, file.lastPathComponent)
        XCTAssertTrue(window.isDocumentEdited)
        let workspace = try XCTUnwrap(item("workspaceDestination", writer) as? NSToolbarItemGroup)
        XCTAssertTrue(workspace.subitems.allSatisfy { $0.image != nil && !$0.label.isEmpty })
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        try await captureExploreWindow(window, named: "writing-minimum-edited")
        let visible = try XCTUnwrap(window.toolbar?.visibleItems)
        for control in [workspace, mode, style, save] {
            XCTAssertTrue(visible.contains { $0 === control }, "\(control.itemIdentifier) is in overflow")
        }
        writer.toggleSource(nil)
        window.setContentSize(NSSize(width: 940, height: 480))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(mode.controlRepresentation, .expanded)
        XCTAssertTrue(workspace.subitems.allSatisfy { $0.image == nil && $0.title == $0.label })
        XCTAssertTrue(mode.subitems.allSatisfy { $0.image != nil && !$0.label.isEmpty })
        XCTAssertTrue(style.subitems.allSatisfy { $0.image == nil && $0.title == $0.label })
        XCTAssertEqual(mode.selectedIndex, 1)
        XCTAssertEqual(style.selectedIndex, 1)
        XCTAssertTrue(save.showsIndicator)
        XCTAssertTrue(save.menu.items.contains { $0.action == #selector(WritingWindow.saveMarkdownAs(_:)) })
        XCTAssertTrue(writer.hasChanges)
        try await captureExploreWindow(window, named: "writing-source-edited")
    }

    func testEditedIndicatorAndCommandsTrackUndoRedoAndSavingWithoutChangingTheTitle() async throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try Data("# Atlas".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let owner = try ReaderWindow(url: file)
        defer { owner.close() }
        let sessions = WritingSessions()
        let writer = try sessions.show(MarkdownDraft(contentsOf: file), owner: owner)
        let window = try XCTUnwrap(owner.window)
        let undo = try item("undoMarkdown", writer)
        let redo = try item("redoMarkdown", writer)
        let save = try XCTUnwrap(item("saveMarkdown", writer) as? NSMenuToolbarItem)
        let cleanPriority = save.visibilityPriority
        let title = window.title
        XCTAssertFalse(undo.isEnabled)
        XCTAssertFalse(redo.isEnabled)
        XCTAssertEqual(window.subtitle, "")
        XCTAssertEqual(save.menu.items.map(\.action), [#selector(WritingWindow.saveMarkdownAs(_:))])
        XCTAssertEqual(save.label, writingString("saveAs"))
        XCTAssertEqual(save.image?.accessibilityDescription, save.label)
        XCTAssertEqual(save.style, .plain)
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(save.menu.items.first?.target === writer)
        XCTAssertTrue(writer.editor.insertLiteral(" review", replacing: NSRange(7..<7)))
        XCTAssertEqual(window.title, title)
        XCTAssertEqual(window.subtitle, writingString("edited"))
        XCTAssertTrue(window.isDocumentEdited)
        XCTAssertTrue(undo.isEnabled)
        XCTAssertFalse(redo.isEnabled)
        XCTAssertEqual(save.action, #selector(WritingWindow.saveMarkdown(_:)))
        XCTAssertEqual(save.label, writingString("save"))
        XCTAssertEqual(save.image?.accessibilityDescription, save.label)
        XCTAssertEqual(save.style, .prominent)
        XCTAssertGreaterThan(save.visibilityPriority.rawValue, cleanPriority.rawValue)
        let revert = try XCTUnwrap(save.menu.items.last)
        XCTAssertEqual(revert.action, #selector(WritingWindow.revertToSaved(_:)))
        XCTAssertEqual(revert.title, writingString("revertToSaved"))
        XCTAssertTrue(writer.validateMenuItem(revert))
        let overflow = try XCTUnwrap(save.menuFormRepresentation?.submenu)
        XCTAssertEqual(
            overflow.items.compactMap(\.action),
            [
                #selector(WritingWindow.saveMarkdown(_:)), #selector(WritingWindow.saveMarkdownAs(_:)),
                #selector(WritingWindow.revertToSaved(_:)),
            ])
        try perform(undo)
        XCTAssertEqual(writer.editor.string, "# Atlas")
        XCTAssertEqual(save.style, .plain)
        XCTAssertEqual(save.visibilityPriority, cleanPriority)
        XCTAssertEqual(save.label, writingString("saveAs"))
        XCTAssertFalse(window.isDocumentEdited)
        XCTAssertEqual(window.subtitle, "")
        XCTAssertFalse(undo.isEnabled)
        XCTAssertTrue(redo.isEnabled)
        try perform(redo)
        XCTAssertEqual(writer.editor.string, "# Atlas review")
        XCTAssertEqual(save.style, .prominent)
        XCTAssertEqual(window.subtitle, writingString("edited"))
        try perform(save)
        for _ in 0..<200 where writer.isSaving { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(writer.isSaving)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "# Atlas review")
        XCTAssertFalse(window.isDocumentEdited)
        XCTAssertEqual(window.subtitle, "")
        XCTAssertEqual(save.menu.items.map(\.action), [#selector(WritingWindow.saveMarkdownAs(_:))])
        XCTAssertEqual(save.style, .plain)
        XCTAssertEqual(save.label, writingString("saveAs"))
        try perform(undo)
        XCTAssertEqual(window.subtitle, writingString("edited"))
        try perform(redo)
        XCTAssertFalse(window.isDocumentEdited)
        XCTAssertEqual(window.subtitle, "")
    }

    func testUntitledDraftAndPendingSaveValidateActionsIndependently() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let save = try XCTUnwrap(item("saveMarkdown", writer) as? NSMenuToolbarItem)
        let undo = try item("undoMarkdown", writer)
        XCTAssertEqual(save.action, #selector(WritingWindow.saveMarkdown(_:)))
        writer.editor.insertText("First edit", replacementRange: NSRange())
        XCTAssertTrue(undo.isEnabled)
        XCTAssertEqual(save.menu.items.last?.title, writingString("discardChanges"))
        writer.pendingDestination = URL(fileURLWithPath: "/tmp/example.md")
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(undo.isEnabled)
        writer.undoMarkdown(nil)
        XCTAssertEqual(writer.editor.string, "First edit")
        writer.pendingDestination = nil
        XCTAssertTrue(save.isEnabled)
        try perform(undo)
        XCTAssertEqual(writer.editor.string, "")
        XCTAssertFalse(writer.hasChanges)
        XCTAssertEqual(save.action, #selector(WritingWindow.saveMarkdown(_:)))
        XCTAssertFalse(save.menu.items.contains { $0.action == #selector(WritingWindow.revertToSaved(_:)) })
    }
}
