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

    private func perform(_ item: NSButton) throws {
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
            XCTAssertFalse(identifiers.contains("compareDocument"))
            XCTAssertTrue(toolbar.centeredItemIdentifiers.contains(ReaderToolbar.workspaceID))
            XCTAssertEqual(window.titleVisibility, .hidden)
            let path = try XCTUnwrap(toolbar.items[2].view as? ReaderBreadcrumb)
            return (path, try XCTUnwrap(toolbar.items[1] as? NSToolbarItemGroup))
        }
        let (original, navigationButtons) = try navigation()
        let writer = try sessions.show(MarkdownDraft(contentsOf: file), owner: owner)
        let (editing, history) = try navigation()
        XCTAssertIdentical(original, editing)
        XCTAssertEqual(editing.componentNames, original.componentNames)
        XCTAssertEqual(Array(editing.componentNames.suffix(2)), ["operations", "rollout.md"])
        XCTAssertEqual(history.subitems.map(\.isEnabled), [true, false])
        XCTAssertTrue(writer.editor.insertLiteral(" review", replacing: NSRange(7..<7)))
        XCTAssertEqual(editing.editingStatus, writingString("edited"))
        history.selectedIndex = 0
        try perform(history)
        let warning = try XCTUnwrap(window.attachedSheet)
        owner.refreshModePicker()
        XCTAssertFalse(owner.fileBar.save.isEnabled)
        try await captureExploreWindow(warning, named: "writing-leave-draft")
        window.endSheet(warning, returnCode: .alertSecondButtonReturn)
        for _ in 0..<100 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(owner.writer === writer)
        for _ in 0..<100 where !owner.fileBar.save.isEnabled { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(owner.fileBar.save.isEnabled)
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
        let bar = owner.fileBar
        let mode = bar.modes
        let style = bar.style
        let save = bar.save
        XCTAssertEqual(save.action, #selector(WritingWindow.saveMarkdown(_:)))
        XCTAssertTrue(save.target === writer)
        for picker in [mode, style] {
            for index in 0..<picker.segmentCount {
                XCTAssertNil(picker.toolTip(forSegment: index))
                XCTAssertFalse(try XCTUnwrap(picker.image(forSegment: index)?.accessibilityDescription).isEmpty)
            }
        }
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
        XCTAssertTrue(visible.contains { $0 === workspace })
        for control in [mode, style, save] as [NSControl] {
            XCTAssertFalse(control.isHiddenOrHasHiddenAncestor)
            XCTAssertFalse(control.visibleRect.isEmpty)
        }
        writer.toggleSource(nil)
        window.setContentSize(NSSize(width: 940, height: 480))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(workspace.subitems.allSatisfy { $0.image == nil && $0.title == $0.label })
        XCTAssertEqual(style.image(forSegment: 1)?.accessibilityDescription, writingString("source"))
        XCTAssertEqual(mode.selectedSegment, 1)
        XCTAssertEqual(style.selectedSegment, 1)
        XCTAssertFalse(bar.options.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(writer.saveMenu().items.contains { $0.action == #selector(WritingWindow.saveMarkdownAs(_:)) })
        XCTAssertTrue(writer.hasChanges)
        try await captureExploreWindow(window, named: "writing-source-edited")
    }

    func testFileCommandsRevealLabelsWithoutMovingSelectionOrTakingFocus() async throws {
        _ = NSApplication.shared
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Field-Notes.md")
        let owner = try ReaderWindow(url: file)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        let writer = try WritingSessions().show(MarkdownDraft(contentsOf: file), owner: owner)
        window.setContentSize(NSSize(width: 940, height: 530))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(writer.editor))
        let bar = owner.fileBar
        let document = try XCTUnwrap(owner.comparison.view)
        let modes = bar.modes
        let initial = modes.convert(modes.bounds, to: nil)
        func hover(_ point: NSPoint) throws {
            let event = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            bar.mouseMoved(with: event)
        }
        let segments = try XCTUnwrap(modes.cell?.accessibilityChildren() as? [NSAccessibilityProtocol])
        XCTAssertEqual(segments.count, modes.segmentCount)
        for (index, segment) in segments.enumerated() {
            let frame = window.convertFromScreen(segment.accessibilityFrame())
            try hover(NSPoint(x: frame.midX, y: frame.midY))
            let caption = try XCTUnwrap(document.subviews.compactMap { $0 as? FileCommandCaption }.first)
            let label = try XCTUnwrap(caption.subviews.compactMap { $0 as? NSTextField }.first)
            let name = try XCTUnwrap(modes.image(forSegment: index)?.accessibilityDescription)
            XCTAssertTrue(label.stringValue.hasPrefix(name))
            var proposed = label.bounds
            proposed.size.height = .greatestFiniteMagnitude
            XCTAssertLessThanOrEqual(
                try XCTUnwrap(label.cell).cellSize(forBounds: proposed).height, label.bounds.height)
            XCTAssertNil(caption.hitTest(NSPoint(x: caption.frame.midX, y: caption.frame.midY)))
            XCTAssertTrue(document.bounds.contains(caption.frame))
            XCTAssertTrue(window.firstResponder === writer.editor)
            XCTAssertEqual(modes.selectedSegment, 1)
            XCTAssertEqual(modes.convert(modes.bounds, to: nil), initial)
            if index == 0 { try await captureExploreWindow(window, named: "file-bar-hover") }
        }
        let save = bar.save.convert(bar.save.bounds, to: nil)
        try hover(NSPoint(x: save.midX, y: save.midY))
        let caption = try XCTUnwrap(document.subviews.compactMap { $0 as? FileCommandCaption }.first)
        let label = try XCTUnwrap(caption.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(label.stringValue, writingString("saveAs") + " (⇧⌘S)")
        XCTAssertNil(bar.save.toolTip)
        XCTAssertTrue(document.bounds.contains(caption.frame))
        try await captureExploreWindow(window, named: "file-bar-save-hover")
        XCTAssertTrue(window.makeFirstResponder(bar.style))
        let cell = try XCTUnwrap(bar.style.cell as? NSSegmentedCell)
        cell.makeNextSegmentKey()
        let exit = try XCTUnwrap(
            NSEvent.enterExitEvent(
                with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        bar.mouseExited(with: exit)
        XCTAssertTrue(label.stringValue.hasPrefix(writingString("source")))
        XCTAssertTrue(writer.live)
        XCTAssertTrue(window.firstResponder === bar.style)
        owner.showWorkspace(.comments)
        XCTAssertNil(caption.superview)
    }

    func testNarrowSplitKeepsEveryDraftCommandReachableAndHidesDiskActions() throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try Data("# Meeting".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let owner = try ReaderWindow(url: file)
        defer { owner.close() }
        let writer = try WritingSessions().show(MarkdownDraft(contentsOf: file), owner: owner)
        XCTAssertTrue(writer.editor.insertLiteral(" agenda", replacing: NSRange(9..<9)))
        let window = try XCTUnwrap(owner.window)
        let more = try XCTUnwrap(DocumentActionToolbar.moreItem(in: window)?.menu)
        more.delegate?.menuNeedsUpdate?(more)
        XCTAssertNil(more.item(withTitle: localized("Open in Editor")))
        XCTAssertNil(more.item(withTitle: localized("Share")))
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let narrow = split.splitViewItems[1].minimumThickness
        // Layout the same commands in isolation. AppKit otherwise restores
        // the size of the split item when its accessory gets a new frame.
        let bar = DocumentFileBar()
        bar.update(for: owner, canEdit: true)
        for width in [narrow, window.contentMinSize.width, CGFloat(900)] {
            bar.setFrameSize(NSSize(width: width, height: 32))
            bar.layoutSubtreeIfNeeded()
            XCTAssertEqual(bar.bounds.width, width)
            var frames = [NSRect]()
            let controls: [NSControl] = [
                bar.modes, bar.style, bar.undo, bar.redo, bar.format, bar.insert, bar.save, bar.options,
            ]
            for control in controls where !control.isHiddenOrHasHiddenAncestor {
                let frame = control.convert(control.bounds, to: bar)
                XCTAssertTrue(bar.bounds.contains(frame), "Control \(frame) exceeds bar \(bar.bounds)")
                XCTAssertFalse(frames.contains { $0.intersects(frame) })
                frames.append(frame)
            }
            if width == narrow {
                XCTAssertTrue(bar.insert.isHidden)
                let menu = try XCTUnwrap(bar.menu(for: bar.format))
                XCTAssertTrue(menu.items.contains { $0.action == #selector(WritingWindow.undoMarkdown(_:)) })
                XCTAssertTrue(menu.items.contains { $0.action == #selector(WritingWindow.redoMarkdown(_:)) })
                XCTAssertTrue(menu.items.contains { $0.keyEquivalent == "b" })
                XCTAssertTrue(menu.items.contains { $0.keyEquivalent == "k" })
            } else {
                XCTAssertFalse(bar.undo.isHiddenOrHasHiddenAncestor)
                XCTAssertFalse(bar.insert.isHiddenOrHasHiddenAncestor)
            }
        }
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
        let undo = owner.fileBar.undo
        let redo = owner.fileBar.redo
        let save = owner.fileBar.save
        let title = window.title
        XCTAssertFalse(undo.isEnabled)
        XCTAssertFalse(redo.isEnabled)
        XCTAssertEqual(window.subtitle, "")
        XCTAssertEqual(writer.saveMenu().items.map(\.action), [#selector(WritingWindow.saveMarkdownAs(_:))])
        XCTAssertEqual(save.accessibilityLabel(), writingString("saveAs"))
        XCTAssertNotNil(save.image)
        XCTAssertTrue(owner.fileBar.options.isHidden)
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(writer.saveMenu().items.first?.target === writer)
        XCTAssertTrue(writer.editor.insertLiteral(" review", replacing: NSRange(7..<7)))
        XCTAssertEqual(window.title, title)
        XCTAssertEqual(window.subtitle, writingString("edited"))
        XCTAssertTrue(window.isDocumentEdited)
        XCTAssertTrue(undo.isEnabled)
        XCTAssertFalse(redo.isEnabled)
        XCTAssertEqual(save.action, #selector(WritingWindow.saveMarkdown(_:)))
        XCTAssertEqual(save.accessibilityLabel(), writingString("save"))
        XCTAssertNotNil(save.image)
        XCTAssertFalse(owner.fileBar.options.isHidden)
        let revert = try XCTUnwrap(writer.saveMenu().items.last)
        XCTAssertEqual(revert.action, #selector(WritingWindow.revertToSaved(_:)))
        XCTAssertEqual(revert.title, writingString("revertToSaved"))
        XCTAssertTrue(writer.validateMenuItem(revert))
        try perform(undo)
        XCTAssertEqual(writer.editor.string, "# Atlas")
        XCTAssertTrue(owner.fileBar.options.isHidden)
        XCTAssertEqual(save.accessibilityLabel(), writingString("saveAs"))
        XCTAssertFalse(window.isDocumentEdited)
        XCTAssertEqual(window.subtitle, "")
        XCTAssertFalse(undo.isEnabled)
        XCTAssertTrue(redo.isEnabled)
        try perform(redo)
        XCTAssertEqual(writer.editor.string, "# Atlas review")
        XCTAssertFalse(owner.fileBar.options.isHidden)
        XCTAssertEqual(window.subtitle, writingString("edited"))
        try perform(save)
        for _ in 0..<200 where writer.isSaving { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(writer.isSaving)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "# Atlas review")
        XCTAssertFalse(window.isDocumentEdited)
        XCTAssertEqual(window.subtitle, "")
        XCTAssertEqual(writer.saveMenu().items.map(\.action), [#selector(WritingWindow.saveMarkdownAs(_:))])
        XCTAssertTrue(owner.fileBar.options.isHidden)
        XCTAssertEqual(save.accessibilityLabel(), writingString("saveAs"))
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
        let save = owner.fileBar.save
        let undo = owner.fileBar.undo
        XCTAssertEqual(save.action, #selector(WritingWindow.saveMarkdown(_:)))
        writer.editor.insertText("First edit", replacementRange: NSRange())
        XCTAssertTrue(undo.isEnabled)
        XCTAssertEqual(writer.saveMenu().items.last?.title, writingString("discardChanges"))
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
        XCTAssertFalse(writer.saveMenu().items.contains { $0.action == #selector(WritingWindow.revertToSaved(_:)) })
    }
}
