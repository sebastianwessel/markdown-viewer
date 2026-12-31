import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class ExploreConflictActionTests: XCTestCase {
    private func wait(until ready: () -> Bool, line: UInt = #line) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while !ready() && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(ready(), line: line)
    }

    func testCompareCheckedSourcesWithoutAProviderAndInvalidateOnChange() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a macOS desktop")
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("booking.md")
        let question = "What is the rehearsal room deposit?"
        let source = question + "\n\n[Schedule](schedule.md) and [Terms](terms.md)"
        try Data(source.utf8).write(to: file)
        let schedule = root.appendingPathComponent("schedule.md")
        let terms = root.appendingPathComponent("terms.md")
        try Data("The rehearsal room deposit is €15.".utf8).write(to: schedule)
        try Data("The rehearsal room deposit is €25.".utf8).write(to: terms)

        let owner = try ReaderWindow(root: root, document: file)
        defer { owner.close() }
        owner.showWindow(nil)
        let text = owner.reader.textView
        text.setSelectedRange((text.string as NSString).range(of: question))
        let pin = try XCTUnwrap(owner.captureExploreAnchor())
        let index = try RelatedPassageIndex.scan(
            root: root, document: file, source: source, focus: question, focusRange: pin.range, includeAdditional: true)
        let selection = index.selection(in: file, range: pin.range, text: question, bytes: Data(source.utf8))
        let list = RelatedPassageList()
        list.configure(root: root, impact: false, canAttach: true, document: file)
        list.pin(pin)
        list.canDiscuss = false
        let window = NSWindow(contentViewController: list)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 350, height: 560))
        window.orderBack(nil)
        list.display(index, selection: selection)
        let first = try XCTUnwrap(list.rows.firstIndex { $0.url == schedule })
        let second = try XCTUnwrap(list.rows.firstIndex { $0.url == terms })
        var comparisons = [EvidencePages]()
        list.presentCanvas = {
            comparisons.append($0)
            return true
        }
        var scopeChanges = 0
        list.scopeChanged = { _ in scopeChanges += 1 }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func action() -> NSButton? {
            descendants(list.view).first { $0.identifier?.rawValue == "ExploreConflict" } as? NSButton
        }

        window.layoutIfNeeded()
        let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
        func toggle(_ row: Int) throws {
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true))
            let box = try XCTUnwrap(cell.subviews.compactMap { $0 as? NSButton }.first)
            XCTAssertFalse(box.isHidden)
            XCTAssertTrue(box.isEnabled)
            box.performClick(nil)
        }
        for row in [first, second] where !list.selected.contains(row) { try toggle(row) }
        let changesBeforeReview = scopeChanges
        try await wait { action()?.isHiddenOrHasHiddenAncestor == false }
        let button = try XCTUnwrap(action())
        window.layoutIfNeeded()
        XCTAssertFalse(button.visibleRect.isEmpty)
        button.performClick(nil)
        try await wait { !comparisons.isEmpty }
        let pages = try XCTUnwrap(comparisons.first)
        XCTAssertTrue(pages.source.sameSource(as: list.rows[min(first, second)]))
        XCTAssertEqual(pages.related.count, 1)
        XCTAssertTrue(try XCTUnwrap(pages.related.first).sameSource(as: list.rows[max(first, second)]))
        XCTAssertEqual(list.selected, [first, second])

        XCTAssertEqual(scopeChanges, changesBeforeReview)
        try toggle(second)
        XCTAssertEqual(list.selected, [first])
        XCTAssertTrue(button.isHidden)
        try toggle(second)
        XCTAssertEqual(scopeChanges, changesBeforeReview + 2)
        try await wait { !button.isHiddenOrHasHiddenAncestor }
        try Data("The rehearsal room deposit is €15.".utf8).write(to: terms)
        button.performClick(nil)
        try await wait {
            descendants(list.view).contains { ($0 as? NSTextField)?.stringValue == passageString("changed") }
        }
        XCTAssertEqual(comparisons.count, 1)
        list.wait()
        XCTAssertTrue(button.isHidden)
        list.open = { _ in XCTFail("A prior comparison must not reopen an obsolete source") }
        pages.onOpen(pages.source)
    }
}
