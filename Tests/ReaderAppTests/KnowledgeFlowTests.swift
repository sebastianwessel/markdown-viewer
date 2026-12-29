import AppKit
import Combine
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class KnowledgeFlowTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<400 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("No current folder results")
    }

    func testClarityUsesOnlyAuthorizedRanges() throws {
        let root = try folder()
        let url = root.appendingPathComponent("guide.md")
        let instruction = "Set the request timeout to 30."
        let source = "# 雪\nThe request timeout is measured in hours.\n\n" + instruction
        let bytes = Data(source.utf8)
        try bytes.write(to: url)
        let project = try XCTUnwrap(
            AssistantProject(passages: [
                AssistantPassage(url: url, bytes: bytes, range: (source as NSString).range(of: instruction))
            ]))
        let report = AssistantClarity.scan(project.source, project: project)
        let issue = try XCTUnwrap(report.issues.first { $0.kind == .unit })
        XCTAssertNil(issue.replacement)
        let evidence = try XCTUnwrap(issue.evidence.first)
        XCTAssertEqual(project.resolve(evidence)?.1, (source as NSString).range(of: instruction))
        XCTAssertFalse(report.issues.flatMap(\.evidence).contains { $0.quote.contains("hours") })
    }
}

extension KnowledgeFlowTests {
    private func reader(_ root: URL, file: URL?, width: CGFloat = 1200) throws -> ReaderWindow {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
        _ = NSApplication.shared
        let owner = try ReaderWindow(root: root, document: file)
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: width, height: 760))
        owner.showWindow(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return owner
    }

    private func capture(_ owner: ReaderWindow, _ name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["KNOWLEDGE_CAPTURES"] else { return }
        let view = try XCTUnwrap(owner.window?.contentView)
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        func pane(in view: NSView) -> NSView? {
            if view is InspectorHost<FolderReviewPane> { return view }
            for child in view.subviews { if let match = pane(in: child) { return match } }
            return nil
        }
        if let panel = pane(in: view) {
            let frame = view.convert(panel.bounds, from: panel).integral
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: frame))
            view.cacheDisplay(in: frame, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: directory).appendingPathComponent(name + "-panel.png"))
        }
    }

    func testFolderFindPinsNestedScopeAndSelectsHiddenLinkDestinationWithoutEditing() async throws {
        let project = try folder()
        let root = project.appendingPathComponent("Department", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let file = root.appendingPathComponent("Checklist.md")
        let source = "# 🚲 Dispatch\n\n[Open](handover.md) for handover."
        try Data(source.utf8).write(to: file)
        try Data("handover".utf8).write(to: project.appendingPathComponent("Outside.md"))
        let parent = try reader(project, file: nil)
        let results = try reader(root, file: nil)
        let target = try reader(root, file: file)
        defer {
            target.close()
            results.close()
            parent.close()
        }
        results.inheritProjectAccess(from: parent)
        target.inheritProjectAccess(from: parent)
        let scope = try XCTUnwrap(results.knowledgeScope)
        XCTAssertNotEqual(scope.grant, scope.project)
        XCTAssertEqual(scope.grant, ProjectFolderIdentity(root))
        let search = FolderFind(owner: results, scope: scope, text: "handover")
        search.search()
        try await wait { !search.loading }
        XCTAssertEqual(search.results.map(\.passage.url), [file])
        let item = try XCTUnwrap(search.results.first)
        results.onOpenSourceTab = { $0 == file ? target : nil }
        search.visit(item)
        try await wait { !search.loading }
        XCTAssertNil(search.notice)
        XCTAssertNil(target.writer)
        XCTAssertFalse(target.reader.textView.isEditable)
        XCTAssertEqual(target.reader.textView.string, source)
        XCTAssertEqual(target.reader.textView.selectedRange(), (source as NSString).range(of: "handover"))
        XCTAssertEqual(try Data(contentsOf: file), Data(source.utf8))
        try FileManager.default.moveItem(at: root, to: project.appendingPathComponent("Old"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        XCTAssertFalse(search.current)
    }

    func testEmptyFolderCanStartWithoutInventingASelectionAndRevocationDiscardsIt() async throws {
        let root = try folder()
        let owner = try reader(root, file: nil)
        defer { owner.close() }
        let menu = NSMenu()
        owner.populateReviewMenu(menu)
        let item = try XCTUnwrap(menu.items.first { $0.action == #selector(ReaderWindow.checkFolder(_:)) })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        let review = try XCTUnwrap(owner.relatedPassages.folder)
        try await wait { review.snapshot != nil }
        XCTAssertEqual(review.snapshot?.coverage.checked, 0)
        XCTAssertTrue(owner.exploreActive)
        XCTAssertNil(owner.documentURL)
        XCTAssertNil(owner.relatedPassages.chat)
        owner.openedProjectRoot = nil
        XCTAssertNil(owner.relatedPassages.folder)
        XCTAssertFalse(owner.exploreActive)
        owner.checkFolder(nil)
        XCTAssertNil(owner.relatedPassages.folder)
    }

    func testSharedSessionReusesOnlyCurrentDocumentsAndRejectsChangedGrants() async throws {
        let root = try folder()
        let current = root.appendingPathComponent("current.md")
        let detail = root.appendingPathComponent("detail.md")
        let source = "[Temperatur](detail.md)"
        try Data(source.utf8).write(to: current)
        try Data("Thermostat auf 16 °C einstellen.".utf8).write(to: detail)
        let identity = try XCTUnwrap(ProjectFolderIdentity(root))
        let session = KnowledgeSession()
        async let a = session.reconcile(root, authorizedBy: identity)
        async let b = session.reconcile(root, authorizedBy: identity)
        let (one, two) = try await (a, b)
        XCTAssertEqual(one.generation, two.generation)
        let seed = await session.preparedPages(in: root)
        XCTAssertNotNil(seed)
        let context = AssistantRelatedContext(document: current, source: source, root: root, included: [current])
        let first = try RelatedPassageIndex.scan(
            root: root, document: current, source: source, focus: "", previous: seed)
        XCTAssertTrue(try first.stillAdmitted(for: context, range: nil))
        let words = try XCTUnwrap(seed?.pages[current]?.lines.first?.prepared)
        XCTAssertTrue(first.library.pages[current]?.lines.first?.prepared === words)
        let draft = try RelatedPassageIndex.scan(
            root: root, document: current, source: "Keine Links.", focus: "", previous: seed)
        XCTAssertFalse(draft.library.pages[current]?.lines.first?.prepared === words)
        XCTAssertEqual(seed?.pages[current]?.bytes, Data(source.utf8))
        try Data("Thermostat auf 19 °C einstellen.".utf8).write(to: detail)
        XCTAssertFalse(try first.stillAdmitted(for: context, range: nil))
        let next = try await session.reconcile(root, authorizedBy: identity)
        XCTAssertNotEqual(one.generation, next.generation)
        let revised = try RelatedPassageIndex.scan(
            root: root, document: current, source: source, focus: "", previous: seed)
        XCTAssertFalse(revised.matches.contains { $0.quote.contains("16") })
        let other = try folder()
        let denied = await session.preparedPages(in: other)
        XCTAssertNil(denied)
        do {
            _ = try await session.reconcile(other, authorizedBy: identity)
            XCTFail("Reused an unrelated grant")
        } catch { XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoPermission) }
    }

    func testReplacedFolderRequiresNewGrant() async throws {
        let root = try folder()
        let moved = try folder().appendingPathComponent("moved")
        let owner = try reader(root, file: nil)
        defer { owner.close() }
        owner.checkFolder(nil)
        let model = try XCTUnwrap(owner.relatedPassages.folder)
        try await wait { model.snapshot != nil }
        try FileManager.default.moveItem(at: root, to: moved)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try Data("- [ ] Another project".utf8).write(to: root.appendingPathComponent("new.md"))
        model.refresh()
        XCTAssertNil(owner.knowledgeRoot)
        XCTAssertNil(owner.relatedDocumentRoot)
        XCTAssertFalse(owner.allowsProjectSuggestions)
        XCTAssertNil(model.snapshot)
        XCTAssertFalse(owner.relatedPassages.hasWorkspace)
        let next = try reader(root, file: root.appendingPathComponent("new.md"))
        defer { next.close() }
        next.inheritProjectAccess(from: owner)
        XCTAssertNil(next.openedProjectRoot)
        owner.openedProjectRoot = root
        next.inheritProjectAccess(from: owner)
        XCTAssertTrue(next.knowledgeSession === owner.knowledgeSession)
        owner.checkFolder(nil)
        try await wait { owner.relatedPassages.folder?.snapshot?.coverage.checked == 1 }
        XCTAssertFalse(owner.relatedPassages.folder === model)
    }

    func testBackResumesCompactFolderReview() async throws {
        let root = try folder()
        let file = root.appendingPathComponent("guide.md")
        try Data("# Oficina\n\n- [ ] Revisar el calendario".utf8).write(to: file)
        let owner = try reader(root, file: nil, width: 520)
        let target = try reader(root, file: file, width: 520)
        defer {
            target.close()
            owner.close()
        }
        owner.onOpenSourceTab = { [weak owner] _ in
            owner?.window?.addTabbedWindow(target.window!, ordered: .above)
            target.showWindow(nil)
            return target
        }
        owner.checkFolder(nil)
        let model = try XCTUnwrap(owner.relatedPassages.folder)
        try await wait { model.snapshot != nil }
        let issue = try XCTUnwrap(model.issues.first)
        model.selection = issue.id
        model.visit(issue, passage: issue.source, explore: false)
        try await wait { target.reader.selectedPassageRange != nil }
        owner.leaveExploreMode()
        target.goBack(nil)
        try await wait { owner.exploreActive }
        XCTAssertEqual(model.selection, issue.id)
        XCTAssertTrue(owner.relatedPassages.folder === model)
    }

    func testStoppingFolderAndSourceChecksKeepsThePriorResultsAndAllowsLocalRetry() async throws {
        let root = try folder()
        let file = root.appendingPathComponent("guide.md")
        try Data("[Policy](missing.md)".utf8).write(to: file)
        let owner = try reader(root, file: file)
        defer { owner.close() }
        owner.checkFolder(nil)
        let review = try XCTUnwrap(owner.relatedPassages.folder)
        try await wait { review.snapshot != nil }
        review.filter = .links
        let issue = try XCTUnwrap(review.issues.first)
        let generation = review.snapshot?.generation
        review.selection = issue.id
        owner.onOpenSourceTab = { _ in
            XCTFail("Cancelled checks cannot open a new tab")
            return nil
        }
        review.visit(issue, passage: issue.source, explore: false)
        XCTAssertTrue(review.checkingPassage)
        review.stop()
        review.refresh()
        XCTAssertTrue(review.checking)
        review.stop()
        await Task.yield()
        XCTAssertFalse(review.checkingPassage)
        XCTAssertFalse(review.checking)
        XCTAssertEqual(review.notice, assistantString("Stopped."))
        XCTAssertEqual(review.selection, issue.id)
        XCTAssertEqual(review.snapshot?.generation, generation)
        try Data("Policy".utf8).write(to: root.appendingPathComponent("missing.md"))
        review.refresh()
        try await wait { review.snapshot?.coverage.checked == 2 && !review.checking }
        XCTAssertEqual(review.filter, .links)
        XCTAssertTrue(review.issues.isEmpty)
        XCTAssertNil(review.selection)
        XCTAssertNil(owner.relatedPassages.chat)
    }

    func testFreshFolderTaskFiltersAndReconcilesOnSaveWithoutOpeningAProvider() async throws {
        let root = try folder()
        let origin = root.appendingPathComponent("scène.md")
        let missing = root.appendingPathComponent("lumière.md")
        let source = "# Spectacle\n\n- [ ] Qui commande les projecteurs ?\n\n[Procédure](lumière.md)"
        try Data(source.utf8).write(to: origin)
        let owner = try reader(root, file: origin)
        defer { owner.close() }
        owner.checkFolder(nil)
        let review = try XCTUnwrap(owner.relatedPassages.folder)
        try await wait { review.snapshot != nil }
        review.filter = .changes
        let checked = review.snapshot?.generation
        review.updateChanges([origin.path])
        XCTAssertFalse(review.issues.isEmpty)
        review.updateChanges([])
        XCTAssertTrue(review.issues.isEmpty)
        XCTAssertEqual(review.snapshot?.generation, checked)
        review.filter = .links
        let issue = try XCTUnwrap(review.issues.first)
        XCTAssertEqual(issue.kind, .missingLink)
        review.selection = issue.id
        owner.leaveExploreMode()
        XCTAssertFalse(owner.exploreActive)
        owner.enterExploreMode(nil)
        XCTAssertTrue(owner.relatedPassages.folder === review)
        XCTAssertEqual(review.selection, issue.id)
        try Data("# Régie\n\nLa régisseuse commande les projecteurs.".utf8).write(to: missing)
        owner.markdownSaved(at: missing)
        try await wait { review.issues.isEmpty && review.snapshot?.coverage.checked == 2 }
        XCTAssertNil(review.selection)
        review.filter = .task
        review.query = "projecteurs"
        XCTAssertEqual(review.issues.count, 1)
        review.hide(try XCTUnwrap(review.issues.first))
        XCTAssertTrue(review.issues.isEmpty)
        review.reset()
        XCTAssertEqual(review.issues.count, 1)
        XCTAssertNil(owner.relatedPassages.chat)
        XCTAssertEqual(try Data(contentsOf: origin), Data(source.utf8))
    }

    func testAtlasFolderInvestigationOpensExactEvidenceInOwnTab() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas", isDirectory: true)
        let owner = try reader(root, file: root.appendingPathComponent("README.md"), width: 1360)
        var sibling: ReaderWindow?
        defer {
            sibling?.close()
            owner.close()
        }
        owner.onOpenSourceTab = { [weak owner] url in
            guard let owner, let target = try? ReaderWindow(root: root, document: url), let tab = target.window
            else { return nil }
            sibling = target
            owner.window?.addTabbedWindow(tab, ordered: .above)
            target.showWindow(nil)
            return target
        }
        owner.checkFolder(nil)
        let model = try XCTUnwrap(owner.relatedPassages.folder)
        try await wait { model.snapshot != nil }
        let issue = try XCTUnwrap(model.issues.first { $0.source.quote.contains("export timeout") })
        model.selection = issue.id
        try await Task.sleep(for: .milliseconds(210))
        try capture(owner, "atlas")
        owner.window?.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(for: .milliseconds(210))
        try capture(owner, "atlas-light")
        model.visit(issue, passage: issue.source, explore: true)
        try await wait { sibling?.relatedPassages.list?.rows.isEmpty == false }
        let target = try XCTUnwrap(sibling)
        XCTAssertTrue(target.relatedPassages.isPinned)
        let rows = try XCTUnwrap(target.relatedPassages.list?.rows)
        XCTAssertEqual(rows.first?.range, issue.source.range)
        XCTAssertEqual(rows.first?.quote, issue.source.quote)
        XCTAssertTrue(rows.dropFirst().contains(where: { $0.quote.contains("export timeout") }))
        #if !APP_STORE
            let selected = try XCTUnwrap(target.relatedPassages.list?.selected)
            XCTAssertTrue(
                selected.contains(where: {
                    rows[$0].quote.contains("export timeout") && rows[$0].url != issue.source.url
                }))
        #endif
        XCTAssertFalse(target.relatedPassages.chat?.hasConversation == true)
        XCTAssertEqual(model.selection, issue.id)
        XCTAssertEqual(owner.documentURL?.lastPathComponent, "README.md")
    }
}

extension KnowledgeFlowTests {
    func testRevisitUsesOnlyOriginalExcerptsAndRejectsAmbiguousOrExpandedScope() throws {
        let root = try folder()
        let files = ["a.md", "b.md"].map { root.appendingPathComponent($0) }
        let passages = try files.enumerated().map { index, file -> AssistantPassage in
            let quote = "送水圧 P_\(index) = 400 kPa"
            let text = "# 排水 💧\n\n" + quote + "\n\nOther private details"
            let data = Data(text.utf8)
            try data.write(to: file)
            return AssistantPassage(url: file, bytes: data, range: (text as NSString).range(of: quote))
        }
        let project = try XCTUnwrap(AssistantProject(passages: passages))
        try Data("# 排水 💧\n\n送水圧 P_0 = 450 kPa\n\nOther private details".utf8).write(to: files[0])
        try Data("Moved to another section\n送水圧 P_1 = 400 kPa".utf8).write(to: files[1])
        let updated = try project.revisited(in: root)
        XCTAssertEqual(updated.map(\.quote), ["送水圧 P_0 = 450 kPa", "送水圧 P_1 = 400 kPa"])
        XCTAssertThrowsError(try project.revisited(in: folder()))
        try Data("# 排水 💧\n\nUnrelated new content\n\nOther private details".utf8).write(to: files[1])
        XCTAssertThrowsError(try project.revisited(in: root))
        try Data("送水圧 P_1 = 400 kPa\n送水圧 P_1 = 400 kPa".utf8).write(to: files[1])
        XCTAssertThrowsError(try project.revisited(in: root))
        try Data("# 排水 💧\n\n送水圧 P_1 = 450 kPa\nnew secret\n\nOther private details".utf8).write(to: files[1])
        XCTAssertThrowsError(try project.revisited(in: root))
    }

    func testRecheckDoesNotReturnAStaleNumericPrefixOrAnUnrelatedOccurrence() throws {
        let root = try folder()
        let url = root.appendingPathComponent("depth.md")
        let quote = "Use depth 10"
        let old = "# Canal\n" + quote + "\n"
        try Data(old.utf8).write(to: url)
        let project = try XCTUnwrap(
            AssistantProject(passages: [
                AssistantPassage(url: url, bytes: Data(old.utf8), range: (old as NSString).range(of: quote))
            ]))
        for corrected in ["Use depth 100", "Use depth 10 metres"] {
            try Data(("# Canal\n" + corrected + "\n").utf8).write(to: url)
            XCTAssertEqual(try project.revisited(in: root).first?.quote, corrected)
        }
        try Data("# New page\nHistorical example: Use depth 10 metres.\n".utf8).write(to: url)
        XCTAssertThrowsError(try project.revisited(in: root))
    }

    func testProjectQuestionOpensDraftOnExactSourceAndRejectsChangedDocument() throws {
        let root = try folder()
        let a = root.appendingPathComponent("order.md")
        let b = root.appendingPathComponent("supplier.md")
        try Data("Order the next shipment by Friday.".utf8).write(to: a)
        let text = "# Cutoffs\n\nContact the freight agent on Wednesday."
        try Data(text.utf8).write(to: b)
        let project = try XCTUnwrap(AssistantProject([a, b]))
        let quote = "freight agent"
        let item = AssistantEvidence(
            number: 1, quote: quote, sourceRange: (project.source as NSString).range(of: quote),
            markerRange: .init(location: 0, length: 0))
        let owner = try reader(root, file: a)
        let target = try reader(root, file: b)
        defer {
            target.close()
            owner.close()
        }
        var visits = 0
        owner.onOpenSourceTab = { url in
            XCTAssertEqual(url, b)
            visits += 1
            return target
        }
        XCTAssertTrue(owner.draftProjectQuestion(item, body: "Which office?", project: project, from: nil))
        XCTAssertEqual(
            target.reader.selectedPassageRange.map { (target.reader.textView.string as NSString).substring(with: $0) },
            quote)
        try Data("Archived".utf8).write(to: b)
        XCTAssertFalse(owner.draftProjectQuestion(item, body: "Which office?", project: project, from: nil))
        XCTAssertEqual(visits, 1)
    }
}

extension KnowledgeFlowTests {
    func testAtlasSidebarFixAndSavedRecheckKeepOtherDecisionsAndTaskReachable() async throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas", isDirectory: true)
        let root = try folder().appendingPathComponent("Atlas", isDirectory: true)
        try FileManager.default.copyItem(at: source, to: root)
        let origin = root.appendingPathComponent("product/clarity.md")
        let owner = try reader(root, file: origin, width: 1360)
        let host = try XCTUnwrap(owner.window)
        let sessions = WritingSessions()
        owner.writingSessions = sessions
        var opened: ReaderWindow?
        defer {
            owner.onOpenSourceTab = nil
            opened?.close()
            owner.close()
        }
        owner.onOpenSourceTab = { [weak owner] url in
            guard let target = try? ReaderWindow(root: root, document: url), let tab = target.window else { return nil }
            target.writingSessions = sessions
            target.onEditMarkdown = { _, _, _ in }
            owner?.window?.addTabbedWindow(tab, ordered: .above)
            target.showWindow(nil)
            opened = target
            return target
        }
        func action(in view: NSView) -> NSButton? {
            if view.identifier?.rawValue == "checkFolder" { return view as? NSButton }
            for child in view.subviews { if let button = action(in: child) { return button } }
            return nil
        }
        let start = try XCTUnwrap(action(in: try XCTUnwrap(host.contentView)))
        XCTAssertEqual(start.title, knowledgeString("check"))
        XCTAssertNotNil(start.image)
        XCTAssertFalse(start.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(start.visibleRect.isEmpty)
        start.performClick(nil)
        let review = try XCTUnwrap(owner.relatedPassages.folder)
        try await wait { review.snapshot != nil }
        let first = try XCTUnwrap(review.issues.first)
        XCTAssertEqual(first.kind, .clarification)
        XCTAssertEqual(first.primaryAction, "fix")
        let proposed = try XCTUnwrap(review.snapshot?.fixes.first)
        XCTAssertEqual(first.source.url, origin)
        XCTAssertEqual(first.related.first?.url.lastPathComponent, "settings.md")
        try await captureExploreWindow(host, named: "atlas-findings")
        review.selection = first.id
        try await captureExploreWindow(host, named: "atlas-fix")
        review.act(on: first)
        try await wait { opened?.writer?.hasChanges == true }
        XCTAssertNil(host.attachedSheet, "The proposed correction was already reviewed beside its sources")
        let writer = try XCTUnwrap(opened?.writer)
        XCTAssertTrue(writer.editor.string.contains("Set the request timeout to 30 seconds."))
        try await captureExploreWindow(XCTUnwrap(opened?.window), named: "atlas-edit-draft")
        XCTAssertEqual(try Data(contentsOf: origin), first.source.bytes)
        let undo = try XCTUnwrap(writer.editor.undoManager)
        undo.undo()
        XCTAssertFalse(writer.hasChanges)
        undo.redo()
        var saved: Bool?
        writer.save(asCopy: false) { saved = $0 }
        try await wait { saved != nil }
        XCTAssertEqual(saved, true)
        XCTAssertTrue(first.related.allSatisfy(\.current))
        opened?.close()
        opened = nil
        owner.showWindow(nil)
        review.refresh()
        try await wait { review.snapshot?.fixes.isEmpty == true && review.selection == nil }
        XCTAssertTrue(try XCTUnwrap(review.snapshot).confirms(proposed))
        let fix = try XCTUnwrap(KnowledgeIndex.scan(root: source).fixes.first)
        XCTAssertFalse(try XCTUnwrap(review.snapshot).confirms(fix), "Another root cannot verify this edit.")
        review.act(on: first)
        XCTAssertNil(host.attachedSheet)
        review.query = "export timeout"
        let disagreement = try XCTUnwrap(review.issues.first)
        XCTAssertEqual(disagreement.primaryAction, "ask")
        await review.prepareRepair(for: disagreement)
        XCTAssertTrue(review.offersOptions(disagreement))
        let decision = try XCTUnwrap(review.decision(for: disagreement))
        XCTAssertTrue(review.conflict(for: disagreement))
        XCTAssertNotNil(review.decisionSummary(for: disagreement))
        XCTAssertNil(decision.choice)
        review.selection = disagreement.id
        try await captureExploreWindow(host, named: "atlas-choose")
        let keepApproved = try XCTUnwrap(
            decision.plan.options.firstIndex { $0.edits.first?.source.url == origin })
        decision.choose(keepApproved)
        XCTAssertTrue(decision.canApply)
        XCTAssertNil(host.attachedSheet)
        XCTAssertTrue(disagreement.source.quote.contains("10 seconds"))
        XCTAssertTrue(disagreement.related.contains { $0.quote.contains("20 seconds") })
        try await captureExploreWindow(host, named: "atlas-different-rules")
        owner.goBack(nil)
        XCTAssertNil(review.selection)
        XCTAssertEqual(review.query, "export timeout")
        XCTAssertEqual(review.position, disagreement.id)
        review.selection = disagreement.id
        XCTAssertTrue(review.decision(for: disagreement) === decision)
        XCTAssertEqual(decision.choice, keepApproved)
        review.query = "evening shift"
        let task = try XCTUnwrap(review.issues.first)
        XCTAssertEqual(task.primaryAction, "openTask")
        review.selection = task.id
        review.act(on: task)
        try await wait { opened?.reader.selectedPassageRange != nil }
        let target = try XCTUnwrap(opened)
        XCTAssertEqual(target.documentURL?.lastPathComponent, "tasks.md")
        target.goBack(nil)
        try await wait { owner.exploreActive && review.selection == task.id }
        XCTAssertNil(owner.relatedPassages.chat)
        XCTAssertEqual(try Data(contentsOf: task.source.url), task.source.bytes)
        owner.openedProjectRoot = nil
        XCTAssertTrue(start.isHiddenOrHasHiddenAncestor || start.superview == nil)
    }
}

extension KnowledgeFlowTests {
    func testReviewReusesAnIndependentTabAndPreservesCurrentFindings() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas", isDirectory: true).standardizedFileURL
        let file = root.appendingPathComponent("product/clarity.md")
        let origin = try reader(root, file: file, width: 1200)
        let source = origin.readingSource
        let sibling = try ReaderWindow(root: root, document: nil)
        let sessions = WritingSessions()
        defer { withExtendedLifetime(sessions) {} }
        sibling.writingSessions = sessions
        sibling.inheritProjectAccess(from: origin)
        defer {
            sibling.close()
            origin.close()
        }
        let tab = try XCTUnwrap(sibling.window)
        let window = try XCTUnwrap(origin.window)
        var requests = 0
        origin.onFolderReviewTab = {
            requests += 1
            if requests == 1 {
                window.addTabbedWindow(tab, ordered: .above)
                sibling.showWindow(nil)
            }
            return sibling
        }
        origin.checkFolder(nil)
        let model = try XCTUnwrap(sibling.relatedPassages.folder)
        try await wait { model.snapshot != nil }
        XCTAssertFalse(sibling.canReplaceEmptyWindow)
        XCTAssertNil(sibling.documentURL)
        XCTAssertNil(origin.reviewContent)
        XCTAssertNil(origin.relatedPassages.folder)
        XCTAssertEqual(window.tabGroup?.selectedWindow, tab)
        XCTAssertTrue(tab.title.contains(knowledgeString("check")))
        let first = try XCTUnwrap(model.issues.first)
        XCTAssertEqual(first.group, .ready)
        XCTAssertNotNil(model.correction(for: first))
        XCTAssertTrue(model.issues.contains { $0.group == .decisions })
        XCTAssertTrue(model.issues.contains { $0.group == .task })
        XCTAssertTrue(model.snapshot?.issues.contains { $0.kind == .topic } == true)
        XCTAssertFalse(model.issues.contains { $0.kind == .topic || $0.kind == .repeated })
        XCTAssertEqual(
            model.issues.map(\.id),
            FolderReview.Group.allCases.flatMap { model.results.sections[$0, default: []] }.map(\.id))
        XCTAssertTrue(model.expandedGroups.contains(.ready))
        let view = try XCTUnwrap(sibling.reviewContent)
        tab.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.isDescendant(of: sibling.comparison.view))
        let split = try XCTUnwrap(tab.contentViewController as? NSSplitViewController)
        XCTAssertTrue(try XCTUnwrap(split.splitViewItems.last).isCollapsed)
        XCTAssertEqual(view.bounds.width, sibling.comparison.view.safeAreaRect.width, accuracy: 1)
        try await captureExploreWindow(tab, named: "review-dashboard")
        let decisions = try XCTUnwrap(model.results.sections[.decisions])
        XCTAssertNotNil(decisions.first?.conflictingValues)
        model.filter = .decisions
        XCTAssertEqual(model.issues.map(\.id), decisions.map(\.id))
        XCTAssertNil(model.selection)
        let conflict = try XCTUnwrap(model.issues.first)
        model.selection = conflict.id
        try await wait { model.decision(for: conflict) != nil }
        let answer = try XCTUnwrap(model.decision(for: conflict))
        XCTAssertNil(answer.choice)
        try await captureExploreWindow(tab, named: "review-conflict")
        let approved = try XCTUnwrap(answer.plan.options.firstIndex { $0.edits.first?.source.url == file })
        answer.choose(approved)
        try await captureExploreWindow(tab, named: "review-proposed")
        if ProcessInfo.processInfo.environment["MD_EXPLORE_CAPTURE"] != nil {
            let frame = tab.frame
            tab.setContentSize(NSSize(width: tab.contentMinSize.width, height: 640))
            try await captureExploreWindow(tab, named: "review-stack")
            tab.setFrame(frame, display: true)
        }
        sibling.goBack(nil)
        XCTAssertNil(model.selection)
        XCTAssertEqual(model.position, conflict.id)
        XCTAssertEqual(model.filter, .decisions)
        model.showAllResults()
        if ProcessInfo.processInfo.environment["KNOWLEDGE_CAPTURES"] != nil {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                tab.appearance = NSAppearance(named: appearance)
                try await Task.sleep(for: .milliseconds(210))
                try capture(sibling, "review-" + name)
            }
            tab.setContentSize(NSSize(width: tab.contentMinSize.width, height: 600))
            try await Task.sleep(for: .milliseconds(210))
            try capture(sibling, "review-compact")
        }
        model.query = "export timeout"
        model.selection = try XCTUnwrap(model.issues.first).id
        let selection = model.selection
        window.tabGroup?.selectedWindow = window
        origin.checkFolder(nil)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(window.tabGroup?.selectedWindow, tab)
        XCTAssertTrue(sibling.reviewContent === view)
        XCTAssertEqual(model.query, "export timeout")
        XCTAssertEqual(selection, model.selection)
        XCTAssertEqual(origin.documentURL, file)
        XCTAssertEqual(origin.readingSource, source)
        model.onClose?()
        try await wait { sibling.reviewContent == nil }
        XCTAssertNil(origin.relatedPassages.folder)
        XCTAssertEqual(origin.documentURL, file)
    }
}

