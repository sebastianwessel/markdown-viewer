import AppKit
import XCTest
@testable import ReaderApp

@MainActor
final class ReaderNavigationToolbarTests: XCTestCase {
    func testPathStaysWithinRootAndHandlesUnrelatedDocument() {
        let root = URL(fileURLWithPath: "/tmp/project", isDirectory: true)
        let document = root.appendingPathComponent("docs/guide.md")
        XCTAssertEqual(ReaderNavigationToolbar.pathURLs(documentURL: document, rootURL: root).map(\.path),
                       ["/tmp/project", "/tmp/project/docs", "/tmp/project/docs/guide.md"])
        XCTAssertEqual(ReaderNavigationToolbar.pathURLs(documentURL: root, rootURL: root), [root.standardizedFileURL])
        let unrelated = URL(fileURLWithPath: "/tmp/project-other/guide.md")
        XCTAssertEqual(ReaderNavigationToolbar.pathURLs(documentURL: unrelated, rootURL: root), [unrelated.standardizedFileURL])
    }

    func testHistoryButtonsReflectStateAndDispatchActions() throws {
        _ = NSApplication.shared
        let navigation = ReaderNavigationToolbar()
        let item = navigation.makeHistoryItem(identifier: NSToolbarItem.Identifier("history-test"))
        let stack = try XCTUnwrap(item.view as? NSStackView)
        let overflow = try XCTUnwrap(item.menuFormRepresentation?.submenu)
        let buttons = stack.arrangedSubviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.count, 2)
        XCTAssertTrue(buttons[0].toolTip?.contains("⌘[") == true)
        XCTAssertTrue(buttons[1].toolTip?.contains("⌘]") == true)
        XCTAssertTrue(item.isNavigational)
        XCTAssertFalse(buttons[0].isEnabled)
        XCTAssertEqual(overflow.items.map(\.isEnabled), [false, false])
        var wentBack = false
        navigation.onBack = { wentBack = true }
        let root = URL(fileURLWithPath: "/tmp/project", isDirectory: true)
        navigation.update(documentURL: root.appendingPathComponent("guide.md"), rootURL: root,
                          canGoBack: true, canGoForward: false)
        XCTAssertTrue(buttons[0].isEnabled)
        XCTAssertFalse(buttons[1].isEnabled)
        XCTAssertEqual(overflow.items.map(\.isEnabled), [true, false])
        buttons[0].performClick(nil)
        XCTAssertTrue(wentBack)
        wentBack = false
        let back = overflow.items[0]
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(back.action), to: back.target, from: back))
        XCTAssertTrue(wentBack)
        var wentForward = false
        navigation.onForward = { wentForward = true }
        navigation.update(documentURL: root.appendingPathComponent("guide.md"), rootURL: root,
                          canGoBack: false, canGoForward: true)
        XCTAssertEqual(buttons.map(\.isEnabled), [false, true])
        XCTAssertEqual(overflow.items.map(\.isEnabled), [false, true])
        buttons[1].performClick(nil)
        XCTAssertTrue(wentForward)
    }

    func testPathHeaderUsesAvailableWidthAndRetainsFullComponentNames() throws {
        _ = NSApplication.shared
        let navigation = ReaderNavigationToolbar()
        let header = navigation.makePathHeader()
        let path = try XCTUnwrap(header.subviews.compactMap { $0 as? ReaderBreadcrumb }.first)
        let root = URL(fileURLWithPath: "/tmp/a-long-documentation-repository-name", isDirectory: true)
        let document = root.appendingPathComponent("another-long-directory-name/Getting Started.md")
        navigation.update(documentURL: document, rootURL: root, canGoBack: false, canGoForward: false)

        let names = ReaderNavigationToolbar.pathURLs(documentURL: document, rootURL: root).map {
            FileManager.default.displayName(atPath: $0.path)
        }
        XCTAssertEqual(path.componentNames, names)
        XCTAssertEqual(path.toolTip, names.joined(separator: " / "))

        for width in [CGFloat(600), 300] {
            header.frame = NSRect(x: 0, y: 0, width: width, height: 36)
            header.layoutSubtreeIfNeeded()
            XCTAssertEqual(path.frame.width, width - 24, accuracy: 1)
            XCTAssertEqual(path.frame.minX, 12, accuracy: 1)
        }
        header.frame = NSRect(x: 0, y: 0, width: 800, height: 36)
        header.layoutSubtreeIfNeeded()
        let folders = path.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden && !$0.title.isEmpty }
        XCTAssertEqual(folders.count, 2)
        navigation.update(documentURL: document, rootURL: root, canGoBack: true, canGoForward: false)
        XCTAssertTrue(folders.allSatisfy { $0.superview === path })
        var revealed: URL?
        navigation.onRevealFolder = { revealed = $0 }
        folders[1].performClick(nil)
        XCTAssertEqual(revealed?.path, document.deletingLastPathComponent().path)
        header.frame.size.width = 180
        header.layoutSubtreeIfNeeded()
        let overflow = try XCTUnwrap(path.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.image != nil })
        XCTAssertTrue(overflow.frame.width > 0)
        let filename = try XCTUnwrap(path.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(filename.stringValue, names.last)
        XCTAssertGreaterThan(filename.frame.width, 40)
        XCTAssertFalse(filename.frame.intersects(overflow.frame))
    }
}
