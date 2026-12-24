import Foundation
import XCTest

@testable import ReaderApp

final class KnowledgeIntegrityTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func bytes(_ text: String) -> Data { Data(text.utf8) }

    func testChangedRuleAndItsOriginalWordingRemainAnchoredThroughAnUnrelatedEdit() throws {
        let root = try folder()
        let card = root.appendingPathComponent("Counter.md")
        let manual = root.appendingPathComponent("Manual.md")
        let original = "Refrigerate samples within 15 minutes."
        let changed = "Refrigerate samples within 50 minutes."
        let old = bytes("# Sampling\r\n\r\n\(original)\r\n")
        let new = bytes("# Sampling\r\n\r\n\(changed)\r\n")
        try bytes(original).write(to: manual)
        try new.write(to: card)
        let report = try KnowledgeIntegrity.check(
            root: root, changes: [.init(url: card, before: old, after: new)])
        XCTAssertFalse(report.partial)
        XCTAssertEqual(report.issues.map(\.kind), [.changedCopy])
        let issue = try XCTUnwrap(report.issues.first)
        let rows = [issue.source] + issue.related
        XCTAssertEqual(rows.filter(report.changed).map(\.url), [card])
        XCTAssertEqual(rows.compactMap { report.previous(for: $0)?.quote }, [original])
        try bytes("🍏\n" + original).write(to: manual)
        let updated = try report.rechecking(index: KnowledgeIndex.scan(root: root))
        XCTAssertEqual(updated.issues.map(\.kind), [.changedCopy])
        try old.write(to: card)
        let corrected = try updated.rechecking(index: KnowledgeIndex.scan(root: root))
        XCTAssertTrue(corrected.issues.isEmpty)
    }

    func testOnlyNewEvidenceAndNoIntermediateStatesFromGroupedSaves() throws {
        let root = try folder()
        let left = root.appendingPathComponent("Lab.md")
        let right = root.appendingPathComponent("Field.md")
        let limit = "Allow the instrument to warm up for 7 hours."
        let revised = "Allow the instrument to warm up for 9 hours."
        let oldLeft = bytes("[Paper](old.md)\n\(limit)")
        let newLeft = bytes("A new introduction.\n\n[Paper](old.md)\n\(revised)")
        let oldRight = bytes(limit)
        let newRight = bytes(revised)
        try newLeft.write(to: left)
        try newRight.write(to: right)
        let result = try KnowledgeIntegrity.check(
            root: root,
            changes: [
                .init(url: left, before: oldLeft, after: newLeft),
                .init(url: right, before: oldRight, after: newRight),
            ])
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertEqual(result.index.issues.filter { $0.kind == .missingLink }.map(\.title), ["old.md"])
        XCTAssertTrue(result.resolved.isEmpty)
        let noChange = try KnowledgeIntegrity.check(
            root: root,
            changes: [
                .init(url: left, before: newLeft, after: oldLeft), .init(url: left, before: oldLeft, after: newLeft),
            ])
        XCTAssertTrue(noChange.issues.isEmpty)
        XCTAssertFalse(noChange.partial)
    }

    func testSameNumberWithDifferentBoundariesRemainsAReviewableDecision() throws {
        let root = try folder()
        let north = root.appendingPathComponent("Safety.md")
        let south = root.appendingPathComponent("Equipment.md")
        let strict = "Close the room if humidity stays above 42% for 8 minutes."
        let inclusive = "Close the room if humidity stays at least 42% for 8 minutes."
        let before = [north: bytes(strict), south: bytes(strict)]
        func check(_ alternative: String) throws -> KnowledgeIntegrity {
            try .compare(root: root, before: before, after: [north: bytes(strict), south: bytes(alternative)])
        }
        let finding = try check(inclusive)
        XCTAssertEqual(finding.issues.map(\.kind), [.changedCopy])
        XCTAssertEqual(KnowledgeRule.alternatives(in: [strict, inclusive]), ["above 42%", "at least 42%"])
        XCTAssertEqual(IntegrityRepair.aligned(target: strict, reference: inclusive), inclusive)
        XCTAssertEqual(
            KnowledgeRule.alternatives(in: ["Kühlen bei < 12 °C.", "Kühlen bei ≤ 12 °C."]),
            ["< 12 °C", "≤ 12 °C"])
        XCTAssertTrue(try check(strict.replacing("above", with: ">")).issues.isEmpty)
        XCTAssertTrue(try check(inclusive.replacing("humidity", with: "occupancy")).issues.isEmpty)
        XCTAssertNil(KnowledgeRule.alternatives(in: [strict, inclusive.replacing("8 minutes", with: "6 minutes")]))
    }

    func testMissingFieldCanRestoreEarlierValueOnlyForTheSameField() throws {
        let root = try folder()
        let card = root.appendingPathComponent("Access.md")
        for earlier in ["Badge issuer: Front desk", "Locker key: Front desk"] {
            let report = try KnowledgeIntegrity.compare(
                root: root, before: [card: bytes(earlier)],
                after: [card: bytes("Badge issuer: TBD")])
            let issue = try XCTUnwrap(report.issues.first)
            let choice = report.restoration(for: issue)
            XCTAssertEqual(choice?.previous.quote, earlier.hasPrefix("Badge") ? earlier : nil)
        }
    }

    func testExistingMissingDestinationOnSameLineDoesNotHideASecondLoss() throws {
        let root = try folder()
        let guide = root.appendingPathComponent("Handbook.md")
        let linked = root.appendingPathComponent("Course.md")
        let text = bytes("[Hours](hours.md) · [Course](Course.md)")
        let report = try KnowledgeIntegrity.compare(
            root: root, before: [guide: text, linked: bytes("Orientation")], after: [guide: text])
        XCTAssertEqual(report.issues.map(\.title), ["Course.md"])
    }

    func testExistingReviewKeepsItsOwnEvidenceAndInvalidatesAnOldChoiceWhenASourceChanges() throws {
        let root = try folder()
        let first = root.appendingPathComponent("Desk.md")
        let second = root.appendingPathComponent("Roster.md")
        let other = root.appendingPathComponent("Notes.md")
        try bytes("Keep vouchers for 7 days.").write(to: first)
        try bytes("Keep vouchers for 8 days.").write(to: second)
        let saved = try KnowledgeIndex.scan(root: root)
        let issue = try XCTUnwrap(saved.issues.first { $0.kind == .changedCopy })
        let report = try XCTUnwrap(KnowledgeIntegrity.review(issue, in: saved))
        XCTAssertTrue(report.existing)
        XCTAssertFalse(report.changed(issue.source))
        XCTAssertNil(report.restoration(for: issue))
        let plan = IntegrityRepair(issue: issue, report: report)
        XCTAssertEqual(plan.options.count, 2)

        try bytes("Mailroom: TBD").write(to: other)
        let refreshed = try report.rechecking(index: KnowledgeIndex.scan(root: root))
        XCTAssertEqual(refreshed.issues.map(\.fingerprint), [issue.fingerprint])
        XCTAssertTrue(plan.stillOffered(in: refreshed, option: 0))
        try bytes("Keep vouchers for 8 days.\n\nThis applies only during the pilot.").write(to: second)
        let stale = try refreshed.rechecking(index: KnowledgeIndex.scan(root: root))
        XCTAssertNil(KnowledgeIntegrity.review(issue, in: stale.index))
        XCTAssertTrue(stale.issues.isEmpty)
        XCTAssertTrue(stale.resolved.isEmpty)
        XCTAssertFalse(plan.stillOffered(in: stale, option: 0))
    }

    func testRemovedTargetAndRenamedAnchorAffectUntouchedReader() throws {
        let root = try folder()
        let contents = root.appendingPathComponent("Manual.md")
        let target = root.appendingPathComponent("Vault.md")
        let old = bytes("# Schließen\nZwei Personen sind erforderlich.")
        let new = bytes("# Verriegeln\nZwei Personen sind erforderlich.")
        try bytes("[Tür](Vault.md#schließen)").write(to: contents)
        try new.write(to: target)
        let first = try KnowledgeIntegrity.check(
            root: root, changes: [.init(url: target, before: old, after: new)])
        XCTAssertEqual(first.issues.map(\.kind), [.missingHeading])
        XCTAssertEqual(first.issues.first?.source.url, contents)
        try FileManager.default.removeItem(at: target)
        let second = try KnowledgeIntegrity.check(
            root: root, changes: [.init(url: target, before: old, after: nil)], previous: first.index)
        XCTAssertEqual(second.issues.map(\.kind), [.missingLink])
        XCTAssertEqual(second.issues.first?.source.url, contents)
        try old.write(to: target)
        let third = try KnowledgeIntegrity.check(
            root: root, changes: [.init(url: target, before: nil, after: old)], previous: second.index)
        XCTAssertTrue(third.issues.isEmpty)
        XCTAssertEqual(third.resolved.map(\.kind), [.missingLink])
    }

    func testNoDiskSubstitutionForOutgoingChangesAndNoAssumptionOfAbsenceWhenPartial() throws {
        let root = try folder()
        let document = root.appendingPathComponent("Instruction.md")
        let terms = root.appendingPathComponent("Policy.md")
        let initial = bytes("Keep storage logs for 6 hours.")
        let outgoing = bytes("Keep storage logs for 8 hours.")
        try outgoing.write(to: terms)
        let result = try KnowledgeIntegrity.compare(
            root: root,
            before: [document: initial, terms: initial], after: [document: outgoing, terms: initial])
        XCTAssertEqual(result.issues.map(\.kind), [.changedCopy])
        XCTAssertEqual(result.index.library.pages[terms]?.bytes, initial)
        let disk = try KnowledgeIndex.scan(root: root, previous: result.index)
        XCTAssertEqual(disk.library.pages[terms]?.bytes, outgoing)
        XCTAssertNil(disk.library.pages[document])

        let links = bytes("[missing](none.md)\n[diagram](photo.mmd)\n[image](picture.png)")
        let incomplete = try KnowledgeIntegrity.compare(
            root: root, before: [:], after: [document: links], partial: true)
        XCTAssertTrue(incomplete.partial)
        XCTAssertTrue(incomplete.issues.isEmpty)
        let complete = try KnowledgeIntegrity.compare(root: root, before: [:], after: [document: links])
        XCTAssertEqual(complete.issues.map(\.title), ["none.md"])
    }

    func testOnlyExplicitGapsAndRequiredTableValuesAreRaised() throws {
        let root = try folder()
        let page = root.appendingPathComponent("Desk.md")
        let new = """
            Desk lead: TBD
            Witness (required):
            A perfectly ordinary label:
            - Read the procedure.
            - [ ] Ask who should sign.

            | Step | Responsable (obligatoire) | Another person |
            | --- | --- | --- |
            | Receive |  | Erin |
            | Verify | Mary |  |

            ~~~text
            Example: TODO
            ~~~
            <!-- Contact: TBD -->
            Vale todo
            """
        let report = try KnowledgeIntegrity.compare(root: root, before: [:], after: [page: bytes(new)])
        XCTAssertEqual(report.issues.map(\.kind), [.gap, .gap, .gap])
        XCTAssertEqual(
            report.issues.map(\.source.quote),
            ["Desk lead: TBD", "Witness (required):", "| Receive |  | Erin |"])
        XCTAssertEqual(
            report.issues.last?.related.first?.quote, "| Step | Responsable (obligatoire) | Another person |")
    }

    func testLostLinkedSectionCanRestoreExactUnicodeTextWithoutTouchingNeighbors() throws {
        let root = try folder()
        let reader = root.appendingPathComponent("Guide.md")
        let target = root.appendingPathComponent("Depot.md")
        let link = bytes("[Notes](Depot.md#préparer)")
        let original = "# Préparer\r\n\r\n🌿 Mettre le sceau.\r\n\r\n# Fin\r\nSigner."
        let edited = "# Préparer\r\n\r\n# Fin\r\nSigner."
        let report = try KnowledgeIntegrity.compare(
            root: root,
            before: [reader: link, target: bytes(original)], after: [reader: link, target: bytes(edited)])
        XCTAssertEqual(report.issues.map(\.kind), [.gap])
        let issue = try XCTUnwrap(report.issues.first)
        XCTAssertEqual(issue.related.first?.url, reader)
        let restore = try XCTUnwrap(report.restoration(for: issue))
        XCTAssertEqual(restore.source.url, target)
        let restored = (edited as NSString).replacingCharacters(in: restore.source.range, with: restore.previous.quote)
        XCTAssertEqual(bytes(restored), bytes(original))
        let unrelated = try KnowledgeIntegrity.compare(
            root: root, before: [target: bytes(original)], after: [target: bytes(edited)])
        XCTAssertTrue(unrelated.issues.isEmpty)
    }

    func testMissingUnitAndLostEvidenceNeverInventAUnit() throws {
        let root = try folder()
        let page = root.appendingPathComponent("Service.md")
        let supporting = root.appendingPathComponent("Conventions.md")
        let text = bytes("Set the transfer timeout to 17.\n\n[Conventions](Conventions.md)")
        let old = bytes("The transfer timeout is measured in hours.\nThe office is closed.")
        let new = bytes("The office is closed.")
        let report = try KnowledgeIntegrity.compare(
            root: root, before: [page: text, supporting: old], after: [page: text, supporting: new])
        XCTAssertEqual(report.issues.map(\.kind), [.gap])
        XCTAssertTrue(report.index.fixes.isEmpty)
        let issue = try XCTUnwrap(report.issues.first)
        XCTAssertEqual(issue.source.quote, "Set the transfer timeout to 17.")
        let restore = try XCTUnwrap(report.restoration(for: issue))
        XCTAssertEqual(restore.source.url, supporting)
        XCTAssertEqual(restore.previous.quote, "The transfer timeout is measured in hours.\n")
        let prior = try KnowledgeIntegrity.compare(root: root, before: [:], after: [page: text, supporting: old])
        XCTAssertEqual(prior.issues.map(\.kind), [.clarification])
    }

    func testEmptyPageRepairsRequireOneTargetAndDoNotDuplicateAMissingDefinition() throws {
        let root = try folder()
        let reader = root.appendingPathComponent("Checklist.md")
        let office = root.appendingPathComponent("Office.md")
        let floor = root.appendingPathComponent("Floor.md")
        let links = bytes("[Office](Office.md) and [Floor](Floor.md)")
        let empty = try KnowledgeIntegrity.compare(
            root: root,
            before: [reader: links, office: bytes("Lock the safe."), floor: bytes("Lock the door.")],
            after: [reader: links, office: Data(), floor: Data()])
        XCTAssertEqual(Set(empty.issues.map(\.title)), ["Office.md", "Floor.md"])
        for issue in empty.issues { XCTAssertNil(empty.restoration(for: issue)) }

        let link = bytes("[Floor](Floor.md)")
        let single = try KnowledgeIntegrity.compare(
            root: root,
            before: [reader: link, floor: bytes("Lock the door.")], after: [reader: link, floor: Data()])
        let option = try XCTUnwrap(single.restoration(for: XCTUnwrap(single.issues.first)))
        XCTAssertEqual(option.source.url, floor)
        XCTAssertEqual(option.source.range, NSRange(0..<0))
        XCTAssertEqual(option.previous.quote, "Lock the door.")

        let instruction = bytes("Set the transfer timeout to 17.\n\n[Office](Office.md)")
        let definition = "The transfer timeout is measured in hours."
        let removed = try KnowledgeIntegrity.compare(
            root: root,
            before: [reader: instruction, office: bytes(definition)], after: [reader: instruction, office: Data()])
        XCTAssertEqual(removed.issues.map(\.source.quote), ["Set the transfer timeout to 17."])
        let restored = try XCTUnwrap(removed.restoration(for: XCTUnwrap(removed.issues.first)))
        XCTAssertEqual(restored.source.url, office)
        XCTAssertEqual(restored.previous.quote, definition)
    }

    func testStaleOrOutsideFilesNeverEnterTheEarlierReviewAndDoNotClaimResolution() throws {
        let root = try folder()
        let file = root.appendingPathComponent("Rules.md")
        let outside = root.deletingLastPathComponent().appendingPathComponent("Outside.md")
        let hidden = root.appendingPathComponent(".hidden.md")
        let actual = bytes("Who: TBD")
        try actual.write(to: file)
        try actual.write(to: hidden)
        let result = try KnowledgeIntegrity.check(
            root: root,
            changes: [
                .init(url: file, before: bytes("Who: Curtis"), after: bytes("Who: Gale")),
                .init(url: hidden, before: bytes("Who: Ken"), after: actual),
                .init(url: outside, before: bytes("Who: Drew"), after: nil),
            ])
        XCTAssertTrue(result.partial)
        XCTAssertEqual(result.baseline.library.pages[file]?.bytes, actual)
        XCTAssertNil(result.baseline.library.pages[hidden])
        XCTAssertNil(result.baseline.library.pages[outside])
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertTrue(result.resolved.isEmpty)
        XCTAssertThrowsError(try result.rechecking(index: KnowledgeIndex.scan(root: folder())))
    }
}
