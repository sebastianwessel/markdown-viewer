import Foundation
import XCTest

@testable import ReaderApp

final class DiscoverRankingTests: XCTestCase {
    private func matches(in path: String, selecting phrase: String) throws -> [RelatedPassage] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
        let document = root.appendingPathComponent(path)
        let source = try String(contentsOf: document, encoding: .utf8)
        let span = (source as NSString).range(of: phrase)
        XCTAssertNotEqual(span.location, NSNotFound)
        let results = try RelatedPassageIndex.scan(
            root: root, document: document, source: source, focus: phrase, focusRange: span)
        return results.matches
    }

    func testTimeoutSelectionFindsTheDefinitionInTheLinkedSettings() throws {
        let results = try matches(in: "product/clarity.md", selecting: "Set the request timeout to 30.")
        let first = try XCTUnwrap(results.first)
        XCTAssertEqual(first.url.lastPathComponent, "settings.md")
        XCTAssertEqual(first.quote, "The request timeout is measured in seconds.")
    }

    func testUnlinkedDefinitionOutranksIncidentalWordingInALinkedFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = root.appendingPathComponent("main.md")
        let instruction = "Die maximale Wartezeit ist 30."
        let source = instruction + "\n\n[Andere Regeln](export.md)"
        let definition = "Die maximale Wartezeit wird in Sekunden angegeben."
        try Data(source.utf8).write(to: document)
        try Data(definition.utf8).write(to: root.appendingPathComponent("definition.md"))
        try Data("Die Wartezeit beim Export beträgt 30 Sekunden.".utf8)
            .write(to: root.appendingPathComponent("export.md"))
        let results = try RelatedPassageIndex.scan(
            root: root, document: document, source: source, focus: instruction,
            focusRange: (source as NSString).range(of: instruction))
        XCTAssertEqual(results.matches.first?.quote, definition)
        XCTAssertTrue(results.matches.contains { $0.reason == .linked })
    }

    func testAlarmSelectionKeepsTheDecisionAndInstructionsInView() throws {
        let results = try matches(in: "operations/rollback.md", selecting: "five consecutive complete minutes above 2%")
        XCTAssertEqual(
            Set(results.prefix(3).map { $0.url.lastPathComponent }), ["002-alarm.md", "rollout.md", "recovery.mmd"])
    }
}
