import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ReviewWorkspaceSidebarTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/sample-project")
    private var file: URL { root.appendingPathComponent("Guide.md") }

    private func fixture() throws -> (ReviewSidebar, NSWindow) {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let host = NSViewController()
        host.addChild(sidebar)
        let panes = NSStackView(views: [sidebar.view, sidebar.notesView])
        panes.orientation = .horizontal
        panes.alignment = .height
        panes.distribution = .fillEqually
        panes.spacing = 0
        host.view = panes
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 520, height: 525))
        sidebar.setRepositoryRoot(root)
        sidebar.revealFile(file)
        sidebar.setChangedFiles([(file, .modified)], root: root)
        sidebar.isComparisonActive = true
        sidebar.addDocumentComment = {}
        sidebar.attachSelected = {}
        return (sidebar, window)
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

    func testOpenCountReflectsCurrentDocumentWithoutOpeningInspector() throws {
        let (sidebar, window) = try fixture()
        defer { window.close() }
        var previous = try note(previous: true)
        let resolved = try note(previous: false, resolved: true)
        var count = -1
        var changed = false
        sidebar.onNotesUpdate = {
            count = $0
            changed = $1
        }
        XCTAssertEqual(count, 0)
        sidebar.indicateChanges(true)
        sidebar.display([previous, resolved], ranges: [:])
        XCTAssertFalse(sidebar.isShowingNotes)
        XCTAssertEqual(count, 1)
        XCTAssertTrue(changed)
        previous.resolved = true
        sidebar.display([previous, resolved], ranges: [:])
        XCTAssertEqual(count, 0)
        sidebar.indicateChanges(false)
        sidebar.display(try (0..<101).map { _ in try note(previous: true) }, ranges: [:])
        XCTAssertEqual(count, 101)
        XCTAssertFalse(changed)
        sidebar.display([], ranges: [:])
        XCTAssertEqual(count, 0)
        XCTAssertFalse(sidebar.isShowingNotes)
    }

    func testHiddenRevisionIsRevealableAndDistinctFromMissingText() throws {
        let (sidebar, window) = try fixture()
        defer { window.close() }
        let previous = try note(previous: true)
        let current = try note(previous: false)
        let ranges = [current.id: NSRange(location: 1, length: 5)]
        var revealed: [UUID] = []
        sidebar.selectNote = { revealed.append($0.id) }
        sidebar.display([previous, current], ranges: ranges, reveal: previous.id, revealable: [previous.id])
        window.contentView?.layoutSubtreeIfNeeded()
        let details = try XCTUnwrap(
            controls(NSTextView.self, in: sidebar.notesView).first { !$0.isHiddenOrHasHiddenAncestor })
        let table = try XCTUnwrap(
            controls(NSTableView.self, in: sidebar.notesView).first { !$0.isHiddenOrHasHiddenAncestor })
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
        let unavailable = try label(0)
        XCTAssertTrue(unavailable.contains(reviewString("Passage unavailable")))
        XCTAssertTrue(unavailable.contains(localized("changes.before")))
        XCTAssertFalse(try label(1).contains(reviewString("Passage unavailable")))
        XCTAssertTrue(
            details.string.contains(notesUIString("Select the replacement text, then click the link button.")))
        sidebar.display([previous, current], ranges: ranges, revealable: [previous.id])
        XCTAssertTrue(try label(0).contains(localized("changes.before")))
        XCTAssertFalse(try label(0).contains(reviewString("Passage unavailable")))
        XCTAssertEqual(revealed, [previous.id])
    }

    func testFileScopeAndNotesRemainIndependentWithoutChangingTheBaseline() throws {
        let (sidebar, window) = try fixture()
        defer { window.close() }
        let target = GitComparisonBranch(ref: "refs/heads/main", name: "main", isRemote: false)
        let baseline = GitComparisonBaseline.branch(target.ref)
        sidebar.comparisonFooter.setComparisonContext(
            GitComparisonOptions(root: root, source: "release", branches: [target]), baseline: baseline)
        let request = try note(previous: false)
        sidebar.display([request], ranges: [request.id: NSRange(location: 0, length: 1)], reveal: request.id)
        sidebar.onOpenFile = { _ in XCTFail("Changing the sidebar must preserve the open document.") }
        sidebar.comparisonFooter.onBaselineChange = { _ in XCTFail("The comparison baseline must stay pinned.") }
        var scopeChanges = 0
        sidebar.onScopeChange = { scopeChanges += 1 }
        window.setContentSize(NSSize(width: 410, height: 420))
        window.contentView?.layoutSubtreeIfNeeded()
        let scope = try XCTUnwrap(sidebar.view.subviews.compactMap { $0 as? NSPopUpButton }.first)
        XCTAssertFalse(scope.isHidden)
        scope.selectItem(withTitle: sidebarString("Changed files"))
        try press(scope)
        XCTAssertEqual(scopeChanges, 1)
        XCTAssertTrue(sidebar.isShowingNotes)
        XCTAssertTrue(sidebar.isShowingChangedFiles)
        XCTAssertEqual(sidebar.selectedNote?.id, request.id)
        sidebar.setNotesVisible(false)
        XCTAssertNil(sidebar.selectedNote)
        XCTAssertTrue(sidebar.isShowingChangedFiles)
        sidebar.setNotesVisible(true)
        XCTAssertEqual(sidebar.selectedNote?.id, request.id)
        XCTAssertEqual(scopeChanges, 1)
        let selected = sidebar.comparisonFooter.makeBaselineMenu().items.first { $0.state == .on }
        XCTAssertEqual(selected?.representedObject as? GitComparisonBaseline, baseline)
    }
}
