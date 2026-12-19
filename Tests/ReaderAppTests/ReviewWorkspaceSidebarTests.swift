import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ReviewWorkspaceSidebarTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/sample-project")
    private var file: URL { root.appendingPathComponent("Guide.md") }

    private func fixture() throws -> (ReviewSidebar, NSWindow, NSSegmentedControl) {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let window = NSWindow(contentViewController: sidebar)
        window.setContentSize(NSSize(width: 260, height: 525))
        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(file)
        sidebar.setChangedFiles([(file, "Modified")], root: root)
        sidebar.isComparisonActive = true
        sidebar.addDocumentComment = {}
        sidebar.attachSelected = {}
        let tabs = try XCTUnwrap(sidebar.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        return (sidebar, window, tabs)
    }

    private func note(previous: Bool, resolved: Bool = false) throws -> ReviewNote {
        let quote = "Keep the archive."
        let range = NSRange(location: 0, length: quote.utf16.count)
        let anchor = try XCTUnwrap(
            PassageAnchor(text: quote, selection: range, sourceRange: range, digest: "fixture"))
        let source = ReviewSource(
            digest: "fixture", range: range, side: previous ? "previous" : "current",
            commit: previous ? "old" : nil, path: file.lastPathComponent)
        return ReviewNote(
            anchor: anchor, comment: "For how long?", intent: .question, resolved: resolved, source: source)
    }

    private func controls<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { child in
            ((child as? T).map { [$0] } ?? []) + controls(type, in: child)
        }
    }

    private func press(_ control: NSControl) throws {
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
    }

    func testOpenCountReflectsCurrentDocumentWithoutSwitchingTabs() throws {
        let (sidebar, window, tabs) = try fixture()
        defer { window.close() }
        var previous = try note(previous: true)
        let resolved = try note(previous: false, resolved: true)
        sidebar.indicateChanges(true)
        sidebar.display([previous, resolved], ranges: [:])
        XCTAssertFalse(sidebar.isShowingNotes)
        XCTAssertEqual(tabs.label(forSegment: 1), sidebarString("Notes") + " 1")
        XCTAssertTrue(tabs.toolTip(forSegment: 1)?.contains(sidebarString("Files changed since handoff")) == true)
        previous.resolved = true
        sidebar.display([previous, resolved], ranges: [:])
        XCTAssertEqual(tabs.label(forSegment: 1), sidebarString("Notes"))
        sidebar.indicateChanges(false)
        sidebar.display(try (0..<101).map { _ in try note(previous: true) }, ranges: [:])
        XCTAssertTrue(tabs.label(forSegment: 1)?.hasSuffix("99+") == true)
        XCTAssertTrue(tabs.toolTip(forSegment: 1)?.contains("101") == true)
        for width in [205, 260, 340] {
            window.setContentSize(NSSize(width: width, height: 500))
            sidebar.view.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(tabs.frame.maxX, sidebar.view.bounds.maxX)
            XCTAssertGreaterThanOrEqual(tabs.frame.minX, 0)
        }
        sidebar.display([], ranges: [:])
        XCTAssertEqual(tabs.label(forSegment: 1), sidebarString("Notes"))
        XCTAssertFalse(sidebar.isShowingNotes)
    }

    func testHiddenRevisionIsRevealableAndDistinctFromMissingText() throws {
        let (sidebar, window, _) = try fixture()
        defer { window.close() }
        let previous = try note(previous: true)
        let current = try note(previous: false)
        let ranges = [current.id: NSRange(location: 1, length: 5)]
        var revealed: [UUID] = []
        sidebar.selectNote = { revealed.append($0.id) }
        sidebar.display([previous, current], ranges: ranges, reveal: previous.id, revealable: [previous.id])
        sidebar.view.layoutSubtreeIfNeeded()
        let details = try XCTUnwrap(
            controls(NSTextView.self, in: sidebar.view).first { !$0.isHiddenOrHasHiddenAncestor })
        let table = try XCTUnwrap(
            controls(NSTableView.self, in: sidebar.view).first { !$0.isHiddenOrHasHiddenAncestor })
        func label(_ row: Int) throws -> String {
            let cell = try XCTUnwrap(sidebar.tableView(table, viewFor: table.tableColumns.first, row: row))
            return try XCTUnwrap(cell.accessibilityLabel())
        }
        XCTAssertEqual(revealed, [previous.id])
        XCTAssertTrue(details.string.contains(localized("changes.before")))
        XCTAssertTrue(try label(0).contains(localized("changes.before")))
        XCTAssertTrue(try label(1).contains(localized("changes.current")))
        XCTAssertFalse(try label(0).contains(reviewString("Passage unavailable")))
        XCTAssertFalse(
            details.string.contains(notesUIString("Select the replacement text, then click the link button.")))
        sidebar.display([previous, current], ranges: ranges)
        XCTAssertTrue(try label(0).contains(reviewString("Passage unavailable")))
        XCTAssertTrue(
            details.string.contains(notesUIString("Select the replacement text, then click the link button.")))
        XCTAssertEqual(revealed, [previous.id])
    }

    func testOneClickToChangedFilesPreservesTheCurrentBaselineAndNote() throws {
        let (sidebar, window, tabs) = try fixture()
        defer { window.close() }
        let target = GitComparisonBranch(ref: "refs/heads/main", name: "main", isRemote: false)
        let baseline = GitComparisonBaseline.branch(target.ref)
        sidebar.comparisonFooter.setComparisonContext(
            GitComparisonOptions(root: root, source: "release", branches: [target]), baseline: baseline)
        let request = try note(previous: false)
        sidebar.display([request], ranges: [request.id: NSRange(location: 0, length: 1)], reveal: request.id)
        sidebar.onOpenFile = { _ in XCTFail("Changing the sidebar must preserve the open document.") }
        sidebar.comparisonFooter.onBaselineChange = { _ in XCTFail("The comparison baseline must stay pinned.") }
        var tabsChosen: [Bool] = []
        sidebar.onTabChange = { tabsChosen.append($0) }
        window.setContentSize(NSSize(width: 205, height: 420))
        sidebar.view.layoutSubtreeIfNeeded()
        let buttons = controls(NSButton.self, in: sidebar.view).filter { !$0.isHiddenOrHasHiddenAncestor }
        let shortcut = try XCTUnwrap(buttons.first { $0.toolTip == workspaceNoteString("Show Changed Files") })
        let add = try XCTUnwrap(buttons.first { $0.toolTip == reviewString("Add Document Comment…") })
        XCTAssertLessThanOrEqual(shortcut.frame.maxX, add.frame.minX)
        try press(shortcut)
        XCTAssertFalse(sidebar.isShowingNotes)
        XCTAssertTrue(sidebar.isShowingChangedFiles)
        XCTAssertEqual(tabs.toolTip(forSegment: 0), workspaceNoteString("Show Changed Files"))
        tabs.selectedSegment = 1
        try press(tabs)
        XCTAssertTrue(shortcut.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(sidebar.selectedNote?.id, request.id)
        tabs.selectedSegment = 0
        try press(tabs)
        XCTAssertEqual(tabsChosen, [false, true, false])
        XCTAssertTrue(sidebar.isShowingChangedFiles)
        let selected = sidebar.comparisonFooter.makeBaselineMenu().items.first { $0.state == .on }
        XCTAssertEqual(selected?.representedObject as? GitComparisonBaseline, baseline)
    }
}
