import Foundation
import XCTest

@testable import ReaderApp

/// Check automatic disclosure separately from what a reader can find locally.
final class ExploreScopePrecisionTests: XCTestCase {
    private func checkScope(
        _ question: String, beside sibling: String? = nil, include answers: [String], exclude alternatives: [String],
        selection: String? = nil, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let document = root.appendingPathComponent("requests.md")
        let source = ([question] + [sibling].compactMap { $0 }).map { "- [ ] " + $0 }.joined(separator: "\n")
        let bytes = Data(source.utf8)
        try bytes.write(to: document)
        // A distractor can precede the answer in directory order.
        for (index, passage) in (alternatives + answers).enumerated() {
            try Data(passage.utf8).write(to: root.appendingPathComponent("rule-\(index).md"))
        }
        let question = selection ?? question
        let range = NSRange(try XCTUnwrap(source.range(of: question)), in: source)
        let context = AssistantRelatedContext(document: document, source: source, root: root, included: [document])
        for languageTools in [false, true] {
            let index = try RelatedPassageIndex.scan(
                context, focus: question, focusRange: range, forAssistant: false,
                includeAdditional: true, includeOrigin: true, useLanguageModels: languageTools)
            let pin = index.selection(in: document, range: range, text: question, bytes: bytes)
            let rows = [pin] + index.matches
            let chosen = RelatedPassageIndex.exploreRows(in: rows)
            let excerpts = Set(chosen.map { rows[$0].quote })
            XCTAssertEqual(
                excerpts, Set(answers.compactMap { $0.split(separator: "\n").last.map(String.init) }),
                "Language tools enabled: \(languageTools)", file: file, line: line)
        }
    }

    func testSimilarWordEndingsDoNotSupplyASecondFact() throws {
        try checkScope(
            "Where should the contract be filed after approval?", include: [],
            exclude: ["Approval is required for contractor travel."])
    }

    func testAHeadingDoesNotAuthorizeUnrelatedInformation() throws {
        try checkScope(
            "Where must volunteers return their winter jackets?",
            include: ["# Volunteers at Eastborough\n\nVolunteers must return their winter jackets at reception."],
            exclude: ["Volunteers in Eastborough receive confidential room assignments."])
    }

    func testDistantWordsDoNotFormASubject() throws {
        try checkScope(
            "Where should the light switch sit in the house?",
            include: ["Mount the light switch in the house hallway."],
            exclude: ["The lighthouse administrator keeps private records."])
    }

    func testPartialChecklistSelectionDoesNotBorrowASecondQuestion() throws {
        let selection = "Who opens the exhibition?"
        try checkScope(
            selection + " Where are the parking vouchers stored?",
            include: ["The director opens the exhibition."],
            exclude: ["Parking vouchers are stored behind reception."], selection: selection)
    }

    func testPermitForAnotherAudienceDoesNotSupplyTheRenewalRule() throws {
        try checkScope(
            "Who can renew the seasonal vendor permit?",
            include: ["Only the stall owner can renew the seasonal vendor permit."],
            exclude: ["Any assistant can renew the temporary vendor permit."])
    }

    func testDescriptionOfAnObjectDoesNotEstablishItsWarranty() throws {
        try checkScope(
            "Which warranty covers the dispatch scanner?", include: [],
            exclude: ["The dispatch scanner rests behind the sales desk."])
    }

    func testSeparateChecklistRequestsDoNotBorrowEachOthersEvidence() throws {
        let waiver = "Where should volunteers sign the dock access waiver?"
        let badge = "Where should volunteers return the dock access badge?"
        let entry = "Volunteers sign the dock access waiver at reception."
        let exit = "Volunteers return the dock access badge to the guard."
        try checkScope(waiver, beside: badge, include: [entry], exclude: [exit])
        try checkScope(badge, beside: waiver, include: [exit], exclude: [entry])
    }

    func testOneDigitCanChangeTheSubjectButConflictingValuesForThatSubjectStayVisible() throws {
        try checkScope(
            "How many sealed cartons fit on trolley T14?",
            include: ["Trolley T14 holds 18 sealed cartons.", "Trolley T14 holds 24 sealed cartons."],
            exclude: ["Trolley T41 holds 30 sealed cartons."])
    }

    func testAnotherAudienceWithTheSameOpeningIsNotAnAnswer() throws {
        try checkScope(
            "音声版の修正を頼むときは誰に何を送りますか。",
            include: ["音声版の修正依頼は制作部に送ってください。", "音声版の修正時にはページ数を送ります。"],
            exclude: ["音声版の印刷依頼は営業部に送ってください。"])
    }

    func testRelatedRulesContributeDifferentPartsOfTheSameAnswer() throws {
        try checkScope(
            "Qui valide le dossier de candidature et où conserver la copie signée ?",
            include: [
                "La directrice valide le dossier de candidature.",
                "Conserver la copie signée dans le coffre du secrétariat.",
            ],
            exclude: ["Le trésorier valide le dossier de remboursement."])
    }
}
