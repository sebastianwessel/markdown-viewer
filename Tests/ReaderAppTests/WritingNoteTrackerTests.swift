import Foundation
import ReaderRendering
import XCTest

@testable import ReaderApp

final class WritingNoteTrackerTests: XCTestCase {
    private func note(_ text: String, _ phrase: String, backwards: Bool = false) throws -> ReviewNote {
        let span = (text as NSString).range(of: phrase, options: backwards ? [.literal, .backwards] : .literal)
        let digest = PassageAnchor.fingerprint(text)
        let anchor = try XCTUnwrap(PassageAnchor(text: text, selection: span, sourceRange: span, digest: digest))
        return ReviewNote(anchor: anchor, comment: "Confirm", source: ReviewSource(digest: digest, range: span))
    }

    func testUsesRawCoordinatesAcrossBOMCRLFAndRenderedFormatting() throws {
        let raw = "\u{feff}# 🐦\r\n\r\n**cafe\u{301}**\r\n30 seconds\r"
        let source = try note(raw, "cafe\u{301}**\r\n30")
        let visible = "cafe\u{301}\n30"
        let anchor = try XCTUnwrap(
            PassageAnchor(
                text: visible, selection: NSRange(0..<visible.utf16.count), sourceRange: source.source?.range,
                digest: PassageAnchor.fingerprint(visible)))
        let original = ReviewNote(anchor: anchor, source: source.source)
        var tracker = WritingNoteTracker(notes: [original], source: raw)
        let normalized = "# 🐦\n\n**cafe\u{301}**\n30 seconds\n"
        let excerpt = "cafe\u{301}**\n30"
        XCTAssertEqual(tracker.entries[0].range, (normalized as NSString).range(of: excerpt))
        tracker.update(normalized)
        let inserted = "🧭\n\n" + normalized
        tracker.update(inserted)
        XCTAssertEqual(tracker.entries[0].range, (inserted as NSString).range(of: excerpt))
        XCTAssertEqual(tracker.entries[0].state, .current)
        XCTAssertEqual(tracker.entries[0].note, original)
    }

    func testEditingOverlappingNotesThenDeletingAndUndoingKeepsTheOriginalRequest() throws {
        let original = "Set timeout to 30 seconds."
        let comments = try [note(original, "30 seconds"), note(original, "30"), note(original, "Set")]
        var tracker = WritingNoteTracker(notes: comments, source: original)
        let moved = "Details\n" + original
        tracker.update(moved)
        let changed = "Details\nSet timeout to 120 seconds."
        tracker.update(changed, editedRange: (changed as NSString).range(of: "120"))
        XCTAssertEqual(tracker.entries.map(\.state), [.changed, .changed, .current])
        XCTAssertEqual(tracker.entries[0].range, (changed as NSString).range(of: "120 seconds"))
        XCTAssertEqual(tracker.entries[1].range, (changed as NSString).range(of: "120"))
        let removed = "Details\nSet timeout to ."
        tracker.update(removed, editedRange: NSRange(location: "Details\nSet timeout to ".utf16.count, length: 0))
        XCTAssertNil(tracker.entries[0].range)
        XCTAssertNil(tracker.entries[1].range)
        XCTAssertEqual(tracker.entries.map(\.state), [.changed, .changed, .current])
        tracker.update(changed)
        XCTAssertEqual(tracker.entries[1].range, (changed as NSString).range(of: "120"))
        tracker.update(moved)
        XCTAssertEqual(tracker.entries.map(\.state), [.current, .current, .current])
        XCTAssertEqual(tracker.entries[1].range, (moved as NSString).range(of: "30"))
        tracker.update(original)
        XCTAssertEqual(tracker.entries.map(\.note), comments)
        XCTAssertEqual(tracker.entries[0].range, comments[0].source?.range)
    }

