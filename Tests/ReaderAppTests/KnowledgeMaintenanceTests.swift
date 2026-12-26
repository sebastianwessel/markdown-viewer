import Foundation
import ReaderRendering
import XCTest

@testable import ReaderApp

final class KnowledgeMaintenanceTests: XCTestCase {
    private func folder(_ documents: [String: String] = [:]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        for (file, content) in documents {
            try Data(content.utf8).write(to: root.appendingPathComponent(file))
        }
        return root
    }

    private func differences(_ left: String, _ right: String) throws -> [KnowledgeIndex.Issue] {
        let root = try folder(["A.md": left, "B.md": right])
        return try KnowledgeIndex.scan(root: root).issues.filter { $0.kind == .changedCopy }
    }

    func testARepeatedInstructionStillExposesEveryDisagreeingPage() throws {
        let root = try folder()
        let current = Data("Esperar 90 minutos antes de retirar el equipo.".utf8)
        let replacement = Data("Esperar 45 minutos antes de retirar el equipo.".utf8)
        let pages = (1...35).map { root.appendingPathComponent("Department-\($0).md") }
        var before = Dictionary(uniqueKeysWithValues: pages.map { ($0, current) })
        let offsite = root.appendingPathComponent("Contractor.md")
        let archived = root.appendingPathComponent("Old.md")
        before[offsite] = Data("---\naudience: external\n---\nEsperar 120 minutos antes de retirar el equipo.".utf8)
        before[archived] = Data("---\nstatus: archived\n---\nEsperar 15 minutos antes de retirar el equipo.".utf8)
        for url in pages { before[url] = Data("---\naudience: staff\n---\n".utf8) + current }
        let revised = try XCTUnwrap(pages.last)
        var after = before
        after[revised] = Data("---\naudience: staff\n---\n".utf8) + replacement
        let result = try KnowledgeIntegrity.compare(root: root, before: before, after: after)
        let conflicts = result.issues.filter { $0.kind == .changedCopy }
        XCTAssertFalse(result.partial)
        XCTAssertEqual(Set(conflicts.flatMap { [$0.source.url] + $0.related.map(\.url) }), Set(pages))
        for conflict in conflicts {
            XCTAssertTrue(([conflict.source] + conflict.related).contains { $0.url == revised })
            XCTAssertNotNil(TeamQuestion(issue: conflict, root: root))
            let proposal = IntegrityRepair(issue: conflict, report: result)
            XCTAssertTrue(proposal.options.contains { $0.edits.contains { $0.source.url == revised } })
        }
        var fewer = after
        fewer.removeValue(forKey: pages[1])
        let removed = try KnowledgeIntegrity.compare(root: root, before: after, after: fewer)
        XCTAssertFalse(removed.issues.contains { $0.kind == .changedCopy })
        XCTAssertFalse(removed.index.issues.filter { $0.kind == .changedCopy }.isEmpty)
        let restored = try KnowledgeIntegrity.compare(root: root, before: after, after: before)
        XCTAssertFalse(restored.index.issues.contains { $0.kind == .changedCopy })
    }

    func testTwoSurvivingPagesDoNotBecomeANewDisagreementWhenTheirGroupsCollapse() throws {
        let root = try folder()
        let pages = Array("ABCDEFGHIJKL").map { root.appendingPathComponent("\($0).md") }
        let all = Dictionary(
            uniqueKeysWithValues: pages.enumerated().map { index, file in
                (file, Data("Keep vouchers for \(index.isMultiple(of: 2) ? 7 : 8) days.".utf8))
            })
        // A and B lead both groups. C and J never appear together until the other pages are removed.
        let pair = all.filter { $0.key == pages[2] || $0.key == pages[9] }
        let reduced = try KnowledgeIntegrity.compare(root: root, before: all, after: pair)
        XCTAssertEqual(reduced.baseline.issues.count { $0.kind == .changedCopy }, 2)
        XCTAssertEqual(reduced.index.issues.count { $0.kind == .changedCopy }, 1)
        XCTAssertTrue(reduced.issues.isEmpty)
        let expanded = try KnowledgeIntegrity.compare(root: root, before: pair, after: all)
        XCTAssertFalse(expanded.resolved.contains { $0.kind == .changedCopy })
        var changed = pair
        changed[pages[9]] = Data("Keep vouchers for 9 days.".utf8)
        let edited = try KnowledgeIntegrity.compare(root: root, before: all, after: changed)
        XCTAssertEqual(edited.issues.map(\.kind), [.changedCopy])
    }

