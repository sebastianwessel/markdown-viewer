import Foundation
import ReaderRendering
import XCTest

@testable import ReaderApp

final class ReviewCheckpointTests: XCTestCase {
    private var workspace: URL!
    private var root: URL!
    private var file: URL!
    private var store: ReviewCheckpointStore!

    override func setUpWithError() throws {
        workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        root = workspace.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        file = root.appendingPathComponent("doc.md")
        store = ReviewCheckpointStore(root: root, directory: workspace.appendingPathComponent("private"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: workspace)
    }

    private func draft(
        _ text: String, _ quote: String, url: URL? = nil, side: String = "current",
        intent: ReviewIntent = .change
    ) throws -> ReviewDraft {
        let digest = PassageAnchor.fingerprint(text)
        let range = (text as NSString).range(of: quote)
        let anchor = try XCTUnwrap(PassageAnchor(text: text, selection: range, sourceRange: range, digest: digest))
        let source = ReviewSource(digest: digest, range: range, side: side)
        let note = ReviewNote(anchor: anchor, comment: "Please check this.", intent: intent, source: source)
        return ReviewDraft(url: url ?? file, note: note, source: text)
    }

    @MainActor
    func testAtlasLinkedPassageReopensOnlyItsDiscussionAndRejectsStalePreview() throws {
        let atlas = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas/operations")
        let rollback = try String(contentsOf: atlas.appendingPathComponent("rollback.md"), encoding: .utf8)
        let rollout = try String(contentsOf: atlas.appendingPathComponent("rollout.md"), encoding: .utf8)
        let plan = root.appendingPathComponent("rollout.md")
        try Data(rollback.utf8).write(to: file)
        try Data(rollout.utf8).write(to: plan)
        let rule = try draft(rollback, "above 2%")
        let linked = try draft(rollout, "exceeds", url: plan)
        let independent = try draft(rollback, "09:07 UTC")
        var note = rule.note
        note.relatedID = linked.id
        let first = ReviewDraft(url: rule.url, note: note, source: rule.source)
        var selection = ReviewSelection(root: root, drafts: [first, independent, linked])
        XCTAssertTrue(ReviewOverview(selection).text.string.contains(workspaceString("Linked requests")))
        selection.toggle(2)
        XCTAssertFalse(ReviewOverview(selection).text.string.contains("rollout.md"))
        XCTAssertFalse(selection.markdown.contains(linked.id.uuidString))
        selection.toggle(2)
        var checkpoint = try store.capture(selection.selected)
        let rows = store.verify(checkpoint)
        XCTAssertEqual(rows[0].passages.count, 2)
        XCTAssertTrue(rows[1].passages.isEmpty)
        for row in rows {
            checkpoint.decisions[row.id] = .accepted
            try store.save(&checkpoint, deciding: row)
        }
        XCTAssertFalse(store.needsReview(checkpoint))
        try Data(rollout.replacingOccurrences(of: "exceeds", with: "is at least").utf8).write(to: plan)
        XCTAssertTrue(store.needsReview(checkpoint))
        XCTAssertThrowsError(try store.save(&checkpoint, deciding: rows[0]))
        let fresh = store.verify(&checkpoint)
        XCTAssertEqual(checkpoint.decisions, [independent.id: .accepted])
        XCTAssertEqual(fresh[0].statusTitle, workspaceString("Check linked passages"))
        XCTAssertTrue(fresh[0].preview(response: nil).string.contains("is at least"))
        XCTAssertEqual(
            ReviewDiscussion.groups([
                (rule.id, linked.id), (linked.id, independent.id),
                (independent.id, rule.id),
            ]), [[0, 1, 2]])
    }

    func testHandoffUsesActualBytesAndSeparatesUnrequestedEdits() throws {
        let source = "Already dirty.\r\n\r\n🦊 [Guide](old.md)\r\n\r\nOther.\r\n"
        try Data(source.utf8).write(to: file)
        let request = try draft(source, "Guide")
        let handoff = try store.capture([request])
        XCTAssertEqual(handoff.baseline(for: "doc.md"), source)
        XCTAssertEqual(store.verify(handoff).map(\.status), [.unchanged])
        let updated = source.replacingOccurrences(of: "old.md", with: "new.md")
            .replacingOccurrences(of: "Other.", with: "Also changed.")
        try Data(updated.utf8).write(to: file)
        let rows = store.verify(handoff)
        XCTAssertEqual(rows.map(\.status), [.changed, .other])
        XCTAssertEqual(rows.first?.item?.note.id, request.note.id)
        XCTAssertEqual(rows.first?.before, "🦊 [Guide](old.md)\r\n")
        XCTAssertEqual(rows.first?.after, "🦊 [Guide](new.md)\r\n")
        XCTAssertEqual(rows.last?.after, "Also changed.\r\n")
        XCTAssertEqual(rows.last?.id, store.verify(handoff).last?.id)
        XCTAssertTrue(handoff.decisions.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), Data(updated.utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["doc.md"])
    }

    func testPriorSideAndStaleNotesNeverClaimPreexistingEdits() throws {
        let before = "Base only\n\nStill here\n"
        let handoff = "Locally modified\n\nStill here\n"
        try Data(handoff.utf8).write(to: file)
        let old = try draft(before, "Base only", side: "previous")
        let known = try draft(before, "Still here", side: "previous")
        let stale = ReviewDraft(url: file, note: try draft(before, "Base").note, source: nil)
        let checkpoint = try store.capture([old, known, stale])
        XCTAssertEqual(store.verify(checkpoint).map(\.status), [.uncertain, .unchanged, .uncertain])
        try Data("Locally modified\n\n".utf8).write(to: file)
        XCTAssertEqual(store.verify(checkpoint).map(\.status), [.uncertain, .removed, .uncertain])
    }

    func testAmbiguityAndNewDuplicateNeverAttachToSurvivor() throws {
        let text = "Same\nSame\n"
        try Data(text.utf8).write(to: file)
        let checkpoint = try store.capture([draft(text, "Same")])
        try Data("Same\n".utf8).write(to: file)
        XCTAssertEqual(store.verify(checkpoint).map(\.status), [.uncertain, .other])
        let next = try store.capture([draft("Same\n", "Same")])
        try Data(text.utf8).write(to: file)
        XCTAssertEqual(store.verify(next).map(\.status), [.uncertain, .other])
    }

    func testRejectsEscapeAndDoesNotReadThroughReplacementSymlink() throws {
        let source = "Public\n"
        try Data(source.utf8).write(to: file)
        let outside = workspace.appendingPathComponent("outside.md")
        try Data("Private\n".utf8).write(to: outside)
        XCTAssertThrowsError(try store.capture([draft("Private\n", "Private", url: outside)]))
        let checkpoint = try store.capture([draft(source, "Public")])
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(store.verify(checkpoint).first?.status, .missing)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        XCTAssertNil(store.verify(checkpoint).first?.current)
        XCTAssertThrowsError(try store.capture([draft(source, "Public")]))
    }

    func testHistoryRespondDecideReopenDeleteAndConflict() throws {
        let source = "First\n\nSecond\n"
        try Data(source.utf8).write(to: file)
        let a = try draft(source, "First", intent: .question)
        let b = try draft(source, "Second", intent: .preserve)
        let alias = workspace.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        let privateDirectory = workspace.appendingPathComponent("private")
        let same = ReviewCheckpointStore(root: alias, directory: privateDirectory)
        let other = ReviewCheckpointStore(root: workspace, directory: privateDirectory)
        var checkpoint = try store.capture([a, b], instructions: "Review terminology")
        var stale = checkpoint
        let serialized = try JSONEncoder().encode([a.id.uuidString.lowercased(): "Answered"])
        try checkpoint.importResponses(String(decoding: serialized, as: UTF8.self))
        XCTAssertEqual(checkpoint.responses, [a.id: "Answered"])
        XCTAssertTrue(checkpoint.decisions.isEmpty)
        checkpoint.decisions[a.id] = .accepted
        checkpoint.decisions[b.id] = .reopen
        try store.save(&checkpoint)
        XCTAssertThrowsError(try store.save(&stale))
        XCTAssertThrowsError(try store.staleRequests(in: stale))
        let first = try XCTUnwrap(same.history().first)
        XCTAssertEqual(first.decisions, checkpoint.decisions)
        XCTAssertEqual(first.responses, checkpoint.responses)
        XCTAssertEqual(first.instructions, checkpoint.instructions)
        XCTAssertFalse(first.followUp().contains(a.id.uuidString))
        XCTAssertTrue(first.followUp().contains(b.id.uuidString))
        XCTAssertTrue(first.followUp().contains("Review terminology"))
        XCTAssertFalse(first.followUp().contains("Answered"))
        XCTAssertFalse(first.followUp().contains(root.path))
        XCTAssertTrue(try other.history().isEmpty)
        XCTAssertTrue(other.verify(checkpoint).isEmpty)
        XCTAssertThrowsError(try other.delete(checkpoint))
        XCTAssertThrowsError(try other.save(&checkpoint))
        checkpoint.decisions[b.id] = .dismissed
        XCTAssertTrue(checkpoint.followUp().isEmpty)
        try same.save(&checkpoint)
        let newer = try same.capture([b])
        XCTAssertEqual(try store.history().map(\.id), [newer.id, checkpoint.id])
        try store.delete(checkpoint)
        XCTAssertThrowsError(try same.save(&checkpoint))
        XCTAssertThrowsError(try same.staleRequests(in: checkpoint))
        XCTAssertEqual(try same.history().map(\.id), [newer.id])
        try same.delete(newer)
        XCTAssertTrue(try store.history().isEmpty)
    }

    func testRejectsPrivateNotesAndInvalidOrPartialImports() throws {
        let source = "Topic"
        try Data(source.utf8).write(to: file)
        let request = try draft(source, source)
        XCTAssertThrowsError(try store.capture([]))
        XCTAssertThrowsError(try store.capture([request, request]))
        XCTAssertThrowsError(try store.capture([request, draft(source, source, intent: .note)]))
        var checkpoint = try store.capture([request])
        let key = request.id.uuidString
        for invalid in [
            "", "{}", "[]", "{\"\(key)\":true}", "{\"\(key)\":\" \"}",
            "{\"\(key)\":\"claim\",\"\(UUID())\":\"unknown\"}",
            "{\"\(key)\":\"\(String(repeating: "x", count: 1_048_576))\"}",
        ] {
            XCTAssertThrowsError(try checkpoint.importResponses(invalid))
            XCTAssertTrue(checkpoint.responses.isEmpty)
        }
    }

    func testRenameMustStayInsideRoot() throws {
        let source = "Original\n"
        try Data(source.utf8).write(to: file)
        let checkpoint = try store.capture([draft(source, "Original")])
        let target = root.appendingPathComponent("renamed.md")
        try FileManager.default.moveItem(at: file, to: target)
        let row = try XCTUnwrap(store.verify(checkpoint).first)
        XCTAssertEqual(row.previousPath, "doc.md")
        XCTAssertEqual(row.path, "renamed.md")
        XCTAssertEqual(row.status, .unchanged)
        try FileManager.default.moveItem(at: target, to: workspace.appendingPathComponent("outside.md"))
        XCTAssertEqual(store.verify(checkpoint).first?.status, .missing)
        XCTAssertNil(store.verify(checkpoint).first?.current)
    }

    func testAdditionalEditsAreReviewableAndNeedAFreshDecisionAfterChange() throws {
        let source = "Heading\n\nText\n"
        try Data(source.utf8).write(to: file)
        let request = try draft(source, "Text")
        var checkpoint = try store.capture([request])
        try Data(("New\n" + source).utf8).write(to: file)
        let rows = store.verify(checkpoint)
        XCTAssertEqual(rows.map(\.status), [.unchanged, .other])
        let other = try XCTUnwrap(rows.last)
        checkpoint.decisions[request.id] = .accepted
        XCTAssertTrue(checkpoint.followUp(rows).isEmpty)
        checkpoint.decisions[other.id] = .reopen
        XCTAssertTrue(checkpoint.followUp(rows).contains(other.id.uuidString))
        XCTAssertFalse(checkpoint.followUp(rows).contains("New"))
        try store.save(&checkpoint)
        try Data(("Something else\n" + source).utf8).write(to: file)
        let newer = store.verify(checkpoint)
        XCTAssertNotEqual(newer.last?.id, other.id)
        XCTAssertTrue(checkpoint.followUp(newer).isEmpty)
    }

    func testMissingAtCaptureAndDocumentRequests() throws {
        let source = "Earlier\n"
        let previous = try draft(source, "Earlier", side: "previous")
        let checkpoint = try store.capture([previous])
        XCTAssertNil(checkpoint.baseline(for: "doc.md"))
        XCTAssertEqual(store.verify(checkpoint).first?.status, .missing)
        try Data(source.utf8).write(to: file)
        XCTAssertEqual(store.verify(checkpoint).map(\.status), [.uncertain, .other])
        let document = ReviewNote(anchor: .document, comment: "Review structure", intent: .question, isDocument: true)
        let whole = try store.capture([ReviewDraft(url: file, note: document, source: source)])
        XCTAssertEqual(store.verify(whole).map(\.status), [.unchanged])
        try Data("Replacement\n".utf8).write(to: file)
        XCTAssertEqual(store.verify(whole).map(\.status), [.changed, .other])
        try Data([0xff]).write(to: file)
        XCTAssertEqual(store.verify(whole).first?.status, .uncertain)
        XCTAssertThrowsError(try store.capture([previous]))
    }

    func testLatestAndIndicatorOnlyReflectOutstandingChangesInReviewedFiles() throws {
        let source = "Read\n\nHere\n"
        try Data(source.utf8).write(to: file)
        let request = try draft(source, "Read")
        XCTAssertNil(try store.latest())
        XCTAssertTrue(try store.history().isEmpty)
        var prior = try store.capture([request])
        var latest = try store.capture([request])
        XCTAssertEqual(try store.latest()?.id, latest.id)
        prior.decisions[request.id] = .accepted
        try store.save(&prior)
        XCTAssertEqual(try store.latest()?.id, latest.id)
        try Data("Ignored".utf8).write(to: root.appendingPathComponent("unrelated.md"))
        XCTAssertFalse(store.needsReview(latest))
        try Data("Review\n\nHere\n".utf8).write(to: file)
        XCTAssertTrue(store.needsReview(latest))
        latest.decisions[request.id] = .accepted
        XCTAssertFalse(store.needsReview(latest))
        try Data("Review\n\nNew\n".utf8).write(to: file)
        XCTAssertTrue(store.needsReview(latest))
        let extra = try XCTUnwrap(store.verify(latest).last)
        latest.decisions[extra.id] = .accepted
        XCTAssertFalse(store.needsReview(latest))
        latest.decisions[extra.id] = .reopen
        XCTAssertTrue(store.needsReview(latest))
        try store.delete(latest)
        XCTAssertEqual(try store.latest()?.id, prior.id)
    }

    func testMultilinePassageAndCrossFileOrder() throws {
        let text = "a\nb\nc\nd\n"
        let second = root.appendingPathComponent("b.md")
        try Data(text.utf8).write(to: file)
        try Data(text.utf8).write(to: second)
        let request = try draft(text, "a\nb\nc")
        let otherFile = try draft(text, "b", url: second)
        let checkpoint = try store.capture([request, otherFile])
        try Data("a\nc\nd\n".utf8).write(to: file)
        try FileManager.default.moveItem(at: second, to: root.appendingPathComponent("moved.md"))
        let rows = store.verify(checkpoint)
        XCTAssertEqual(rows.map(\.id), [request.id, otherFile.id])
        XCTAssertEqual(rows.first?.status, .changed)
        XCTAssertEqual(rows.first?.after, "a\nc\n")
        XCTAssertEqual(rows.last?.path, "moved.md")
        XCTAssertTrue(checkpoint.followUp(rows).contains("moved.md"))
    }

    func testDecisionRequiresCurrentEvidenceAndExpiresWhenPassageChangesAgain() throws {
        let source = "Read\n\nHere\n"
        try Data(source.utf8).write(to: file)
        let request = try draft(source, "Read")
        var checkpoint = try store.capture([request])
        let first = try XCTUnwrap(store.verify(&checkpoint).first)
        checkpoint.decisions[request.id] = .accepted
        try Data("Review\n\nHere\n".utf8).write(to: file)
        XCTAssertThrowsError(try store.save(&checkpoint, deciding: first))
        XCTAssertTrue(try XCTUnwrap(store.latest()).decisions.isEmpty)
        let changed = try XCTUnwrap(store.verify(&checkpoint).first)
        let stale = checkpoint
        try store.save(&checkpoint, deciding: changed)
        XCTAssertThrowsError(try store.delete(stale))
        var loaded = try XCTUnwrap(store.latest())
        XCTAssertFalse(store.needsReview(loaded))
        _ = store.verify(&loaded)
        XCTAssertEqual(loaded.decisions[request.id], .accepted)
        try Data("Revised again\n\nHere\n".utf8).write(to: file)
        XCTAssertTrue(store.needsReview(loaded))
        _ = store.verify(&loaded)
        XCTAssertNil(loaded.decisions[request.id])
        try FileManager.default.removeItem(at: file)
        let missing = try XCTUnwrap(store.verify(&loaded).first)
        loaded.decisions[request.id] = .reopen
        try store.save(&loaded, deciding: missing)
        XCTAssertTrue(loaded.followUp().contains(request.id.uuidString))
    }

    func testHistoryWithoutEvidenceReopensForCheckingAndRetainsResponses() throws {
        let source = "Read"
        try Data(source.utf8).write(to: file)
        let request = try draft(source, source)
        var saved = try store.capture([request])
        saved.responses[request.id] = "See guide"
        saved.decisions[request.id] = .accepted
        let evidence = try XCTUnwrap(store.verify(saved).first)
        try store.save(&saved, deciding: evidence)
        let urls = try XCTUnwrap(FileManager.default.enumerator(at: workspace, includingPropertiesForKeys: nil))
        let state = try XCTUnwrap((urls.allObjects as? [URL])?.first { $0.pathExtension == "state" })
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: state)) as? [String: Any])
        fields.removeValue(forKey: "fingerprints")
        try JSONSerialization.data(withJSONObject: fields).write(to: state)
        var reopened = try XCTUnwrap(store.latest())
        XCTAssertTrue(store.needsReview(reopened))
        _ = store.verify(&reopened)
        XCTAssertNil(reopened.decisions[request.id])
        XCTAssertEqual(reopened.responses[request.id], "See guide")
    }

    func testOversizedOrRedirectedDecisionsCannotReplaceEarlierReview() throws {
        let source = "Read"
        try Data(source.utf8).write(to: file)
        let request = try draft(source, source)
        var checkpoint = try store.capture([request])
        checkpoint.decisions[request.id] = .accepted
        try store.save(&checkpoint)
        let urls = try XCTUnwrap(FileManager.default.enumerator(at: workspace, includingPropertiesForKeys: nil))
        let state = try XCTUnwrap((urls.allObjects as? [URL])?.first { $0.pathExtension == "state" })
        let saved = try Data(contentsOf: state)
        checkpoint.responses[request.id] = String(repeating: "a", count: 4 * 1024 * 1024)
        XCTAssertThrowsError(try store.save(&checkpoint))
        XCTAssertEqual(try Data(contentsOf: state), saved)
        XCTAssertEqual(try store.latest()?.decisions[request.id], .accepted)
        let redirected = workspace.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: state, to: redirected)
        try FileManager.default.createSymbolicLink(at: state, withDestinationURL: redirected)
        XCTAssertThrowsError(try store.latest())
        XCTAssertEqual(try Data(contentsOf: redirected), saved)
    }

    func testCorruptReviewDoesNotHideHealthyHistoryOrLoseDecisionsSilently() throws {
        let source = "Read"
        try Data(source.utf8).write(to: file)
        let request = try draft(source, source)
        let healthy = try store.capture([request])
        var damaged = try store.capture([request])
        try store.save(&damaged)
        let urls = try XCTUnwrap(FileManager.default.enumerator(at: workspace, includingPropertiesForKeys: nil))
        let state = try XCTUnwrap((urls.allObjects as? [URL])?.first { $0.pathExtension == "state" })
        let corrupt = Data("invalid".utf8)
        try corrupt.write(to: state)
        var skipped = 0
        let history = try store.history { skipped += 1 }
        XCTAssertEqual(history.map(\.id), [healthy.id])
        XCTAssertEqual(skipped, 1)
        XCTAssertEqual(try store.latest()?.id, healthy.id)
        try store.delete(healthy)
        XCTAssertThrowsError(try store.history())
        XCTAssertThrowsError(try store.latest())
        XCTAssertEqual(try Data(contentsOf: state), corrupt)
    }
}
