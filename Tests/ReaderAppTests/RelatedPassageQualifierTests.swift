import Foundation
import XCTest

@testable import ReaderApp

final class RelatedPassageQualifierTests: XCTestCase {
    private func suggestions(_ question: String, candidates: [String]) throws -> Set<String> {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = "- [ ] " + question
        let file = root.appendingPathComponent("queue.md")
        try Data(source.utf8).write(to: file)
        try Data(candidates.joined(separator: "\n\n").utf8).write(to: root.appendingPathComponent("handbook.md"))
        let range = (source as NSString).range(of: question)
        let index = try RelatedPassageIndex.scan(
            root: root, document: file, source: source, focus: question, focusRange: range, includeAdditional: true)
        XCTAssertEqual(Set(index.matches.map(\.quote)), Set(candidates), "Keep every competing passage available")
        let pin = index.selection(in: file, range: range, text: question, bytes: Data(source.utf8))
        let rows = [pin] + index.matches
        let selected = RelatedPassageIndex.exploreRows(in: rows)
        XCTAssertEqual(selected, RelatedPassageIndex.suggestedRows(in: rows))
        return Set(selected.map { rows[$0].quote })
    }

    func testLinkedDocumentDoesNotQualifyEveryParagraph() throws {
        let relevant = "The deposit for a private studio booking is refundable."
        let other = "The deposit for a classroom booking is forfeited."
        let chosen = try suggestions(
            "Is the [deposit](handbook.md) for a private studio booking refundable?", candidates: [relevant, other])
        XCTAssertEqual(chosen, [relevant])
    }

    func testSharedPhraseAndQualifierOutweighScatteredWords() throws {
        let relevant = "The northern terminal shuttle leaves every morning from platform six."
        let other = "The eastern terminal shuttle leaves the platform before the morning train arrives."
        let chosen = try suggestions(
            "Which platform does the northern terminal shuttle leave from every morning before sunrise?",
            candidates: [other, relevant])
        XCTAssertEqual(chosen, [relevant])
    }

    func testDistinctSubquestionsCanUseTwoPassagesFromOneLinkedFile() throws {
        let deposit = "The studio deposit is thirty credits."
        let booking = "Online booking closes at noon."
        let chosen = try suggestions(
            "What is the [studio deposit](handbook.md) and when does online booking close?",
            candidates: [booking, deposit])
        XCTAssertEqual(chosen, [deposit, booking])
    }

    func testDestinationNameAndOneScatteredWordAreInsufficient() throws {
        let rule = "Pay the studio deposit before collecting the access badge."
        let other = "The handbook includes a reminder to leave before closing."
        let chosen = try suggestions(
            "Must I pay the [studio deposit](handbook.md) before collecting the access badge?",
            candidates: [rule, other])
        XCTAssertEqual(chosen, [rule])
    }

    func testParallelRulesPreferTheRequestedGroupEvenWhenTheAnswerIsNo() throws {
        let junior = "A junior member may borrow the winter equipment after training."
        let senior = "A senior member may borrow the winter equipment before training."
        for order in [[junior, senior], [senior, junior]] {
            let checked = try suggestions(
                "Can a junior member borrow the winter equipment before training?", candidates: order)
            XCTAssertEqual(checked, [junior])
        }
    }

    func testAQualifierCanChangeItsGrammaticalEnding() throws {
        let first = "W poniedziałek potwierdzamy rezerwację prywatnych sal do południa."
        let second = "W poniedziałek potwierdzamy rezerwację publicznych sal do południa."
        let checked = try suggestions(
            "Gdzie w poniedziałek przywrócić rezerwację na prywatną salę?", candidates: [second, first])
        XCTAssertEqual(checked, [first])
    }

    func testShortPrepositionQualifiesAnOtherwiseIdenticalPhrase() throws {
        let first = "A member can carry the sample on clean ice inside the station."
        let second = "A member can carry the sample without clean ice inside the station."
        let checked = try suggestions(
            "Can a member carry the sample on ice inside the station?", candidates: [second, first])
        XCTAssertEqual(checked, [first])
    }

    func testAnObjectNameAloneDoesNotAnswerAPropertyQuestion() throws {
        let description = "The concert platform stands behind the side door."
        let question = "What materials line the concert platform?"
        XCTAssertTrue(try suggestions(question, candidates: [description]).isEmpty)
        let fact = "The concert platform has space for 16."
        XCTAssertEqual(try suggestions("How many people fit on the concert platform?", candidates: [fact]), [fact])
    }

    func testConflictingAnswersWithIdenticalSubjectEvidenceStayVisibleAndChecked() throws {
        let first = "The concert platform supports 25 musicians."
        let second = "The concert platform supports 40 musicians."
        let checked = try suggestions(
            "How many musicians can the concert platform support?", candidates: [first, second])
        XCTAssertEqual(checked, [first, second])
    }
}
