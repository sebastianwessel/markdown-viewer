import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

final class ReviewSourcesTests: XCTestCase {
    var base: URL!
    var root: URL!
    var policy: URL!
    var manual: URL!
    var archive: URL!
    var store: ReviewCheckpointStore!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .resolvingSymlinksInPath()
        root = base.appendingPathComponent("atelier", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        archive = base.appendingPathComponent("private", isDirectory: true)
        manual = root.appendingPathComponent("manuel.md")
        policy = root.appendingPathComponent("contrat.md")
        try Data("Le responsable confirme les tarifs avant livraison.\n\nPeser le colis.\n".utf8).write(to: manual)
        try Data("Le responsable valide la commande.\n".utf8).write(to: policy)
        store = ReviewCheckpointStore(root: root, directory: archive, projectGrant: root)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: base) }

    func draft(_ quote: String, file: URL? = nil, related: UUID? = nil) throws -> ReviewDraft {
        let url = file ?? manual!
        let text = try String(contentsOf: url, encoding: .utf8)
        let digest = PassageAnchor.fingerprint(text)
        let range = (text as NSString).range(of: quote)
        let anchor = try XCTUnwrap(PassageAnchor(text: text, selection: range, sourceRange: range, digest: digest))
        let source = ReviewSource(digest: digest, range: range, side: "current")
        var note = ReviewNote(anchor: anchor, comment: "Est-ce exact ?", intent: .question, source: source)
        note.relatedID = related
        return ReviewDraft(url: url, note: note, source: text)
    }

    @MainActor
    func testUpstreamOnlyChangeReopensLinkedDiscussionAndPreservesEarlierDecision() throws {
        let first = try draft("confirme les tarifs avant livraison")
        let linked = try draft("responsable", related: first.id)
        let other = try draft("Peser")
        let original = try store.capture([first, linked, other])
        try store.track(.add([policy]), for: first.id, in: original)
        XCTAssertThrowsError(try store.track(.remove("contrat.md"), for: first.id, in: original))
        var saved = try XCTUnwrap(store.latest())
        let oldRows = store.verify(&saved)
        for row in oldRows {
            saved.decisions[row.id] = .accepted
            try store.save(&saved, deciding: row)
        }
        XCTAssertFalse(store.needsReview(saved))
        try Data("Le directeur valide la commande.\n".utf8).write(to: policy)
        XCTAssertThrowsError(try store.save(&saved, deciding: oldRows[0]))
        XCTAssertTrue(store.needsReview(saved))
        let rows = store.verify(&saved)
        XCTAssertEqual(saved.decisions, [other.id: .accepted])
        XCTAssertEqual(rows[0].statusTitle, reviewSourceString("changed"))
        XCTAssertEqual(rows[1].statusTitle, reviewSourceString("changed"))
        XCTAssertEqual(rows[0].earlierDecision, .accepted)
        XCTAssertTrue(rows[0].preview(response: nil).string.contains("contrat.md"))
        XCTAssertFalse(saved.followUp(rows).contains("contrat.md"))
        XCTAssertFalse(saved.followUp(rows).contains("directeur"))
        saved.responses[first.id] = "Réponse"
        try store.save(&saved)
        saved = try XCTUnwrap(store.latest())
        XCTAssertEqual(store.verify(&saved)[0].earlierDecision, .accepted)
        for row in rows.prefix(2) {
            saved.decisions[row.id] = .accepted
            try store.save(&saved, deciding: row)
        }
        XCTAssertFalse(store.needsReview(saved))
        try store.delete(saved)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 2)
        XCTAssertTrue(try store.history().isEmpty)
    }

    func testTrackedSourcesDoNotFollowReplacementFolderAtSamePath() throws {
        let scope = store.sourceScope
        XCTAssertEqual(try scope.read([policy]).count, 1)
        try FileManager.default.moveItem(at: root, to: base.appendingPathComponent("prior"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try Data("Different project".utf8).write(to: policy)
        XCTAssertNil(scope.folder)
        XCTAssertThrowsError(try scope.read([policy]))
        XCTAssertThrowsError(try scope.inventory())
    }

    func testOnlyExplicitlyGrantedEligibleSourcesMayBeRead() throws {
        let request = try draft("tarifs")
        let original = try store.capture([request])
        let outside = base.appendingPathComponent("other.md")
        try Data("private".utf8).write(to: outside)
        let alias = root.appendingPathComponent("unsafe.md")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)
        let denied = ReviewCheckpointStore(root: root, directory: archive)
        for file in [outside, alias, manual!] {
            XCTAssertThrowsError(try store.track(.add([file]), for: request.id, in: original))
        }
        XCTAssertThrowsError(try denied.track(.add([policy]), for: request.id, in: original))
        try store.track(.add([policy]), for: request.id, in: original)
        var saved = try XCTUnwrap(store.latest())
        XCTAssertTrue(denied.verify(saved)[0].sources.unavailable)
        try FileManager.default.removeItem(at: policy)
        try FileManager.default.createSymbolicLink(at: policy, withDestinationURL: outside)
        let unavailable = store.verify(saved)[0]
        XCTAssertTrue(unavailable.sources.unavailable)
        XCTAssertNil(unavailable.sources.sources.first?.text)
        saved.decisions[request.id] = .accepted
        XCTAssertThrowsError(try store.save(&saved, deciding: unavailable))
    }

    func testNewMentionIsALeadOnlyAndDueDateReopensAnUnchangedTask() throws {
        let request = try draft("confirme les tarifs avant livraison")
        let original = try store.capture([request])
        try store.track(.findNew(true), for: request.id, in: original)
        var saved = try XCTUnwrap(store.latest())
        let row = store.verify(&saved)[0]
        saved.decisions[row.id] = .accepted
        try store.save(&saved, deciding: row)
        try Data("L’agence confirme les tarifs avant livraison.".utf8)
            .write(to: root.appendingPathComponent("brief.md"))
        try Data("Les tarifs mensuels.".utf8).write(to: root.appendingPathComponent("unrelated.md"))
        let matches = store.verify(&saved)[0]
        XCTAssertEqual(matches.sources.suggestions, ["brief.md"])
        XCTAssertTrue(matches.sources.sources.isEmpty)
        XCTAssertEqual(saved.decisions[request.id], .accepted)
        XCTAssertFalse(store.needsReview(saved))
        try store.track(.revisit(Date(timeIntervalSinceNow: -180)), for: request.id, in: saved)
        saved = try XCTUnwrap(store.latest())
        XCTAssertTrue(store.needsReview(saved))
        XCTAssertTrue(store.verify(&saved)[0].sources.due)
        XCTAssertNil(saved.decisions[request.id])
    }

    func testAtlasChangeOutsideTheReviewIsRechecked() throws {
        let atlas = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
        try Data(contentsOf: atlas.appendingPathComponent("operations/rollout.md")).write(to: manual)
        let decision = try String(contentsOf: atlas.appendingPathComponent("decisions/002-alarm.md"), encoding: .utf8)
        try Data(decision.utf8).write(to: policy)
        let request = try draft("five consecutive minutes")
        let review = try store.capture([request])
        try store.track(.add([policy]), for: request.id, in: review)
        var checkpoint = try XCTUnwrap(store.latest())
        let row = store.verify(&checkpoint)[0]
        checkpoint.decisions[row.id] = .accepted
        try store.save(&checkpoint, deciding: row)
        try Data(decision.replacingOccurrences(of: "exceeds", with: "is at least").utf8).write(to: policy)
        let changed = store.verify(&checkpoint)[0]
        XCTAssertEqual(changed.status, .unchanged)
        XCTAssertTrue(changed.sources.changed)
        XCTAssertEqual(changed.earlierDecision, .accepted)
    }

    func testPreTrackingHistoryRetainsOriginalFingerprintAndReviewOnReopen() throws {
        let request = try draft("tarifs")
        var saved = try store.capture([request])
        let first = store.verify(saved)[0]
        saved.decisions[request.id] = .accepted
        try store.save(&saved, deciding: first)
        let urls = try XCTUnwrap(FileManager.default.enumerator(at: archive, includingPropertiesForKeys: nil))
        let files = try XCTUnwrap(urls.allObjects as? [URL])
        XCTAssertFalse(files.contains { $0.pathExtension == "sources" })
        let state = try XCTUnwrap(files.first { $0.pathExtension == "state" })
        let legacy = try Data(contentsOf: state)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["revision", "decisions", "responses", "fingerprints"])
        let reopened = try XCTUnwrap(store.latest())
        XCTAssertFalse(store.needsReview(reopened))
        XCTAssertEqual(store.verify(reopened)[0].fingerprint, first.fingerprint)
        try store.track(.add([policy]), for: request.id, in: reopened)
        // Simulate a version that only knows the old .state file.
        try legacy.write(to: state, options: .atomic)
        var rechecked = try XCTUnwrap(store.latest())
        let row = store.verify(&rechecked)[0]
        XCTAssertEqual(row.sources.sources.first?.path, "contrat.md")
        XCTAssertEqual(row.earlierDecision, .accepted)
        XCTAssertNil(rechecked.decisions[request.id])
    }
}
