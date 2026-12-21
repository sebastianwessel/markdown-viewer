import XCTest

@testable import ReaderApp

final class TimelinePassageTests: XCTestCase {
    private func track(_ sources: [String], selecting text: String) -> TimelinePassage {
        let pairs = zip(sources, sources.dropFirst()).map { (before: $0.0, after: $0.1) }
        return TimelinePassage.track(pairs, selection: (sources.last! as NSString).range(of: text))
    }

    func testSkipUnrelatedChangesAndMapOffsetsThroughRepeatedRewrites() throws {
        let old = "Set the **timeout** to 20 seconds."
        let next = "Set the **timeout** to 30 seconds."
        let final = "Set the **timeout** to 35 seconds."
        let sources = [
            "# Atlas\n\n\(old)",
            "# Atlas\n\n\(next)",
            "# Atlas\n\n🗓️ Pilot\n\n\(next)",
            "# Atlas\n\n🗓️ Pilot\n\n\(final)",
            "# Atlas\n\n\(final)\n\nRelease notes",
        ]
        let result = track(sources, selecting: "35")
        XCTAssertFalse(result.partial)
        XCTAssertEqual(result.matches.map(\.index), [0, 2])
        for (match, pair) in zip(result.matches, [(old, next), (next, final)]) {
            XCTAssertEqual(try XCTUnwrap(match.before), (sources[match.index] as NSString).range(of: pair.0))
            XCTAssertEqual(match.after, (sources[match.index + 1] as NSString).range(of: pair.1))
        }
    }

    func testWrappedMarkdownWithCRLFAndUnicode() throws {
        let heading = "# 👩🏾‍🔧 設定\r\n"
        let old = "タイムアウトを\r\n**30秒**に設定してください。"
        let new = "タイムアウトを\r\n**45秒**に設定してください。"
        let first = heading + old + "\r\n"
        let second = heading + new + "\r\n"
        let result = track([first, second], selecting: "タイムアウト")
        XCTAssertFalse(result.partial)
        let match = try XCTUnwrap(result.matches.first)
        XCTAssertEqual(match.before, (first as NSString).range(of: old))
        XCTAssertEqual(match.after, (second as NSString).range(of: new))
    }

    func testSeparateAdjacentItemsRowsAndCodeLines() {
        for (before, after, selection) in [
            ("- [ ] Ship\n- [ ] Audit", "- [x] Ship\n- [ ] Audit", "Audit"),
            ("| Pilot | 30 |\n| Release | 5 |", "| Pilot | 10 |\n| Release | 5 |", "Release"),
            ("```ts\nlet a = 1\nlet b = 2\n```", "```ts\nlet a = 3\nlet b = 2\n```", "let b"),
            ("1. Ship\n2. Audit", "1. Prepare\n2. Audit", "Audit"),
        ] {
            let result = track([before, after], selecting: selection)
            XCTAssertFalse(result.partial)
            XCTAssertTrue(result.matches.isEmpty)
        }
    }

    func testReappearanceEndsAtAdditionWithoutHoppingToOlderCopy() throws {
        let original = "# Rollout\n\nRestart the worker."
        let result = track(["", original, "# Rollout", original], selecting: "Restart")
        XCTAssertFalse(result.partial)
        XCTAssertEqual(result.matches.map(\.index), [2])
        let match = try XCTUnwrap(result.matches.first)
        XCTAssertNil(match.before)
        XCTAssertEqual(match.after, (original as NSString).range(of: "Restart the worker."))
    }

    func testAdjacentInsertionAndRewriteMatchOnlyTheEditedParagraph() throws {
        let original = "Set the request timeout to 30."
        let updated = "Confirm access.\n\nSet the request timeout to 30 seconds."
        let result = track([original, updated], selecting: "seconds")
        XCTAssertFalse(result.partial)
        XCTAssertEqual(try XCTUnwrap(result.matches.first?.before), NSRange(location: 0, length: original.utf16.count))
        XCTAssertTrue(track([original, updated], selecting: "Confirm").partial)
    }

