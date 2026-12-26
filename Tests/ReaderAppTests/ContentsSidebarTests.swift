import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ContentsSidebarTests: XCTestCase {
    func testNotesSelectionSurvivesComparisonChangesAndChat() throws {
        _ = NSApplication.shared
        let sidebar = ContentsSidebar()
        let notes = NSView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 600),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(sidebar.view)
        sidebar.view.setFrameSize(NSSize(width: 440, height: 600))
        var changes: [Bool] = []
        var manual = 0
        sidebar.onNavigationChange = { manual += 1 }
        sidebar.onNotesVisibility = { [weak sidebar] visible in
            XCTAssertEqual(notes.isHidden, !visible)
            changes.append(visible)
            sidebar?.updateNotes(count: 103, changed: true)
        }
        sidebar.attachNotes(notes)
        let tabs = try XCTUnwrap(sidebar.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        let action = try XCTUnwrap(tabs.action)
        XCTAssertTrue(notes.isHidden)
        XCTAssertTrue(notes.window === window)
        XCTAssertEqual(tabs.segmentCount, 3)
        XCTAssertEqual(tabs.selectedSegment, 0)
        tabs.selectedSegment = 1
        XCTAssertTrue(NSApp.sendAction(action, to: tabs.target, from: tabs))
        XCTAssertTrue(sidebar.showsNotes)
        sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(tabs.label(forSegment: 0), sidebarString("Outline"))
        XCTAssertEqual(tabs.label(forSegment: 1), sidebarString("Notes") + " 99+")
        XCTAssertEqual(tabs.label(forSegment: 2), assistantString("Assistant"))
        let help = try XCTUnwrap(tabs.toolTip(forSegment: 1))
        XCTAssertTrue(help.contains("103"))
        XCTAssertTrue(help.contains(sidebarString("Files changed since handoff")))
        func checkNotesAccessibility() throws {
            let segments = try XCTUnwrap(tabs.cell?.accessibilityChildren() as? [NSAccessibilityProtocol])
            XCTAssertEqual(
                segments.map { $0.accessibilityLabel() },
                [
                    sidebarString("Outline"), sidebarString("Notes"), assistantString("Assistant"),
                ])
            XCTAssertEqual(segments[1].accessibilityHelp(), help)
        }
        try checkNotesAccessibility()
        let change = GitChange(root: URL(fileURLWithPath: "/sample"), path: "Plan.md", oldPath: nil, status: .modified)
        let snapshot = GitSnapshot(
            change: change, changes: [change], baseCommit: "base", currentCommit: nil,
            old: Data("Old".utf8), new: Data("New".utf8), diff: "")
        sidebar.updateSummary(SummaryInput(id: UUID(), snapshot: snapshot))
        sidebar.update([])
        XCTAssertEqual(tabs.selectedSegment, 1)
        XCTAssertEqual(tabs.toolTip(forSegment: 2), assistantString("Assistant"))
        sidebar.attachChat(NSTextField(string: "Keep me"))
        XCTAssertTrue(notes.isHidden)
        XCTAssertEqual(tabs.selectedSegment, 2)
        sidebar.showNotes()
        sidebar.showNotes()
        sidebar.view.setFrameSize(NSSize(width: 180, height: 600))
        sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(tabs.selectedSegment, 1)
        XCTAssertTrue(sidebar.view.bounds.contains(tabs.frame))
        XCTAssertEqual(tabs.label(forSegment: 1), "99+")
        try checkNotesAccessibility()
        for index in 0..<3 {
            XCTAssertEqual(tabs.image(forSegment: index)?.accessibilityDescription, tabs.toolTip(forSegment: index))
        }
        tabs.selectedSegment = 2
        XCTAssertTrue(NSApp.sendAction(action, to: tabs.target, from: tabs))
        sidebar.updateSummary(nil)
        XCTAssertEqual(tabs.selectedSegment, 2)
        sidebar.detachChat()
        XCTAssertTrue(sidebar.showsNotes)
        XCTAssertFalse(notes.isHidden)
        XCTAssertEqual(tabs.selectedSegment, 1)
        sidebar.showOutline()
        XCTAssertTrue(notes.isHidden)
        XCTAssertEqual(changes, [true, false, true, false, true, false])
        XCTAssertEqual(manual, 2)
    }

    func testAssistantIsAvailableBeforeChatInReadAndEditAndDeferredHighlightsRespectNavigation() throws {
        _ = NSApplication.shared
        let sidebar = ContentsSidebar()
        sidebar.attachNotes(NSView())
        sidebar.view.setFrameSize(NSSize(width: 440, height: 600))
        sidebar.view.layoutSubtreeIfNeeded()
        let tabs = try XCTUnwrap(sidebar.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        var requests = 0
        sidebar.onOpenAssistant = { requests += 1 }
        XCTAssertEqual(tabs.segmentCount, 3)
        XCTAssertEqual(tabs.toolTip(forSegment: 2), assistantString("Assistant"))
        XCTAssertEqual(requests, 0)
        tabs.selectedSegment = 2
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(tabs.action), to: tabs.target, from: tabs))
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(tabs.selectedSegment, 0, "A floating panel must leave the visible outline selected")
        sidebar.isEditingDocument = true
        XCTAssertEqual(tabs.segmentCount, 2)
        XCTAssertEqual(tabs.toolTip(forSegment: 1), assistantString("Assistant"))
        let segments = try XCTUnwrap(tabs.cell?.accessibilityChildren() as? [NSAccessibilityProtocol])
        XCTAssertEqual(segments.last?.accessibilityLabel(), assistantString("Assistant"))
        tabs.selectedSegment = 1
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(tabs.action), to: tabs.target, from: tabs))
        XCTAssertEqual(requests, 2)
        sidebar.isEditingDocument = false
        let change = GitChange(root: URL(fileURLWithPath: "/sample"), path: "Plan.md", oldPath: nil, status: .modified)
        let snapshot = GitSnapshot(
            change: change, changes: [change], baseCommit: "base", currentCommit: nil,
            old: Data("Old".utf8), new: Data("New".utf8), diff: "")
        sidebar.showSummary()
        sidebar.showNotes()
        sidebar.updateSummary(SummaryInput(id: UUID(), snapshot: snapshot))
        XCTAssertEqual(requests, 2)
        XCTAssertTrue(sidebar.showsNotes)
        sidebar.updateSummary(nil)
        sidebar.showSummary()
        XCTAssertEqual(requests, 2)
        sidebar.updateSummary(SummaryInput(id: UUID(), snapshot: snapshot))
        XCTAssertEqual(requests, 3)
        XCTAssertEqual(tabs.segmentCount, 3)
    }

    func testInspectorRetainsChatDraftWithoutMovingTabsOrKeepingWideLayout() throws {
        _ = NSApplication.shared
        let sidebar = ContentsSidebar()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 600),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(sidebar.view)
        defer { window.close() }
        let tabs = try XCTUnwrap(sidebar.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        let draft = NSTextField(string: "Do the new steps cover rollback?")
        draft.widthAnchor.constraint(greaterThanOrEqualToConstant: 400).isActive = true
        var changes: [Bool] = []
        sidebar.onChatVisibility = { visible in
            XCTAssertEqual(draft.superview != nil, visible)
            changes.append(visible)
        }
        sidebar.view.setFrameSize(NSSize(width: 440, height: 600))
        sidebar.attachChat(draft)
        sidebar.view.layoutSubtreeIfNeeded()
        let tabFrame = tabs.frame
        XCTAssertFalse(sidebar.view.subviews.contains { $0 is NSButton })
        XCTAssertEqual(tabs.controlSize, .regular)
        XCTAssertEqual(tabs.segmentDistribution, .fillEqually)
        XCTAssertEqual(tabs.accessibilityLabel(), sidebarString("Inspector view"))
        XCTAssertEqual(tabs.toolTip(forSegment: 1), assistantString("Assistant"))
        let change = GitChange(root: URL(fileURLWithPath: "/sample"), path: "Plan.md", oldPath: nil, status: .modified)
        let snapshot = GitSnapshot(
            change: change, changes: [change], baseCommit: "base", currentCommit: nil,
            old: Data("Old".utf8), new: Data("New".utf8), diff: "")
        sidebar.updateSummary(SummaryInput(id: UUID(), snapshot: snapshot))
        XCTAssertEqual(tabs.selectedSegment, 1)
        XCTAssertEqual(tabs.toolTip(forSegment: 1), assistantString("Assistant"))
        sidebar.showOutline()
        sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(tabs.frame, tabFrame)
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
        XCTAssertEqual(tabs.toolTip(forSegment: 1), assistantString("Assistant"))
        XCTAssertNotNil(tabs.image(forSegment: 1))
        tabs.selectedSegment = 1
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
        let table = try XCTUnwrap(
            root.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first)
        let headings = reader.headings
        XCTAssertEqual(headings.count, 3)
        var navigation: [String] = []
        sidebar.navigate = { navigation.append($0) }
        sidebar.update(headings, selected: headings[2].id)
        sidebar.update(headings, selected: headings[1].id)
        XCTAssertEqual(table.selectedRow, 1)
        XCTAssertTrue(navigation.isEmpty)

        let enter = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
        table.keyDown(with: enter)
        XCTAssertEqual(navigation, [headings[1].id])

        var explored: String?
        sidebar.relatedForHeading = { id in (passageString("related"), { explored = id }) }
        let context = try XCTUnwrap(table.menu(for: enter))
        context.performActionForItem(at: 0)
        XCTAssertEqual(explored, headings[1].id)

        sidebar.update([], status: localized("comparison.loading"))
        XCTAssertEqual(table.numberOfRows, 0)
        XCTAssertEqual(table.selectedRow, -1)
        XCTAssertEqual(navigation, [headings[1].id])
        XCTAssertTrue(
            root.subviews.compactMap { $0 as? NSTextField }.contains {
                !$0.isHidden && $0.stringValue == localized("comparison.loading")
            })
    }

    func testHoldingSpaceOrReturnDoesNotRepeatSourceActions() throws {
        _ = NSApplication.shared
        let table = SidebarTableView()
        var actions: [String] = []
        table.toggleSelection = { actions.append("check") }
        table.activateSelection = { actions.append("open") }
        for (code, key) in [(49, " "), (36, "\r"), (76, "\u{3}")] {
            for repeating in [false, true] {
                let event = try XCTUnwrap(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                        context: nil, characters: key, charactersIgnoringModifiers: key,
                        isARepeat: repeating, keyCode: UInt16(code)))
                table.keyDown(with: event)
            }
        }
        XCTAssertEqual(actions, ["check", "open", "open"])
    }
}
