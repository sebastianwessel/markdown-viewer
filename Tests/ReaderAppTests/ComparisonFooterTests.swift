import AppKit
import XCTest

@testable import ReaderApp

final class ComparisonFooterTests: XCTestCase {
    @MainActor
    func testCompactFooterRemainsAtBottomAndDoesNotOverlapListing() throws {
        _ = NSApplication.shared
        let sidebar = ReviewSidebar()
        let window = NSWindow(contentViewController: sidebar)
        defer { window.close() }
        window.setContentSize(NSSize(width: 205, height: 420))
        let root = URL(fileURLWithPath: "/sample")
        sidebar.setRepositoryRoot(root)
        sidebar.setChangedFiles([], root: root)
        let footer = sidebar.comparisonFooter
        let target = GitComparisonBranch(
            ref: "refs/remotes/origin/feature/some-long-name", name: "origin/feature/some-long-name", isRemote: true)
        let context = GitComparisonOptions(
            root: root, source: "docs/feature/a-name-that-exceeds-sidebar-width", branches: [target])
        footer.setComparisonContext(context, baseline: .branch(target.ref))
        XCTAssertTrue(footer.view.isHidden)
        sidebar.isComparisonActive = true
        for width in [205, 260, 340, 205] {
            window.setContentSize(NSSize(width: width, height: 420))
            sidebar.view.layoutSubtreeIfNeeded()
            let rootBounds = sidebar.view.bounds
            let footerFrame = sidebar.view.convert(footer.view.bounds, from: footer.view)
            XCTAssertFalse(footer.view.isHidden)
            XCTAssertGreaterThan(footerFrame.height, 40)
            XCTAssertLessThan(footerFrame.height, 80)
            XCTAssertEqual(footerFrame.minY, rootBounds.minY, accuracy: 1)
            XCTAssertEqual(footerFrame.width, rootBounds.width, accuracy: 1)
            let pickers = footer.view.subviews.compactMap { $0 as? NSPopUpButton }
            XCTAssertEqual(pickers.count, 2)
            for picker in pickers {
                XCTAssertTrue(picker.isEnabled)
                XCTAssertGreaterThan(picker.frame.width, 100)
                XCTAssertTrue(footer.view.bounds.insetBy(dx: 10, dy: 2).contains(picker.frame))
            }
            let first = try XCTUnwrap(pickers.first)
            let last = try XCTUnwrap(pickers.last)
            XCTAssertEqual(first.accessibilityLabel(), localized("changes.before"))
            XCTAssertEqual(last.accessibilityLabel(), localized("changes.current"))
            XCTAssertGreaterThan(first.frame.minY, last.frame.maxY)
            XCTAssertEqual(first.frame.minX, last.frame.minX, accuracy: 1)
            let list = try XCTUnwrap(
                sidebar.view.subviews.first { child in
                    child !== footer.view && !child.isHidden && child.subviews.contains { $0 is NSScrollView }
                })
            let listFrame = sidebar.view.convert(list.bounds, from: list)
            XCTAssertGreaterThanOrEqual(listFrame.minY + 1, footerFrame.maxY)
        }
        sidebar.showNotes()
        XCTAssertTrue(sidebar.isShowingNotes)
        XCTAssertFalse(footer.view.isHidden)
        sidebar.isComparisonActive = false
        XCTAssertTrue(footer.view.isHidden)
    }