extension KnowledgeFlowTests {
    func testNextConflictPreparesItsOwnChoicesAndBackKeepsThePriorAnswer() async throws {
        let root = try folder()
        let file = root.appendingPathComponent("Visitor desk.md")
        let manual = root.appendingPathComponent("Staff handbook.md")
        let first = """
            Return visitor badges within 24 hours.

            Keep parking receipts for 15 days.
            """
        let second = """
            Return visitor badges within 48 hours.

            Keep parking receipts for 45 days.
            """
        try Data(first.utf8).write(to: file)
        try Data(second.utf8).write(to: manual)
        let owner = try reader(root, file: nil)
        let sessions = WritingSessions()
        owner.writingSessions = sessions
        defer { withExtendedLifetime(sessions) { owner.close() } }
        owner.checkFolder(nil)
        let model = try XCTUnwrap(owner.relatedPassages.folder)
        try await wait { model.snapshot != nil }
        model.filter = .decisions
        let start = try XCTUnwrap(model.issues.first)
        let next = try XCTUnwrap(model.issues.dropFirst().first)
        XCTAssertTrue(model.conflict(for: start) && model.conflict(for: next))
        // Let the mounted detail prepare the choices just as it does on a click.
        model.selection = start.id
        try await wait { model.decision(for: start) != nil }
        let choice = try XCTUnwrap(model.decision(for: start))
        choice.choose(0)
        model.advance(from: start, forward: true)
        try await wait { model.decision(for: next) != nil }
        let other = try XCTUnwrap(model.decision(for: next))
        XCTAssertNil(other.choice)
        XCTAssertEqual(other.plan.issue.id, next.id)
        model.advance(from: next, forward: false)
        XCTAssertTrue(model.decision(for: start) === choice)
        XCTAssertEqual(choice.choice, 0)
        XCTAssertEqual(try Data(contentsOf: file), Data(first.utf8))
        XCTAssertEqual(try Data(contentsOf: manual), Data(second.utf8))
    }

