import Foundation
import NaturalLanguage
import XCTest

@testable import ReaderApp

final class PassageQueryTests: XCTestCase {
    private func project(atlas: Bool = false) throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        if atlas {
            let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
            try FileManager.default.copyItem(at: path, to: root)
        } else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testAtlasDiscoverySeparatesSupportingEvidenceFromIncidentalNumbers() throws {
        let root = try project(atlas: true)
        let doc = root.appendingPathComponent("operations/rollback.md")
        let source = try String(contentsOf: doc, encoding: .utf8)
        let context = AssistantRelatedContext(document: doc, source: source, root: root, included: [doc])
        let samples = [
            "same.md": "For eu-west, roll back after five consecutive complete minutes above 2%.",
            "rephrased.md":
                "For the western region, fail back if more than two percent of queries fail in each of the last five full one-minute intervals.",
            "irrelevant.md": "Keep the battery above 2% for five consecutive minutes before disconnecting the charger.",
            "training.md": "In the Atlas 2.4 west drill, send the route change at 09:07 UTC.",
        ]
        for (path, text) in samples {
            try Data(text.utf8).write(to: root.appendingPathComponent(path))
        }
        let edited = source.replacingOccurrences(of: "above 2%", with: "at least 2%")
        let change = RelatedPassageIndex.impact(before: source, current: edited)
        let impact = try RelatedPassageIndex.scan(
            root: root, document: doc, source: edited, focus: change.focus, focusRange: change.anchor)
        XCTAssertTrue(impact.matches.contains { $0.url.lastPathComponent == "training.md" })
        for focus in ["above 2%", "five consecutive complete minutes above 2%"] {
            let local = try RelatedPassageIndex.scan(root: root, document: doc, source: source, focus: focus)
            let assistant = try AssistantProjectSearch.scan(context, focus: focus)
            let names = Set(local.matches.map { $0.url.lastPathComponent })
            XCTAssertTrue(
                names.isSuperset(of: ["same.md", "training.md", "rollout.md", "002-alarm.md", "recovery.mmd"]))
            XCTAssertFalse(names.contains("irrelevant.md"))
            XCTAssertEqual(local.matches.first { $0.url.lastPathComponent == "training.md" }?.evidence, "09:07 UTC")
            XCTAssertEqual(local.matches.first { $0.url.lastPathComponent == "recovery.mmd" }?.evidence, "2%")
            XCTAssertTrue(assistant.matches.contains { $0.id.lastPathComponent == "irrelevant.md" && !$0.suggested })
            XCTAssertFalse(assistant.matches.contains { $0.id.pathExtension == "mmd" })
            let request = try AssistantProjectSearch.Check(assistant, local: false)
            XCTAssertFalse(request.prompt.contains("battery"))
            XCTAssertFalse(request.prompt.contains("Count failed user searches once"))
            XCTAssertTrue(request.candidates.contains { $0.id.lastPathComponent == "training.md" })
            if local.semantic && NLEmbedding.sentenceEmbedding(for: .english)?.revision == 1 {
                XCTAssertEqual(local.matches.first { $0.url.lastPathComponent == "rephrased.md" }?.reason, .semantic)
                XCTAssertTrue(request.candidates.contains { $0.id.lastPathComponent == "rephrased.md" })
            }
        }
    }

    func testRepeatedSelectionUsesOnlyItsOwnSectionAndKeepsLocalContextOutOfThePrompt() throws {
        let root = try project()
        let doc = root.appendingPathComponent("guide.md")
        let source = """
            ## Delivery
            Check the status.
            Freight dispatch confirmation code.

            ## Books
            Check the status.
            Library membership renewal period.
            """
        try Data(source.utf8).write(to: doc)
        try Data("Freight dispatch confirmation code.".utf8).write(to: root.appendingPathComponent("freight.md"))
        try Data("Library membership renewal period.".utf8).write(to: root.appendingPathComponent("books.md"))
        let focus = "Check the status."
        let second = (source as NSString).range(of: focus, options: .backwards)
        let index = try RelatedPassageIndex.scan(
            root: root, document: doc, source: source, focus: focus, focusRange: second)
        XCTAssertEqual(index.matches.first?.url.lastPathComponent, "books.md")
        XCTAssertFalse(index.matches.contains { $0.url.lastPathComponent == "freight.md" })
        let context = AssistantRelatedContext(document: doc, source: source, root: root, included: [doc])
        let prompt = try AssistantProjectSearch.Check(AssistantProjectSearch.scan(context, focus: focus), local: false)
        XCTAssertFalse(prompt.prompt.contains("Freight dispatch"))
    }

    func testLateSelectionIsNotReplacedByTheOpeningTopicOfALongParagraph() throws {
        let root = try project()
        let doc = root.appendingPathComponent("visit.md")
        let opening = "The cafeteria serves sandwiches and warm drinks near the dining room."
        let question = "Where can I safely leave my luggage while visiting the exhibition?"
        let source = "# Visitor information\n\n" + String(repeating: opening + " 🥪 ", count: 12) + question
        let storage = "Leave your luggage in the lockers while visiting the exhibition."
        for (file, body) in [("visit.md", source), ("food.md", opening), ("storage.md", storage)] {
            try Data(body.utf8).write(to: root.appendingPathComponent(file))
        }
        let range = (source as NSString).range(of: question)
        func similarity(in text: String) throws -> Double? {
            let page = try PassageLibrary.Page(file: doc, bytes: Data(text.utf8), source: text)
            let query = PassageQuery(
                source: text, subject: question, range: (text as NSString).range(of: question),
                outline: page.outline, evidence: [])
            return try query.embeddings?.similarity(to: storage)
        }
        let context = AssistantRelatedContext(document: doc, source: source, root: root, included: [doc])
        for models in [false, true] {
            let result = try RelatedPassageIndex.scan(
                context, focus: question, focusRange: range, forAssistant: false,
                includeAdditional: true, useLanguageModels: models)
            let pin = result.selection(in: doc, range: range, text: question, bytes: Data(source.utf8))
            let rows = [pin] + result.matches
            let checked = RelatedPassageIndex.suggestedRows(in: rows).map { rows[$0].quote }
            XCTAssertEqual(checked, [storage])
        }
        try XCTSkipUnless(NLEmbedding.sentenceEmbedding(for: .english) != nil, "English embedding unavailable")
        let expected = try XCTUnwrap(similarity(in: "# Visitor information\n\n" + question))
        XCTAssertEqual(try similarity(in: source), expected)
    }