    @MainActor
    func testSelectionIncludesFullContextAndDisambiguatesLocalAndRemote() throws {
        _ = NSApplication.shared
        let footer = ComparisonFooter()
        let root = URL(fileURLWithPath: "/sample")
        let name = "origin/feature/long-branch"
        let local = GitComparisonBranch(ref: "refs/heads/\(name)", name: name, isRemote: false)
        let remote = GitComparisonBranch(ref: "refs/remotes/\(name)", name: name, isRemote: true)
        let context = GitComparisonOptions(root: root, source: "docs/review", branches: [local, remote])
        let change = GitChange(root: root, path: "Guide.md", oldPath: nil, status: .modified)
        let snapshot = GitSnapshot(
            change: change, changes: [change], baseCommit: "1234567890", currentCommit: "abcdef1234", old: nil,
            new: nil, diff: "")
        footer.setComparisonContext(context, baseline: .branch(remote.ref), snapshot: snapshot)
        let picker = try XCTUnwrap(footer.view.subviews.compactMap { $0 as? NSPopUpButton }.first)
        XCTAssertEqual(picker.selectedItem?.representedObject as? GitComparisonBaseline, .branch(remote.ref))
        let source = try XCTUnwrap(footer.view.subviews.compactMap { $0 as? NSPopUpButton }.last)
        XCTAssertEqual(source.titleOfSelectedItem, "docs/review")
        XCTAssertTrue(source.accessibilityHelp()?.contains("abcdef1234") == true)
        XCTAssertTrue(source.accessibilityHelp()?.contains("refs/heads/docs/review") == true)
        XCTAssertTrue(picker.toolTip?.contains(name) == true)
        XCTAssertTrue(picker.accessibilityHelp()?.contains(remote.ref) == true)
        XCTAssertTrue(picker.accessibilityHelp()?.contains("1234567890") == true)
        let localItem = try XCTUnwrap(
            picker.itemArray.first { $0.representedObject as? GitComparisonBaseline == .branch(local.ref) })
        XCTAssertNotEqual(localItem.title, picker.titleOfSelectedItem)
        var choice: GitComparisonBaseline?
        footer.onBaselineChange = { choice = $0 }
        picker.select(localItem)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
        XCTAssertEqual(choice, .branch(local.ref))

        let menu = footer.makeBaselineMenu()
        let selected = try XCTUnwrap(
            menu.items.first { $0.representedObject as? GitComparisonBaseline == .branch(remote.ref) })
        XCTAssertEqual(selected.state, .on)
        let working = try XCTUnwrap(menu.items.first { $0.representedObject as? GitComparisonBaseline == .workingTree })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(working.action), to: working.target, from: working))
        XCTAssertEqual(choice, .workingTree)

        footer.setComparisonContext(nil, baseline: .workingTree)
        XCTAssertFalse(picker.isEnabled)
        XCTAssertTrue(footer.makeBaselineMenu().items.allSatisfy { !$0.isEnabled })
        choice = nil
        let other = GitComparisonOptions(root: URL(fileURLWithPath: "/other"), source: "main", branches: [remote])
        footer.setComparisonContext(other, baseline: .workingTree)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(selected.action), to: selected.target, from: selected))
        XCTAssertNil(choice, "An old menu cannot change a different checkout with the same branch name.")
        let empty = GitComparisonOptions(root: root, source: "main", branches: [])
        footer.setComparisonContext(empty, baseline: .branch("refs/remotes/origin/removed"))
        XCTAssertTrue(picker.isEnabled)
        XCTAssertTrue(picker.titleOfSelectedItem?.contains("origin/removed") == true)
        XCTAssertFalse(picker.selectedItem?.isEnabled == true)
        XCTAssertTrue(
            picker.itemArray.contains { $0.representedObject as? GitComparisonBaseline == .workingTree && $0.isEnabled }
        )

        footer.setComparisonContext(nil, baseline: .workingTree, status: localized("comparison.unavailable"))
        XCTAssertEqual(picker.titleOfSelectedItem, localized("comparison.unavailable"))
        XCTAssertFalse(picker.isEnabled)
    }

    @MainActor
    func testChooseEitherSideReverseAndReturnToWorkingCopy() throws {
        _ = NSApplication.shared
        let footer = ComparisonFooter()
        let checkout = GitComparisonBranch(ref: "refs/heads/main", name: "main", isRemote: false)
        let source = GitComparisonBranch(ref: "refs/remotes/origin/review", name: "origin/review", isRemote: true)
        let target = GitComparisonBranch(ref: "refs/remotes/team/main", name: "team/main", isRemote: true)
        let context = GitComparisonOptions(
            root: URL(fileURLWithPath: "/sample"), source: checkout.name, branches: [target, source])
        footer.setComparisonContext(context, baseline: .workingTree)
        let pickers = footer.view.subviews.compactMap { $0 as? NSPopUpButton }
        let previous = try XCTUnwrap(pickers.first)
        let current = try XCTUnwrap(pickers.last)
        var choices: [GitComparisonBaseline] = []
        footer.onBaselineChange = { choices.append($0) }
        func select(_ picker: NSPopUpButton, _ name: String, expect expected: GitComparisonBaseline) throws {
            let item = try XCTUnwrap(picker.item(withTitle: name))
            XCTAssertTrue(item.isEnabled)
            picker.select(item)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
            XCTAssertEqual(choices.last, expected)
            footer.setComparisonContext(context, baseline: expected)
            for control in pickers {
                XCTAssertEqual(control.selectedItem?.representedObject as? GitComparisonBaseline, expected)
            }
        }
        try select(current, source.name, expect: .pair(source: source, target: checkout))
        try select(previous, target.name, expect: .pair(source: source, target: target))
        try select(previous, source.name, expect: .pair(source: target, target: source))
        XCTAssertEqual(current.titleOfSelectedItem, target.name)
        let sourceMenu = try XCTUnwrap(footer.makeBaselineMenu().items.first?.submenu)
        XCTAssertEqual(sourceMenu.items.first { $0.state == .on }?.title, target.name)
        let working = try XCTUnwrap(
            sourceMenu.items.first { $0.representedObject as? GitComparisonBaseline == .workingTree })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(working.action), to: working.target, from: working))
        XCTAssertEqual(choices.last, .workingTree)
        XCTAssertEqual(choices.count, 4)
    }

    @MainActor
    func testManualComparisonKeepsOppositePullRequestPinAndRestoresCancelledChoice() throws {
        _ = NSApplication.shared
        let footer = ComparisonFooter()
        let head = GitComparisonBranch(
            ref: "refs/pull/5/head", name: "feature", isRemote: true, pinnedCommit: "a1b2c3d4e5")
        let base = GitComparisonBranch(
            ref: "refs/remotes/origin/main", name: "origin/main", isRemote: true, pinnedCommit: "ffeeddccbb")
        let local = GitComparisonBranch(ref: "refs/heads/next", name: "next", isRemote: false)
        let context = GitComparisonOptions(root: URL(fileURLWithPath: "/sample"), source: "work", branches: [local])
        let pinned = GitComparisonBaseline.pair(source: head, target: base)
        footer.setComparisonContext(context, baseline: pinned)
        let pickers = footer.view.subviews.compactMap { $0 as? NSPopUpButton }
        let previous = try XCTUnwrap(pickers.first)
        let current = try XCTUnwrap(pickers.last)
        XCTAssertTrue(current.toolTip?.contains(head.ref) == true)
        XCTAssertTrue(previous.toolTip?.contains(base.ref) == true)
        XCTAssertTrue(previous.titleOfSelectedItem?.contains("ffeeddcc") == true)
        XCTAssertTrue(current.titleOfSelectedItem?.contains("a1b2c3d4") == true)
        var choice: GitComparisonBaseline?
        footer.onBaselineChange = { choice = $0 }
        for picker in pickers {
            picker.selectItem(withTitle: local.name)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
            XCTAssertEqual(
                choice, picker === current ? .pair(source: local, target: base) : .pair(source: head, target: local))
            footer.setComparisonContext(context, baseline: pinned)
            XCTAssertEqual(picker.selectedItem?.representedObject as? GitComparisonBaseline, pinned)
        }
    }
}