    func testBackgroundChangesPreserveSelectionAndDoNotRestartTheVisibleScan() async throws {
        let root = try folder()
        let file = root.appendingPathComponent("Departures.md")
        let contents = Data("[Reserve equipment](booking.md)".utf8)
        try contents.write(to: file)
        let owner = try reader(root, file: nil)
        defer { owner.close() }
        owner.checkFolder(nil)
        let model = try XCTUnwrap(owner.relatedPassages.folder)
        try await wait { model.snapshot != nil && !model.checking }
        let issue = try XCTUnwrap(model.issues.first)
        model.query = "booking"
        model.selection = issue.id
        var sawProgress = false
        let observation = model.$checking.dropFirst().sink { if $0 { sawProgress = true } }
        defer { observation.cancel() }
        let extra = root.appendingPathComponent("Bikes.md")
        try Data("Use the lift.".utf8).write(to: extra)
        model.refresh(delayed: true)
        try await wait { model.snapshot?.coverage.checked == 2 }
        XCTAssertFalse(sawProgress)
        XCTAssertEqual(model.selection, issue.id)
        XCTAssertEqual(model.query, "booking")
        try Data("Reserve a bike.".utf8).write(to: root.appendingPathComponent("booking.md"))
        model.refresh(delayed: true)
        try await wait { model.snapshot?.coverage.checked == 3 }
        XCTAssertFalse(sawProgress)
        XCTAssertNil(model.selection)
        XCTAssertEqual(model.notice, knowledgeString("rechecked"))
        XCTAssertTrue(model.issues.isEmpty)
    }

