import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class RelatedPassageMapTests: XCTestCase {
    func testKeyboardAndAccessibleActionsDistinguishPassagesInOneDocument() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit requires a desktop session.")
        _ = NSApplication.shared
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = temporary.appendingPathComponent("Store", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let file = root.appendingPathComponent("Overview.md")
        let source = "Read the [returns policy](Returns.md)."
        let policy = root.appendingPathComponent("Returns.md")
        let quotes = ["Bring your receipt.", "Keep the original box."]
        let contents = "# In store\n\n" + quotes.joined(separator: "\n\n")
        let bytes = Data(contents.utf8)
        try Data(source.utf8).write(to: file)
        try bytes.write(to: policy)
        let passages = quotes.enumerated().map { index, quote in
            RelatedPassage(
                url: policy, bytes: bytes, range: (contents as NSString).range(of: quote),
                quote: quote, heading: "In store", metadata: "", reason: .linked, score: 0,
                sourceLine: index == 0 ? 3 : 5)
        }
        let index = try RelatedPassageIndex.scan(root: root, document: file, source: source, focus: "returns policy")
        let list = RelatedPassageList()
        list.configure(root: root, impact: false, canAttach: true, document: file)
        let window = NSWindow(contentViewController: list)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 380, height: 480))
        window.orderBack(nil)
        list.display(index.including(passages), selection: nil)
        list.view.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let controls = descendants(list.view)
        let mode = try XCTUnwrap(controls.first { $0.identifier?.rawValue == "RelatedPassageMapToggle" } as? NSButton)
        let table = try XCTUnwrap(controls.compactMap { $0 as? SidebarTableView }.first)
        func buttons(_ row: Int) throws -> [NSButton] {
            try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true)).subviews.compactMap {
                $0 as? NSButton
            }
        }
        func press(_ character: String, _ key: UInt16) throws {
            table.keyDown(
                with: try XCTUnwrap(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false,
                        keyCode: key)))
        }
        var opened = [String]()
        list.open = { opened.append($0.quote) }
        for map in [false, true] {
            if map { mode.performClick(nil) }
            for (row, line) in [3, 5].enumerated() {
                let actions = try buttons(row)
                XCTAssertEqual(actions.count, map ? 1 : 2)
                for action in actions {
                    XCTAssertTrue(
                        try XCTUnwrap(action.accessibilityLabel()).contains(proposalReviewString("line", line)))
                }
            }
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            try press(" ", 49)
            XCTAssertEqual(list.selected, map ? [] : [1])
            try press("\r", 36)
            if !map {
                try await captureExploreWindow(window, named: "discover-distinct-passages")
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                try press(" ", 49)
                XCTAssertTrue(
                    controls.contains { ($0 as? NSTextField)?.stringValue == proposalReviewString("selected", 2) })
                try press(" ", 49)
            }
        }
        XCTAssertEqual(opened, [quotes[1], quotes[1]])
        list.preview(policy, passages[0].range)
        let excerpt = try XCTUnwrap(controls.compactMap { $0 as? NSTextView }.first { $0.string == quotes[0] })
        XCTAssertTrue(try XCTUnwrap(excerpt.accessibilityLabel()).contains(proposalReviewString("line", 3)))
        mode.performClick(nil)
        list.wait()
        table.reloadData()
        XCTAssertTrue(try buttons(1).allSatisfy { !$0.isEnabled })
        try press("\r", 36)
        XCTAssertEqual(opened.count, 2)
    }

    func testSwitchPreservesCheckedExcerptsAndOpenTarget() throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit requires a desktop session.")
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = "EDIT_LIMIT governs [settings](settings.md) and [drills](drills.md)."
        let file = root.appendingPathComponent("main.md")
        try Data(source.utf8).write(to: file)
        for link in ["settings.md", "drills.md"] {
            try Data("Use EDIT_LIMIT in production.".utf8).write(to: root.appendingPathComponent(link))
        }
        let index = try RelatedPassageIndex.scan(root: root, document: file, source: source, focus: "EDIT_LIMIT")
        XCTAssertEqual(index.matches.count, 2)
        let selection = RelatedPassage(
            url: file, bytes: Data(source.utf8), range: NSRange(0..<10), quote: "EDIT_LIMIT",
            heading: nil, metadata: "", reason: .selection, score: 0)
        let list = RelatedPassageList()
        list.configure(root: root, impact: false, canAttach: true, document: file)
        let window = NSWindow(contentViewController: list)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 380, height: 480))
        list.display(index, selection: selection)
        list.view.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let controls = descendants(list.view).compactMap { $0 as? NSButton }
        let mode = try XCTUnwrap(controls.first { $0.identifier?.rawValue == "RelatedPassageMapToggle" })
        let attach = try XCTUnwrap(controls.first { $0.title == passageString("attach") })
        let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
        func cell(_ row: Int) throws -> NSView {
            try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true))
        }
        func check(_ row: Int) throws -> NSButton {
            try XCTUnwrap(descendants(try cell(row)).compactMap { $0 as? NSButton }.first)
        }
        var opened: URL?
        var included = [URL]()
        list.open = { opened = $0.url }
        list.include = { included = $0.map(\.url) }
        XCTAssertFalse(try cell(0) is RelatedPassageMap)
        try check(0).performClick(nil)
        table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        XCTAssertEqual(mode.toolTip, passageString("showMap"))
        mode.performClick(nil)
        XCTAssertEqual(mode.toolTip, passageString("showList"))
        XCTAssertEqual(table.selectedRow, 2)
        XCTAssertEqual(try check(0).state, .on)
        let row = try XCTUnwrap(try cell(2) as? RelatedPassageMap)
        row.layoutSubtreeIfNeeded()
        let toggle = try check(2)
        let label = try XCTUnwrap(row.textField)
        XCTAssertGreaterThanOrEqual(toggle.bounds.width, toggle.intrinsicContentSize.width)
        XCTAssertFalse(label.visibleRect.isEmpty)
        XCTAssertFalse(toggle.convert(toggle.bounds, to: row).intersects(label.convert(label.bounds, to: row)))
        XCTAssertTrue(row.toolTip?.contains(list.rows[2].url.lastPathComponent) == true)
        XCTAssertNotNil(row.subviews.compactMap { ($0 as? NSImageView)?.image }.first)
        table.toggleSelection?()
        table.activateSelection?()
        XCTAssertEqual(opened, list.rows[2].url)
        mode.performClick(nil)
        XCTAssertEqual(table.selectedRow, 2)
        XCTAssertEqual(try check(2).state, .on)
        attach.performClick(nil)
        XCTAssertEqual(included, [file, list.rows[2].url])
        list.display(index, selection: nil)
        mode.performClick(nil)
        XCTAssertEqual(table.numberOfRows, 2)
        XCTAssertTrue(try cell(0) is RelatedPassageMap)
        XCTAssertTrue(descendants(list.view).contains { ($0 as? RelatedPassageMap)?.toolTip == "main.md" })
        list.wait()
        XCTAssertFalse(mode.isEnabled)
        list.fail(passageString("empty"))
        XCTAssertTrue(mode.isHidden)
    }
}
