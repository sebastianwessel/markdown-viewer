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

    func testIndependentRuleSurvivesExtraInflectionsInAnotherAccount() throws {
        try checkScope(
            "Stimmen die beiden aktuellen Vorschriften beim Ladungsgewicht einer versiegelten Transportkiste überein?",
            include: [
                "Die aktuelle Vorschrift setzt das Ladungsgewicht für eine versiegelte Transportkiste auf 14 kg.",
                "Für eine versiegelte Transportkiste beträgt das Ladungsgewicht 18 kg.",
            ],
            exclude: ["Für eine offene Transportkiste beträgt das Ladungsgewicht 24 kg."])
    }

    func testInflectedContainerDoesNotOverrideItsContents() throws {
        try checkScope(
            "Welches Ladungsgewicht gilt für den Versand einer Transportkiste Messgeräte?",
            include: ["Der Versand einer Transportkiste Messgeräte ist auf ein Ladungsgewicht von 14 kg begrenzt."],
            exclude: ["Für eine Transportkiste Ersatzteile beträgt das Ladungsgewicht 24 kg."])
    }

    func testSeparateRequirementsShareAConditionWhenAnotherRuleRepeatsBothActions() throws {
        try checkScope(
            "We supply four samples for a laboratory. Which container do we order and when should we sign the delivery form?",
            include: [
                "For a laboratory with four or more samples, order container B-1.",
                "For a laboratory with four or more samples, sign the delivery form before dispatch.",
                "To order container B-1 for four laboratory samples, email a copy of the delivery form.",
            ],
            exclude: ["A laboratory stores personal records upstairs."])
    }

    func testCommonProductNameDoesNotOverrideARepeatedQualifier() throws {
        try checkScope(
            "Do the current instructions agree on the service interval for the portable version of Sea Glass?",
            include: [
                "The current maintenance schedule sets a 14-day interval for the portable version of Sea Glass.",
                "The current user manual recommends 21 days for the portable version of Sea Glass.",
            ],
            exclude: ["The installed version of Sea Glass requires servicing every 60 days."])
    }

    func testSharedIdentifierCannotOverrideAMoreSpecificSiblingTask() throws {
        try checkScope(
            "What is the temperature in vault LX-82 in August?",
            beside: "Who controls access to vault LX-82 in August?",
            include: ["In August the temperature in vault LX-82 stays at 14 degrees."],
            exclude: ["In August an attendant controls access to vault LX-82."])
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
        let checklist = (1...40).map { "Where should volunteers store supply box \($0)?" } + [badge]
        try checkScope(waiver, beside: checklist.joined(separator: "\n- [ ] "), include: [entry], exclude: [exit])
    }

    func testOneDigitCanChangeTheSubjectButConflictingValuesForThatSubjectStayVisible() throws {
        try checkScope(
            "How many sealed cartons fit on trolley T14?",
            include: ["Trolley T14 holds 18 sealed cartons.", "Trolley T14 holds 24 sealed cartons."],
            exclude: ["Trolley T41 holds 30 sealed cartons."])
    }

    func testHyphenatedAssetCodeSurvivesDifferentWordingAndRejectsTransposedDigits() throws {
        try checkScope(
            "Welche Temperaturgrenze gilt im August für den Lagerraum K-35?",
            include: [
                "Im August gilt für den Lagerraum K-35 eine Temperaturgrenze von 16 °C.",
                "Die Betriebsvorschrift erlaubt im August für K-35 bis zu 19 °C.",
            ],
            exclude: ["Im August gilt für den Lagerraum K-53 eine Temperaturgrenze von 28 °C."])
    }

    func testDifferentSourcesCanSetDifferentLimitsOnTheSameMeasuredSubject() throws {
        try checkScope(
            "What is the current maximum capacity for a single encrypted attachment?",
            include: [
                "The current delivery policy sets the maximum capacity for a single encrypted attachment at 9 MiB.",
                "The current transfer manual restricts each encrypted attachment to 12 MiB.",
            ],
            exclude: ["The current transfer manual limits an unencrypted attachment to 22 MiB."])
    }

    func testSeparateActionsCanReferToTheSameCompoundObject() throws {
        try checkScope(
            "After the museum closes where do I collect the visitor pass and how do I open the box?",
            include: [
                "After the museum closes collect the visitor pass from a box near the desk.",
                "After closing, unlock the visitor pass box with your entry code.",
            ],
            exclude: ["During museum hours collect the visitor pass from the desk."])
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

    func testSharedSubjectCanHaveSeveralIndependentRequirements() throws {
        try checkScope(
            "Who can inspect the unabridged stage ledger and what identification is required?",
            include: [
                "Only the lead can inspect the unabridged stage ledger.",
                "The unabridged stage ledger requires a studio key.",
            ],
            exclude: ["The abridged stage ledger requires a visitor pass."])
    }

    func testPluralSubjectWithIndependentEvidence() throws {
        try checkScope(
            "Comment distinguer une veste marquée en attente de lavage et qui peut la retirer du stock ?",
            include: [
                "Les vestes marquées pour lavage portent une agrafe jaune.",
                "Le responsable peut retirer la veste marquée du stock.",
            ],
            exclude: ["Les vestes marquées en stock portent une agrafe bleue."])
    }

    func testUnsegmentedSubjectWithSharedAdditionalContext() throws {
        try checkScope(
            "夏季营地申请表提交后发现错误，应该如何更改？在哪里操作？",
            include: [
                "夏季营地申请表提交后，发现错误的家长请通过网上系统申请更改。",
                "夏季营地申请表的家长可进入网上系统选择“更改”。",
            ],
            exclude: ["夏季营地申请表提交前，家长可以直接更改。"])
    }

    func testJoinedSubjectNeedsIndependentEvidenceOfTheCondition() throws {
        try checkScope(
            "Ein Wagen kommt ohne Fahrer ins Werk. Wer steuert den Wagen und wo hält er?",
            include: [
                "Der Leitstand steuert den Wagen.",
                "Werkwagen ohne Begleitung halten am Nordtor.",
            ],
            exclude: ["Werkwagen mit Begleitung fahren zum Innenhof."])
    }

    func testShortQualifierDistinguishesARequestedPartFromASiblingQuestion() throws {
        try checkScope(
            "Which material should we choose for the display lid?",
            beside: "What do we use for the display stand at each station?",
            include: [
                "Use the same material for the display lid at each station.",
                "Choose a transparent material for indoor displays.",
            ],
            exclude: ["The display stand is stored at each station."])
    }

    func testParallelRulesWithDifferentQuantitiesStayVisible() throws {
        try checkScope(
            "关于线上申请的通知时间，现行规定是否一致？",
            include: [
                "现行规定要求线上申请的通知时间不得超过提交后3天。",
                "现行指南要求线上申请的通知时间不得超过提交后5天。",
            ],
            exclude: ["书面申请的通知时间不得超过提交后8天。"])
    }
}
