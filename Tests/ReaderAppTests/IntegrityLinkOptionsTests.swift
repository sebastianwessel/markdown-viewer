import Foundation
import XCTest

@testable import ReaderApp

final class IntegrityLinkOptionsTests: XCTestCase {
    private func suggestions(
        _ kind: KnowledgeIndex.Kind, before: [String: String], after: [String: String]
    ) throws -> [String] {
        let root = URL(fileURLWithPath: "/archive", isDirectory: true)
        func data(_ texts: [String: String]) -> [URL: Data] {
            Dictionary(uniqueKeysWithValues: texts.map { (root.appendingPathComponent($0.key), Data($0.value.utf8)) })
        }
        let report = try KnowledgeIntegrity.compare(root: root, before: data(before), after: data(after))
        let issue = try XCTUnwrap(report.issues.first(where: { $0.kind == kind }))
        return IntegrityLinkOptions.suggestions(for: issue, report: report).map(\.change.replacement)
    }

    func testMovedPageOnlyReplacesTheIntendedDestination() throws {
        let sentence = "🚚 [Route](Route.md#docks \"Arrival\") or [Help](Help.md)."
        let page = "# Docks\nUse the eastern loading bay."
        let before = ["Guide.md": sentence, "Route.md": page, "Help.md": "# Help"]
        var current = ["Guide.md": sentence, "New site/Entry.md": page, "Help.md": "# Help"]
        XCTAssertEqual(
            try suggestions(.missingLink, before: before, after: current),
            ["🚚 [Route](New%20site/Entry.md#docks \"Arrival\") or [Help](Help.md)."])
        current["Other.md"] = page
        XCTAssertTrue(try suggestions(.missingLink, before: before, after: current).isEmpty)
    }

    func testRenamedHeadingRequiresUniqueSectionText() throws {
        let line = "Voir [le tarif](tickets.md#prix) pour demain."
        let was = ["guide.md": line, "tickets.md": "## Prix\nUn billet coûte 10 €."]
        var now = ["guide.md": line, "tickets.md": "## Tarif normal\nUn billet coûte 10 €."]
        XCTAssertEqual(
            try suggestions(.missingHeading, before: was, after: now),
            ["Voir [le tarif](tickets.md#tarif-normal) pour demain."])
        now["tickets.md"]! += "\n## Autre tarif\nUn billet coûte 10 €."
        XCTAssertTrue(try suggestions(.missingHeading, before: was, after: now).isEmpty)
    }

    func testWikiAliasOffersExplicitTargetsAndPreservesLabel() throws {
        let note = "See [[Policy|terms]] for collection."
        let was = ["Guide.md": note, "north/Policy.md": "Northern desk"]
        let now = was.merging(["south/Policy.md": "Southern desk"]) { old, _ in old }
        XCTAssertEqual(
            try suggestions(.ambiguous, before: was, after: now),
            ["See [[north/Policy.md|terms]] for collection.", "See [[south/Policy.md|terms]] for collection."])
    }

    func testRestoredAndRenamedSectionsOnTheSamePageHaveDistinctDestinations() throws {
        let root = URL(fileURLWithPath: "/archive", isDirectory: true)
        let guide = root.appendingPathComponent("Guide.md")
        let policy = root.appendingPathComponent("Policy.md")
        let original = "# Visits\n\n## Fees\nPay on arrival.\n\n## Waiting\nTake a seat."
        let updated = original.replacingOccurrences(of: "Waiting", with: "Waiting area")
        let report = try KnowledgeIntegrity.compare(
            root: root,
            before: [guide: Data("[Details](Policy.md#fees)".utf8), policy: Data(original.utf8)],
            after: [guide: Data("[Details](Policy.md#waiting)".utf8), policy: Data(updated.utf8)])
        let issue = try XCTUnwrap(report.issues.first { $0.kind == .missingHeading })
        let options = IntegrityLinkOptions.suggestions(for: issue, report: report)
        XCTAssertEqual(options.compactMap { $0.target.section?.title }, ["Fees", "Waiting area"])
        XCTAssertEqual(
            options.map { $0.target.address(relativeTo: root) }, ["Policy.md#fees", "Policy.md#waiting-area"])
        XCTAssertEqual(
            options.map(\.change.replacement), ["[Details](Policy.md#fees)", "[Details](Policy.md#waiting-area)"])
    }

    func testRestorationRequiresOnlyTargetChangedAndStillResolves() throws {
        let original = "Read [the handbook](manual.md)."
        let typo = "Read [the handbook](manuals.md)."
        let before = ["Guide.md": original, "manual.md": "Procedures"]
        let current = ["Guide.md": typo, "manual.md": "Procedures"]
        XCTAssertEqual(try suggestions(.missingLink, before: before, after: current), [original])
        XCTAssertTrue(try suggestions(.missingLink, before: before, after: ["Guide.md": typo]).isEmpty)
        let unrelated = ["Guide.md": "Review [the handbook](manuals.md).", "manual.md": "Procedures"]
        XCTAssertTrue(try suggestions(.missingLink, before: before, after: unrelated).isEmpty)
    }

    func testReferenceLinkCannotChangeItsLookalikeInsideCode() throws {
        let source = "Read [guide][book] or `[example](old.md)`.\n\n[book]: old.md"
        let before = ["Index.md": source, "old.md": "Handbook contents"]
        let after = ["Index.md": source, "new.md": "Handbook contents"]
        XCTAssertTrue(try suggestions(.missingLink, before: before, after: after).isEmpty)
    }

    func testMovedDestinationRemainsPartOfApprovalEvidence() throws {
        let root = URL(fileURLWithPath: "/archive", isDirectory: true)
        let file = root.appendingPathComponent("Index.md")
        let old = root.appendingPathComponent("Storage.md")
        let new = root.appendingPathComponent("Handling.md")
        let source = Data("[Procedure](Storage.md)".utf8)
        let contents = Data("Store under cover.".utf8)
        let report = try KnowledgeIntegrity.compare(
            root: root, before: [file: source, old: contents], after: [file: source, new: contents])
        let issue = try XCTUnwrap(report.issues.first { $0.kind == .missingLink })
        let suggestion = try XCTUnwrap(IntegrityLinkOptions.suggestions(for: issue, report: report).first)
        XCTAssertEqual(suggestion.target.url, new)
        let fix = suggestion.change
        XCTAssertEqual(IntegrityLinkOptions.evidence(for: fix, in: report), [new: contents])
        let unsafe = PassageChange(source: fix.source, replacement: "[Procedure](../outside.md)")
        XCTAssertTrue(IntegrityLinkOptions.evidence(for: unsafe, in: report).isEmpty)
        let changed = try KnowledgeIntegrity.compare(
            root: root, before: [file: source, old: contents], after: [file: source, new: Data("Updated".utf8)])
        XCTAssertFalse(IntegrityRepair(issue: issue, report: report).stillOffered(in: changed, option: 0))
    }
}
