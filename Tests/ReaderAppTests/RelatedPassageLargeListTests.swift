import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class RelatedPassageLargeListTests: XCTestCase {
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    func testLargeListStaysResponsiveWhenItAppearsAndResizes() throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a macOS desktop")
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let phrase = "Reserve a room for the monthly choir rehearsal."
        let document = root.appendingPathComponent("rehearsal.md")
        try Data(phrase.utf8).write(to: document)
        for file in 0..<300 {
            let lines = (0..<5).map { line in
                "The **monthly** choir rehearsal number \(file)-\(line) needs `room \(line)`"
                    + String(repeating: " with chairs, stands and lamps", count: line) + "."
            }
            try Data(lines.joined(separator: "\n\n").utf8).write(to: root.appendingPathComponent("note-\(file).md"))
        }
        let owner = try ReaderWindow(root: root, document: document)
        defer { owner.close() }
        owner.localReview.cancel()
        owner.showWindow(nil)
        let text = owner.reader.textView
        text.setSelectedRange((text.string as NSString).range(of: phrase))
        let anchor = try XCTUnwrap(owner.captureExploreAnchor())
        let index = try RelatedPassageIndex.scan(
            root: root, document: document, source: phrase, focus: phrase, focusRange: anchor.range,
            includeAdditional: true)
        let selection = index.selection(
            in: document, range: anchor.range, text: phrase, bytes: Data(phrase.utf8))
        let list = RelatedPassageList()
        list.configure(root: root, impact: false, canAttach: true, document: document)
        list.pin(anchor)
        let window = NSWindow(contentViewController: list)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 420, height: 700))
        window.layoutIfNeeded()
        let candidates = [selection] + index.matches
        XCTAssertGreaterThan(index.matches.count, 1000)
        XCTAssertNil(index.suggestions)
        let prepared = index.suggesting(for: selection)
        XCTAssertEqual(prepared.suggestions, RelatedPassageIndex.exploreRows(in: candidates))

        // Diagnostics only. Timing on a shared machine is not a pass criterion.
        let clock = ContinuousClock()
        func median(_ work: () -> Void) -> Duration {
            (0..<9).map { _ in clock.measure(work) }.sorted()[4]
        }
        let display = median {
            list.display(prepared, selection: selection)
            window.layoutIfNeeded()
        }
        let resize = clock.measure {
            for step in 1...20 {
                window.setContentSize(NSSize(width: 420 + CGFloat(step) * 5, height: 700))
                window.layoutIfNeeded()
            }
        }
        let reload = clock.measure {
            list.canDiscuss = false
            window.layoutIfNeeded()
        }
        print("Explore list with \(list.rows.count) rows: display \(display), 20 resizes \(resize), reload \(reload)")
        let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
        let column = try XCTUnwrap(table.tableColumns.first)
        XCTAssertGreaterThan(prepared.suggestions?.count ?? 0, 700)
        for width in [column.width, 260, 700, column.width] {
            column.width = width
            for row in [1, 2, 3, 4, 5, 700] {
                let excerpt = DiscoverExcerpt(
                    list.rows[row], path: "",
                    shared: DiscoverExcerpt.sharedPhrase(in: list.rows[row].quote, selection: phrase))
                XCTAssertEqual(list.tableView(table, heightOfRow: row), excerpt.height(width: column.width))
            }
        }

        // The order and the checks match a list that prepares its own suggestions.
        let rows = list.rows
        let recommended = list.recommended
        list.display(index, selection: selection)
        XCTAssertEqual(list.recommended, recommended)
        XCTAssertTrue(list.rows.elementsEqual(rows, by: { $0.sameSource(as: $1) }))
    }
}
