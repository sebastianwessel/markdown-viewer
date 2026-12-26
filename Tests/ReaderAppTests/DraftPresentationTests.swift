import AppKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class DraftPresentationTests: XCTestCase {
    private func pick(_ index: Int, in window: NSWindow) throws {
        let picker = try XCTUnwrap(
            window.toolbar?.items.first { $0.itemIdentifier == ReaderToolbar.compareID } as? NSToolbarItemGroup)
        XCTAssertFalse(picker.isHidden)
        guard picker.subitems.indices.contains(index) else { return XCTFail("Missing presentation") }
        XCTAssertTrue(picker.subitems[index].isEnabled)
        picker.selectedIndex = index
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(picker.selectedIndex, index)
    }

    private func folder() throws -> URL {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testSwitchWhileEditingKeepsWorkingTextUndoAndSelectionOffDisk() async throws {
        let url = try folder().appendingPathComponent("Visites.md")
        let bytes = Data(
            "# Horaires 🦉\r\n\r\nLa **visite** commence à midi.\r\n\r\n## Entrée\r\n\r\nPassez par le jardin.".utf8)
        try bytes.write(to: url)
        let owner = try ReaderWindow(url: url)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 1240, height: 680))
        owner.showWindow(nil)
        let sessions = WritingSessions()
        let writer = try sessions.show(MarkdownDraft(contentsOf: url), owner: owner)
        writer.setLive(false)
        let old = writer.editor.string
        let word = "quinze heures"
        let target = (old as NSString).range(of: "midi")
        XCTAssertTrue(writer.editor.insertLiteral(word, replacing: target))
        let selection = (writer.editor.string as NSString).range(of: word)
        writer.editor.setSelectedRange(selection)
        let undo = try XCTUnwrap(writer.editor.undoManager)
        let toolbar = window.toolbar
        try pick(0, in: window)
        XCTAssertEqual(owner.mode, .read)
        XCTAssertTrue(writer.editor.isHiddenOrHasHiddenAncestor)
        XCTAssertIdentical(window.firstResponder, writer.visibleText)
        XCTAssertTrue(writer.visibleText.string.contains(word))
        XCTAssertFalse(writer.visibleText.string.contains("**"))
        XCTAssertEqual(writer.capturePosition()?.selection, selection)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(owner.readingSource, String(decoding: bytes, as: UTF8.self))
        let draftActions = try XCTUnwrap(writer.draftSurface?.selectionActions?())
        XCTAssertNotNil(draftActions.comment)
        XCTAssertNotNil(
            window.toolbar?.items.first(where: { $0.itemIdentifier == ReaderToolbar.findID && !$0.isHidden }))
        try await captureExploreWindow(window, named: "draft-read")
        if ReaderDistribution.current.supportsExternalTools {
            try pick(2, in: window)
            XCTAssertEqual(owner.mode, .compare)
            XCTAssertTrue(writer.visibleText.string.contains(word))
            XCTAssertEqual(writer.capturePosition()?.selection, selection)
            XCTAssertFalse(owner.comparison.isActive)
            XCTAssertNil(owner.comparison.summaryInput)
            try await captureExploreWindow(window, named: "draft-compare")
        }
        let surface = writer.visibleText
        owner.showWorkspace(.comments)
        XCTAssertEqual(owner.workspaceDestination, .comments)
        owner.showWorkspace(.work)
        XCTAssertIdentical(writer.visibleText, surface)
        XCTAssertEqual(writer.capturePosition()?.selection, selection)
        try pick(1, in: window)
        XCTAssertIdentical(window.toolbar, toolbar)
        XCTAssertIdentical(writer.editor.undoManager, undo)
        XCTAssertEqual(writer.editor.selectedRange(), selection)
        XCTAssertFalse(writer.live)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        writer.undoMarkdown(nil)
        XCTAssertEqual(writer.editor.string, old)
        XCTAssertFalse(writer.hasChanges)
        writer.redoMarkdown(nil)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertTrue(writer.editor.string.contains(word))
        owner.toggleChanges(nil)
        owner.editMarkdown(nil)
        XCTAssertEqual(owner.mode, .edit)
        XCTAssertIdentical(owner.writer, writer)
        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testSaveUnderCommentsRetiresOnlyTheObsoleteDraftComparison() async throws {
        let file = try folder().appendingPathComponent("Quota.md")
        let original = "Up to eight bookings."
        try Data(original.utf8).write(to: file)
        let owner = try ReaderWindow(url: file)
        let sessions = WritingSessions()
        defer {
            owner.close()
            withExtendedLifetime(sessions) {}
        }
        let window = try XCTUnwrap(owner.window)
        owner.showWindow(nil)
        let writer = try sessions.show(MarkdownDraft(contentsOf: file), owner: owner)
        XCTAssertTrue(writer.editor.insertLiteral("nine", replacing: (original as NSString).range(of: "eight")))
        owner.showDraftMode(ReaderDistribution.current.supportsExternalTools ? .compare : .read)
        XCTAssertNotNil(writer.presentation)
        owner.showWorkspace(.comments)
        let comments = try XCTUnwrap(owner.reviewContent)
        let ok = await withCheckedContinuation { result in writer.write(to: file) { result.resume(returning: $0) } }
        XCTAssertTrue(ok)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Up to nine bookings.")
        XCTAssertNil(writer.presentation)
        XCTAssertIdentical(owner.reviewContent, comments)
        XCTAssertEqual(owner.workspaceDestination, .comments)
        XCTAssertFalse(window.firstResponder === writer.editor)
        owner.showWorkspace(.work)
        XCTAssertEqual(owner.mode, .edit)
        XCTAssertFalse(writer.hasChanges)
        XCTAssertIdentical(window.firstResponder, writer.editor)
        writer.undoMarkdown(nil)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(writer.editor.string, original)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Up to nine bookings.")
    }

    func testReopeningForEditingRevealsExistingDraftBehindComments() throws {
        let file = try folder().appendingPathComponent("Terms.md")
        try Data("Refunds".utf8).write(to: file)
        let owner = try ReaderWindow(url: file)
        defer { owner.close() }
        owner.showWindow(nil)
        let sessions = WritingSessions()
        let writer = try sessions.show(MarkdownDraft(contentsOf: file), owner: owner)
        XCTAssertTrue(writer.editor.insertLiteral("Full ", replacing: NSRange(location: 0, length: 0)))
        owner.showDraftMode(.read)
        owner.showWorkspace(.comments)
        sessions.edit(file, selection: nil, source: nil, owner: owner)
        XCTAssertIdentical(owner.writer, writer)
        XCTAssertEqual(owner.workspaceDestination, .work)
        XCTAssertEqual(owner.mode, .edit)
        XCTAssertNil(owner.reviewContent)
        XCTAssertIdentical(owner.window?.firstResponder, writer.editor)
        XCTAssertEqual(writer.editor.string, "Full Refunds")
        XCTAssertEqual(try Data(contentsOf: file), Data("Refunds".utf8))
    }

    func testUntitledPreviewInNarrowWindowNeedsNoSavePanel() async throws {
        let directory = try folder()
        let owner = try ReaderWindow(root: directory)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 750, height: 520))
        owner.showWindow(nil)
        let split = try XCTUnwrap(window.contentViewController as? ReaderSplitViewController)
        let item = try XCTUnwrap(split.splitViewItems.first)
        let sidebar = try XCTUnwrap(item.viewController as? ReviewSidebar)
        func checkFolderAccess() {
            split.view.layoutSubtreeIfNeeded()
            let folder = sidebar.locations.menu
            let frame = folder.convert(folder.bounds, to: nil)
            XCTAssertFalse(folder.isHiddenOrHasHiddenAncestor)
            if item.allowsFullHeightLayout && window.tabGroup?.isTabBarVisible == true {
                XCTAssertGreaterThan(frame.midY, window.contentLayoutRect.maxY)
            } else {
                XCTAssertLessThanOrEqual(
                    frame.maxY, window.contentLayoutRect.maxY,
                    "The visible tab strip must leave the folder picker reachable.")
            }
        }
        let sessions = WritingSessions()
        defer { withExtendedLifetime(sessions) {} }
        let writer = sessions.show(directory: directory, owner: owner)
        try pick(0, in: window)
        XCTAssertEqual(writer.mode, .read)
        try pick(1, in: window)
        XCTAssertTrue(writer.editor.insertLiteral("# 利用時間\n\n返却は **翌日** です。", replacing: NSRange()))
        if ReaderDistribution.current.supportsExternalTools {
            try pick(2, in: window)
            XCTAssertTrue(writer.visibleText.string.contains("翌日"))
            try await captureExploreWindow(window, named: "draft-untitled-compare")
            checkFolderAccess()
            window.setContentSize(NSSize(width: 1240, height: 520))
            try await captureExploreWindow(window, named: "draft-untitled-wide")
            checkFolderAccess()
            window.setContentSize(NSSize(width: 750, height: 520))
            try await captureExploreWindow(window, named: "draft-untitled-narrow-again")
            checkFolderAccess()
        }
        try pick(0, in: window)
        XCTAssertTrue(writer.visibleText.string.contains("翌日"))
        XCTAssertNil(writer.draft.fileURL)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        let url = directory.appendingPathComponent("貸出.md")
        let ok = await withCheckedContinuation { result in writer.write(to: url) { result.resume(returning: $0) } }
        XCTAssertTrue(ok)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), writer.editor.string)
        XCTAssertEqual(owner.documentURL, url)
        XCTAssertFalse(writer.hasChanges)
        XCTAssertNil(window.attachedSheet)
    }
}