    func testRepeatedOrUnrelatedPassagesDoNotProduceSpeculativeMatches() {
        let repeated = "Restart now.\n\nRestart now."
        for (before, after) in [
            (repeated, "Restart now."),
            ("Restart now.", repeated),
            ("Restart node 1.\n\nRestart node 2.", "Restart node 3."),
            ("Restart node 1.\n\n# Pilot", "Restart node 2.\n\n# Pilot\n\nRestart node 1."),
            ("Recheck chart labels.", "Restart all workers."),
        ] {
            let result = track([before, after], selecting: "Restart")
            XCTAssertTrue(result.partial)
            XCTAssertTrue(result.matches.isEmpty)
        }
    }

    func testTrackInvisibleLinkDestinationChangesAndCheckboxEdits() throws {
        let task = "- [ ] Verify [settings](settings.md)"
        let updated = "- [ ] Verify [settings](api/settings.md)"
        let done = "- [x] Verify [settings](api/settings.md)"
        let sources = ["", task, updated, done]
        let result = track(sources, selecting: "Verify")
        XCTAssertFalse(result.partial)
        XCTAssertEqual(result.matches.map(\.index), [0, 1, 2])
        XCTAssertNil(try XCTUnwrap(result.matches.first).before)
        for match in result.matches {
            XCTAssertEqual(match.after, NSRange(location: 0, length: sources[match.index + 1].utf16.count))
        }
    }

    func testCanonicalEquivalenceCannotJoinNonidenticalRevisions() {
        let previous = "Café"
        let current = "Cafe\u{301}"
        XCTAssertEqual(previous, current)
        let result = TimelinePassage.track(
            [("", previous), (current, current)], selection: NSRange(location: 0, length: 1))
        XCTAssertTrue(result.partial)
        XCTAssertTrue(result.matches.isEmpty)
    }

    func testPreserveKnownChangesWhenHistoryBreaks() {
        let result = TimelinePassage.track(
            [("", "Other source"), ("Set timeout to 30.", "Set timeout to 35.")],
            selection: NSRange(location: 0, length: 3))
        XCTAssertTrue(result.partial)
        XCTAssertEqual(result.matches.map(\.index), [1])
    }

    func testBatchHistoryKeepsIndependentStoppingPointsAndRejectsAmbiguousCitations() {
        let current = """
            # Atlas 🗺️

            Send a rollback alert after 20 errors.

            ## Limits

            Set the worker timeout to 45 seconds.

            ## Tasks

            - [ ] Repeat
            - [ ] Repeat

            A new paragraph.
            """
        let middle = current.replacingOccurrences(of: "45 seconds", with: "30 seconds")
            .replacingOccurrences(of: "\n\nA new paragraph.", with: "")
        let original = middle.replacingOccurrences(of: "20 errors", with: "10 errors")
        let pairs = [("", original), (original, middle), (middle, current)]
        let raw = current as NSString
        let valid: Set<NSRange> = [raw.range(of: "20 errors"), raw.range(of: "worker"), raw.range(of: "45 seconds")]
        let queries = valid.union([
            raw.range(of: "Repeat"), raw.range(of: "Atlas"), raw.range(of: "missing"),
            raw.range(of: "new paragraph"), raw.range(of: "Limits\n\nSet"),
        ])
        XCTAssertEqual(TimelinePassage.traceable(pairs, selections: queries), valid)
        XCTAssertEqual(valid, queries.filter { TimelinePassage.track(pairs, selection: $0).matches.count > 1 })
        XCTAssertTrue(TimelinePassage.traceable([], selections: queries).isEmpty)
        XCTAssertTrue(TimelinePassage.traceable(pairs, selections: []).isEmpty)
        XCTAssertTrue(TimelinePassage.traceable([("", original), (middle, current)], selections: queries).isEmpty)
    }

    func testRejectInvalidOrCrossParagraphSelectionsAndBoundWork() {
        let source = "🌤 Forecast\n\nNext"
        for range in [
            NSRange(location: 1, length: 1), NSRange(location: NSNotFound, length: 1),
            NSRange(location: 1, length: Int.max), NSRange(location: 0, length: 0),
            NSRange(location: 0, length: source.utf16.count),
        ] {
            let result = TimelinePassage.track([("", source)], selection: range)
            XCTAssertTrue(result.partial)
            XCTAssertTrue(result.matches.isEmpty)
        }
        let huge = String(repeating: "x", count: 2 * 1024 * 1024 + 1)
        XCTAssertTrue(track(["", huge], selecting: "x").partial)
    }
}
