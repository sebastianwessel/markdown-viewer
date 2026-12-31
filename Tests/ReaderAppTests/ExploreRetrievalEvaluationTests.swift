import Foundation
import XCTest

@testable import ReaderApp

/// Run locally without a provider. Report candidates and automatic inclusions
/// separately so a larger result list cannot hide a noisy default selection.
final class ExploreRetrievalEvaluationTests: XCTestCase {
    struct Pair: Decodable {
        let selection, heading, related, otherHeading, expect: String
        var distractor: String?
        var additional: String?
    }

    func testLocalRetrieval() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MD_EXPLORE_RETRIEVAL"] == "1")
        let languageTools = ProcessInfo.processInfo.environment["MD_EXPLORE_LANGUAGE_TOOLS"] != "0"
        let sets = [
            ("lenses", Array(1...8)), ("branches", Array(1...16)), ("unfamiliar", [1, 5, 8, 10, 11]),
            ("distant", [2, 5, 6, 8]), ("final-reading", [1, 5]), ("neighbours", Array(1...8)),
            ("crosscheck", Array(1...10)), ("final-context", Array(1...8)), ("library", Array(1...10)),
            ("topic-scope", Array(1...20)),
        ]
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DiscoveryEvaluation")
        for (name, numbers) in sets {
            let data = try Data(contentsOf: fixtures.appendingPathComponent(name + ".json"))
            let pairs = try JSONDecoder().decode([Pair].self, from: data)
            for number in numbers {
                let pair = pairs[number - 1]
                for linked in [false, true] {
                    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                        .appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                    defer { try? FileManager.default.removeItem(at: root) }
                    let file = root.appendingPathComponent("guide.md")
                    let pin = pair.selection
                    let link = linked ? "\n[Reference](reference.md)\n" : ""
                    let source = "# \(pair.heading)\n\n\(pin)\n\(link)"
                    try Data(source.utf8).write(to: file)
                    try Data("# \(pair.otherHeading)\n\n\(pair.related)\n".utf8)
                        .write(to: root.appendingPathComponent("reference.md"))
                    if let other = pair.distractor ?? pair.additional {
                        try Data(other.utf8).write(to: root.appendingPathComponent("alternative.md"))
                    }
                    if name == "library" {
                        // Let the other topics compete without revealing the relevance labels.
                        for (i, candidate) in pairs.enumerated() where i != number - 1 {
                            let page = "# \(candidate.otherHeading)\n\n\(candidate.related)\n"
                            try Data(page.utf8).write(to: root.appendingPathComponent("page-\(i).md"))
                            let competitor = try XCTUnwrap(candidate.distractor)
                            try Data(competitor.utf8).write(to: root.appendingPathComponent("note-\(i).md"))
                        }
                    }
                    let range = (source as NSString).range(of: pin)
                    let start = ContinuousClock.now
                    let context = AssistantRelatedContext(
                        document: file, source: source, root: root, included: [file])
                    let index = try RelatedPassageIndex.scan(
                        context, focus: pin, focusRange: range, forAssistant: false,
                        includeAdditional: true, useLanguageModels: languageTools)
                    let selection = index.selection(in: file, range: range, text: pin, bytes: Data(source.utf8))
                    let rows = [selection] + index.matches
                    let chosen = RelatedPassageIndex.suggestedRows(in: rows).sorted().map { rows[$0] }
                    let found = index.matches.contains { $0.quote == pair.related }
                    let included = chosen.contains { $0.quote == pair.related }
                    let extra = chosen.filter { $0.url.lastPathComponent != "reference.md" }.count
                    XCTAssertLessThanOrEqual(chosen.count, 3)
                    print(
                        "Survey", name, number, pair.expect, linked, found, included, extra > 0,
                        start.duration(to: .now), extra)

                    // Measure the actual wider scope too. Finding a reference
                    // and including it in the first prompt are separate outcomes.
                    let selected = RelatedPassageIndex.exploreRows(in: rows)
                    let checked = selected.map { rows[$0] }
                    let review = ExploreConflicts(rows: rows, library: index.library, includePin: true)
                    let alerts = await review.compare(rows, checked: selected)
                    print("ExploreConflicts", name, number, linked, alerts.count)
                    var expected = pair.expect == "unrelated" ? Set<String>() : [pair.related]
                    if let second = pair.additional?.split(separator: "\n").last { expected.insert(String(second)) }
                    let matched = expected.intersection(checked.map(\.quote)).count
                    let bytes = checked.reduce(0) { $0 + $1.quote.utf8.count }
                    print("ExploreScope", name, number, linked, expected.count, matched, checked.count - matched, bytes)
                }
            }
        }
    }
}
