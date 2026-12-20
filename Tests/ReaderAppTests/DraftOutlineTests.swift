import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class DraftOutlineTests: XCTestCase {
    private func temporaryFolder() throws -> URL {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func save(_ writer: WritingWindow, to url: URL) async {
        let saved = await withCheckedContinuation { result in
            writer.write(to: url) { result.resume(returning: $0) }
        }
        XCTAssertTrue(saved)
    }

    func testSidebarDraftNavigatesUnsavedHeadingsAndKeepsItsTabOnSave() async throws {
        let folder = try temporaryFolder()
        let reader = try ReaderWindow(root: folder)
        defer { reader.close() }
        let sessions = WritingSessions()
        let window = try XCTUnwrap(reader.window)
        // A restored narrow frame legitimately keeps Outline closed in Edit.
        window.setContentSize(NSSize(width: 1100, height: 700))
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let files = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let inspector = try XCTUnwrap(split.splitViewItems.last)
        let sidebar = try XCTUnwrap(inspector.viewController as? ContentsSidebar)
        let table = try XCTUnwrap(
            sidebar.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first)
        reader.onNewMarkdown = { [weak reader] directory in
            guard let reader else { return }
            sessions.show(directory: directory, owner: reader)
        }
        let button = try XCTUnwrap(files.view.subviews.first { $0.identifier?.rawValue == "newDocument" } as? NSButton)
        button.performClick(nil)
        let writer = try XCTUnwrap(reader.writer)
        let editor = writer.editor
        XCTAssertEqual(writer.directory, folder)
        XCTAssertIdentical(window.firstResponder, editor)
        XCTAssertFalse(reader.canReplaceEmptyWindow)
        XCTAssertFalse(inspector.isCollapsed)
        XCTAssertTrue(sidebar.isEditingDocument)
        let source =
            "# Café 🗺️\n\n## Walk\n\n~~~\n# Hidden\n~~~\n\n" + String(repeating: "Step\n\n", count: 100) + "## Walk\n"
        editor.insertText(source, replacementRange: editor.selectedRange())
        func titles() -> [String] {
            (0..<table.numberOfRows).compactMap { sidebar.tableView(table, typeSelectStringFor: nil, row: $0) }
        }
        for _ in 0..<200 where table.numberOfRows != 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(titles(), ["Café 🗺️", "Walk", "Walk"])
        editor.setSelectedRange(.init(location: 0, length: 0))
        table.selectRowIndexes([2], byExtendingSelection: false)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(table.action), to: table.target, from: table))
        let last = (source as NSString).range(of: "## Walk", options: .backwards)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: last.location, length: 0))
        XCTAssertIdentical(window.firstResponder, editor)
        XCTAssertEqual(editor.string, source)
        writer.setLive(false)
        editor.insertText("## Return", replacementRange: last)
        for _ in 0..<200 where titles().last != "Return" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(titles().last, "Return")
        let prefix = "A new introduction 🥾\n\n"
        editor.insertText(prefix, replacementRange: NSRange(location: 0, length: 0))
        sidebar.navigate?("return")
        let expected = last.location + prefix.utf16.count
        for _ in 0..<200 where editor.selectedRange().location != expected {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(editor.selectedRange(), NSRange(location: expected, length: 0))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        let file = folder.appendingPathComponent("Walk.md")
        await save(writer, to: file)
        XCTAssertEqual(reader.documentURL, file)
        XCTAssertIdentical(reader.writer, writer)
        XCTAssertIdentical(writer.host, window)
        XCTAssertEqual(titles().last, "Return")
        reader.editMarkdown(nil)
        XCTAssertFalse(sidebar.isEditingDocument)
        XCTAssertNil(reader.writer)
        XCTAssertEqual(titles(), reader.reader.headings.map(\.title))
    }

    func testWelcomeDraftAdoptsFolderAndKeepsLargeSourceNavigable() async throws {
        let folder = try temporaryFolder()
        let reader = try ReaderWindow()
        defer { reader.close() }
        let sessions = WritingSessions()
        let writer = sessions.show(owner: reader)
        XCTAssertFalse(reader.isWelcome)
        XCTAssertFalse(reader.canReplaceEmptyWindow)
        let source = "# Start\n\n" + String(repeating: "x", count: 262_145) + "\n\n# End"
        let editor = writer.editor
        editor.insertText(source, replacementRange: editor.selectedRange())
        XCTAssertTrue(writer.largeDocument)
        let offset = (source as NSString).range(of: "# End").location
        writer.draftOutline.jump(to: "end")
        for _ in 0..<300 where editor.selectedRange().location != offset {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(editor.selectedRange(), NSRange(location: offset, length: 0))
        editor.insertText("# Final", replacementRange: NSRange(location: 0, length: source.utf16.count))
        let file = folder.appendingPathComponent("Final.md")
        await save(writer, to: file)
        XCTAssertEqual(reader.treeRoot, folder)
        reader.editMarkdown(nil)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(reader.documentURL, file)
        XCTAssertEqual(reader.reader.rawMarkdown, "# Final")
        XCTAssertNil(reader.writer)
        XCTAssertFalse(reader.isWelcome)
    }
}
