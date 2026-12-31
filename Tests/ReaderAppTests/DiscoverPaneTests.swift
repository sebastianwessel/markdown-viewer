import AppKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class DiscoverPaneTests: XCTestCase {
    func testHeadingWinsOverLongMetadataAndRestoresOnResize() async throws {
        let heading = "Evening shift handover"
        let metadata = "Approved · Evening operations and customer support"
        let source = RelatedPassage(
            url: URL(fileURLWithPath: "/Support.md"), bytes: Data(), range: NSRange(location: 0, length: 0),
            quote: "Call the supervisor.", heading: heading, metadata: metadata, reason: .linked, score: 0)
        let cell = DiscoverPassageCell(DiscoverExcerpt(source, path: "Support.md"), check: NSButton()) {}
        let title = try XCTUnwrap(cell.textField)
        let badge = try XCTUnwrap(cell.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == metadata })
        let roomy = title.intrinsicContentSize.width + badge.intrinsicContentSize.width + 150
        let compact = roomy - badge.intrinsicContentSize.width / 2
        for width in [roomy, compact, roomy] {
            cell.frame.size = NSSize(width: width, height: 130)
            cell.layoutSubtreeIfNeeded()
            XCTAssertGreaterThanOrEqual(title.frame.width, title.intrinsicContentSize.width)
            XCTAssertFalse(title.frame.intersects(badge.frame))
            XCTAssertTrue(title.toolTip?.contains(metadata) == true)
            XCTAssertFalse(badge.isHidden)
            XCTAssertEqual(badge.stringValue, width == roomy ? metadata : "Approved")
        }
    }

    private func reader(_ path: String) throws -> ReaderWindow {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a macOS desktop")
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
        let owner = try ReaderWindow(root: root, document: root.appendingPathComponent(path))
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1306, height: 880))
        owner.showWindow(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return owner
    }

    private func inspect(_ phrase: String, in owner: ReaderWindow) async throws -> RelatedPassageList {
        let view = owner.reader.textView
        let range = (view.string as NSString).range(of: phrase)
        XCTAssertNotEqual(range.location, NSNotFound)
        view.setSelectedRange(range)
        owner.reader.revealRange(range)
        XCTAssertTrue(owner.window?.makeFirstResponder(view) == true)
        owner.reader.finishSelection()
        let bar = try XCTUnwrap(owner.reader.selectionToolbar)
        let button = try XCTUnwrap(bar.buttons.first)
        XCTAssertEqual(button.title, passageString("related"))
        try toggleExplore(owner)
        let list = try XCTUnwrap(owner.relatedPassages.list)
        for _ in 0..<600 where list.rows.isEmpty || list.preparingChat { try await Task.sleep(for: .milliseconds(10)) }
        let anchor = try XCTUnwrap(owner.captureExploreAnchor())
        XCTAssertEqual(list.rows.first?.range, anchor.contextRange)
        XCTAssertEqual(list.rows.first?.quote, (anchor.source as NSString).substring(with: anchor.contextRange))
        XCTAssertTrue(list.view.window === owner.window)
        XCTAssertEqual(owner.reader.selectedPassageRange, range)
        return list
    }

    private func revealSources(_ list: RelatedPassageList) throws {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let disclosure = try XCTUnwrap(
            descendants(list.view).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "ExploreSources" })
        if !disclosure.isHiddenOrHasHiddenAncestor {
            XCTAssertTrue(disclosure.title.contains(passageString("sources")))
            disclosure.performClick(nil)
        }
        list.view.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
        XCTAssertFalse(table.isHiddenOrHasHiddenAncestor)
    }

    #if !APP_STORE
        func testAtlasRuleMapKeepsTheSameSourceWhenChangingAppearance() async throws {
            let owner = try reader("operations/rollback.md")
            defer { owner.close() }
            try prepareExploreProvider(owner)
            let list = try await inspect("five consecutive complete minutes above 2%", in: owner)
            for _ in 0..<300 where list.explainTitle == nil { try await Task.sleep(for: .milliseconds(10)) }
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let toggle = try XCTUnwrap(
                descendants(list.view).compactMap { $0 as? NSButton }.first {
                    $0.identifier?.rawValue == "RelatedPassageMapToggle"
                })
            try revealSources(list)
            XCTAssertFalse(toggle.isHiddenOrHasHiddenAncestor)
            let before = list.bookmark()
            let window = try XCTUnwrap(owner.window)
            let originalSize = window.frame.size
            toggle.performClick(nil)
            for (appearance, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
                window.appearance = NSAppearance(named: appearance)
                window.contentView?.layoutSubtreeIfNeeded()
                XCTAssertEqual(window.frame.size, originalSize)
                XCTAssertTrue(list.bookmark().map)
                XCTAssertEqual(list.bookmark().row, before.row)
                XCTAssertEqual(list.bookmark().included, before.included)
                guard let path = ProcessInfo.processInfo.environment["MD_EXPLORE_CAPTURE"] else { continue }
                try await Task.sleep(for: .milliseconds(220))
                let view = try XCTUnwrap(window.contentView)
                let rect = list.view.convert(list.view.bounds, to: view)
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
                view.cacheDisplay(in: rect, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("rule-map-" + name + ".png"))
            }
        }

        func testAtlasOffersSettingsWithNoManualSearchOrSelection() async throws {
            let owner = try reader("product/clarity.md")
            defer {
                owner.close()
                XCTAssertTrue(owner.reader.textView.string.isEmpty, "A closed Explore window must release its document")
            }
            try prepareExploreProvider(owner)
            let list = try await inspect("timeout to 30", in: owner)
            for _ in 0..<300 where list.explainTitle == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(list.rows.first?.quote, "Set the request timeout to 30.")
            XCTAssertEqual(owner.relatedPassages.chat?.assistant.project?.highlight, "timeout to 30")
            let checked = list.selected.map { list.rows[$0] }
            XCTAssertTrue(checked.contains { $0.url.lastPathComponent == "settings.md" })
            XCTAssertEqual(checked.map(\.quote), ["The request timeout is measured in seconds."])
            owner.enterExploreMode(nil)
            XCTAssertTrue(owner.relatedPassages.list === list)
            XCTAssertNotNil(list.explainTitle)
            XCTAssertNil(owner.window?.attachedSheet)
            let window = try XCTUnwrap(owner.window)
            try await captureExploreWindow(window, named: "atlas-quick")
            try revealSources(list)
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let toggle = try XCTUnwrap(
                descendants(list.view).compactMap { $0 as? NSButton }.first {
                    $0.identifier?.rawValue == "RelatedPassageMapToggle"
                })
            let before = list.bookmark()
            XCTAssertEqual(before.row, 1)
            toggle.performClick(nil)
            XCTAssertTrue(
                descendants(list.view).compactMap { $0 as? NSTextView }.contains {
                    !$0.isHiddenOrHasHiddenAncestor && $0.string == "The request timeout is measured in seconds."
                })
            window.appearance = NSAppearance(named: .aqua)
            try await captureExploreWindow(window, named: "atlas-map")
            XCTAssertTrue(list.bookmark().map)
            toggle.performClick(nil)
            XCTAssertEqual(list.bookmark().included, before.included)
            XCTAssertEqual(list.bookmark().row, before.row)
            try await captureExploreWindow(window, named: "atlas-list")
        }
    #endif

    func testDiscoverJumpsToTheDefinitionAndBack() async throws {
        let owner = try reader("product/clarity.md")
        defer { owner.close() }
        let phrase = "Set the request timeout to 30."
        let list = try await inspect(phrase, in: owner)
        let first = try XCTUnwrap(list.rows.dropFirst().first)
        XCTAssertEqual(first.url.lastPathComponent, "settings.md")
        XCTAssertEqual(first.quote, "The request timeout is measured in seconds.")
        XCTAssertNil(owner.activeAssistant)
        try revealSources(list)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        list.view.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
        let link = try XCTUnwrap(
            cell.subviews.compactMap { $0 as? NSButton }.first {
                $0.identifier?.rawValue == "DiscoverOpenSource"
            })
        XCTAssertTrue(link.title.contains("product/settings.md"))
        XCTAssertTrue(cell.bounds.contains(link.convert(link.bounds, to: cell)))
        XCTAssertTrue(
            cell.hitTest(cell.convert(NSPoint(x: link.frame.midX, y: link.frame.midY), to: cell.superview)) === link)
        link.performClick(nil)
        for _ in 0..<600 where owner.documentURL != first.url { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(owner.documentURL, first.url)
        XCTAssertTrue(owner.relatedPassages.isPinned)
        let view = owner.reader.textView
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), first.quote)
        owner.goBack(nil)
        XCTAssertEqual(owner.documentURL?.lastPathComponent, "clarity.md")
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), phrase)
    }

    func testDetailRestoresInspectorAndLeavesDraftAlone() async throws {
        let owner = try reader("operations/rollback.md")
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let inspector = split.splitViewItems[2]
        let sidebar = try XCTUnwrap(inspector.viewController as? ContentsSidebar)
        let phrase = "five consecutive complete minutes above 2%"
        inspector.isCollapsed = true
        let list = try await inspect(phrase, in: owner)
        XCTAssertTrue(sidebar.showsDiscovery)
        XCTAssertFalse(inspector.isCollapsed)
        XCTAssertEqual(list.view.bounds.width, inspector.viewController.view.bounds.width, accuracy: 1)
        list.dismiss?()
        XCTAssertTrue(inspector.isCollapsed)
        XCTAssertNil(owner.relatedPassages.list)
        owner.openAssistant(automatic: false)
        let chat = try XCTUnwrap(owner.activeAssistant)
        chat.panel.question.string = "Keep this draft"
        let second = try await inspect(phrase, in: owner)
        XCTAssertTrue(sidebar.showsDiscovery)
        sidebar.showNotes()
        XCTAssertTrue(sidebar.showsDiscovery)
        XCTAssertFalse(sidebar.discoveryVisible)
        XCTAssertTrue(sidebar.showsNotes)
        XCTAssertNotNil(second.open)
        sidebar.revealDiscovery()
        XCTAssertTrue(sidebar.discoveryVisible)
        XCTAssertTrue(owner.relatedPassages.list === second)
        XCTAssertEqual(chat.panel.question.string, "Keep this draft")
        chat.panel.question.string = ""
    }

    func testSuggestedChecksAreSilentAndCompactActionsRespectProviderAvailability() throws {
        let owner = try reader("product/clarity.md")
        defer { owner.close() }
        let phrase = "Set the request timeout to 30."
        let view = owner.reader.textView
        let range = NSRange(try XCTUnwrap(view.string.range(of: phrase)), in: view.string)
        view.setSelectedRange(range)
        owner.reader.revealRange(range)
        let anchor = try XCTUnwrap(owner.captureExploreAnchor())
        let index = try RelatedPassageIndex.scan(
            root: try XCTUnwrap(anchor.root), document: anchor.document, source: anchor.source,
            focus: phrase, focusRange: anchor.range
        )
        let selection = index.selection(
            in: anchor.document, range: anchor.range, text: phrase, bytes: Data(anchor.source.utf8))
        let list = RelatedPassageList()
        list.configure(root: anchor.root, impact: false, canAttach: true, document: anchor.document)
        list.pin(anchor)
        list.canDiscuss = false
        let window = NSWindow(contentViewController: list)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 380, height: 480))
        list.display(index, selection: selection)
        XCTAssertEqual(list.rows.first?.metadata, "draft · Branch coordination")
        XCTAssertEqual(list.rows.dropFirst().first?.metadata, "approved · Search operations")
        list.view.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let table = try XCTUnwrap(descendants(list.view).compactMap { $0 as? SidebarTableView }.first)
        func checkbox() throws -> NSButton {
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
            return try XCTUnwrap(cell.subviews.compactMap { $0 as? NSButton }.first)
        }
        func visibleButton(_ name: String) -> NSButton? {
            descendants(list.view).compactMap { $0 as? NSButton }.first {
                !$0.isHiddenOrHasHiddenAncestor && ($0.title == name || $0.toolTip == name)
            }
        }
        var changes = 0
        var questions = 0
        var explanations = 0
        list.scopeChanged = { _ in changes += 1 }
        list.switchSurface = { if $0 { questions += 1 } }
        list.onExplain = { explanations += 1 }
        list.suggest([-1, 0, 1, list.rows.count])
        XCTAssertEqual(list.selected, [1])
        XCTAssertFalse(try checkbox().isHidden)
        XCTAssertNil(visibleButton(passageString("discussPassages")))
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        table.toggleSelection?()
        XCTAssertTrue(list.selected.isEmpty)
        table.toggleSelection?()
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(questions, 0)
        let bookmark = list.bookmark()
        list.suggest([])
        list.restore(bookmark)
        list.canDiscuss = true
        XCTAssertEqual(list.selected, [1])
        XCTAssertEqual(try checkbox().state, .on)
        XCTAssertFalse(try checkbox().isHidden)
        XCTAssertNotNil(visibleButton(passageString("discussPassages")))
        list.mount(NSView(), discussing: false)
        let title = "Explain with provider"
        list.explainTitle = title
        try XCTUnwrap(visibleButton(passageString("backToChat"))).performClick(nil)
        XCTAssertEqual(questions, 1)
        XCTAssertEqual(explanations, 0)
        try XCTUnwrap(visibleButton(title)).performClick(nil)
        XCTAssertEqual(explanations, 1)
        XCTAssertEqual(changes, 2)
        list.expanded = true
        XCTAssertNil(visibleButton(title))
        XCTAssertNil(visibleButton(assistantString("Ask a question")))
        list.expanded = false
        list.explainTitle = nil
        XCTAssertNotNil(visibleButton(passageString("backToChat")))
        list.canDiscuss = false
        XCTAssertFalse(try checkbox().isHidden)
        XCTAssertNil(visibleButton(passageString("backToChat")))
    }

    func testBackRefreshesPassagesWhenSupportingFileChanged() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("counter.md")
        let reference = root.appendingPathComponent("hours.md")
        let phrase = "Registration starts at 11."
        try Data((phrase + "\n\n[Hours](hours.md)").utf8).write(to: source)
        try Data("Registration starts at 11 AM.".utf8).write(to: reference)
        let owner = try ReaderWindow(root: root, document: source)
        defer { owner.close() }
        owner.window?.setContentSize(NSSize(width: 1200, height: 820))
        owner.showWindow(nil)
        let list = try await inspect(phrase, in: owner)
        let passage = try XCTUnwrap(list.rows.first { $0.url == reference })
        XCTAssertTrue(passage.quote.contains("11 AM"))
        list.open?(passage)
        for _ in 0..<600 where owner.documentURL != reference { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(owner.documentURL, reference)
        try Data("Registration starts at 11 PM.".utf8).write(to: reference)
        owner.goBack(nil)
        let restored = try XCTUnwrap(owner.relatedPassages.list)
        for _ in 0..<600 where restored.rows.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(restored.rows.contains { $0.quote.contains("11 PM") })
        XCTAssertFalse(restored.rows.contains { $0.quote.contains("11 AM") })
    }

    func testDiscoverRejectsAnExternallyRevisedPassage() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("newsletter.md")
        let reference = root.appendingPathComponent("policy.md")
        let phrase = "Club members can borrow three books."
        try Data((phrase + "\n\n[Rules](policy.md)").utf8).write(to: source)
        try Data("Club members can borrow four books.".utf8).write(to: reference)
        let owner = try ReaderWindow(root: root, document: source)
        defer { owner.close() }
        owner.window?.setContentSize(NSSize(width: 1200, height: 820))
        owner.showWindow(nil)
        let list = try await inspect(phrase, in: owner)
        let passage = try XCTUnwrap(list.rows.first { $0.url == reference })
        try Data("Club members can borrow three books.".utf8).write(to: reference)
        list.open?(passage)
        for _ in 0..<300 where !list.rows.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(list.rows.isEmpty)
        XCTAssertEqual(owner.documentURL, source)
    }
}