    func testRetryAfterAnUnreadableSaveKeepsTheNewCoverageForAnUnchangedFolder() async throws {
        let root = try folder()
        let file = root.appendingPathComponent("Refunds.md")
        let current = Data("Refund deadline: TBD".utf8)
        try current.write(to: file)
        let owner = try reader(root, file: nil)
        defer { owner.close() }
        owner.checkSavedChanges([.init(url: file, before: Data("Visit the main desk.".utf8), after: current)])
        try await wait { owner.integritySession.report != nil }
        owner.reviewSavedChanges(nil)
        let review = try XCTUnwrap(owner.relatedPassages.folder)
        try await wait { !review.checking && review.checkedChanges != nil }
        XCTAssertEqual(review.filter, .integrity)
        XCTAssertEqual(review.checkedChanges?.report.partial, false)

        let omitted = root.appendingPathComponent("Warranty.md")
        owner.integritySession.unavailable(omitted)
        try await wait { owner.integritySession.report?.unchecked == [omitted] }
        review.stop()
        review.refresh()
        try await wait { !review.checking }
        XCTAssertEqual(review.checkedChanges?.report.unchecked, [omitted])
        XCTAssertEqual(review.checkedChanges?.report.partial, true)
        XCTAssertEqual(review.filter, .integrity)
    }

