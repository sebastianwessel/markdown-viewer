import Foundation
import XCTest

@testable import ReaderApp

final class PassageTopicTests: XCTestCase {
    private func scan(
        heading: String, pin: String, documents: [String: String], links: [String] = []
    ) throws -> (manual: [RelatedPassage], suggested: [String]) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("source.md")
        let source = "# \(heading)\n\n\(pin)\n\n" + links.map { "[See also](\($0))" }.joined(separator: "\n")
        let bytes = Data(source.utf8)
        try bytes.write(to: file)
        for (name, body) in documents {
            try Data(body.utf8).write(to: root.appendingPathComponent(name))
        }
        let range = (source as NSString).range(of: pin)
        let index = try RelatedPassageIndex.scan(
            root: root, document: file, source: source, focus: pin, focusRange: range, includeAdditional: true)
        let rows = [index.selection(in: file, range: range, text: pin, bytes: bytes)] + index.matches
        return (index.matches, RelatedPassageIndex.suggestedRows(in: rows).map { rows[$0].quote })
    }

    func testSharedInstructionsDoNotAutomaticallyCrossSubjects() throws {
        let pin = "Before recording the orchestra, place each stand on a clear mark."
        let rehearsal = "The orchestra rehearses with the stand positions marked in red."
        let stall = "Before opening the market, place each stand on a clear mark."
        let documents = [
            "rehearsal.md": "# Orchestra layout\n\n" + rehearsal,
            "stall.md": "# Outdoor vendors\n\n" + stall,
        ]
        for links in [[], ["stall.md"], ["rehearsal.md"]] {
            let findings = try scan(
                heading: "Recording an orchestra", pin: pin, documents: documents, links: links)
            XCTAssertTrue(findings.manual.contains { $0.quote == stall })
            XCTAssertEqual(findings.suggested, [rehearsal])
        }
    }

    func testSectionSupportsInflectedWordsWithoutIncludingTheHeadingInTheQuote() throws {
        let answer = "Les étiquettes des cartons doivent rester lisibles."
        let result = try scan(
            heading: "Livraisons", pin: "Vérifier le carton et son étiquette avant livraison.",
            documents: ["other.md": "# Livraison en magasin\n\n" + answer])
        XCTAssertEqual(result.suggested, [answer])
    }

    func testIdeographicCompoundsCanOverlapWithoutWhitespaceOrLanguageModels() throws {
        let answer = "防災用品の点検は毎年行います。"
        let result = try scan(
            heading: "作業手順", pin: "防災用品はいつ確認する？",
            documents: ["other.md": "# 日程\n\n" + answer])
        XCTAssertEqual(result.suggested, [answer])
    }

    func testBidirectionalCompoundBridgeNeedsTwoFields() throws {
        let detail = "Die Gartenparzellen stehen bis Ende September zur Verfügung."
        let result = try scan(
            heading: "Garten am Stadtrand", pin: "Wie beantrage ich einen Pachtvertrag?",
            documents: [
                "plot.md": "# Pachtmodell\n\n" + detail,
                "delivery.md": "# Lieferung\n\nGartenartikel werden dienstags ausgeliefert.",
            ])
        XCTAssertEqual(result.suggested, [detail])
        let topic = PassageTopic(text: "Wie beantrage ich einen Pachtvertrag?", heading: "Garten am Stadtrand")
        XCTAssertFalse(topic.compare(detail, under: .init("Gebühren")).corroborated)
        XCTAssertFalse(topic.compare("Anträge im Rathaus abgeben.", under: .init("Pachtmodell")).corroborated)
    }

    func testStrongIdentifierSurvivesDifferentSectionVocabulary() throws {
        let answer = "Set ENGINE_STOP before replacing the filter."
        let result = try scan(
            heading: "Schedule maintenance", pin: "The maintenance checklist uses ENGINE_STOP for the filter.",
            documents: ["other.md": "# Interlock\n\n" + answer])
        XCTAssertEqual(result.suggested, [answer])
    }
}