    func testRepeatedLinesNeedAnExactEditSite() throws {
        let source = "check\ncheck\n"
        let comments = try [note(source, "check"), note(source, "check", backwards: true)]
        var tracker = WritingNoteTracker(notes: comments, source: source)
        tracker.update("check\n")
        XCTAssertEqual(tracker.entries.map(\.state), [.unplaced, .unplaced])
        XCTAssertTrue(tracker.entries.allSatisfy { $0.range == nil })
        tracker.update(source)
        tracker.update("check\n", editedRange: NSRange(0..<0))
        XCTAssertEqual(tracker.entries.map(\.state), [.changed, .current])
        XCTAssertNil(tracker.entries[0].range)
        XCTAssertEqual(tracker.entries[1].range, NSRange(0..<5))
        tracker.update("")
        tracker.update(source)
        tracker.update("check\n", editedRange: NSRange(6..<6))
        XCTAssertEqual(tracker.entries.map(\.state), [.current, .changed])
        XCTAssertNil(tracker.entries[1].range)
    }

    func testFormattingTracksTheTextAndNeverAcceptsAChangedNumberAsAWrap() throws {
        let source = "Use 20 seconds."
        var tracker = WritingNoteTracker(notes: [try note(source, "20")], source: source)
        tracker.update("Use **20** seconds.")
        XCTAssertEqual(tracker.entries[0].range, NSRange(6..<8))
        XCTAssertEqual(tracker.entries[0].state, .current)
        tracker.update("Use **120** seconds.", editedRange: NSRange(6..<9))
        XCTAssertEqual(tracker.entries[0].range, NSRange(6..<9))
        XCTAssertEqual(tracker.entries[0].state, .changed)
        tracker.update("Use **120** seconds.\nMore.")
        XCTAssertEqual(tracker.entries[0].state, .changed)
        tracker.update("Use 120 seconds.\nMore.", editedRange: NSRange(4..<7))
        XCTAssertEqual(tracker.entries[0].range, NSRange(4..<7))
        XCTAssertEqual(tracker.entries[0].state, .changed)
        tracker.update(source)
        tracker.update("Use -20 seconds.", editedRange: NSRange(4..<7))
        XCTAssertEqual(tracker.entries[0].state, .changed)
    }

    func testCombiningMarkAndEmojiEditsOnlySelectCompleteCharacters() throws {
        let original = "cafe 🐦"
        var tracker = WritingNoteTracker(notes: try [note(original, "cafe"), note(original, "🐦")], source: original)
        tracker.update("cafe\u{301} 🐦", editedRange: NSRange(4..<5))
        XCTAssertEqual(tracker.entries[0].range, NSRange(0..<5))
        XCTAssertEqual(tracker.entries[0].state, .changed)
        tracker.update("cafe\u{301} 🐳")
        XCTAssertEqual(tracker.entries[1].range, NSRange(6..<8))
        XCTAssertEqual(tracker.entries[1].state, .changed)
    }

    func testUntrustedOffsetsAndPreviousRevisionDoNotBecomeEditorLocations() throws {
        let raw = "🐦 check"
        let current = try note(raw, "check")
        let digest = PassageAnchor.fingerprint(raw)
        let sources: [ReviewSource?] = [
            nil, ReviewSource(digest: digest, range: nil),
            ReviewSource(digest: digest, range: NSRange(1..<2)),
            ReviewSource(digest: digest, range: NSRange(location: NSNotFound, length: 2)),
            ReviewSource(digest: "stale", range: current.source?.range),
            ReviewSource(digest: digest, range: current.source?.range, side: "previous"),
        ]
        let notes = sources.map { ReviewNote(anchor: current.anchor, source: $0) }
        let whole = ReviewNote(anchor: .document, isDocument: true)
        var tracker = WritingNoteTracker(notes: notes + [whole], source: raw)
        tracker.update("check")
        XCTAssertTrue(tracker.entries.dropLast().allSatisfy { $0.state == .unplaced && $0.range == nil })
        XCTAssertEqual(tracker.entries.last?.state, .document)
    }
}