    func testIntegrityOpensOnlyNewFindingsAndRechecksTrackedChanges() async throws {
        let root = try folder().appendingPathComponent("Visitor services", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let file = root.appendingPathComponent("Visitor desk.md")
        let card = root.appendingPathComponent("Parking policy.md")
        let desk = root.appendingPathComponent("Welcome card.md")
        let before = Data("# Walk-ins\n\n[Parking](parking.md)\n\nPermit issuer: Reception\n".utf8)
        let edited = Data("# Walk-ins\n\n[Parking](parking.md)\n\nPermit issuer: TBD\n".utf8)
        let common = Data("Keep parking receipts for 30 days.".utf8)
        let longer = Data("Keep parking receipts for 60 days.".utf8)
        try common.write(to: desk)
        try longer.write(to: card)
        try edited.write(to: file)
        let owner = try reader(root, file: nil)
        defer { owner.close() }
        owner.checkSavedChanges([
            .init(url: file, before: before, after: edited), .init(url: card, before: common, after: longer),
        ])
        try await wait { owner.integritySession.report != nil }
        owner.reviewSavedChanges(nil)
        let review = try XCTUnwrap(owner.relatedPassages.folder)
        try await wait { !review.checking && review.checkedChanges != nil }
        XCTAssertEqual(review.filter, .integrity)
        XCTAssertEqual(Set(review.issues.map(\.kind)), [.gap, .changedCopy])
        let issue = try XCTUnwrap(review.issues.first { $0.kind == .gap })
        let difference = try XCTUnwrap(review.issues.first { $0.kind == .changedCopy })
        await review.prepareRepair(for: issue)
        await review.prepareRepair(for: difference)
        XCTAssertTrue(review.offersOptions(issue))
        XCTAssertTrue(review.offersOptions(difference))
        XCTAssertTrue(difference.reviewTitle.contains("30 days"))
        XCTAssertTrue(difference.reviewTitle.contains("60 days"))
        XCTAssertEqual(issue.source.quote, "Permit issuer: TBD")
        let question = try XCTUnwrap(FolderQuestion(issue: issue, root: root))
        XCTAssertTrue(try XCTUnwrap(question.suggestedQuestion(for: issue)).contains(issue.title))
        if ProcessInfo.processInfo.environment["KNOWLEDGE_CAPTURES"] != nil {
            owner.window?.appearance = NSAppearance(named: .aqua)
            try await Task.sleep(for: .milliseconds(210))
            try capture(owner, "after-save")
            owner.window?.appearance = NSAppearance(named: .darkAqua)
            try await Task.sleep(for: .milliseconds(210))
            try capture(owner, "after-save-dark")
            review.selection = difference.id
            try await Task.sleep(for: .milliseconds(210))
            try capture(owner, "after-save-detail")
        }
        let host = try XCTUnwrap(owner.window)
        review.selection = issue.id
        review.act(on: issue, ask: true)
        let draft = try XCTUnwrap(review.questionDraft)
        try await wait { host.attachedSheet != nil }
        let saved = await review.saveQuestion(draft, text: "Who issues the permit?")
        XCTAssertTrue(saved)
        let notes = try CommentCollection.load(root: root, document: nil)
        XCTAssertEqual(notes.map(\.note.comment), ["Who issues the permit?"])
        try await wait { host.attachedSheet == nil }
        XCTAssertEqual(try Data(contentsOf: file), edited)
        review.filter = .all
        XCTAssertTrue(review.issues.contains { $0.kind == .missingLink })
        review.filter = .integrity
        try before.write(to: file, options: .atomic)
        try common.write(to: card, options: .atomic)
        owner.checkSavedChanges([
            .init(url: file, before: edited, after: before), .init(url: card, before: longer, after: common),
        ])
        try await wait {
            review.checkedChanges?.issues.isEmpty == true && !review.checking
                && owner.integritySession.report?.issues.isEmpty == true
        }
        review.selection = issue.id
        review.act(on: issue, ask: true)
        XCTAssertNil(review.questionDraft)
        XCTAssertNil(host.attachedSheet, "Old questions cannot target a corrected passage.")
        XCTAssertNil(owner.relatedPassages.chat)
    }

    func testRestoringALinkedSectionRetiresItsSaveOnlyDetail() async throws {
        let root = try folder()
        let summary = root.appendingPathComponent("Visitor.md")
        let page = root.appendingPathComponent("Bikes.md")
        let full = Data("# Parking\n\nLock bicycles beside the gate.".utf8)
        let empty = Data("# Parking\n".utf8)
        try Data("[Parking](Bikes.md#parking)".utf8).write(to: summary)
        try empty.write(to: page)
        let owner = try reader(root, file: nil)
        defer { owner.close() }
        owner.checkSavedChanges([.init(url: page, before: full, after: empty)])
        try await wait { owner.integritySession.state == .attention(1) }
        owner.reviewSavedChanges(nil)
        let folder = try XCTUnwrap(owner.relatedPassages.folder)
        try await wait { !folder.checking && folder.checkedChanges != nil }
        let issue = try XCTUnwrap(folder.issues.first)
        folder.selection = issue.id
        XCTAssertTrue(folder.isSelected(issue))
        XCTAssertFalse(folder.snapshot?.issues.contains { $0.id == issue.id } == true)
        try full.write(to: page)
        owner.checkSavedChanges([.init(url: page, before: empty, after: full)])
        try await wait { folder.checkedChanges?.issues.isEmpty == true && !folder.checking }
        XCTAssertNil(folder.selection)
        XCTAssertFalse(folder.isSelected(issue))
        XCTAssertNil(owner.window?.attachedSheet)
    }

    func testOutgoingIntegrityRetainsOnlyTheReviewedEvidence() async throws {
        let root = try folder()
        let guide = root.appendingPathComponent("Lab.md")
        let policy = root.appendingPathComponent("Samples.md")
        let untouched = root.appendingPathComponent("Payroll.md")
        let link = Data("See [the storage procedure](Samples.md#storage).".utf8)
        let complete = Data("# Storage\n\nKeep samples dry.".utf8)
        let empty = Data("# Storage\n".utf8)
        let sent = try KnowledgeIntegrity.compare(
            root: root, before: [guide: link, policy: complete], after: [guide: link, policy: empty])
        let opening = FolderIntegrity(sent, outgoing: true)
        XCTAssertEqual(opening.issues.map(\.kind), [.gap])
        try link.write(to: guide)
        try empty.write(to: policy)
        try Data("[Policy](absent.md)".utf8).write(to: untouched)
        let saved = try KnowledgeIndex.scan(root: root)
        let focused = try await opening.rechecked(with: saved)
        XCTAssertEqual(focused.issues.map(\.kind), [.gap], "An unrelated broken link isn't in the update.")
        let missing = try XCTUnwrap(focused.issues.first)
        let item = try XCTUnwrap(FolderQuestion(issue: missing, root: root))
        XCTAssertNotNil(item.suggestedQuestion(for: missing))
        try complete.write(to: policy)
        let current = try KnowledgeIndex.scan(root: root)
        let after = try await focused.rechecked(with: current)
        XCTAssertTrue(after.issues.isEmpty)
        XCTAssertTrue(after.needsOutgoingRefresh)
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        XCTAssertThrowsError(try item.savePrivate("What needs to be recorded?", grant: grant, checkout: nil))
    }
}

extension KnowledgeFlowTests {
    func testAtlasInlineAnswersDecisionsAndTaskDrafts() async throws {
        let atlas = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas", isDirectory: true)
        let root = try folder().appendingPathComponent("Atlas", isDirectory: true)
        try FileManager.default.copyItem(at: atlas, to: root)
        let file = root.appendingPathComponent("product/clarity.md")
        let bytes = try Data(contentsOf: file)
        let owner = try reader(root, file: nil, width: 1280)
        let host = try XCTUnwrap(owner.window)
        let target = try reader(root, file: file)
        let sessions = WritingSessions()
        target.inheritProjectAccess(from: owner)
        target.writingSessions = sessions
        target.onEditMarkdown = { _, _, _ in }
        owner.writingSessions = sessions
        var opened = 0
        owner.onOpenSourceTab = { url in
            guard url == file else { return nil }
            opened += 1
            return target
        }
        defer {
            owner.onOpenSourceTab = nil
            target.close()
            owner.close()
        }
        owner.showWindow(nil)
        owner.checkFolder(nil)
        let review = try XCTUnwrap(owner.relatedPassages.folder)
        try await wait { !review.checking && review.snapshot != nil }
        let correction = try XCTUnwrap(
            review.issues.first { $0.kind == .clarification && $0.source.url == file })
        let fix = try XCTUnwrap(review.correction(for: correction))
        review.selection = correction.id
        let decision = review.input(for: correction)
        try await captureExploreWindow(host, named: "atlas-inline-suggestion")
        XCTAssertNil(review.inlineStatus(for: correction))
        decision.mode = .declined
        review.returnToResults()
        XCTAssertEqual(review.inlineStatus(for: correction), suggestionString("declined"))
        review.selection = correction.id
        review.act(on: correction)
        XCTAssertNil(target.writer)
        XCTAssertNil(host.attachedSheet)
        XCTAssertNil(
            FolderReviewDetail(model: review, item: correction, index: 0).sources.openDraft)
        decision.reset()
        XCTAssertNil(review.inlineStatus(for: correction))
        decision.mode = .adjusting
        decision.wording = "Set the request timeout to **30 seconds**."
        let choice = try XCTUnwrap(fix.change.acceptance(decision.wording))
        XCTAssertTrue(choice.adjusted)
        XCTAssertEqual(choice.before, "Set the request timeout to 30.")
        try await captureExploreWindow(host, named: "atlas-inline-adjust")
        review.returnToResults()
        review.selection = correction.id
        XCTAssertEqual(review.inlineStatus(for: correction), writingString("draft"))
        XCTAssertEqual(review.input(for: correction).wording, decision.wording)
        XCTAssertEqual(opened, 0)
        let gap = try XCTUnwrap(
            review.issues.first {
                $0.kind == .gap && $0.source.url == file && $0.source.quote == "Prerequisites: TBD"
            })
        review.selection = gap.id
        let answer = try XCTUnwrap(review.amendment(for: gap))
        let input = review.input(for: gap)
        func composer(_ view: NSView) -> MarkdownComposerView? {
            if let editor = view as? MarkdownComposerView, !editor.isHiddenOrHasHiddenAncestor,
                editor.textView.accessibilityLabel() == folderAction("answer")
            {
                return editor
            }
            for child in view.subviews { if let editor = composer(child) { return editor } }
            return nil
        }
        let content = try XCTUnwrap(host.contentView)
        try await wait { composer(content) != nil }
        let editor = try XCTUnwrap(composer(content))
        let text = "A **routing console** account and the shift log."
        editor.focus()
        XCTAssertTrue(editor.textView.insertLiteral(text, replacing: NSRange()))
        try await wait { input.answers[0] == text }
        XCTAssertEqual(review.inlineStatus(for: gap), writingString("draft"))
        try await captureExploreWindow(host, named: "atlas-inline-answer")
        review.apply(answer)
        review.stop()
        XCTAssertNil(target.writer)
        XCTAssertEqual(input.answers[0], text)
        review.apply(answer)
        try await wait { !review.checkingPassage }
        XCTAssertEqual(opened, 1)
        XCTAssertNil(review.inlineStatus(for: gap))
        XCTAssertNil(host.attachedSheet)
        let writer = try XCTUnwrap(target.writer)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(
            writer.editor.string,
            writer.draft.text.replacingOccurrences(
                of: "Prerequisites: TBD", with: "Prerequisites: " + text))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        let undo = try XCTUnwrap(writer.editor.undoManager)
        undo.undo()
        XCTAssertFalse(writer.hasChanges)
        owner.showWindow(nil)
        let task = try XCTUnwrap(
            review.issues.first {
                $0.kind == .task && $0.source.url == file
                    && $0.source.quote == "- [ ] Record the pilot start time"
            })
        review.selection = task.id
        let amend = try XCTUnwrap(review.amendment(for: task))
        host.setContentSize(NSSize(width: 825, height: 720))
        try await captureExploreWindow(host, named: "atlas-inline-task")
        let details = review.input(for: task)
        details.mode = .details
        details.wording = "Use **UTC** in the shift log."
        details.done = true
        try await captureExploreWindow(host, named: "atlas-inline-details")
        review.apply(amend)
        try await wait { !review.checkingPassage }
        XCTAssertEqual(
            writer.editor.string,
            writer.draft.text.replacingOccurrences(
                of: task.source.quote,
                with: "- [x] Record the pilot start time\n  Use **UTC** in the shift log."))
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        undo.undo()
        XCTAssertFalse(writer.hasChanges)
        owner.showWindow(nil)
        review.apply(amend, complete: true)
        try await wait { !review.checkingPassage }
        XCTAssertEqual(
            writer.editor.string,
            writer.draft.text.replacingOccurrences(
                of: task.source.quote, with: "- [x] Record the pilot start time"))
        undo.undo()
        XCTAssertFalse(writer.hasChanges)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}