    func testDifferentCalendarDatesAndRetiredRulesDoNotBecomeRepairs() throws {
        XCTAssertTrue(
            try differences(
                "On 2028-04-03, set capacity to 16 seats.", "On 2028-06-03, set capacity to 24 seats."
            ).isEmpty)
        XCTAssertTrue(
            try differences(
                "---\nstatus: superseded\n---\nStore parcels for 3 days.", "Store parcels for 10 days."
            ).isEmpty)
        XCTAssertFalse(
            try differences(
                "On 2028-04-03, set capacity to 16 seats.", "On 2028-04-03, set capacity to 24 seats."
            ).isEmpty)
    }

    func testComparesShortRulesPermissionsAndTableEvidence() throws {
        for (left, right) in [
            ("Archive after 12 days.", "Archive after 15 days."),
            ("保留期为7天。", "保留期为9天。"),
            ("Espere 15 minutos.", "Espere 30 minutos."),
            ("Only a supervisor may authorize a customer refund.", "Any cashier may authorize a customer refund."),
            ("Für die Abholung ist eine Vollmacht erforderlich.", "Die Abholung darf ohne Vollmacht erfolgen."),
            ("Staff must lock the gate.", "Staff must not lock the gate."),
        ] {
            let item = try XCTUnwrap(try differences(left, right).first, left)
            XCTAssertEqual(item.source.quote, left)
            XCTAssertEqual(item.related.map(\.quote), [right])
        }
        let header = "| Shipment | Transit period |"
        let row = "| Furniture | 4 days |"
        let prose = "Furniture shipments have a transit period of 8 days."
        let table = header + "\n| --- | --- |\n" + row
        for (a, b) in [(table, prose), (prose, table)] {
            let item = try XCTUnwrap(try differences(a, b).first)
            XCTAssertEqual(Set(([item.source] + item.related).map(\.quote)), Set([header, row, prose]))
            XCTAssertEqual(item.related.first?.quote, item.source.quote == prose ? row : prose)
        }
        let hours = "| Shipment | Transit period (hours) |\n| --- | --- |\n| Furniture | 48 |"
        XCTAssertFalse(try differences(hours, prose).isEmpty)
        XCTAssertTrue(try differences(hours, "Furniture shipments have a transit period of 2 days.").isEmpty)
    }

    func testTableComparisonNeedsTheCorrectMeasureAsWellAsTheRowKey() throws {
        let table = """
            | District | Collection deadline (hours) | Note |
            | --- | --- | --- |
            | Riverside | 48 | Remind customers of the delivery deadline. |
            """
        XCTAssertTrue(try differences(table, "The Riverside delivery deadline is 6 hours.").isEmpty)
        XCTAssertTrue(try differences(table, "The Hilltop collection deadline is 6 hours.").isEmpty)
        XCTAssertFalse(try differences(table, "The Riverside collection deadline is 6 hours.").isEmpty)
        let pair = "| Service | Reservation window |\n| --- | --- |\n| Shuttle | 10 days |"
        XCTAssertTrue(try differences(pair, "The shuttle service cancellation window is 6 days.").isEmpty)
    }

    func testARepeatedRuleRetainsItsParentEnvironment() throws {
        let pages = """
            ## Production
            ### Orders
            Keep order history for 90 days.

            ## Staging
            ### Orders
            Keep order history for 30 days.

            ## Development
            ### Orders
            Keep order history for 7 days.
            """
        let root = try folder(["Retention.md": pages])
        XCTAssertFalse(try KnowledgeIndex.scan(root: root).issues.contains { $0.kind == .changedCopy })
        let alert = try differences(
            "# Production\nKeep order history for 90 days.", "# Prod\nKeep order history for 7 days.")
        XCTAssertEqual(alert.count, 1)
    }

    func testNumberedSubsectionsKeepTheirParentPolicyAndExcludePastInstructions() throws {
        func policy(_ grouping: String, _ hours: Int) -> String {
            "# \(grouping)\n## 1. Collection\nHold completed orders for \(hours) hours."
        }
        let current = policy("Version 6", 12)
        for older in ["Version 5", "Previous", "Historical", "Vorher"] {
            XCTAssertTrue(try differences(policy(older, 36), current).isEmpty, older)
        }
        XCTAssertTrue(try differences(policy("Previous", 36), policy("Current", 12)).isEmpty)
        XCTAssertEqual(try differences(policy("Version 6", 36), current).count, 1)
        XCTAssertEqual(try differences(policy("Order history", 36), policy("Order history", 12)).count, 1)
    }

