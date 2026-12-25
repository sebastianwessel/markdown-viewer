import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class IntegrityRepairTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func settle(_ condition: @escaping @MainActor () -> Bool) async throws {
        let ready = expectation(description: "The active check or editor finished")
        let waiter = Task { @MainActor in
            while !condition(), !Task.isCancelled { try await Task.sleep(for: .milliseconds(20)) }
            if !Task.isCancelled { ready.fulfill() }
        }
        defer { waiter.cancel() }
        await fulfillment(of: [ready], timeout: 15)
    }

    func testDoNotTransferValuesBetweenOpposingInstructionsOrTableHeadings() {
        XCTAssertNil(
            IntegrityRepair.aligned(target: "Staff must not wait 8 hours.", reference: "Staff must wait 4 hours."))
        XCTAssertNil(IntegrityRepair.aligned(target: "| Vendor | 5 days |", reference: "Wait 4 days before paying."))
        XCTAssertNil(IntegrityRepair.aligned(target: "Only the manager may pay.", reference: "Any supplier can ask."))
        XCTAssertEqual(
            IntegrityRepair.aligned(target: "3. Lock the store.", reference: "1. Lock the store as supervisor."),
            "3. Lock the store as supervisor.")
        XCTAssertEqual(
            IntegrityRepair.aligned(
                target: "Discard above 42% after 8 days.", reference: "Discard at least 42% after 8 days."),
            "Discard at least 42% after 8 days.")
    }

    private func reviewLink(
        _ preview: IntegrityRepairPreview, inspect: (NSWindow) async throws -> Void
    ) async throws {
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 610),
            styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.center()
        host.makeKeyAndOrderFront(nil)
        defer { host.close() }
        let display = Task { await preview.present(in: host) }
        try await settle { host.attachedSheet != nil }
        let sheet = try XCTUnwrap(host.attachedSheet)
        defer { if sheet.sheetParent === host { host.endSheet(sheet, returnCode: .cancel) } }
        try await inspect(sheet)
        host.endSheet(sheet, returnCode: .cancel)
        let response = await display.value
        XCTAssertEqual(response, .cancel)
    }

    func testChoosingALinkTargetKeepsTheOriginalLabelAndUsesOnlyTheChosenFile() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
        _ = NSApplication.shared
        let root = try folder()
        let guide = root.appendingPathComponent("Collection.md")
        let text = Data("Read [[Opening hours|our hours]] before planning a visit.".utf8)
        try text.write(to: guide)
        func addPage(_ location: String, _ hours: String) throws -> URL {
            let folder = root.appendingPathComponent(location, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let url = folder.appendingPathComponent("Opening hours.md")
            try Data("# \(location) branch\n\n\(hours)".utf8).write(to: url)
            return url
        }
        let north = try addPage("North", "Open weekdays from 9 am to 5 pm.")
        let south = try addPage("South", "Open daily from noon to 6 pm.")
        let report = try KnowledgeIntegrity.check(
            root: root, changes: [.init(url: south, before: nil, after: try Data(contentsOf: south))])
        let issue = try XCTUnwrap(report.issues.first { $0.kind == .ambiguous })
        let repair = IntegrityRepair(issue: issue, report: report)
        XCTAssertEqual(repair.options.count, 2)
        let preview = IntegrityRepairPreview(plan: repair)
        XCTAssertNil(preview.choice)
        XCTAssertFalse(preview.canApply)
        XCTAssertEqual(
            repair.options.map(\.origin),
            [
                .link(.init(url: north, section: nil)), .link(.init(url: south, section: nil)),
            ])
        try await reviewLink(preview) { sheet in
            let form = try XCTUnwrap(sheet.contentView)
            try await settle { form.bounds.height < preview.sizing.maximumHeight }
            try await captureExploreWindow(sheet, named: "repair-link-targets")
            let initial = form.bounds.height
            preview.choose(0)
            XCTAssertTrue(preview.canApply)
            XCTAssertEqual(preview.draftCount, 1)
            try await settle { form.bounds.height > initial }
            preview.choose(1)
            let change = try XCTUnwrap(repair.prepare(1, wording: preview.selected).first)
            XCTAssertEqual(change.expected, "Read [[South/Opening hours.md|our hours]] before planning a visit.")
            XCTAssertEqual(change.support[south], try Data(contentsOf: south))
            XCTAssertNil(change.support[north])
            try await captureExploreWindow(sheet, named: "repair-link-choice")
        }
        XCTAssertEqual(try Data(contentsOf: guide), text)
    }

    func testApprovedLinkRetainsTargetAndRejectsAReplacementBeforeDrafting() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
        _ = NSApplication.shared
        let root = try folder()
        let card = root.appendingPathComponent("Visitor.md")
        let old = root.appendingPathComponent("Entrance.md")
        let moved = root.appendingPathComponent("South.md")
        let text = Data("[Entry](Entrance.md)".utf8)
        let instructions = Data("Ask at reception.".utf8)
        try text.write(to: card)
        try instructions.write(to: moved)
        let report = try KnowledgeIntegrity.check(
            root: root,
            changes: [
                .init(url: old, before: instructions, after: nil), .init(url: moved, before: nil, after: instructions),
            ])
        let repair = IntegrityRepair(issue: try XCTUnwrap(report.issues.first), report: report)
        let preview = IntegrityRepairPreview(plan: repair)
        let index = try XCTUnwrap(preview.choice)
        try await reviewLink(preview) { sheet in
            XCTAssertTrue(preview.canApply)
            try await captureExploreWindow(sheet, named: "repair-moved-target")
        }
        let approved = try repair.prepare(index, wording: preview.selected)
        XCTAssertEqual(approved.first?.support[moved], instructions)
        XCTAssertEqual(approved.first?.expected, "[Entry](South.md)")
        let reader = try ReaderWindow(root: root)
        defer { reader.close() }
        var triedToOpen = false
        reader.onOpenSourceTab = { _ in
            triedToOpen = true
            return nil
        }
        try Data("Do not enter.".utf8).write(to: moved)
        XCTAssertThrowsError(try repair.open(approved, from: reader, sessions: WritingSessions()))
        XCTAssertFalse(triedToOpen)
        XCTAssertEqual(try Data(contentsOf: card), text)
    }

    func testAnUnscopedInstructionDoesNotBridgeTwoSeparatePolicies() throws {
        for (one, two) in [
            ("---\nregion: north\n---\n", "---\nregion: south\n---\n"),
            ("# Version 5\n", "# Version 6\n"),
        ] {
            let root = try folder()
            let file = root.appendingPathComponent("A.md")
            try Data("Retain records for 7 days.".utf8).write(to: file)
            try Data((one + "Retain records for 10 days.").utf8).write(to: root.appendingPathComponent("B.md"))
            try Data((two + "Retain records for 15 days.").utf8).write(to: root.appendingPathComponent("C.md"))
            let index = try KnowledgeIndex.scan(root: root)
            let issue = try XCTUnwrap(index.issues.first { $0.kind == .changedCopy })
            let report = try XCTUnwrap(KnowledgeIntegrity.review(issue, in: index))
            XCTAssertTrue(IntegrityRepair(issue: issue, report: report).options.isEmpty)
        }
    }

    func testChooseOneRuleForMultiplePagesAndExcludeAnException() throws {
        let root = try folder()
        let files = ["A.md", "B.md", "C.md"].map { root.appendingPathComponent($0) }
        let prior = Data("Keep admission receipts for 12 days.".utf8)
        let next = Data("Keep admission receipts for 18 days.".utf8)
        for file in files { try (file == files.first ? next : prior).write(to: file) }
        let report = try KnowledgeIntegrity.check(
            root: root,
            changes: [
                .init(url: files[0], before: prior, after: next)
            ])
        let repair = IntegrityRepair(issue: try XCTUnwrap(report.issues.first), report: report)
        let preview = IntegrityRepairPreview(plan: repair)
        XCTAssertNil(preview.choice)
        let choice = try XCTUnwrap(repair.options.firstIndex { $0.edits.count == 2 })
        preview.choose(choice)
        XCTAssertEqual(preview.draftCount, 2)
        let prepared = try repair.prepare(choice, wording: preview.selected)
        XCTAssertEqual(Set(prepared.compactMap { $0.draft.fileURL }), Set(files.dropFirst()))
        XCTAssertTrue(prepared.allSatisfy { Data($0.expected.utf8) == next })
        preview.excluded[choice] = [1]
        XCTAssertEqual(preview.draftCount, 1)
        XCTAssertEqual(try repair.prepare(choice, wording: preview.selected).count, 1)
        for file in files.dropFirst() { XCTAssertEqual(try Data(contentsOf: file), prior) }
    }

    func testChoiceStartsUndecidedCanRefineAndRejectsLateEdits() async throws {
        let root = try folder()
        let card = root.appendingPathComponent("Desk.md")
        let book = root.appendingPathComponent("Terms.md")
        let old = Data("Keep ticket stubs for 45 days.".utf8)
        let new = Data("Keep ticket stubs for 15 days.".utf8)
        try new.write(to: card)
        try old.write(to: book)
        let report = try KnowledgeIntegrity.check(root: root, changes: [.init(url: card, before: old, after: new)])
        let issue = try XCTUnwrap(report.issues.first)
        let repair = IntegrityRepair(issue: issue, report: report)
        let preview = IntegrityRepairPreview(plan: repair)
        XCTAssertNil(preview.choice)
        XCTAssertFalse(preview.canApply)
        let index = try XCTUnwrap(repair.options.firstIndex { $0.edits.first?.source.url == book })
        if CGSessionCopyCurrentDictionary() != nil {
            _ = NSApplication.shared
            let host = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 660),
                styleMask: [.titled], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.appearance = NSAppearance(named: .aqua)
            host.center()
            host.makeKeyAndOrderFront(nil)
            defer { host.close() }
            let display = Task { await preview.present(in: host) }
            try await settle { host.attachedSheet != nil }
            let sheet = try XCTUnwrap(host.attachedSheet)
            let view = try XCTUnwrap(sheet.contentView)
            defer {
                if sheet.sheetParent === host { host.endSheet(sheet, returnCode: .cancel) }
            }
            try await settle {
                view.bounds.height < preview.sizing.maximumHeight && view.bounds.width > sheet.contentMinSize.width
            }
            let initial = view.bounds.size
            XCTAssertGreaterThan(initial.width, sheet.contentMinSize.width)
            try await captureExploreWindow(sheet, named: "repair-options")
            preview.choose(index)
            try await settle { view.bounds.height > initial.height }
            XCTAssertEqual(view.bounds.width, initial.width)
            XCTAssertTrue(preview.canApply)
            try await captureExploreWindow(sheet, named: "repair-wording")
            if let directory = ProcessInfo.processInfo.environment["KNOWLEDGE_CAPTURES"] {
                view.layoutSubtreeIfNeeded()
                let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: image)
                let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("choose-rule.png"))
            }
            host.endSheet(sheet, returnCode: .cancel)
            let response = await display.value
            XCTAssertEqual(response, .cancel)
        } else {
            preview.choose(index)
        }
        XCTAssertEqual(preview.selected[0], String(decoding: new, as: UTF8.self))
        preview.wording[index]?[0] = "Keep ticket stubs for 15 days after entry."
        let prepared = try XCTUnwrap(repair.prepare(index, wording: preview.selected).first)
        XCTAssertEqual(prepared.expected, preview.selected[0])
        XCTAssertEqual(try Data(contentsOf: book), old)
        try Data("Keep ticket stubs for 25 days.".utf8).write(to: card)
        XCTAssertThrowsError(try repair.prepare(index, wording: preview.selected))
        XCTAssertFalse(
            try repair.stillOffered(in: report.rechecking(index: KnowledgeIndex.scan(root: root)), option: index))
    }

    func testCoalescedSavesKeepEarlierIssuesAndUndoRemovesOnlyItsOwn() async throws {
        let root = try folder()
        let session = KnowledgeIntegritySession(root: root)
        let first = root.appendingPathComponent("Receiving.md")
        let second = root.appendingPathComponent("Manager.md")
        let prior = Data("Follow the local guide.".utf8)
        let broken = Data("[Instructions](missing.md)".utf8)
        let gap = Data("Approved by: TBD".utf8)
        try broken.write(to: first)
        try gap.write(to: second)
        session.record([.init(url: first, before: prior, after: broken)])
        session.record([.init(url: second, before: prior, after: gap)])
        try await settle { session.state != .working }
        XCTAssertEqual(Set(session.report?.issues.map(\.kind) ?? []), [.missingLink, .gap])
        let original = try XCTUnwrap(session.report?.baseline.generation)
        try prior.write(to: second)
        session.record([.init(url: second, before: gap, after: prior)])
        try await settle { session.state != .working }
        XCTAssertEqual(session.report?.issues.map(\.kind), [.missingLink])
        XCTAssertEqual(session.report?.baseline.generation, original)
        let unrelated = root.appendingPathComponent("Other.md")
        try Data("Another procedure.".utf8).write(to: unrelated)
        session.recheck()
        try await settle { session.state != .working }
        XCTAssertNotEqual(session.report?.baseline.generation, original)
        XCTAssertNotNil(session.report?.baseline.library.pages[unrelated])
        session.reset()
        XCTAssertNil(session.report)
        XCTAssertEqual(session.state, .idle)
    }

    func testSaveAsUsesDisplacedTextAndAStandaloneDocumentNeverScansItsParent() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
        _ = NSApplication.shared
        let root = try folder()
        let first = root.appendingPathComponent("Fees.md")
        let other = root.appendingPathComponent("Other.md")
        let previous = Data("Different destination.".utf8)
        try Data("Old page.".utf8).write(to: first)
        try previous.write(to: other)
        var draft = try MarkdownDraft(contentsOf: first)
        let replaced = try draft.save("Details: TBD", to: other, replacingExisting: true)
        XCTAssertEqual(replaced, previous)
        let reader = try ReaderWindow(url: other)
        defer { reader.close() }
        reader.checkSavedChanges([.init(url: other, before: replaced, after: draft.savedBytes)])
        XCTAssertNil(reader.knowledgeRoot)
        XCTAssertEqual(reader.integritySession.state, .idle)
    }

    func testEditorSaveFindsDifferenceAndApprovedFixReusesCleanDraftWithUndo() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
        _ = NSApplication.shared
        let root = try folder()
        let card = root.appendingPathComponent("Access.md")
        let terms = root.appendingPathComponent("Museum.md")
        let rule = "Return visitor badges within 24 hours."
        let revised = "Return visitor badges within 48 hours."
        let saved = "# Entry 👩‍💼\r\n\r\n" + rule + "\r\n"
        try Data(saved.utf8).write(to: card)
        try Data(rule.utf8).write(to: terms)
        let origin = try ReaderWindow(root: root, document: card)
        let reportTab = try ReaderWindow(root: root)
        let sessions = WritingSessions()
        for tab in [origin, reportTab] {
            tab.writingSessions = sessions
            tab.localReview.cancel()
            tab.localReview.ready = { false }
            tab.window?.setFrameAutosaveName("")
            tab.showWindow(nil)
        }
        reportTab.inheritProjectAccess(from: origin)
        defer {
            reportTab.close()
            origin.close()
        }
        let editor = sessions.show(try MarkdownDraft(contentsOf: card), owner: origin)
        let range = (editor.editor.string as NSString).range(of: rule)
        XCTAssertTrue(editor.editor.insertLiteral(revised, replacing: range))
        XCTAssertNil(origin.integritySession.report)
        let succeeded = await withCheckedContinuation { result in
            editor.save(asCopy: false) { result.resume(returning: $0) }
        }
        XCTAssertTrue(succeeded)
        try await settle { origin.integritySession.state != .working }
        XCTAssertEqual(origin.integritySession.state, .attention(1))
        let report = try XCTUnwrap(reportTab.integritySession.report)
        let plan = IntegrityRepair(issue: try XCTUnwrap(report.issues.first), report: report)
        let index = try XCTUnwrap(plan.options.firstIndex { $0.edits.first?.source.url == card })
        let model = IntegrityRepairPreview(plan: plan)
        model.choose(index)
        XCTAssertEqual(model.selected[0], rule)
        let prepared = try plan.prepare(index, wording: model.selected)
        try plan.open(prepared, from: reportTab, sessions: sessions)
        XCTAssertTrue(editor.hasChanges)
        XCTAssertEqual(editor.editor.string, MarkdownDraft.normalized(saved))
        XCTAssertEqual(try Data(contentsOf: card), Data(saved.replacingOccurrences(of: rule, with: revised).utf8))
        let undo = try XCTUnwrap(editor.editor.undoManager)
        undo.undo()
        XCTAssertFalse(editor.hasChanges)
        undo.redo()
        let group = try XCTUnwrap(editor.guidance?.group)
        group.advance(from: editor, review: false)
        try await settle { !group.busy && !editor.hasChanges && origin.integritySession.state != .working }
        XCTAssertEqual(try Data(contentsOf: card), Data(saved.utf8))
        XCTAssertEqual(reportTab.integritySession.state, .complete)
        XCTAssertTrue(try XCTUnwrap(reportTab.integritySession.report).issues.isEmpty)
    }
}
