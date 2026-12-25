import AppKit
import ReviewTransport
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class CommentModeTests: XCTestCase {
    private func fixture() throws -> (ReaderWindow, ReviewSidebar, URL) {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Guide.md")
        try Data("# Guide\n\nRead **this** first.".utf8).write(to: url)
        let controller = try ReaderWindow(url: url)
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        return (controller, sidebar, url)
    }

    private func select(_ controller: ReaderWindow) throws -> ReaderSelectionActions {
        let view = controller.reader.textView
        view.setSelectedRange((view.string as NSString).range(of: "this"))
        return try XCTUnwrap(controller.reader.selectionActions?())
    }

    func testReviewMenuKeepsRelatedCommandsTogetherAcrossWorkspaceChanges() throws {
        let (reader, _, url) = try fixture()
        defer { reader.close() }
        let menu = NSMenu()
        func groups() -> [[String]] {
            reader.populateReviewMenu(menu)
            let visible = menu.items.filter { !$0.isHidden }
            XCTAssertFalse(visible.first?.isSeparatorItem == true || visible.last?.isSeparatorItem == true)
            XCTAssertFalse(zip(visible, visible.dropFirst()).contains { $0.isSeparatorItem && $1.isSeparatorItem })
            return visible.split(whereSeparator: \.isSeparatorItem).map { $0.map(\.title) }
        }
        let comment = reviewString("Add Comment…")
        let ask = assistantString("Ask Assistant…")
        let initial = groups()
        let notes = try XCTUnwrap(initial.first { $0.contains(comment) })
        XCTAssertTrue(notes.contains(guidanceString("Show Notes")))
        XCTAssertTrue(notes.contains(reviewString("Add Document Comment…")))
        XCTAssertFalse(notes.contains(ask))
        XCTAssertEqual(initial.joined().filter { $0 == ask }.count, 1)
        reader.showWorkspace(.comments)
        XCTAssertFalse(groups().joined().contains(ask))
        reader.showWorkspace(.work)
        let writers = WritingSessions()
        _ = writers.show(try MarkdownDraft(contentsOf: url), owner: reader)
        let editing = groups()
        XCTAssertFalse(editing.joined().contains(comment))
        XCTAssertEqual(editing.joined().filter { $0 == ask }.count, 1)
    }

    func testCommentGuidanceKeepsActionsVisibleAndCollapsesWhenDone() throws {
        let (window, _, _) = try fixture()
        defer { window.close() }
        let split = try XCTUnwrap(window.window?.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        let bar = session.guidance
        func buttons(_ node: NSView) -> [NSButton] {
            node.subviews.flatMap { view in
                if let button = view as? NSButton { return [button] }
                return buttons(view)
            }
        }
        let title = reviewString("Prepare Review…")
        for width: CGFloat in [670, 1380] {
            window.window?.setContentSize(NSSize(width: width, height: 600))
            bar.update(.question, action: title)
            split.view.layoutSubtreeIfNeeded()
            let visible = buttons(bar).filter { !$0.isHiddenOrHasHiddenAncestor }
            let next = try XCTUnwrap(visible.first { $0.accessibilityLabel() == title })
            let done = try XCTUnwrap(visible.first { $0.title == sidebarString("Done") })
            let nextFrame = next.convert(next.bounds, to: bar)
            let doneFrame = done.convert(done.bounds, to: bar)
            XCTAssertTrue(bar.bounds.contains(nextFrame))
            XCTAssertTrue(bar.bounds.contains(doneFrame))
            XCTAssertGreaterThanOrEqual(nextFrame.height, ReaderChrome.actionSize)
            if bar.userInterfaceLayoutDirection == .rightToLeft {
                XCTAssertLessThan(doneFrame.maxX, nextFrame.minX)
            } else {
                XCTAssertLessThan(nextFrame.maxX, doneFrame.minX)
            }
            bar.update(nil)
            split.view.layoutSubtreeIfNeeded()
            XCTAssertTrue(bar.isHidden)
            XCTAssertEqual(bar.bounds.height, 0)
        }
    }

    func testOptionalAutomaticCommentsOpenNotesAndStoppingRestoresFiles() throws {
        let (window, sidebar, _) = try fixture()
        defer { window.close() }
        XCTAssertFalse(try select(window).autoCompose)
        let list = window.makeCommentMenu()
        let ask = try XCTUnwrap(list.item(withTitle: ReviewIntent.question.modeTitle))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(ask.action), to: ask.target, from: ask))
        XCTAssertTrue(sidebar.isShowingNotes)
        XCTAssertEqual(window.activeCommentIntent, .question)
        XCTAssertTrue(try select(window).autoCompose)
        let review = NSMenu()
        window.populateReviewMenu(review)
        let modes = try XCTUnwrap(review.item(withTitle: guidanceString("Commenting Mode"))?.submenu)
        XCTAssertEqual(modes.item(withTitle: ReviewIntent.question.modeTitle)?.state, .on)
        let stop = try XCTUnwrap(modes.item(withTitle: guidanceString("Off")))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(stop.action), to: stop.target, from: stop))
        XCTAssertNil(window.activeCommentIntent)
        XCTAssertFalse(sidebar.isShowingNotes)
        XCTAssertFalse(try select(window).autoCompose)
    }

    func testManualSidebarChangeSurvivesNavigationAndDone() throws {
        let (window, sidebar, url) = try fixture()
        defer { window.close() }
        let other = try ReaderWindow(url: url)
        defer { other.close() }
        sidebar.showNotes()
        window.chooseCommentMode(.preserve)
        let split = try XCTUnwrap(window.window?.contentViewController as? NSSplitViewController)
        let inspector = try XCTUnwrap(split.splitViewItems.last?.viewController as? ContentsSidebar)
        let tabs = try XCTUnwrap(inspector.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        tabs.selectedSegment = 0
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(tabs.action), to: tabs.target, from: tabs))
        let next = url.deletingLastPathComponent().appendingPathComponent("Second.md")
        try Data("Read this again".utf8).write(to: next)
        window.navigate(to: next)
        XCTAssertEqual(window.documentURL, next)
        XCTAssertTrue(try select(window).autoCompose)
        XCTAssertFalse(try select(other).autoCompose)
        XCTAssertFalse(sidebar.isShowingNotes)
        window.chooseCommentMode(nil)
        XCTAssertFalse(sidebar.isShowingNotes)
        XCTAssertNil(sidebar.guidedIntent)
    }

    func testWaitingBlocksAnotherRequestAndReturnsToPreviousIntent() throws {
        let (window, sidebar, url) = try fixture()
        defer { window.close() }
        window.chooseCommentMode(.question)
        let channel = try ReviewChannel(documentURL: url)
        window.receiveReviewRequest(try XCTUnwrap(ReviewBridge.open(channel.url)))
        let duplicate = try ReviewChannel(documentURL: url)
        window.receiveReviewRequest(try XCTUnwrap(ReviewBridge.open(duplicate.url)))
        XCTAssertThrowsError(try duplicate.receive())
        XCTAssertEqual(window.activeCommentIntent, .change)
        XCTAssertTrue(sidebar.isShowingNotes)
        let menu = NSMenu()
        window.populateReviewMenu(menu)
        XCTAssertNotNil(menu.item(withTitle: sidebarString("Preview feedback…")))
        XCTAssertNil(menu.item(withTitle: reviewString("Check Changes…")))
        sidebar.actions.onCancel?()
        XCTAssertThrowsError(try channel.receive())
        XCTAssertEqual(window.activeCommentIntent, .question)
        window.chooseCommentMode(nil)
        XCTAssertFalse(sidebar.isShowingNotes)
    }

    func testStaleSelectionActionCannotAnnotateAnotherPassageOrFile() throws {
        let (window, sidebar, url) = try fixture()
        defer { window.close() }
        let stale = try select(window)
        window.reader.textView.setSelectedRange(NSRange(location: 0, length: 2))
        try XCTUnwrap(stale.comment)()
        XCTAssertTrue(try ReviewStore(document: url).load().isEmpty)
        let fromFirst = try select(window)
        let other = url.deletingLastPathComponent().appendingPathComponent("Second.md")
        try Data("# Guide\n\nRead **this** first.".utf8).write(to: other)
        window.navigate(to: other)
        let fromSecond = try select(window)
        try XCTUnwrap(fromFirst.comment)()
        XCTAssertTrue(try ReviewStore(document: other).load().isEmpty)
        XCTAssertFalse(sidebar.isShowingNotes)
        XCTAssertFalse(window.review?.isComposing == true)
        try XCTUnwrap(fromSecond.comment)()
        XCTAssertTrue(window.review?.isComposing == true)
        window.review?.dismissComposer()
        XCTAssertTrue(try ReviewStore(document: other).load().isEmpty)
    }

    func testActionFromReusedPaneCannotMarkADifferentRevision() throws {
        let (window, _, url) = try fixture()
        defer { window.close() }
        let previous = ReaderView()
        let raw = "Keep this wording."
        try previous.showComparedSnapshot(raw, at: url, against: "New", otherURL: url, isCurrent: false, raw: false)
        let review = ReviewController(reader: window.reader, window: try XCTUnwrap(window.window))
        review.load()
        review.openDocument(at: url)
        review.isComparisonActive = true
        review.comparisonContexts = [.init(reader: previous, raw: raw, side: "previous", commit: "a")]
        previous.textView.setSelectedRange(NSRange(location: 0, length: 4))
        let action = try XCTUnwrap(previous.selectionActions?())
        review.comparisonContexts = [.init(reader: previous, raw: raw, side: "previous", commit: "b")]
        try XCTUnwrap(action.comment)()
        XCTAssertTrue(try ReviewStore(document: url).load().isEmpty)
    }
}