    func testImpactEmbedsTheCurrentSentenceWhenTheFocusIncludesDeletedWords() throws {
        try XCTSkipUnless(NLEmbedding.sentenceEmbedding(for: .english) != nil, "English embedding unavailable")
        let sentence = "The evening reception opens when the final train arrives."
        let page = try PassageLibrary.Page(
            file: URL(fileURLWithPath: "/events.md"), bytes: Data(sentence.utf8), source: sentence)
        let change = RelatedPassageIndex.impact(
            before: String(repeating: "Guests should call ahead to book breakfast. ", count: 18), current: sentence)
        let query = PassageQuery(
            source: sentence, subject: change.focus, range: try XCTUnwrap(change.anchor),
            outline: page.outline, evidence: [])
        let current = PassageQuery(
            source: sentence, subject: sentence, range: nil, outline: page.outline, evidence: [])
        let expected = try XCTUnwrap(current.embeddings?.similarity(to: sentence))
        XCTAssertEqual(try query.embeddings?.similarity(to: sentence), expected)
    }

    func testLateMatchInLongUnicodeLineIncludesTheWinningExcerptInBothSearches() throws {
        let root = try project()
        let doc = root.appendingPathComponent("guide.md")
        let text = "Use CACHE_WINDOW to decide."
        let file = root.appendingPathComponent("fields.md")
        let page = String(repeating: "A private example 🦊. ", count: 60) + "Set CACHE_WINDOW to 40 minutes."
        try Data(text.utf8).write(to: doc)
        try Data(page.utf8).write(to: file)
        let context = AssistantRelatedContext(document: doc, source: text, root: root, included: [doc])
        let assistant = try AssistantProjectSearch.scan(context, focus: "CACHE_WINDOW")
        let local = try RelatedPassageIndex.scan(root: root, document: doc, source: text, focus: "CACHE_WINDOW")
        let hit = try XCTUnwrap(local.matches.first)
        XCTAssertEqual((page as NSString).substring(with: hit.range), hit.quote)
        XCTAssertEqual(assistant.matches.first?.excerpt, hit.quote)
        XCTAssertLessThanOrEqual(hit.quote.count, 320)
        XCTAssertTrue(hit.quote.contains("CACHE_WINDOW"))
        XCTAssertFalse(local.semantic)
    }

    func testRareIdentifierConnectsUnlinkedPagesAndDisappearsAfterAnEdit() throws {
        let root = try project()
        let doc = root.appendingPathComponent("source.md")
        let file = root.appendingPathComponent("training.md")
        let text = "Consult ADR-002 before deployment."
        try Data(text.utf8).write(to: doc)
        try Data("The governing policy is ADR-002.".utf8).write(to: file)
        let first = try RelatedPassageIndex.scan(root: root, document: doc, source: text, focus: "ADR-002")
        let hit = try XCTUnwrap(first.matches.first)
        XCTAssertEqual(hit.evidence, "ADR-002")
        XCTAssertTrue(hit.quote.contains("ADR-002"))
        try Data("Apply ADR-003.".utf8).write(to: file)
        let second = try RelatedPassageIndex.scan(
            root: root, document: doc, source: text, focus: "ADR-002", previous: first.library)
        XCTAssertFalse(hit.current)
        XCTAssertTrue(second.matches.isEmpty)
    }

    func testLocalGraphKeepsNamesAndExactMeasurementsTiedToTheirPassages() throws {
        let file = URL(fileURLWithPath: "/sample/settings.md")
        let text = "East Quay operators record 30 seconds."
        var graph = PassageGraph(subject: "30 seconds", context: text, section: "Run at 09:07 UTC.")
        graph.index(file: file, offset: 10, text: "East Quay desk", facts: [])
        graph.index(file: file, offset: 20, text: "Wait 30 seconds.", facts: ["30 seconds"])
        graph.index(file: file, offset: 30, text: "Wait 30 ms.", facts: ["30 ms"])
        XCTAssertEqual(graph.connection(file: file, offset: 10)?.literal, "East Quay")
        XCTAssertEqual(graph.connection(file: file, offset: 20)?.literal, "30 seconds")
        XCTAssertNil(graph.connection(file: file, offset: 30))
    }

    func testBoilerplateRemainsSelectableWithoutBecomingAnAutomaticSuggestion() throws {
        let root = try project()
        let doc = root.appendingPathComponent("guide.md")
        let source = "This document explains gateway recovery."
        let other = root.appendingPathComponent("library.md")
        try Data(source.utf8).write(to: doc)
        try Data("This document covers library hours.".utf8).write(to: other)
        let context = AssistantRelatedContext(document: doc, source: source, root: root, included: [doc])
        let search = try AssistantProjectSearch.scan(context, focus: nil)
        XCTAssertFalse(try XCTUnwrap(search.matches.first).suggested)
        XCTAssertTrue(search.candidates(local: false, selection: []).isEmpty)
        XCTAssertEqual(search.candidates(local: false, selection: [other]).count, 1)
    }
}