    func testScopeAndEquivalentDurationsAreNotActionableDifferences() throws {
        for (left, right) in [
            ("Retain records for 2 days.", "Retain records for 48 hours."),
            ("Reply within 30 seconds.", "Reply within 30000 ms."),
            ("En mai, conserver les fiches pendant 30 jours.", "En avril, conserver les fiches pendant 20 jours."),
            ("In 2011, stores opened for 8 hours.", "In 2023, stores opened for 9 hours."),
            ("# Version 5\nClose after 8 hours.", "# Version 6\nClose after 12 hours."),
            ("---\nenvironment: test\n---\nWait 8 seconds.", "---\nenvironment: prod\n---\nWait 20 seconds."),
            ("| Hour | Packages |\n| --- | --- |\n| 08:00 | 9 |", "| Hour | Packages |\n| --- | --- |\n| 09:00 | 12 |"),
            ("The office must archive records. Photographs stay here.", "Photographs may leave without a receipt."),
        ] {
            XCTAssertTrue(try differences(left, right).isEmpty, left)
        }
    }

    func testQuestionIsSpecificSearchableAndDoesNotSharePrivateSourceContent() async throws {
        let root = try folder([
            "A.md": "---\nowner: Logistics\n---\nDeliver parcels within 4 hours.\n\nPrivate details here.",
            "B.md": "Deliver parcels within 6 hours.",
        ])
        let first = try KnowledgeIndex.scan(root: root)
        let issue = try XCTUnwrap(first.issues.first { $0.kind == .changedCopy })
        var item = try XCTUnwrap(TeamQuestion(issue: issue, root: root))
        XCTAssertEqual(item.suggestedOwner, "Logistics")
        XCTAssertTrue(item.suggestedQuestion.contains("Deliver parcels"))
        XCTAssertEqual(item.sourcePaths, "A.md · B.md")
        XCTAssertTrue(item.suggestedQuestion.contains("4 hours"))
        XCTAssertTrue(item.suggestedQuestion.contains("6 hours"))
        item.owner = try XCTUnwrap(item.suggestedOwner)
        let question = try XCTUnwrap(
            item.proposal(author: "Em", text: item.suggestedQuestion, action: .reply, checked: false))
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        try question.save(grant: grant, checkout: nil)
        let records = try await KnowledgeSession().questions(in: root, authorizedBy: grant)
        let saved = try XCTUnwrap(TeamQuestions.matching("logistics", in: records).first)
        XCTAssertEqual(saved.question, question.question)
        XCTAssertTrue(saved.shareText.contains("B.md"))
        XCTAssertFalse(saved.shareText.contains("Private details"))
        XCTAssertFalse(saved.shareText.contains(root.path))
        XCTAssertFalse(saved.shareText.contains("<!--"))
        try Data("---\nowner: Dispatch\n---\nDeliver parcels within 6 hours.".utf8)
            .write(to: root.appendingPathComponent("B.md"))
        let next = try KnowledgeIndex.scan(root: root, previous: first)
        let revised = try XCTUnwrap(next.issues.first { $0.id == issue.id })
        XCTAssertNotEqual(issue.fingerprint, revised.fingerprint)
        XCTAssertNil(TeamQuestion(issue: revised, root: root)?.suggestedOwner)
        XCTAssertTrue(try XCTUnwrap(next.team.records.first).needsCheck)
    }

    func testPrivateQuestionNeedsNoOwnerOrAuthorAndNeverCreatesAFolderRecord() throws {
        let root = try folder([
            "A.md": "Archive documents after 8 days.",
            "B.md": "Archive documents after 16 days.",
        ])
        let issue = try XCTUnwrap(try KnowledgeIndex.scan(root: root).issues.first { $0.kind == .changedCopy })
        let draft = try XCTUnwrap(TeamQuestion(issue: issue, root: root))
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        XCTAssertTrue(draft.owner.isEmpty)
        XCTAssertTrue(draft.askedBy.isEmpty)
        for _ in 0..<2 {
            try draft.savePrivate(draft.suggestedQuestion, grant: grant, checkout: nil)
        }
        let notes = try CommentCollection.load(root: root, document: nil)
        XCTAssertEqual(notes.count, 1)
        let note = try XCTUnwrap(notes.first)
        XCTAssertEqual(note.note.intent, .question)
        XCTAssertEqual(note.note.anchor.quote, issue.source.quote)
        XCTAssertEqual(note.note.comment, draft.suggestedQuestion)
        XCTAssertFalse(FileManager.default.fileExists(atPath: draft.file.path))
        try Data("Use the manual.".utf8).write(to: root.appendingPathComponent("B.md"))
        XCTAssertThrowsError(try draft.savePrivate("What now?", grant: grant, checkout: nil))
    }

