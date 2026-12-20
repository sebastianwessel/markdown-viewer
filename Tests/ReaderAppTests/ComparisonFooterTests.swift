import AppKit
import XCTest
@testable import ReaderApp

final class ComparisonFooterTests: XCTestCase {
    @MainActor
    func testReviewActionKeepsBaselineAndRechecksAvailability() throws {
        _ = NSApplication.shared
        let footer = ComparisonFooter()
        let picker = try XCTUnwrap(footer.view.subviews.compactMap { $0 as? NSPopUpButton }.first)
        let root = URL(fileURLWithPath: "/sample")
        let branch = GitComparisonBranch(ref: "refs/heads/main", name: "main", isRemote: false)
        let context = GitComparisonOptions(root: root, source: "feature", branches: [branch])
        let baseline = GitComparisonBaseline.branch(branch.ref)
        var reviews = 0
        var allowed = true
        footer.onBaselineChange = { _ in XCTFail("Opening a sheet cannot change the comparison") }
        footer.canReviewPullRequest = { allowed }
        footer.onReviewPullRequest = { reviews += 1 }
        footer.setComparisonContext(context, baseline: baseline)
        let title = sidebarString("Review a Pull Request…")
        let viewMenu = footer.makeBaselineMenu()
        guard ReaderDistribution.current.supportsExternalTools else {
            XCTAssertNil(picker.item(withTitle: title))
            XCTAssertNil(viewMenu.item(withTitle: title))
            return
        }
        let review = try XCTUnwrap(picker.item(withTitle: title))
        let menuReview = try XCTUnwrap(viewMenu.item(withTitle: title))
        try XCTUnwrap(picker.menu).performActionForItem(at: picker.index(of: review))
        XCTAssertEqual(picker.selectedItem?.representedObject as? GitComparisonBaseline, baseline)
        XCTAssertEqual(reviews, 1)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(menuReview.action), to: menuReview.target, from: menuReview))
        XCTAssertEqual(reviews, 2)
        allowed = false
        NotificationCenter.default.post(name: NSPopUpButton.willPopUpNotification, object: picker)
        XCTAssertFalse(review.isEnabled)
        XCTAssertFalse(try XCTUnwrap(footer.makeBaselineMenu().item(withTitle: title)).isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(menuReview.action), to: menuReview.target, from: menuReview))
        XCTAssertEqual(reviews, 2)
        footer.setComparisonContext(nil, baseline: .workingTree)
        XCTAssertNil(picker.item(withTitle: title))
    }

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
        let target = GitComparisonBranch(ref: "refs/remotes/origin/feature/some-long-name", name: "origin/feature/some-long-name", isRemote: true)
        let context = GitComparisonOptions(root: root, source: "docs/feature/a-name-that-exceeds-sidebar-width", branches: [target])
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
            let picker = try XCTUnwrap(footer.view.subviews.compactMap { $0 as? NSPopUpButton }.first)
            XCTAssertTrue(picker.isEnabled)
            let frame = footer.view.convert(picker.bounds, from: picker)
            XCTAssertTrue(footer.view.bounds.insetBy(dx: 10, dy: 2).contains(frame))
            let list = try XCTUnwrap(sidebar.view.subviews.first { child in
                child !== footer.view && !child.isHidden && child.subviews.contains { $0 is NSScrollView }
            })
            let listFrame = sidebar.view.convert(list.bounds, from: list)
            XCTAssertGreaterThanOrEqual(listFrame.minY + 1, footerFrame.maxY)
        }
        let tabs = try XCTUnwrap(sidebar.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        tabs.selectedSegment = 1
        _ = NSApp.sendAction(try XCTUnwrap(tabs.action), to: tabs.target, from: tabs)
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
        let snapshot = GitSnapshot(change: change, changes: [change], baseCommit: "1234567890", currentCommit: "abcdef1234", old: nil, new: nil, diff: "")
        footer.setComparisonContext(context, baseline: .branch(remote.ref), snapshot: snapshot)
        let picker = try XCTUnwrap(footer.view.subviews.compactMap { $0 as? NSPopUpButton }.first)
        XCTAssertEqual(picker.selectedItem?.representedObject as? GitComparisonBaseline, .branch(remote.ref))
        let source = try XCTUnwrap(footer.view.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertTrue(source.stringValue.contains("docs/review"))
        XCTAssertTrue(source.accessibilityHelp()?.contains("abcdef1234") == true)
        XCTAssertTrue(source.accessibilityHelp()?.contains("refs/heads/docs/review") == true)
        XCTAssertTrue(picker.toolTip?.contains(name) == true)
        XCTAssertTrue(picker.accessibilityHelp()?.contains(remote.ref) == true)
        XCTAssertTrue(picker.accessibilityHelp()?.contains("1234567890") == true)
        let localItem = try XCTUnwrap(picker.itemArray.first { $0.representedObject as? GitComparisonBaseline == .branch(local.ref) })
        XCTAssertNotEqual(localItem.title, picker.titleOfSelectedItem)
        var choice: GitComparisonBaseline?
        footer.onBaselineChange = { choice = $0 }
        picker.select(localItem)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
        XCTAssertEqual(choice, .branch(local.ref))

        let menu = footer.makeBaselineMenu()
        let selected = try XCTUnwrap(menu.items.first { $0.representedObject as? GitComparisonBaseline == .branch(remote.ref) })
        XCTAssertEqual(selected.state, .on)
        let working = try XCTUnwrap(menu.items.first { $0.representedObject as? GitComparisonBaseline == .workingTree })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(working.action), to: working.target, from: working))
        XCTAssertEqual(choice, .workingTree)

        footer.setComparisonContext(nil, baseline: .workingTree)
        XCTAssertFalse(picker.isEnabled)
        XCTAssertTrue(footer.makeBaselineMenu().items.allSatisfy { !$0.isEnabled })
        let empty = GitComparisonOptions(root: root, source: "main", branches: [])
        footer.setComparisonContext(empty, baseline: .branch("refs/remotes/origin/removed"))
        XCTAssertTrue(picker.isEnabled)
        XCTAssertTrue(picker.titleOfSelectedItem?.contains("origin/removed") == true)
        XCTAssertFalse(picker.selectedItem?.isEnabled == true)
        XCTAssertTrue(picker.itemArray.contains { $0.representedObject as? GitComparisonBaseline == .workingTree && $0.isEnabled })

        footer.setComparisonContext(nil, baseline: .workingTree, status: localized("comparison.unavailable"))
        XCTAssertEqual(picker.titleOfSelectedItem, localized("comparison.unavailable"))
        XCTAssertFalse(picker.isEnabled)
    }
}
