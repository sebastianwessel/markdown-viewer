import AppKit
import Combine
import XCTest

@testable import ReaderApp

@MainActor
final class FolderFindTests: XCTestCase {
    private func settle(_ find: FolderFind) async {
        let finished = expectation(description: "Complete the current folder search or visit")
        let observation = find.$loading.first(where: { !$0 }).sink { _ in finished.fulfill() }
        defer { observation.cancel() }
        // A watchdog for a stuck test task. No latency assertion.
        await fulfillment(of: [finished], timeout: 15)
    }

    func testContinuingTheSearchKeepsEarlierResultsAndDoesNotApplyToANewTerm() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let pageCount = KnowledgeWindow.batchSize + 1
        for index in 0..<pageCount {
            let file = root.appendingPathComponent("Checklist \(index).md")
            try Data("Bring the register for shift \(index).".utf8).write(to: file)
        }
        let owner = try ReaderWindow(root: root)
        defer { owner.close() }
        let find = FolderFind(owner: owner, scope: try XCTUnwrap(owner.knowledgeScope), text: "register")
        find.search()
        await settle(find)
        let earlier = find.results.map(\.id)
        XCTAssertTrue(find.more)
        XCTAssertEqual(find.notice, .partial(earlier.count, more: true))
        let hit = try XCTUnwrap(find.results.first)
        let field = NSSearchField()
        find.search(next: true)
        XCTAssertFalse(find.canNavigate)
        XCTAssertFalse(find.more)
        find.cancel()
        find.move(1, in: field)
        find.visit(hit)
        find.search(next: true)
        XCTAssertNil(find.selection)
        XCTAssertFalse(find.loading)
        XCTAssertFalse(find.more)
        XCTAssertEqual(find.notice, .stopped)
        find.openSelection()
        await settle(find)
        XCTAssertTrue(find.canNavigate)
        XCTAssertTrue(find.more)
        find.search(next: true)
        await settle(find)
        XCTAssertEqual(Set(find.results.map(\.id)).count, pageCount)
        XCTAssertTrue(find.results.map(\.id).starts(with: earlier))
        XCTAssertFalse(find.more)
        XCTAssertNil(find.notice)
        find.text = "shift"
        find.text = "absent"
        await settle(find)
        XCTAssertTrue(find.results.isEmpty)
        XCTAssertTrue(find.more)
    }

    func testTypingReadsTheFolderOnceAndKeepsEarlierResultsUntilThen() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("Bring the register.\n\nLock the shed.".utf8).write(to: root.appendingPathComponent("Rota.md"))
        let owner = try ReaderWindow(root: root)
        defer { owner.close() }
        let find = FolderFind(owner: owner, scope: try XCTUnwrap(owner.knowledgeScope), text: "register")
        find.search()
        await settle(find)
        let earlier = find.results.map(\.id)
        XCTAssertEqual(earlier.count, 1)
        var updates = 0
        let observation = find.$results.dropFirst().sink { _ in updates += 1 }
        defer { observation.cancel() }
        // Long enough that only Return can end the pause.
        find.typingPause = .seconds(600)
        for query in ["s", "sh", "she", "shed"] { find.text = query }
        XCTAssertTrue(find.loading)
        XCTAssertFalse(find.canNavigate)
        XCTAssertEqual(find.results.map(\.id), earlier)
        find.openSelection()
        await settle(find)
        XCTAssertEqual(updates, 1)
        XCTAssertEqual(find.results.map(\.context), ["Lock the shed."])
        find.typingPause = .milliseconds(1)
        find.text = "register"
        await settle(find)
        XCTAssertEqual(find.results.map(\.id), earlier)
        find.text = ""
        XCTAssertTrue(find.results.isEmpty)
        XCTAssertFalse(find.loading)
    }

    func testOpeningFromWorkAndFindingAcrossSavedPages() async throws {
        _ = NSApplication.shared
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = temporary.appendingPathComponent("Harbor dispatch", isDirectory: true)
        let team = root.appendingPathComponent("North Pier", isDirectory: true)
        try FileManager.default.createDirectory(at: team, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let source = root.appendingPathComponent("Welcome.md")
        let reference = team.appendingPathComponent("Handover.md")
        let schedule = root.appendingPathComponent("Café timetable.md")
        try Data("# Welcome\n\nFind the café before the briefing.".utf8).write(to: source)
        try Data("# Schedule\n\nOpen from 8 to 10 on weekdays.".utf8).write(to: schedule)
        let detail = String(repeating: "Read the harbor schedule before each shift. ", count: 15)
        let note = """
            # Café checklist

            Meet the visitors at the café entrance.

            \(detail)On weekends the café closes at midday.

            ## Late arrivals

            Ask the café manager to meet the visitors.
            """
        try Data(note.utf8).write(to: reference)
        let owner = try ReaderWindow(root: root, document: source)
        let results = try ReaderWindow(root: root)
        let visit = try ReaderWindow(root: root, document: reference)
        defer {
            visit.close()
            results.close()
            owner.close()
        }
        let window = try XCTUnwrap(results.window)
        for reader in [owner, results, visit] {
            reader.inheritProjectAccess(from: owner)
            reader.window?.setFrameAutosaveName("")
            reader.window?.setContentSize(NSSize(width: 940, height: 610))
        }
        owner.showWindow(nil)
        owner.onFolderReviewTab = {
            results.showWindow(nil)
            return results
        }
        let body = owner.reader.textView
        let selection = (body.string as NSString).range(of: "café")
        body.setSelectedRange(selection)
        let command = #selector(ReaderWindow.findInFolder(_:))
        XCTAssertTrue(NSApp.sendAction(command, to: owner, from: nil))
        let find = try XCTUnwrap(results.folderFind)
        XCTAssertEqual(find.text, "café")
        await settle(find)
        window.contentView?.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let fields = descendants(try XCTUnwrap(window.contentView)).compactMap { $0 as? NSSearchField }
        let field = try XCTUnwrap(
            fields.first { $0.placeholderString == flowString("find") },
            fields.compactMap(\.placeholderString).joined(separator: ", "))
        XCTAssertEqual(field.accessibilityLabel(), flowString("saved", find.root.lastPathComponent))
        field.selectText(nil)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        func search(_ term: String) async throws {
            editor.selectAll(nil)
            editor.insertText(term, replacementRange: editor.selectedRange())
            await settle(find)
            XCTAssertEqual(find.text, term)
        }
        try await search("cafe")
        XCTAssertEqual(find.results.count, 6)
        let filename = try XCTUnwrap(find.results.first { $0.passage.url == schedule })
        XCTAssertTrue(filename.context.isEmpty)
        let path = filename.displayPath(for: find.query)
        XCTAssertEqual(String(path.characters), schedule.lastPathComponent)
        let match = try XCTUnwrap(path.range(of: "Café"))
        XCTAssertNotNil(path[match].backgroundColor)
        XCTAssertEqual(filename.passage.range.length, 0)
        XCTAssertEqual(find.results.filter(\.startsPage).map(\.passage.url), [schedule, reference, source])
        let preview = try XCTUnwrap(find.results.first { $0.passage.sourceLine == 5 })
        XCTAssertTrue(String(preview.highlightedLine.characters).hasSuffix("On weekends the café closes at midday."))
        XCTAssertFalse(String(preview.highlightedLine.characters).contains(detail))
        XCTAssertEqual(preview.passage.quote, "café")
        try await captureExploreWindow(window, named: "folder-find-results")
        window.setContentSize(NSSize(width: 520, height: 480))
        try await captureExploreWindow(window, named: "folder-find-compact")
        for _ in 0..<4 { editor.doCommand(by: #selector(NSResponder.moveDown(_:))) }
        editor.doCommand(by: #selector(NSResponder.moveUp(_:)))
        let line = try XCTUnwrap(find.results.first { $0.passage.sourceLine == 3 && $0.passage.url == reference })
        XCTAssertEqual(find.selection, line.id)
        find.search()
        await settle(find)
        XCTAssertEqual(find.selection, line.id)
        try await captureExploreWindow(window, named: "folder-find-selected")
        var opened = [URL]()
        results.onOpenSourceTab = { file in
            opened.append(file)
            guard file == reference else { return nil }
            visit.showWindow(nil)
            return visit
        }
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await settle(find)
        XCTAssertEqual(opened, [reference])
        let text = visit.reader.textView
        XCTAssertEqual((text.string as NSString).substring(with: text.selectedRange()), "café")
        window.makeKeyAndOrderFront(nil)
        XCTAssertEqual(find.text, "cafe")
        XCTAssertEqual(find.selection, line.id)
        try Data("# New directions\n\nMeet by the jetty.".utf8).write(to: reference)
        find.openSelection()
        await settle(find)
        XCTAssertEqual(opened, [reference], "A stale line must not open even when it is still selected.")
        XCTAssertEqual(find.notice, .changed)
        XCTAssertFalse(find.canNavigate)
        find.move(-1, in: field)
        find.visit(try XCTUnwrap(find.results.first))
        find.search(next: true)
        XCTAssertFalse(find.loading)
        XCTAssertEqual(find.selection, line.id)
        XCTAssertEqual(opened, [reference])
        try await captureExploreWindow(window, named: "folder-find-stale")
        find.openSelection()
        await settle(find)
        XCTAssertNil(find.selection)
        XCTAssertFalse(find.results.contains { $0.passage.url == reference })
        XCTAssertNil(find.notice)

        find.text = "ferry"
        await settle(find)
        XCTAssertTrue(find.results.isEmpty)
        try await captureExploreWindow(window, named: "folder-find-no-match")
        find.text = ""
        try await captureExploreWindow(window, named: "folder-find-empty")
        let long = root.appendingPathComponent("Archive.md")
        try Data(repeating: 32, count: RelatedPassageInventory.fileByteLimit + 1).write(to: long)
        find.text = "cafe"
        XCTAssertTrue(find.loading)
        find.cancel()
        XCTAssertFalse(find.loading)
        XCTAssertEqual(find.notice, .stopped)
        try await captureExploreWindow(window, named: "folder-find-stopped")
        find.openSelection()
        await settle(find)
        XCTAssertEqual(find.notice, .partial(3, more: false))
        XCTAssertEqual(find.results.count, 2)
        try await captureExploreWindow(window, named: "folder-find-partial")
    }
}