    func testChangedDefinitionFindsImmediateReadersEvenWithoutGit() throws {
        let root = try folder([
            "C.md": "Archive after 6 months.",
            "B.md": "Read the [retention rule](C.md).\n\n- [ ] Check the archive.",
            "A.md": "[Instructions](B.md)",
        ])
        let first = try KnowledgeIndex.scan(root: root)
        let definition = root.appendingPathComponent("C.md")
        try Data("Archive after 8 months.".utf8).write(to: definition)
        let second = try KnowledgeIndex.scan(root: root, previous: first)
        XCTAssertEqual(second.edits(since: first), [definition.path])
        let paths = second.affected(by: second.edits(since: first))
        XCTAssertEqual(paths, [definition.path, root.appendingPathComponent("B.md").path])
        try FileManager.default.removeItem(at: definition)
        let third = try KnowledgeIndex.scan(root: root, previous: second)
        XCTAssertTrue(third.issues.contains { $0.kind == .missingLink })
        XCTAssertEqual(third.affected(by: third.edits(since: second)), paths)
    }

    func testContinueExtendsScanWithoutLosingEarlierTasksOrSilentlyExpandingRefresh() throws {
        let root = try folder()
        let count = KnowledgeWindow.batchSize + 1
        for index in 0..<count {
            try Data("- [ ] Check shipment \(index)".utf8).write(to: root.appendingPathComponent("\(index).md"))
        }
        let first = try KnowledgeIndex.scan(root: root)
        XCTAssertTrue(first.coverage.moreFiles)
        let unchanged = try KnowledgeIndex.scan(root: root, previous: first)
        XCTAssertEqual(first.generation, unchanged.generation)
        let more = try KnowledgeIndex.scan(root: root, previous: unchanged, action: .more)
        XCTAssertFalse(more.coverage.partial)
        let tasks = more.issues.filter { $0.kind == .task }
        XCTAssertEqual(Set(tasks.map { $0.source.url }).count, count)
        XCTAssertTrue(Set(first.issues.map(\.id)).isSubset(of: Set(tasks.map(\.id))))
        XCTAssertTrue(try KnowledgeIndex.scan(root: root, previous: more, action: .restart).coverage.moreFiles)
    }

    func testSavedQuestionRemainsDiscoverableWhenTheFolderGrows() throws {
        let root = try folder([
            "A.md": "Retain recordings for 8 days.",
            "B.md": "Retain recordings for 12 days.",
        ])
        let issue = try XCTUnwrap(try KnowledgeIndex.scan(root: root).issues.first { $0.kind == .changedCopy })
        var draft = try XCTUnwrap(TeamQuestion(issue: issue, root: root))
        draft.owner = "Records"
        let record = try XCTUnwrap(
            draft.proposal(author: "Em", text: draft.suggestedQuestion, action: .reply, checked: false))
        try record.save(grant: XCTUnwrap(ProjectFolderIdentity(root)), checkout: nil)
        // Simulate a small batch. Only the discussion, never its unchecked
        // evidence, can be available before the next batch.
        let inventory = try RelatedPassageInventory.scan(root: root, review: KnowledgeWindow(capacity: 1))
        XCTAssertTrue(inventory.coverage.moreFiles)
        XCTAssertEqual(inventory.documents.map(\.file), [record.file])
        let library = try PassageLibrary(
            root: root, documents: inventory.documents, coverage: inventory.coverage, previous: nil)
        let saved = try XCTUnwrap(TeamQuestions(library: library).records.first)
        XCTAssertEqual(saved.question, record.question)
        XCTAssertFalse(saved.available)
    }

    func testCoverageListsOnlyVisibleAdmittedFilesRelativeToTheReviewedFolder() throws {
        let root = try folder()
        let guides = root.appendingPathComponent("Guides", isDirectory: true)
        try FileManager.default.createDirectory(at: guides, withIntermediateDirectories: false)
        let invalid = Data([0xFF, 0xFE, 0xFF])
        let unreadable = guides.appendingPathComponent("Encoding.md")
        try invalid.write(to: unreadable)
        try invalid.write(to: root.appendingPathComponent(".private.md"))
        try invalid.write(to: root.appendingPathComponent("Other.bin"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("Alias.md"), withDestinationURL: unreadable)
        let long = guides.appendingPathComponent("Long.md")
        try Data(String(repeating: "x\n", count: 5000).utf8).write(to: long)
        let review = try KnowledgeIndex.scan(root: root)
        XCTAssertTrue(review.coverage.partial)
        XCTAssertEqual(review.skippedFiles, ["Guides/Encoding.md"])
        XCTAssertEqual(review.partialFiles, ["Guides/Long.md"])
        XCTAssertTrue(try RelatedPassageInventory.scan(root: root).skipped.isEmpty)
        try Data("Restored.".utf8).write(to: unreadable)
        try Data("Complete.".utf8).write(to: long)
        let updated = try KnowledgeIndex.scan(root: root, previous: review)
        XCTAssertTrue(updated.skippedFiles.isEmpty)
        XCTAssertTrue(updated.partialFiles.isEmpty)
    }
}
