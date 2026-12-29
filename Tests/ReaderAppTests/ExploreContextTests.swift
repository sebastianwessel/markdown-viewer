import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class ExploreContextTests: XCTestCase {
    func testSharedPhrasesRespectValuesAndBoundaries() throws {
        for other in ["12%", "0.2%", "0,2%", "-2%", "x2%"] {
            XCTAssertNil(DiscoverExcerpt.sharedPhrase(in: other, selection: "2%"))
            XCTAssertNil(DiscoverExcerpt.sharedPhrase(in: "2%", selection: other))
        }
        let text = "12% and 0.2% differ from 2%."
        let match = try XCTUnwrap(DiscoverExcerpt.occurrence("2%", in: text))
        XCTAssertEqual(text[match.lowerBound...], "2%.")
        XCTAssertNil(DiscoverExcerpt.sharedPhrase(in: "timeout_ms", selection: "timeout"))
        XCTAssertEqual(
            DiscoverExcerpt.sharedPhrase(
                in: "The request timeout is in seconds.", selection: "Set the request timeout to 30."),
            "the request timeout")
    }

    func testExcerptShowsDistantEvidenceWithOmissionsAndPreservesSource() {
        let quote = String(repeating: "Background. ", count: 60) + "Check the frost warning before departure."
        let row = RelatedPassage(
            url: URL(fileURLWithPath: "/weather.md"), bytes: Data(quote.utf8),
            range: NSRange(quote.startIndex..., in: quote), quote: quote,
            heading: "Weather", metadata: "", reason: .possible, score: 18)
        let excerpt = DiscoverExcerpt(row, path: "weather.md", shared: "frost warning")
        XCTAssertTrue(excerpt.body.string.hasPrefix("…"))
        XCTAssertTrue(excerpt.body.string.contains("frost warning"))
        XCTAssertEqual(row.quote, quote)
    }

    func testReorderPreservesOnlyPreviouslyCheckedExactExcerpts() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("reader.md")
        let ref = root.appendingPathComponent("guide.md")
        let phrase = "Reschedule the volunteer briefing."
        let source = phrase + "\n[Times](guide.md)"
        let answer = "The volunteer briefing starts at 08:15."
        try Data(source.utf8).write(to: main)
        try Data(answer.utf8).write(to: ref)
        let list = RelatedPassageList()
        list.configure(root: root, impact: false, canAttach: true, document: main)
        _ = list.view
        func refresh() throws {
            let index = try RelatedPassageIndex.scan(root: root, document: main, source: source, focus: phrase)
            list.display(index, selection: nil)
        }
        try refresh()
        list.suggest([0])
        let bookmark = list.bookmark()
        try Data((phrase + " Tomorrow.").utf8).write(to: root.appendingPathComponent("additional.md"))
        try refresh()
        XCTAssertGreaterThan(list.rows.count, 1)
        XCTAssertTrue(list.restore(bookmark))
        XCTAssertEqual(list.selected.map { list.rows[$0].url }, [ref])
        try Data((answer + "\nMore context.").utf8).write(to: ref)
        try refresh()
        XCTAssertFalse(list.restore(bookmark))
        XCTAssertTrue(list.selected.isEmpty)
    }
}
