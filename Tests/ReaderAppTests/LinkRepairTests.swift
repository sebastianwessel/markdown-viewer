import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class LinkRepairTests: XCTestCase {
    private func folder() throws -> URL {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func move(in root: URL, path: String, name: String) throws -> LinkRepair {
        let file = try WorkspaceFile(root.appendingPathComponent(path), in: root)
        let destination = try XCTUnwrap(file.perform(renameTo: name))
        return try XCTUnwrap(LinkRepair.scan(root: root, original: file, destination: destination))
    }

    func testImpactAndFolderFindUseAdmittedPagesBeforeAMove() throws {
        let root = try folder()
        let target = root.appendingPathComponent("West Hall.md")
        try Data("# Plan d’entrée".utf8).write(to: target)
        let source = "# Accueil\n\n🗝 Passez par la [réception](West%20Hall.md#porte).\n"
        try Data(source.utf8).write(to: root.appendingPathComponent("Visite.md"))
        try Data("\u{60}[inline](West%20Hall.md)\u{60}".utf8).write(to: root.appendingPathComponent("Snippet.md"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("Alias.md"), withDestinationURL: target)
        let file = try WorkspaceFile(target, in: root)
        XCTAssertEqual(try LinkRepair.incoming(to: file, in: root).paths, ["Visite.md"])
        let inventory = try RelatedPassageInventory.scan(root: root)
        let result = try XCTUnwrap(FolderMatch.find("ReCePTion", in: inventory, root: root).first)
        XCTAssertEqual(result.passage.quote, "réception")
        let line = result.highlightedLine
        XCTAssertEqual(String(line.characters), result.context)
        let emphasis = try XCTUnwrap(line.runs.first { $0.inlinePresentationIntent == .stronglyEmphasized })
        XCTAssertEqual(String(line[emphasis.range].characters), result.passage.quote)
        XCTAssertEqual(result.passage.heading, "Accueil")
        XCTAssertEqual(result.passage.sourceLine, 3)
        XCTAssertEqual(result.passage.range, (source as NSString).range(of: "réception"))
        XCTAssertEqual(try FolderMatch.find("Plan d’entrée", in: inventory, root: root).map(\.path), ["West Hall.md"])
        XCTAssertTrue(try FolderMatch.find("Alias", in: inventory, root: root).isEmpty)
        XCTAssertTrue(result.passage.current)
        try Data("# Moved".utf8).write(to: result.passage.url)
        XCTAssertFalse(result.passage.current)
        XCTAssertEqual(
            WritingWindow.suggestedName(for: "# Events / 2028: **Opening**", fallback: "New"), "Events 2028 Opening.md")
        XCTAssertEqual(WritingWindow.suggestedName(for: "No heading", fallback: "New"), "New")
    }

    func testOnlyConcreteMarkdownDestinationsChange() throws {
        let root = try folder()
        try Data("# Map".utf8).write(to: root.appendingPathComponent("Maps 2028.md"))
        let chapter = root.appendingPathComponent("旅程")
        try FileManager.default.createDirectory(at: chapter, withIntermediateDirectories: false)
        let source = #"""
            ---
            description: "[Draft](../Maps%202028.md)"
            ---
            # Le fjord
            🚢 [Aller](../Maps%202028.md#fjord "Complet") et [retour](<../Maps 2028.md>)
            `[Code](../Maps%202028.md)` ![Image](../Maps%202028.md)
            \[escaped](../Maps%202028.md) [[Maps 2028]]
            [Other](Maps%202028.md) [Web](https://example.org/Maps%202028.md)
            [Overstep](../../Maps%202028.md)
            [Ambiguous](x/../../Maps%202028.md)
            ```md
            [Fake](../Maps%202028.md)
            ```
            [Reise][fjord]

            [fjord]: ../Maps%202028.md#harbour
            [unused]: ../Maps%202028.md
            """#
        let url = chapter.appendingPathComponent("plan.md")
        try Data(source.utf8).write(to: url)
        try Data(source.utf8).write(to: chapter.appendingPathComponent(".hidden.md"))
        try FileManager.default.createSymbolicLink(
            at: chapter.appendingPathComponent("copy.md"), withDestinationURL: url)
        let plan = try move(in: root, path: "Maps 2028.md", name: "Å #9 (sea)")
        XCTAssertEqual(plan.files.count, 1)
        let file = try XCTUnwrap(plan.files.first)
        XCTAssertEqual(file.document.file, url)
        XCTAssertEqual(file.changes.map(\.line), [5, 5, 16])
        // A filesystem can return decomposed Unicode. Assert the decoded path and the
        // encoded Markdown delimiters separately rather than assuming byte normalization.
        XCTAssertEqual(
            file.changes.compactMap { $0.after.removingPercentEncoding },
            ["../Å #9 (sea).md#fjord", "../Å #9 (sea).md", "../Å #9 (sea).md#harbour"])
        XCTAssertTrue(file.changes.allSatisfy { $0.after.contains("%20%239%20%28sea%29.md") })
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), source)
    }

    func testRejectsStaleBatchAndOnlyRestoresDecisionsAgainstMatchingSources() throws {
        let root = try folder()
        let moved = root.appendingPathComponent("Timeline.md")
        let first = root.appendingPathComponent("A.md")
        let second = root.appendingPathComponent("B.md")
        try Data("Dates".utf8).write(to: moved)
        let source = "[Forecast](Timeline.md) [More](Timeline.md#next)"
        for url in [first, second] { try Data(source.utf8).write(to: url) }
        let plan = try move(in: root, path: "Timeline.md", name: "Conference")
        let writing = WritingSessions()
        let review = plan.review(writing: writing)
        XCTAssertEqual(review.files.count, 2)
        XCTAssertEqual(review.selected.count, 4)
        review.selected.remove(0)
        try Data(("📣 " + source).utf8).write(to: second)
        XCTAssertThrowsError(try plan.prepare(selected: review.selected))
        let refresh = try XCTUnwrap(LinkRepair.scan(root: root, original: plan.original, destination: plan.destination))
        let updated = refresh.review(writing: writing, previous: plan, selection: review.selected)
        XCTAssertEqual(updated.selected, [1])
        XCTAssertEqual(updated.unmatchedNotice, repairString("stale"))
        let preview = try refresh.prepare(selected: updated.selected)
        XCTAssertEqual(preview.count, 1)
        XCTAssertEqual(preview.first?.1.replacement, "Conference.md#next")
        try Data("Another timeline".utf8).write(to: moved)
        XCTAssertThrowsError(try refresh.prepare(selected: updated.selected))
        XCTAssertNil(try LinkRepair.scan(root: root, original: plan.original, destination: plan.destination))
    }

    #if !APP_STORE
        func testGitExclusionsApplyToBothDiscoveryAndApproval() throws {
            let root = try folder()
            _ = try GitInspection().run(["init", "--quiet", "--template="], in: root)
            let ignore = root.appendingPathComponent(".gitignore")
            try Data("private.md\n".utf8).write(to: ignore)
            try Data("# Film".utf8).write(to: root.appendingPathComponent("film.md"))
            for path in ["private.md", "showing.md"] {
                try Data("[Écran](film.md)".utf8).write(to: root.appendingPathComponent(path))
            }
            try Data("[Preview](film.md)\r\nNext line\n".utf8).write(to: root.appendingPathComponent("mixed.md"))
            let plan = try move(in: root, path: "film.md", name: "Première.md")
            XCTAssertEqual(plan.files.map { $0.document.file.lastPathComponent }, ["showing.md"])
            XCTAssertTrue(plan.partial)
            let selection = Set(plan.files.flatMap(\.changes).map(\.id))
            XCTAssertEqual(try plan.prepare(selected: selection).count, 1)
            try Data("private.md\nshowing.md\n".utf8).write(to: ignore)
            XCTAssertThrowsError(try plan.prepare(selected: selection))
        }
    #endif

    func testAtlasRenameOnlyUsesExplicitIncomingLinksAndDetectsReplacedTarget() throws {
        let root = try folder().appendingPathComponent("copy")
        let atlas = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
        try FileManager.default.copyItem(at: atlas, to: root)
        let plan = try move(in: root, path: "operations/rollback.md", name: "recovery.md")
        XCTAssertTrue(plan.files.contains { $0.document.file.lastPathComponent == "rollout.md" })
        XCTAssertTrue(plan.files.contains { $0.document.file.lastPathComponent == "README.md" })
        XCTAssertTrue(
            plan.files.flatMap(\.changes).allSatisfy {
                $0.before.contains("rollback.md")
                    && $0.after == $0.before.replacingOccurrences(of: "rollback.md", with: "recovery.md")
            })
        try Data("Replacement".utf8).write(to: plan.destination, options: .atomic)
        XCTAssertThrowsError(try plan.prepare(selected: Set(plan.files.flatMap(\.changes).map(\.id))))
    }

    func testRevalidatesCaseOnlyMoveAndMissingOldPathAfterPreparation() throws {
        for name in ["directions.md", "Index.md"] {
            let root = try folder()
            let old = root.appendingPathComponent("Directions.md")
            try Data("# Trail".utf8).write(to: old)
            try Data("[Trail](Directions.md)".utf8).write(to: root.appendingPathComponent("Cabin.md"))
            let plan = try move(in: root, path: "Directions.md", name: name)
            let writing = WritingSessions()
            let prepared = try plan.prepare(selected: plan.review(writing: writing).selected)
            let reader = try ReaderWindow(root: root, document: plan.destination)
            defer { reader.close() }
            reader.onOpenSourceTab = { _ in
                XCTFail("Opened an editor after the move changed")
                return nil
            }
            if name == "directions.md" {
                _ = try WorkspaceFile(plan.destination, in: root).perform(renameTo: old.lastPathComponent)
            } else {
                try FileManager.default.createSymbolicLink(
                    at: old, withDestinationURL: root.appendingPathComponent("gone.md"))
            }
            XCTAssertFalse(plan.moveIsCurrent)
            let result = plan.openDrafts(prepared, from: reader, writing: writing)
            XCTAssertTrue(result.needsReview)
            XCTAssertEqual(result.remaining.count, 1)
        }
    }

    func testEverySourceBusyExplainsHowToReturnInsteadOfOfferingDisabledDrafts() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires an AppKit desktop.")
        let root = try folder()
        try Data("# Dispatch".utf8).write(to: root.appendingPathComponent("Departures.md"))
        let page = root.appendingPathComponent("Packing.md")
        let bytes = Data("Check [today’s schedule](Departures.md).".utf8)
        try bytes.write(to: page)
        let plan = try move(in: root, path: "Departures.md", name: "Schedule.md")
        let reader = try ReaderWindow(root: root, document: plan.destination)
        defer { reader.close() }
        reader.showWindow(nil)
        let host = try XCTUnwrap(reader.window)
        let writing = WritingSessions()
        let actions = WorkspaceFileActions(writing: writing) { [reader] }
        reader.onOpenSourceTab = { _ in
            XCTFail("No drafts can open while every source is busy")
            return nil
        }
        try await writing.reserveFiles([page]) {
            let review = plan.review(writing: writing)
            XCTAssertTrue(review.selected.isEmpty)
            XCTAssertFalse(review.canConfirm)
            let reason = repairString("allBusy", page.lastPathComponent)
            XCTAssertEqual(review.unmatchedNotice, reason)
            let presented = expectation(forNotification: NSWindow.willBeginSheetNotification, object: host)
            let scan = Task {
                await actions.reviewIncomingLinks(
                    from: plan.original, to: plan.destination, in: root, reader: reader, writing: writing)
            }
            defer { scan.cancel() }
            await fulfillment(of: [presented], timeout: 15)
            let sheet = try XCTUnwrap(host.attachedSheet)
            @MainActor func labels(_ view: NSView) -> [String] {
                if let field = view as? NSTextField { return [field.stringValue] }
                if let button = view as? NSButton { return [button.title] }
                return view.subviews.flatMap { labels($0) }
            }
            let text = labels(try XCTUnwrap(sheet.contentView))
            XCTAssertTrue(text.contains(reason))
            XCTAssertTrue(text.contains(sidebarString("Done")))
            try await captureExploreWindow(sheet, named: "repair-all-busy")
            host.endSheet(sheet, returnCode: .alertFirstButtonReturn)
            await scan.value
        }
        XCTAssertTrue(plan.review(writing: writing).canConfirm)
        XCTAssertEqual(try Data(contentsOf: page), bytes)
    }

    func testBatchStopsBeforeBusyOrChangedSourceAndReportsPartialFailureOnVisibleSibling() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires an AppKit desktop.")
        let root = try folder()
        let old = root.appendingPathComponent("Hut.md")
        let first = root.appendingPathComponent("A.md")
        let second = root.appendingPathComponent("B.md")
        try Data("# Lodge".utf8).write(to: old)
        let bytes = Data("[Lodge](Hut.md)".utf8)
        for file in [first, second] { try bytes.write(to: file) }
        let plan = try move(in: root, path: old.lastPathComponent, name: "Lodge.md")
        let writing = WritingSessions()
        let prepared = try plan.prepare(selected: plan.review(writing: writing).selected)
        let reader = try ReaderWindow(root: root, document: plan.destination)
        var sibling: ReaderWindow?
        defer {
            reader.onOpenSourceTab = nil
            sibling?.close()
            reader.close()
        }
        reader.showWindow(nil)
        reader.onOpenSourceTab = { url in
            guard url == first, let tab = try? ReaderWindow(root: root, document: url) else { return nil }
            tab.writingSessions = writing
            tab.onEditMarkdown = { _, _, _ in }
            sibling = tab
            reader.window?.orderOut(nil)
            tab.showWindow(nil)
            return tab
        }
        try await writing.reserveFiles([second]) {
            let preview = plan.review(writing: writing)
            XCTAssertEqual(preview.selected.count, 1)
            XCTAssertEqual(preview.unmatchedNotice, repairString("busy", second.lastPathComponent))
            XCTAssertFalse(try XCTUnwrap(preview.files.first { $0.id == second }).available)
            let host = try XCTUnwrap(reader.window)
            preview.present(on: host) { _ in }
            try await captureExploreWindow(XCTUnwrap(host.attachedSheet), named: "repair-busy-file")
            preview.close()
            let result = plan.openDrafts(prepared, from: reader, writing: writing)
            XCTAssertEqual(result.busy, [second])
            XCTAssertTrue(result.needsReview)
            XCTAssertEqual(result.remaining, [first, second])
            XCTAssertNil(sibling)
        }
        try Data("Updated".utf8).write(to: second)
        XCTAssertTrue(plan.openDrafts(prepared, from: reader, writing: writing).needsReview)
        XCTAssertNil(sibling)
        try bytes.write(to: second)
        let result = plan.openDrafts(prepared, from: reader, writing: writing)
        XCTAssertEqual(result.remaining, [second])
        XCTAssertFalse(result.needsReview)
        XCTAssertTrue(result.host === sibling?.window)
        XCTAssertEqual(result.host?.isVisible, true)
        let editor = try XCTUnwrap(sibling?.writer)
        XCTAssertTrue(editor.hasChanges)
        XCTAssertEqual(try Data(contentsOf: first), bytes)
        editor.editor.undoManager?.undo()
    }

    func testLinksFixedElsewhereWhileReviewingDoNotOfferADeadEndRetry() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires an AppKit desktop.")
        let root = try folder()
        let old = root.appendingPathComponent("Ancien.md")
        let reference = root.appendingPathComponent("入口.md")
        try Data("# Accueil".utf8).write(to: old)
        try Data("[Accueil](Ancien.md)".utf8).write(to: reference)
        let file = try WorkspaceFile(old, in: root)
        let moved = try XCTUnwrap(file.perform(renameTo: "Accueil.md"))
        let reader = try ReaderWindow(root: root, document: moved)
        defer { reader.close() }
        reader.showWindow(nil)
        reader.onOpenSourceTab = { _ in
            XCTFail("No edit should be offered after the link has been repaired.")
            return nil
        }
        let host = try XCTUnwrap(reader.window)
        let writing = WritingSessions()
        let actions = WorkspaceFileActions(writing: writing) { [reader] }
        let scan = Task {
            await actions.reviewIncomingLinks(from: file, to: moved, in: root, reader: reader, writing: writing)
        }
        defer { scan.cancel() }
        for _ in 0..<200 where host.attachedSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
        let preview = try XCTUnwrap(host.attachedSheet)
        let corrected = Data("[Accueil](Accueil.md)".utf8)
        try corrected.write(to: reference)
        host.endSheet(preview, returnCode: .OK)
        for _ in 0..<200 where host.attachedSheet == nil || host.attachedSheet === preview {
            try await Task.sleep(for: .milliseconds(10))
        }
        let notice = try XCTUnwrap(host.attachedSheet)
        func buttonTitles(_ view: NSView) -> [String] {
            if let button = view as? NSButton { return [button.title] }
            return view.subviews.flatMap { buttonTitles($0) }
        }
        let buttons = buttonTitles(try XCTUnwrap(notice.contentView))
        XCTAssertTrue(buttons.contains(sidebarString("Done")))
        XCTAssertFalse(buttons.contains(pullRequestString("retry")))
        try await captureExploreWindow(notice, named: "repair-already-updated")
        host.endSheet(notice, returnCode: .cancel)
        await scan.value
        XCTAssertFalse(reader.activity.running)
        XCTAssertEqual(try Data(contentsOf: reference), corrected)
    }

    func testRenamingThenReviewingDraftingUndoingSavingAndCheckingAgain() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires an AppKit desktop.")
        let root = try folder()
        let old = root.appendingPathComponent("陶器.md")
        let name = "Kiln guide.md"
        let moved = root.appendingPathComponent(name)
        try Data("# Glaze".utf8).write(to: old)
        let previous = "📌 [Guide](陶器.md)\r\n\r\n[Safety](./陶器.md#glaze)\r\n"
        let revised = previous.replacingOccurrences(of: "陶器.md", with: "Kiln%20guide.md")
        for path in ["Studio.md", "Workshop.md"] {
            try Data(previous.utf8).write(to: root.appendingPathComponent(path))
        }
        let writing = WritingSessions()
        let reader = try ReaderWindow(root: root, document: old)
        var tabs = [ReaderWindow]()
        defer {
            reader.onOpenSourceTab = nil
            for tab in tabs { tab.close() }
            reader.close()
        }
        reader.showWindow(nil)
        reader.onOpenSourceTab = { url in
            guard let tab = try? ReaderWindow(root: root, document: url) else { return nil }
            tab.writingSessions = writing
            tab.onEditMarkdown = { _, _, _ in }
            tab.showWindow(nil)
            tabs.append(tab)
            return tab
        }
        let file = try WorkspaceFile(old, in: root)
        let actions = WorkspaceFileActions(writing: writing) { [reader] }
        try await actions.apply(file, renameTo: name)
        XCTAssertEqual(reader.documentURL, moved)
        let plan = try XCTUnwrap(LinkRepair.scan(root: root, original: file, destination: moved))
        let sheet = plan.review(writing: writing)
        XCTAssertEqual(sheet.anchors.count, 2)
        let host = try XCTUnwrap(reader.window)
        var cancelled = false
        sheet.present(on: host) { cancelled = !$0 }
        try await captureExploreWindow(XCTUnwrap(host.attachedSheet), named: "repair-incoming-links")
        sheet.close()
        for _ in 0..<100 where !cancelled || host.attachedSheet != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(cancelled)
        let edits = try plan.prepare(selected: sheet.selected)
        reader.openedProjectRoot = nil
        XCTAssertEqual(plan.openDrafts(edits, from: reader, writing: writing).remaining.count, 2)
        XCTAssertTrue(tabs.isEmpty)
        reader.openedProjectRoot = root
        let scan = Task {
            await actions.reviewIncomingLinks(from: file, to: moved, in: root, reader: reader, writing: writing)
        }
        defer { scan.cancel() }
        for _ in 0..<200 where host.attachedSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
        let preview = try XCTUnwrap(host.attachedSheet)
        XCTAssertFalse(reader.activity.running)
        XCTAssertTrue(tabs.isEmpty)
        host.endSheet(preview, returnCode: .OK)
        await scan.value
        XCTAssertFalse(reader.activity.running)
        XCTAssertEqual(tabs.count, 2)
        for tab in tabs {
            let writer = try XCTUnwrap(tab.writer)
            let url = try XCTUnwrap(tab.documentURL)
            XCTAssertTrue(writer.hasChanges)
            XCTAssertEqual(writer.editor.string, MarkdownDraft.normalized(revised))
            XCTAssertEqual(try Data(contentsOf: url), Data(previous.utf8))
            let undo = try XCTUnwrap(writer.editor.undoManager)
            undo.undo()
            XCTAssertFalse(writer.hasChanges)
            XCTAssertEqual(writer.editor.string, MarkdownDraft.normalized(previous))
            undo.redo()
            var saved: Bool?
            writer.save(asCopy: false) { saved = $0 }
            for _ in 0..<200 where saved == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(saved, true)
            XCTAssertEqual(try Data(contentsOf: url), Data(revised.utf8))
        }
        XCTAssertNil(try LinkRepair.scan(root: root, original: file, destination: moved))
    }
}
