import AppKit
import ReaderRendering
import XCTest
@testable import ReaderApp

@MainActor
final class ContentsSidebarTests: XCTestCase {
    func testInspectorRetainsChatDraftWithoutKeepingWideLayoutOrCloseButton() throws {
        _ = NSApplication.shared
        let sidebar = ContentsSidebar()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 600),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(sidebar.view)
        defer { window.close() }
        let tabs = try XCTUnwrap(sidebar.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        let close = try XCTUnwrap(sidebar.view.subviews.compactMap { $0 as? NSButton }.first)
        let draft = NSTextField(string: "Do the new steps cover rollback?")
        draft.widthAnchor.constraint(greaterThanOrEqualToConstant: 400).isActive = true
        var changes: [Bool] = []
        sidebar.onChatVisibility = { visible in
            XCTAssertEqual(draft.superview != nil, visible)
            changes.append(visible)
        }
        sidebar.view.setFrameSize(NSSize(width: 440, height: 600))
        sidebar.attachChat(draft)
        XCTAssertFalse(close.isHidden)
        XCTAssertEqual(tabs.accessibilityLabel(), sidebarString("Inspector view"))
        XCTAssertEqual(tabs.label(forSegment: 1), assistantString("Chat"))
        let change = GitChange(root: URL(fileURLWithPath: "/sample"), path: "Plan.md", oldPath: nil, status: .modified)
        let snapshot = GitSnapshot(
            change: change, changes: [change], baseCommit: "base", currentCommit: nil,
            old: Data("Old".utf8), new: Data("New".utf8), diff: "")
        sidebar.updateSummary(SummaryInput(id: UUID(), snapshot: snapshot))
        XCTAssertEqual(tabs.selectedSegment, 2)
        XCTAssertEqual(tabs.toolTip(forSegment: 1), summaryString("summary"))
        sidebar.showOutline()
        XCTAssertTrue(close.isHidden)
        XCTAssertNil(draft.window)
        sidebar.view.setFrameSize(NSSize(width: 180, height: 600))
        sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(sidebar.view.bounds.width, 180, accuracy: 1)
        XCTAssertTrue(sidebar.view.bounds.contains(tabs.frame))
        for index in 0..<tabs.segmentCount {
            XCTAssertEqual(tabs.image(forSegment: index)?.accessibilityDescription, tabs.toolTip(forSegment: index))
            XCTAssertNotNil(tabs.image(forSegment: index))
        }
        sidebar.view.setFrameSize(NSSize(width: 440, height: 600))
        sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(tabs.label(forSegment: 1), summaryString("summary"))
        XCTAssertNil(tabs.image(forSegment: 1))
        tabs.selectedSegment = 2
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(tabs.action), to: tabs.target, from: tabs))
        XCTAssertEqual(draft.stringValue, "Do the new steps cover rollback?")
        XCTAssertTrue(draft.window === window)
        XCTAssertEqual(changes, [true, false, true])
        sidebar.detachChat()
        XCTAssertNil(draft.superview)
        XCTAssertEqual(tabs.segmentCount, 2)
        XCTAssertEqual(tabs.selectedSegment, 0)
    }

    func testOutlineUpdatesAreSilentAndReturnRevisitsTheSelectedHeading() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        try reader.showDocument("# First\n\n## Repeat\n\n## Repeat", at: URL(fileURLWithPath: "/sample.md"))
        let sidebar = ContentsSidebar()
        let root = sidebar.view
        let table = try XCTUnwrap(root.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first)
        let headings = reader.headings
        XCTAssertEqual(headings.count, 3)
        var navigation: [String] = []
        sidebar.navigate = { navigation.append($0) }
        sidebar.update(headings, selected: headings[2].id)
        sidebar.update(headings, selected: headings[1].id)
        XCTAssertEqual(table.selectedRow, 1)
        XCTAssertTrue(navigation.isEmpty)

        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: 0, context: nil,
                                                   characters: "\r", charactersIgnoringModifiers: "\r",
                                                   isARepeat: false, keyCode: 36))
        table.keyDown(with: enter)
        XCTAssertEqual(navigation, [headings[1].id])

        sidebar.update([], status: localized("comparison.loading"))
        XCTAssertEqual(table.numberOfRows, 0)
        XCTAssertEqual(table.selectedRow, -1)
        XCTAssertEqual(navigation, [headings[1].id])
        XCTAssertTrue(root.subviews.compactMap { $0 as? NSTextField }.contains {
            !$0.isHidden && $0.stringValue == localized("comparison.loading")
        })
    }
}
