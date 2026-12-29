import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class IntegratedEditingTests: XCTestCase {
    private let original = "# Atlas\r\n\r\nWalk 🗺️ east past *Café*.\r\n"

    func testProposalFollowsSavedDraftOnlyInGitHubBuild() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #if !APP_STORE
            _ = try GitInspection().run(["init", "--quiet", "--template="], in: root)
            _ = try GitInspection().run(["remote", "add", "origin", "git@github.com:editor/docs.git"], in: root)
        #endif
        let file = folder.appendingPathComponent("Rollback.md")
        let reader = try ReaderWindow(root: root)
        defer { reader.close() }
        let sessions = WritingSessions()
        var proposed = [URL]()
        reader.onFileAction = { action, url in
            if case .propose = action { proposed.append(url) }
        }
        let writer = sessions.show(directory: folder, owner: reader)
        writer.editor.insertText("# Rollback", replacementRange: NSRange(location: 0, length: 0))
        reader.proposeDocument(nil)
        XCTAssertTrue(proposed.isEmpty)
        let saved = await withCheckedContinuation { result in
            writer.write(to: file) { result.resume(returning: $0) }
        }
        XCTAssertTrue(saved)
        XCTAssertEqual(reader.documentURL, file)
        #if !APP_STORE
            for _ in 0..<150 where !reader.canReviewGitHub { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(reader.canReviewGitHub)
        #endif
        reader.proposeDocument(nil)
        let expected = ReaderDistribution.current.supportsExternalTools ? [file] : []
        XCTAssertEqual(proposed, expected)
        writer.editor.insertText(" plan", replacementRange: writer.editor.selectedRange())
        reader.proposeDocument(nil)
        XCTAssertEqual(proposed, expected)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "# Rollback")
    }

    private func openDocument() throws -> (ReaderWindow, WritingSessions, URL) {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Walk.md")
        try Data(original.utf8).write(to: url)
        let reader = try ReaderWindow(url: url)
        let sessions = WritingSessions()
        reader.onEditMarkdown = { [weak reader] target, selection, source in
            guard let reader else { return }
            sessions.edit(target, selection: selection, source: source, owner: reader)
        }
        sessions.onSave = { [weak reader] in reader?.markdownSaved(at: $0) }
        return (reader, sessions, url)
    }

    private func waitForWriter(_ reader: ReaderWindow) async throws -> WritingWindow {
        for _ in 0..<200 where reader.writer == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        return try XCTUnwrap(reader.writer)
    }

    private func modes(in reader: ReaderWindow) throws -> NSToolbarItemGroup {
        try XCTUnwrap(
            reader.window?.toolbar?.items.first {
                $0.itemIdentifier.rawValue == "compareDocument"
            } as? NSToolbarItemGroup)
    }

    func testModeSwitchFormatUndoSaveAndReturnToSelectedPassage() async throws {
        let (reader, sessions, file) = try openDocument()
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        let toolbar = try XCTUnwrap(window.toolbar)
        let initialItems = toolbar.items.map(\.itemIdentifier)
        var modes = try modes(in: reader)
        let action = try XCTUnwrap(modes.action)
        XCTAssertEqual(modes.subitems.count, ReaderDistribution.current.supportsExternalTools ? 3 : 2)
        XCTAssertEqual(modes.selectedIndex, 0)
        XCTAssertTrue(modes.subitems[1].isEnabled)
        let text = reader.reader.textView
        let range = (text.string as NSString).range(of: "east")
        text.setSelectedRange(range)
        modes.selectedIndex = 1
        XCTAssertTrue(NSApp.sendAction(action, to: modes.target, from: modes))
        let writer = try await waitForWriter(reader)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(writer === sessions.existing(for: file))
        XCTAssertIdentical(writer.host, window)
        XCTAssertEqual(NSApp.windows.filter { $0.representedURL == file }, [window])
        XCTAssertTrue(writer.editor.window === window)
        XCTAssertTrue(window.firstResponder === writer.editor)
        XCTAssertTrue(reader.reader.isHidden)
        XCTAssertFalse(writer.editor.isHiddenOrHasHiddenAncestor)
        let viewport = try XCTUnwrap(writer.editor.enclosingScrollView)
        XCTAssertFalse(viewport.documentVisibleRect.isEmpty)
        let selection = writer.editor.firstRect(forCharacterRange: writer.editor.selectedRange(), actualRange: nil)
        let visible = window.convertToScreen(viewport.convert(viewport.bounds, to: nil))
        XCTAssertTrue(visible.intersects(selection))
        modes = try self.modes(in: reader)
        XCTAssertEqual(modes.selectedIndex, 1)
        XCTAssertEqual(writer.editor.selectedRange(), (writer.draft.text as NSString).range(of: "east"))
        let format = try XCTUnwrap(
            window.toolbar?.items.first { $0.itemIdentifier.rawValue == "formatMarkdown" } as? NSMenuToolbarItem)
        let bold = try XCTUnwrap(format.menu.items.first { $0.keyEquivalent == "b" })
        XCTAssertTrue(writer.validateMenuItem(bold))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(bold.action), to: bold.target, from: bold))
        let expected = original.replacingOccurrences(of: "east", with: "**east**")
        XCTAssertEqual(writer.editor.string, MarkdownDraft.normalized(expected))
        XCTAssertTrue(window.isDocumentEdited)
        let undo = try XCTUnwrap(writer.editor.undoManager)
        undo.undo()
        XCTAssertEqual(writer.editor.string, MarkdownDraft.normalized(original))
        XCTAssertFalse(window.isDocumentEdited)
        undo.redo()
        XCTAssertEqual(writer.editor.string, MarkdownDraft.normalized(expected))
        writer.editor.setSelectedRange((writer.editor.string as NSString).range(of: "east"))
        let saved = await withCheckedContinuation { result in
            writer.write(to: file) { result.resume(returning: $0) }
        }
        XCTAssertTrue(saved)
        XCTAssertFalse(window.isDocumentEdited)
        XCTAssertEqual(try Data(contentsOf: file), Data(expected.utf8))
        modes.selectedIndex = 0
        XCTAssertTrue(NSApp.sendAction(action, to: modes.target, from: modes))
        XCTAssertNil(reader.writer)
        XCTAssertNil(sessions.existing(for: file))
        XCTAssertNil(writer.editor.window)
        XCTAssertTrue(window.firstResponder === text)
        XCTAssertFalse(reader.reader.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(reader.reader.rawMarkdown, expected)
        XCTAssertEqual(text.selectedRange(), range)
        XCTAssertEqual(try self.modes(in: reader).selectedIndex, 0)
        XCTAssertIdentical(window.toolbar, toolbar)
        XCTAssertEqual(toolbar.items.map(\.itemIdentifier), initialItems)
    }

    func testSwitchingTwicePreservesTheReaderSearchAndOtherWindowsToolbar() async throws {
        let (reader, _, _) = try openDocument()
        let (other, _, _) = try openDocument()
        defer {
            reader.close()
            other.close()
        }
        let window = try XCTUnwrap(reader.window)
        let toolbar = try XCTUnwrap(window.toolbar)
        let field = try XCTUnwrap(toolbar.items.compactMap { $0 as? NSSearchToolbarItem }.first?.searchField)
        field.stringValue = "east"
        let initialItems = toolbar.items.map(\.itemIdentifier)
        for _ in 0..<2 {
            reader.editMarkdown(nil)
            let writer = try await waitForWriter(reader)
            XCTAssertEqual(try modes(in: reader).selectedIndex, 1)
            XCTAssertEqual(other.window?.toolbar?.items.map(\.itemIdentifier), initialItems)
            let save = window.toolbar?.items.first { $0.itemIdentifier.rawValue == "saveMarkdown" }
            XCTAssertIdentical(save?.target, writer)
            writer.toggleSource(nil)
            writer.toggleSource(nil)
            reader.editMarkdown(nil)
            XCTAssertIdentical(window.toolbar, toolbar)
            XCTAssertEqual(try modes(in: reader).selectedIndex, 0)
            XCTAssertEqual(field.stringValue, "east")
            XCTAssertEqual(toolbar.items.map(\.itemIdentifier), initialItems)
        }
    }

    func testCaretRoundTripInsideFormattedText() async throws {
        let (reader, _, _) = try openDocument()
        defer { reader.close() }
        let text = reader.reader.textView
        let caret = NSRange(location: (text.string as NSString).range(of: "Café").location + 1, length: 0)
        text.setSelectedRange(caret)
        reader.editMarkdown(nil)
        let writer = try await waitForWriter(reader)
        let start = (writer.editor.string as NSString).range(of: "Café").location
        XCTAssertEqual(writer.editor.selectedRange(), NSRange(location: start + 1, length: 0))
        writer.editor.setSelectedRange(NSRange(location: start + 2, length: 0))
        reader.editMarkdown(nil)
        XCTAssertNil(reader.writer)
        XCTAssertEqual(text.selectedRange(), NSRange(location: caret.location + 1, length: 0))
    }

    func testCleanSidebarNavigationKeepsWriterAndMissingFileCannotBeEdited() throws {
        let (reader, sessions, file) = try openDocument()
        defer { reader.close() }
        let other = file.deletingLastPathComponent().appendingPathComponent("Other.md")
        try Data("# Other".utf8).write(to: other)
        let split = try XCTUnwrap(reader.window?.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let outline = try XCTUnwrap(split.splitViewItems.last)
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), owner: reader)
        var requested: URL?
        reader.onOpenFile = { url, destination in
            XCTAssertEqual(destination, .tab)
            requested = url
        }
        sidebar.onOpenFile?(other)
        XCTAssertEqual(requested, other)
        XCTAssertEqual(reader.documentURL, file)
        XCTAssertTrue(reader.writer === writer)
        XCTAssertTrue(sessions.existing(for: file) === writer)
        XCTAssertFalse(outline.isCollapsed)
        XCTAssertEqual(try modes(in: reader).selectedIndex, 1)
        let sibling = try ReaderWindow(url: other)
        defer { sibling.close() }
        try FileManager.default.removeItem(at: other)
        sibling.refreshChanges(nil)
        XCTAssertFalse(sibling.canBeginEditing(other))
        XCTAssertFalse(try modes(in: sibling).subitems[1].isEnabled)
        sibling.onEditMarkdown = { _, _, _ in XCTFail("Missing files cannot start an edit") }
        sibling.editMarkdown(nil)
        XCTAssertNil(sibling.writer)
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
    }

    func testReturningToCleanTabReloadsExternalSavesAndRecoversMissingDocuments() throws {
        let (reader, _, file) = try openDocument()
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        let focus = Notification(name: NSWindow.didBecomeKeyNotification, object: window)
        try Data("# Outside".utf8).write(to: file, options: .atomic)
        reader.windowDidBecomeKey(focus)
        XCTAssertEqual(reader.reader.rawMarkdown, "# Outside")
        try FileManager.default.removeItem(at: file)
        reader.windowDidBecomeKey(focus)
        XCTAssertNil(reader.sharingPicker)
        XCTAssertTrue(reader.reader.textView.string.contains(localized("reader.unavailableFile")))
        try Data("# Restored".utf8).write(to: file)
        reader.refreshIfChanged()
        XCTAssertEqual(reader.reader.rawMarkdown, "# Restored")
        XCTAssertEqual(reader.availableOriginalURL, file)
    }

    func testExternalChangesOnlyReplaceTheReadingCopyAfterLeavingEdit() throws {
        let (reader, sessions, file) = try openDocument()
        defer { reader.close() }
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), owner: reader)
        let window = try XCTUnwrap(reader.window)
        try Data("# Outside".utf8).write(to: file)
        reader.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        reader.refreshAfterReview()
        XCTAssertTrue(reader.writer === writer)
        XCTAssertEqual(writer.editor.string, MarkdownDraft.normalized(original))
        reader.editMarkdown(nil)
        XCTAssertEqual(reader.reader.rawMarkdown, "# Outside")
    }

    func testDirtyDraftSurvivesSidebarSelectionAndSaveAsFollowsCopy() async throws {
        let (reader, sessions, file) = try openDocument()
        defer { reader.close() }
        let other = file.deletingLastPathComponent().appendingPathComponent("Other.md")
        try Data("# Other".utf8).write(to: other)
        let split = try XCTUnwrap(reader.window?.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), owner: reader)
        let editor = writer.editor
        editor.setSelectedRange((editor.string as NSString).range(of: "east"))
        editor.insertText("west", replacementRange: editor.selectedRange())
        var target: URL?
        reader.onOpenFile = { url, destination in
            XCTAssertEqual(destination, .tab)
            target = url
        }
        sidebar.onOpenFile?(other)
        XCTAssertEqual(target, other)
        XCTAssertEqual(reader.documentURL, file)
        XCTAssertTrue(reader.writer === writer)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertTrue(editor.string.contains("west"))
        let copy = file.deletingLastPathComponent().appendingPathComponent("West.md")
        let saved = await withCheckedContinuation { result in
            writer.write(to: copy) { result.resume(returning: $0) }
        }
        XCTAssertTrue(saved)
        XCTAssertEqual(reader.documentURL, copy)
        XCTAssertEqual(reader.window?.representedURL, copy)
        XCTAssertTrue(writer === sessions.existing(for: copy))
        XCTAssertNil(sessions.existing(for: file))
        XCTAssertTrue(reader.window?.firstResponder === editor)
        reader.editMarkdown(nil)
        XCTAssertTrue(reader.reader.textView.string.contains("west"))
        reader.goBack(nil)
        XCTAssertEqual(reader.documentURL, file)
        XCTAssertTrue(reader.reader.textView.string.contains("east"))
        XCTAssertEqual(try Data(contentsOf: file), Data(original.utf8))
    }
}
