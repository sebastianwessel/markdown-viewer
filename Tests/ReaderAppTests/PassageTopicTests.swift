import Foundation
import XCTest

@testable import ReaderApp

final class PassageTopicTests: XCTestCase {
    private func scan(
        heading: String, pin: String, documents: [String: String], links: [String] = []
    ) throws -> (manual: [RelatedPassage], suggested: [String], expanded: Set<String>) {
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
        return (
            index.matches, RelatedPassageIndex.suggestedRows(in: rows).map { rows[$0].quote },
            Set(RelatedPassageIndex.exploreRows(in: rows).map { rows[$0].quote })
        )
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
            XCTAssertEqual(findings.expanded, [rehearsal])
        }
    }

    func testWiderSearchKeepsIndependentAnswersToTheSameQuestion() throws {
        let retention = "Keep shipping records for seven years."
        let edit = "Only supervisors can correct shipping records."
        let results = try scan(
            heading: "Shipping labels", pin: "How long do we keep shipping records and who can correct them?",
            documents: ["records.md": "# Retention\n\n" + retention, "changes.md": "# Corrections\n\n" + edit])
        XCTAssertEqual(results.expanded, [retention, edit])
    }

    func testSharedNounDoesNotEraseTheQualifierFromTheHeading() throws {
        let bike = "Wait fifteen minutes for delivery by bicycle."
        let store = "Wait until evening for delivery."
        let results = try scan(
            heading: "Delivery by bicycle", pin: "How long must I wait for delivery?",
            documents: ["courier.md": "# Couriers\n\n" + bike, "store.md": "# Warehouse\n\n" + store])
        XCTAssertTrue(results.manual.contains { $0.quote == store })
        XCTAssertEqual(results.expanded, [bike])
    }

    func testWordCountAloneCannotEliminateACompetingRuleWithoutLanguageTools() throws {
        let pin = passage(
            "query.md",
            "Les achats de logiciels doivent être validés par le responsable du service au-delà du plafond mensuel.",
            reason: .selection)
        var matches = [
            passage(
                "travel.md",
                "Le responsable du service peut relever le plafond mensuel de la carte pour les achats de billets de train."
            ),
            passage("licenses.md", "Le plafond mensuel pour les licences logicielles est de 500 € par équipe."),
        ]
        let topic = PassageTopic(text: pin.quote, heading: "Dépenses informatiques")
        try topic.rerank(&matches, task: false, useLanguageModels: false)
        XCTAssertTrue(RelatedPassageIndex.exploreRows(in: [pin] + matches).contains(2))
    }

    func testHeadingAdvantageCannotHideAConflictingRule() throws {
        let first = "Set the export request timeout to 10 seconds."
        let second = "Set the export request timeout to 20 seconds."
        let results = try scan(
            heading: "Export request", pin: "What is the export request timeout?",
            documents: ["a.md": "# Export request\n\n" + first, "b.md": second])
        XCTAssertEqual(results.expanded, [first, second])
    }

    func testAnIncidentalMatchRemainsInspectableEvenWhenLinked() throws {
        let other = "Au début de la séance, posez le tunnel de la souris à droite du tapis."
        for links in [[], ["note.md"]] {
            let results = try scan(
                heading: "Atelier de saisie au clavier",
                pin: "Au début de la séance, vérifiez que le tapis de la souris est bien à droite du clavier.",
                documents: ["note.md": "# Observation des rongeurs\n\n" + other], links: links)
            XCTAssertTrue(results.manual.contains { $0.quote == other })
            XCTAssertTrue(results.expanded.isEmpty)
        }
    }

    func testSectionSupportsInflectedWordsWithoutIncludingTheHeadingInTheQuote() throws {
        let answer = "Les étiquettes des cartons doivent rester lisibles."
        let result = try scan(
            heading: "Livraisons", pin: "Vérifier le carton et son étiquette avant livraison.",
            documents: ["other.md": "# Livraison en magasin\n\n" + answer])
        XCTAssertEqual(result.suggested, [answer])
    }

    private func passage(_ file: String, _ text: String, reason: RelatedPassage.Reason = .possible) -> RelatedPassage {
        RelatedPassage(
            url: URL(fileURLWithPath: file), bytes: Data(text.utf8),
            range: NSRange(location: 0, length: text.utf16.count), quote: text, heading: nil,
            metadata: "", reason: reason, score: 10)
    }

    func testLexicalRankingKeepsSeparateAnswersAndSkipsRedundantCrossMatches() throws {
        let pin = passage(
            "query.md", "Where should visitors collect badges and when does overnight parking close?",
            reason: .selection)
        var matches = [
            passage("entry.md", "Visitors should collect badges at reception."),
            passage("travel.md", "Overnight parking will close at midnight."),
            passage("poster.md", "The poster shows visitors with parking passes."),
        ]
        let topic = PassageTopic(text: pin.quote, heading: "")
        try topic.rerank(&matches, task: false, useLanguageModels: false)
        let rows = [pin] + matches
        let suggested = RelatedPassageIndex.suggestedRows(in: rows).map { rows[$0].url.lastPathComponent }
        XCTAssertEqual(Set(suggested), ["entry.md", "travel.md"])

        let separate = passage("time.md", "The gates close when the last train departs.")
        var independent = [matches[0], separate]
        try topic.rerank(&independent, task: false, useLanguageModels: false)
        XCTAssertEqual(RelatedPassageIndex.suggestedRows(in: [pin] + independent), [1, 2])
    }

    func testLexicalRankingHandlesInflectionsInEitherDirection() throws {
        for (selected, related) in [("invoice", "invoices"), ("invoices", "invoice")] {
            let pin = passage("source.md", "Check overdue \(selected) before payment.", reason: .selection)
            let topic = PassageTopic(text: pin.quote, heading: "")
            var matches = [
                passage("billing.md", "Check overdue payment status."),
                passage("schedule.md", "Check overdue \(related) daily."),
                passage("labels.md", "Check the labels invoice and invoices."),
            ]
            try topic.rerank(&matches, task: false, useLanguageModels: false)
            let rows = [pin] + matches
            let suggested = RelatedPassageIndex.suggestedRows(in: rows).map { rows[$0].url.lastPathComponent }
            XCTAssertEqual(Set(suggested), ["billing.md", "schedule.md"], pin.quote)
        }
    }

    func testLiteralPhraseAndInflectedActionSurviveStrongerAnswersWithoutLanguageModels() throws {
        let questions = [
            (
                "Wo erhalte ich gedruckte Fahrpläne und welchen Ausweis muss ich zeigen?",
                "Gedruckte Fahrpläne liegen am Kiosk.",
                "Bei gedruckten Fahrplänen muss jede Person einen Ausweis zeigen.",
                "Unsere Fahrpläne ersetzen gedruckte Broschüren."
            ),
            (
                "¿Dónde entrego los informes de becas y quién los aprueba?",
                "Entrega los informes de becas en recepción.",
                "El director aprueba los informes de becas.",
                "Los informes de becas tienen cuatro páginas."
            ),
        ]
        for (question, place, requirement, incidental) in questions {
            let pin = passage("source.md", question, reason: .selection)
            let topic = PassageTopic(text: question, heading: "")
            let candidates = [
                passage("place.md", place), passage("rules.md", requirement), passage("other.md", incidental),
            ]
            for var matches in [candidates, Array(candidates.reversed())] {
                try topic.rerank(&matches, task: false, useLanguageModels: false)
                let rows = [pin] + matches
                let selected = RelatedPassageIndex.suggestedRows(in: rows).map { rows[$0].quote }
                XCTAssertEqual(Set(selected), [place, requirement], question)
            }
        }
    }

    func testOverlappingCharacterPairsDoNotMakeADifferentActivityAnExtraAnswer() throws {
        let pin = passage("query.md", "美術館で団体見学の予約を変更できますか。", reason: .selection)
        let topic = PassageTopic(text: pin.quote, heading: "美術館の団体見学")
        var matches = [
            passage("visit.md", "美術館の団体見学は前日まで日程を変えられます。"),
            passage("cleanup.md", "公園の清掃活動では予約を変更できます。"),
        ]
        try topic.rerank(&matches, task: false, useLanguageModels: false)
        XCTAssertEqual(RelatedPassageIndex.suggestedRows(in: [pin] + matches), [1])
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
