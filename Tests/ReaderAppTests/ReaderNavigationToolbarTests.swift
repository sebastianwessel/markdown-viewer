import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class ReaderNavigationToolbarTests: XCTestCase {
    func testPathStaysWithinRootAndHandlesUnrelatedDocument() {
        let root = URL(fileURLWithPath: "/tmp/project", isDirectory: true)
        let document = root.appendingPathComponent("docs/guide.md")
        XCTAssertEqual(
            ReaderNavigationToolbar.pathURLs(documentURL: document, rootURL: root).map(\.path),
            ["/tmp/project", "/tmp/project/docs", "/tmp/project/docs/guide.md"])
        XCTAssertEqual(ReaderNavigationToolbar.pathURLs(documentURL: root, rootURL: root), [root.standardizedFileURL])
        let unrelated = URL(fileURLWithPath: "/tmp/project-other/guide.md")
        XCTAssertEqual(
            ReaderNavigationToolbar.pathURLs(documentURL: unrelated, rootURL: root), [unrelated.standardizedFileURL])
    }

    func testHistoryButtonsReflectStateAndDispatchActions() throws {
        _ = NSApplication.shared
        let navigation = ReaderNavigationToolbar()
        let item = navigation.makeHistoryItem(identifier: NSToolbarItem.Identifier("history-test"))
        let group = try XCTUnwrap(item as? NSToolbarItemGroup)
        let buttons = group.subitems
        func activate(_ index: Int) throws {
            group.selectedIndex = index
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(group.action), to: group.target, from: group))
        }
        XCTAssertEqual(buttons.count, 2)
        XCTAssertTrue(buttons[0].toolTip?.contains("⌘[") == true)
        XCTAssertTrue(buttons[1].toolTip?.contains("⌘]") == true)
        XCTAssertTrue(item.isNavigational)
        XCTAssertFalse(buttons[0].isEnabled)
        XCTAssertEqual(buttons.map(\.isEnabled), [false, false])
        var wentBack = false
        navigation.onBack = { wentBack = true }
        let root = URL(fileURLWithPath: "/tmp/project", isDirectory: true)
        navigation.update(
            documentURL: root.appendingPathComponent("guide.md"), rootURL: root,
            canGoBack: true, canGoForward: false)
        XCTAssertEqual(buttons.map(\.isEnabled), [true, false])
        try activate(0)
        XCTAssertTrue(wentBack)
        wentBack = false
        try activate(1)
        XCTAssertFalse(wentBack)
        var wentForward = false
        navigation.onForward = { wentForward = true }
        navigation.update(
            documentURL: root.appendingPathComponent("guide.md"), rootURL: root,
            canGoBack: false, canGoForward: true)
        XCTAssertEqual(buttons.map(\.isEnabled), [false, true])
        try activate(1)
        XCTAssertTrue(wentForward)

        let destination = "العودة إلى مراجعة المستندات"
        navigation.setPassageReturn(destination, canGoBack: false)
        XCTAssertEqual(group.controlRepresentation, .expanded)
        XCTAssertTrue(buttons.allSatisfy { $0.image != nil })
        XCTAssertEqual(buttons[0].label, destination)
        XCTAssertEqual(buttons[0].image?.accessibilityDescription, destination)
        XCTAssertEqual(buttons[0].toolTip, destination + " (⌘[)")
        try activate(0)
        XCTAssertTrue(wentBack)
        navigation.setPassageReturn(nil, canGoBack: false)
        XCTAssertEqual(buttons[0].label, localized("Back"))
        XCTAssertEqual(buttons[0].image?.accessibilityDescription, localized("Back"))
        XCTAssertEqual(buttons.map(\.isEnabled), [false, true])
    }

    func testToolbarOverflowKeepsParentActionsAndRejectsAnOldPath() throws {
        let root = URL(fileURLWithPath: "/Atlas", isDirectory: true)
        let navigation = ReaderNavigationToolbar()
        let item = navigation.makePathItem(identifier: .init("documentPath"))
        let path = try XCTUnwrap(item.view as? ReaderBreadcrumb)
        var revealed: URL?
        navigation.onRevealFolder = { revealed = $0 }
        navigation.update(
            documentURL: root.appendingPathComponent("product/settings.md"), rootURL: root, canGoBack: false,
            canGoForward: false)
        XCTAssertEqual(item.menuFormRepresentation?.submenu?.items.map(\.title), ["Atlas", "product"])
        let parent = try XCTUnwrap(item.menuFormRepresentation?.submenu?.items.last)
        let button = try XCTUnwrap(path.subviews.compactMap { $0 as? NSButton }.first { $0.title == "product" })
        let action = try XCTUnwrap(parent.action)
        XCTAssertTrue(NSApp.sendAction(action, to: parent.target, from: parent))
        XCTAssertEqual(revealed?.lastPathComponent, "product")
        navigation.setHistoricalTitle("settings.md — Earlier")
        XCTAssertEqual(path.subviews.compactMap { $0 as? NSTextField }.first?.stringValue, "settings.md — Earlier")
        navigation.setHistoricalTitle(nil)
        navigation.update(
            documentURL: root.appendingPathComponent("operations/README.md"), rootURL: root,
            canGoBack: true, canGoForward: false)
        revealed = nil
        _ = NSApp.sendAction(action, to: parent.target, from: parent)
        XCTAssertNil(revealed)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(button.action), to: button.target, from: button))
        XCTAssertNil(revealed)
        XCTAssertEqual(path.componentNames.last, "README.md")
    }

    func testPathActionsFollowReadingDirectionAndKeepTheirOriginalFolder() throws {
        _ = NSApplication.shared
        let navigation = ReaderNavigationToolbar()
        let root = URL(fileURLWithPath: "/tmp/Harbor", isDirectory: true)
        let document = root.appendingPathComponent("Operations/Service/Roster.md")
        let header = navigation.makePathHeader()
        let path = try XCTUnwrap(header.subviews.compactMap { $0 as? ReaderBreadcrumb }.first)
        var revealed: URL?
        navigation.onRevealFolder = { revealed = $0 }
        navigation.update(documentURL: document, rootURL: root, canGoBack: true, canGoForward: false)
        let file = try XCTUnwrap(path.subviews.compactMap { $0 as? NSTextField }.first)
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            path.userInterfaceLayoutDirection = direction
            for width in [CGFloat(600), 170] {
                header.frame = NSRect(x: 0, y: 0, width: width, height: 36)
                header.layoutSubtreeIfNeeded()
                let buttons = path.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
                let targets = buttons.map(\.frame) + [file.frame]
                for (first, next) in zip(targets, targets.dropFirst()) {
                    XCTAssertTrue(path.bounds.contains(first))
                    XCTAssertTrue(direction == .rightToLeft ? first.minX >= next.maxX : first.maxX <= next.minX)
                }
                for button in buttons where button.image == nil {
                    let center = NSPoint(x: button.frame.midX, y: button.frame.midY)
                    XCTAssertTrue(path.hitTest(header.convert(center, from: path)) === button)
                    revealed = nil
                    button.performClick(nil)
                    XCTAssertEqual(revealed?.path, button.toolTip)
                }
            }
        }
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
        let overflow = try XCTUnwrap(
            path.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.image != nil })
        XCTAssertTrue(overflow.frame.width > 0)
        let filename = try XCTUnwrap(path.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(filename.stringValue, names.last)
        XCTAssertFalse(filename.visibleRect.isEmpty)
        XCTAssertTrue(path.bounds.contains(filename.frame))
        XCTAssertFalse(filename.frame.intersects(overflow.frame))
    }
}
