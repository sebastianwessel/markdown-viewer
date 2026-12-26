import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ReadingContinuityTests: XCTestCase {
    private func settle(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Reader controls did not reach expected state", file: file, line: line)
    }

    func testUseSelectionForFindContinuesAfterCurrentHitAndCountsInUTF16() async throws {
        _ = NSApplication.shared
        let text = NSTextView()
        text.string = "🏔️ Café then CAFE"
        let toolbar = DocumentFindToolbar { text }
        let item = toolbar.makeItem(identifier: .init("find"))
        let field = item.searchField
        let matches = DocumentFindToolbar.matchRanges(query: "cafe", in: text.string)
        XCTAssertEqual(matches.count, 2)
        text.setSelectedRange(matches[0])
        toolbar.perform(.setSearchString)
        XCTAssertEqual(field.stringValue, "Café")
        XCTAssertTrue(field.isEditable)
        XCTAssertEqual(text.selectedRange(), matches[0])
        toolbar.perform(.nextMatch)
        XCTAssertEqual(text.selectedRange(), matches[1])
        try await settle { field.toolTip == String(format: localized("toolbar.findCount"), 2, 2) }
        toolbar.perform(.nextMatch)
        XCTAssertEqual(field.toolTip, String(format: localized("toolbar.findCount"), 1, 2))
        XCTAssertEqual(text.selectedRange(), matches[0])
        toolbar.update(document: URL(fileURLWithPath: "/tmp/Another.md"))
        XCTAssertNil(field.toolTip)
        XCTAssertTrue(field.stringValue.isEmpty)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        toolbar.perform(.setSearchString)
        XCTAssertTrue(field.stringValue.isEmpty)
        text.string = String(repeating: "x", count: 1300)
        field.stringValue = "x"
        toolbar.perform(.nextMatch)
        try await settle { field.toolTip == localized("toolbar.findMany") }
        text.setSelectedRange(NSRange(location: 1200, length: 1))
        toolbar.perform(.nextMatch)
        XCTAssertEqual(text.selectedRange(), NSRange(location: 1201, length: 1))
    }

    func testFindSurvivesToolbarRebuildOnlyForTheSameFile() {
        _ = NSApplication.shared
        let text = NSTextView()
        text.string = "One two one"
        let toolbar = DocumentFindToolbar { text }
        let file = URL(fileURLWithPath: "/tmp/Notes.md")
        toolbar.update(document: file)
        autoreleasepool {
            let item = toolbar.makeItem(identifier: .init("find"))
            text.setSelectedRange(NSRange(location: 0, length: 3))
            toolbar.perform(.setSearchString)
            XCTAssertEqual(item.searchField.stringValue, "One")
        }
        toolbar.update(document: file)
        autoreleasepool {
            let item = toolbar.makeItem(identifier: .init("find"))
            XCTAssertEqual(item.searchField.stringValue, "One")
            toolbar.perform(.nextMatch)
            XCTAssertEqual(text.selectedRange(), NSRange(location: 8, length: 3))
        }
        toolbar.update(document: URL(fileURLWithPath: "/tmp/Other.md"))
        XCTAssertTrue(toolbar.makeItem(identifier: .init("find")).searchField.stringValue.isEmpty)
    }

    func testScrollFollowsRepeatedTitlesWithoutNavigatingOrTakingFocus() async throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        reader.frame = NSRect(x: 0, y: 0, width: 550, height: 330)
        let content = String(repeating: "This is a full paragraph.\n\n", count: 30)
        try reader.showDocument(
            "# First\n\n\(content)## Echo\n\n\(content)## Echo\n\n\(content)",
            at: URL(fileURLWithPath: "/tmp/Outline.md"))
        reader.layoutSubtreeIfNeeded()
        let sidebar = ContentsSidebar()
        var jumps: [String] = []
        sidebar.navigate = { jumps.append($0) }
        sidebar.update(reader.headings)
        sidebar.follow(reader)
        let table = try XCTUnwrap(
            sidebar.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first)
        XCTAssertEqual(table.delegate?.tableView?(table, typeSelectStringFor: nil, row: 1), "Echo")
        XCTAssertNil(table.delegate?.tableView?(table, typeSelectStringFor: nil, row: -1))
        for index in [1, 2, 0] {
            let y = try XCTUnwrap(reader.verticalPosition(forHeading: reader.headings[index].id))
            reader.restoreScrollPosition(CGPoint(x: 0, y: y))
            try await settle { table.selectedRow == index }
        }
        XCTAssertEqual(jumps, [])
        XCTAssertEqual(reader.textView.selectedRange().length, 0)
    }

    func testFolderReturnAndNameTypeSelectionDoNotOpenDocuments() throws {
        _ = NSApplication.shared
        let files = RepoFilesSidebar()
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true).resolvingSymlinksInPath()
        let url = root.appendingPathComponent("Manual/Guide.md")
        files.onOpenFile = { _ in XCTFail("Folder opened a document") }
        files.setRoot(root, changes: [url.path: .added], changedOnly: true)
        let tree = try XCTUnwrap(
            files.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSOutlineView }.first)
        let file = try XCTUnwrap(tree.item(atRow: 1))
        XCTAssertEqual(tree.delegate?.outlineView?(tree, typeSelectStringFor: nil, item: file), "Guide.md")
        let enter = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
                keyCode: 36))
        tree.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        tree.keyDown(with: enter)
        XCTAssertEqual(tree.numberOfRows, 1)
        tree.keyDown(with: enter)
        XCTAssertEqual(tree.numberOfRows, 2)
        XCTAssertEqual(tree.selectedRow, 0)
    }

    func testGuidedHighlightsTraverseEveryChangeAndRememberDecisionsPerRevision() async throws {
        let model = ReviewSummaryModel()
        let change = GitChange(root: URL(fileURLWithPath: "/tmp"), path: "Guide.md", oldPath: nil, status: .modified)
        let old = (0..<12).map { "## Step \($0)\nWait 5 seconds.\n" }.joined()
        func load(_ commit: String) async throws -> UUID {
            let snapshot = GitSnapshot(
                change: change, changes: [change], baseCommit: commit, currentCommit: nil,
                old: Data(old.utf8), new: Data(old.replacing("5 seconds", with: "30 seconds").utf8), diff: "")
            let id = UUID()
            model.update(SummaryInput(id: id, snapshot: snapshot))
            model.load()
            try await settle { model.brief != nil }
            return id
        }
        let first = try await load("first")
        XCTAssertEqual(model.visibleCount, 12)
        var visited = [String]()
        model.onShow = { snapshot, item, comment in
            XCTAssertEqual(snapshot, first)
            XCTAssertFalse(comment)
            visited.append(item.section)
            return true
        }
        model.activate(1, snapshot: UUID())
        model.available = false
        model.activate(1, snapshot: first)
        model.available = true
        XCTAssertNil(model.selected)
        model.activate(2, snapshot: first)
        XCTAssertEqual(model.position, 2)
        XCTAssertEqual(visited, ["Step 2"])
        XCTAssertTrue(model.checked.isEmpty)
        visited.removeAll()
        for index in 0..<12 {
            model.activate(index, snapshot: first)
            XCTAssertEqual(model.position, index)
            XCTAssertGreaterThan(model.visibleCount, index)
        }
        XCTAssertEqual(visited, (0..<12).map { "Step \($0)" })
        model.show(10, comment: false, snapshot: first)
        model.markChecked(2, true, snapshot: first)
        model.markChecked(10, true, snapshot: first)
        model.toggleDismissed(10, snapshot: first)
        visited.removeAll()
        model.activate(2, snapshot: first)
        XCTAssertEqual(model.position, 2)
        model.activate(10, snapshot: first)
        XCTAssertEqual(model.position, 10)
        XCTAssertTrue(visited.isEmpty)
        XCTAssertEqual(model.checked, [2])
        XCTAssertEqual(model.dismissed, [10])
        XCTAssertTrue(model.progressText.contains("12"))
        _ = try await load("second")
        model.activate(2, snapshot: first)
        XCTAssertTrue(visited.isEmpty)
        model.toggleDismissed(2, snapshot: first)
        XCTAssertEqual(model.visibleCount, 12)
        XCTAssertNil(model.position)
        XCTAssertTrue(model.dismissed.isEmpty)
        XCTAssertTrue(model.checked.isEmpty)
        let restored = try await load("first")
        XCTAssertEqual(model.position, 10)
        XCTAssertEqual(model.visibleCount, 12)
        XCTAssertEqual(model.dismissed, [10])
        XCTAssertEqual(model.checked, [2])
        model.toggleDismissed(10, snapshot: restored)
        XCTAssertTrue(model.dismissed.isEmpty)
        XCTAssertEqual(model.checked, [2])
    }

    func testFinishingHighlightsStaysInThisComparisonAndReopeningRestoresWork() async throws {
        let model = ReviewSummaryModel()
        let change = GitChange(root: URL(fileURLWithPath: "/tmp"), path: "Guide.md", oldPath: nil, status: .modified)
        let old = (0..<3).map { "## Step \($0)\nWait 5 seconds.\n" }.joined()
        let snapshot = GitSnapshot(
            change: change, changes: [change], baseCommit: "base", currentCommit: nil,
            old: Data(old.utf8), new: Data(old.replacing("5 seconds", with: "30 seconds").utf8), diff: "")
        let token = UUID()
        model.update(SummaryInput(id: token, snapshot: snapshot))
        model.load()
        try await settle { model.brief != nil }
        model.onShow = { _, _, _ in
            XCTFail("Checking, dismissing and reopening must not change the document selection")
            return false
        }
        model.markChecked(2, true, snapshot: UUID())
        XCTAssertEqual(model.remaining, 3)
        model.markChecked(2, true, snapshot: token)
        XCTAssertEqual(model.position, 0)
        model.toggleDismissed(0, snapshot: token)
        XCTAssertEqual(model.position, 1)
        XCTAssertEqual(model.remaining, 1)
        model.markChecked(1, true, snapshot: token)
        XCTAssertEqual(model.position, 1)
        XCTAssertEqual(model.remaining, 0)
        XCTAssertTrue(model.progressText.contains(String(format: briefString("openCount"), 0)))
        model.toggleDismissed(0, snapshot: token)
        XCTAssertEqual(model.position, 0)
        XCTAssertEqual(model.remaining, 1)
        model.markChecked(1, false, snapshot: token)
        XCTAssertEqual(model.position, 1)
        model.markChecked(1, true, snapshot: token)
        XCTAssertEqual(model.position, 0)
        model.available = false
        model.markChecked(0, true, snapshot: token)
        XCTAssertEqual(model.remaining, 1)
    }

    func testCheckedSummaryTracksExactFilesAndIgnoresStaleButtons() async throws {
        let model = ReviewSummaryModel()
        func show(_ path: String, _ minutes: Int, commit: String = "base") async throws {
            let change = GitChange(root: URL(fileURLWithPath: "/tmp"), path: path, oldPath: nil, status: .modified)
            let snapshot = GitSnapshot(
                change: change, changes: [change], baseCommit: commit, currentCommit: nil,
                old: Data("Wait 1 minute.".utf8), new: Data("Wait \(minutes) minutes.".utf8), diff: "")
            model.update(SummaryInput(id: UUID(), snapshot: snapshot))
            model.load()
            try await settle { model.brief != nil }
            XCTAssertEqual(model.brief?.items.count, 1)
        }
        try await show("Guide.md", 2)
        let original = try XCTUnwrap(model.input?.id)
        model.onShow = { _, _, _ in true }
        model.show(0, comment: false)
        model.markChecked(0, true, snapshot: original)
        model.update(nil)
        XCTAssertTrue(model.checked.isEmpty)
        try await show("Setup.md", 2)
        XCTAssertTrue(model.checked.isEmpty)
        model.show(0, comment: true, snapshot: original)
        XCTAssertNil(model.selected)
        try await show("Guide.md", 2)
        XCTAssertEqual(model.checked, [0])
        XCTAssertEqual(model.selected, 0)
        try await show("Guide.md", 3)
        XCTAssertTrue(model.checked.isEmpty)
        model.markChecked(0, true, snapshot: try XCTUnwrap(model.input?.id))
        try await show("Guide.md", 3, commit: "new-base")
        XCTAssertTrue(model.checked.isEmpty)
        model.onShow = { _, _, _ in false }
        model.show(0, comment: true)
        XCTAssertEqual(model.failed, 0)
        XCTAssertNil(model.selected)
    }
}
