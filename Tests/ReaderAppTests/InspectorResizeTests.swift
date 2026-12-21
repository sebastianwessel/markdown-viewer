import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class InspectorResizeTests: XCTestCase {
    func testDividerAndIndependentNavigationAndChatWidths() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Guide.md")
        try Data("# Quick Start\n\nRead this first.".utf8).write(to: url)
        let reader = try ReaderWindow(root: folder, document: url)
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        window.setContentSize(NSSize(width: 1200, height: 700))
        let controller = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let panes = controller.splitView
        let inspector = controller.splitViewItems[2]
        let sidebar = try XCTUnwrap(inspector.viewController as? ContentsSidebar)
        window.contentView?.layoutSubtreeIfNeeded()
        let files = controller.splitViewItems[0].viewController.view
        let review = try XCTUnwrap(controller.splitViewItems[0].viewController as? ReviewSidebar)
        panes.setPosition(240, ofDividerAt: 0)
        window.contentView?.layoutSubtreeIfNeeded()
        let filesWidth = files.frame.width

        func checkWidth(_ width: CGFloat, line: UInt = #line) {
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertFalse(inspector.isCollapsed, line: line)
            XCTAssertEqual(sidebar.view.frame.width, width, accuracy: 1, line: line)
            XCTAssertEqual(files.frame.width, filesWidth, accuracy: 1, line: line)
            if sidebar.showsNotes {
                XCTAssertFalse(review.notesView.isHiddenOrHasHiddenAncestor, line: line)
                XCTAssertEqual(review.notesView.frame.width, width, accuracy: 1, line: line)
            }
            XCTAssertGreaterThanOrEqual(controller.splitViewItems[1].viewController.view.frame.width, 310, line: line)
        }
        func resize(to width: CGFloat, line: UInt = #line) {
            panes.setPosition(panes.bounds.maxX - width, ofDividerAt: 1)
            checkWidth(width, line: line)
        }

        resize(to: 460)
        let divider = panes.arrangedSubviews[1].frame.maxX
        for offset in [-4, 4] {
            let point = NSPoint(x: divider + CGFloat(offset), y: panes.bounds.midY)
            XCTAssertTrue(panes.hitTest(panes.convert(point, to: panes.superview)) === panes)
        }
        resize(to: 225)
        XCTAssertTrue(reader.performShortcut(.ask("")))
        XCTAssertTrue(sidebar.showsChat)
        resize(to: 510)
        window.setContentSize(NSSize(width: 1200, height: 680))
        window.contentView?.layoutSubtreeIfNeeded()
        checkWidth(510)
        sidebar.showNotes()
        XCTAssertTrue(sidebar.showsNotes)
        checkWidth(225)
        resize(to: 460)
        resize(to: 180)
        resize(to: 315)
        window.setContentSize(NSSize(width: 1060, height: 650))
        resize(to: 250)
        window.setContentSize(NSSize(width: 1200, height: 700))
        resize(to: 315)
        // Repeated tab switches must not accumulate divider-width offsets.
        for _ in 0..<3 {
            sidebar.showChat()
            checkWidth(510)
            sidebar.showChat()
            checkWidth(510)
            sidebar.showOutline()
            checkWidth(315)
        }
        // A wide Chat preference must fit around Files in a narrower window.
        window.setContentSize(NSSize(width: 1000, height: 650))
        window.contentView?.layoutSubtreeIfNeeded()
        let document = controller.splitViewItems[1]
        let spare = document.viewController.view.frame.width - document.minimumThickness
        let maximumChat = sidebar.view.frame.width + spare
        XCTAssertLessThan(maximumChat, 510)
        sidebar.showChat()
        checkWidth(maximumChat)
        XCTAssertEqual(document.viewController.view.frame.width, document.minimumThickness, accuracy: 1)
        sidebar.showNotes()
        checkWidth(315)
        window.setContentSize(NSSize(width: 1200, height: 700))
        window.contentView?.layoutSubtreeIfNeeded()
        sidebar.showChat()
        checkWidth(510)
        sidebar.showNotes()
        checkWidth(315)
        resize(to: 285)
        reader.activeAssistant?.close()
        checkWidth(285)

        // If even the minimum Chat width would squeeze Files, keep the panes in place.
        window.setContentSize(NSSize(width: 960, height: 650))
        panes.setPosition(340, ofDividerAt: 0)
        window.contentView?.layoutSubtreeIfNeeded()
        let before = panes.arrangedSubviews.map(\.frame.width)
        XCTAssertTrue(reader.performShortcut(.ask("Which step?")))
        let chat = try XCTUnwrap(reader.activeAssistant)
        defer { chat.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(chat.isDocked)
        XCTAssertTrue(chat.panel.parent === window)
        XCTAssertEqual(chat.panel.question.string, "Which step?")
        XCTAssertTrue(sidebar.showsNotes)
        XCTAssertEqual(panes.arrangedSubviews.map(\.frame.width), before)
    }
}
