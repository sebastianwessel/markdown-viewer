import XCTest

@testable import ReaderApp

final class PassageConflictTests: XCTestCase {
    func testIdentifierCaseOnlyMattersInMatchingAssignments() {
        assertConflict(.value, "The configuration key is cacheID.", "The configuration key is cacheId.")
        assertConflict(.value, "Schlüssel: `Werk`", "Schlüssel: `werk`")
        assertConflict(.value, "パラメータ=USER_KEY", "パラメータ=user_key")
        assertConflict(.value, "Key: `CAN`", "Key: `can`")
        assertConflict(.value, "Key: hostID", "Key: hostid")
        assertCompatible("`CAN` = hostID", "`can` = hostId")
        assertCompatible("The guide is Ready.", "The guide is ready.")
        assertCompatible("cacheID is enabled.", "cacheId is enabled.")
        assertCompatible("If debugMode is on, key: hostID.", "If debugMode is off, key: hostId.")
        assertCompatible("Key: hostID", "Label: hostId")
        assertCompatible("See `Help`.", "See `help`.")
        assertCompatible("Key: hostID", "Key: hostID")
    }

    func testComparableValuesKeepTheExactSubjectAndUnits() {
        assertConflict(.value, "El cupo por familia es de 7 plazas.", "El cupo por familia es de 9 plazas.")
        assertConflict(.value, "Die Gebühr beträgt 8,40 €.", "Die Gebühr beträgt €8.90.")
        assertConflict(.value, "再試行の間隔は30秒です。", "再試行の間隔は45秒です。")
        assertConflict(.value, "Le jeudi, la visite débute à 09:00.", "Le jeudi, la visite débute à 09:30.")
        assertConflict(.value, "- Charging power: 3 mW", "Charging power: 3 MW")
        assertConflict(.value, "Prova di carico: 15 minuti", "Prova di carico: 15 secondi")
    }

    func testEquivalentRepresentationsAreNotConflicts() {
        assertCompatible("Le délai est de 90 minutes.", "Le délai est de 1,5 heure.")
        assertCompatible("Cycle: 900 ms", "Cycle: 0.9 s")
        assertCompatible("Batch mass: 2 kg", "Batch mass: 2000 g")
        assertCompatible("Air pressure: 30 kPa", "Air pressure: 30000 Pa")
        assertCompatible("Offer ends at 6:00.", "Offer ends at 06:00.")
        assertCompatible("Tolerance: 4,25 %", "Tolerance: 4.25 percent")
        assertCompatible("Tolerance: 1,000", "Tolerance: 1000")
    }

    func testDifferentScopeAndIncompleteEvidenceAreNotConflicts() {
        assertCompatible("Guide ages 12 to 15", "Guide ages 12 to 16")
        assertCompatible("Pay €3 if travelling on weekdays.", "Pay €5 if travelling on holidays.")
        assertCompatible("On Tuesday the door opens at 13:00.", "On Friday the door opens at 12:00.")
        assertCompatible("The oven must stay below 65 °C.", "The oven must stay above 35 °C.")
        assertCompatible("The oven must stay below 65 °C.", "The oven must stay below 75 °C.")
        assertCompatible("Humidity ≥ 30%", "Humidity ≥ 40%")
        assertCompatible("Die Temperatur bleibt unter 20 °C.", "Die Temperatur bleibt unter 30 °C.")
        assertCompatible("Room 7 is available.", "Room 9 is available.")
        assertCompatible("Lift 8 opens here.", "Lift 9 opens here.")
        assertCompatible("Use channel 4.", "Use channel 7.")
        assertCompatible("Rate: 6 USD", "Rate: 7 EUR")
        assertCompatible("Wait: 8", "Wait: 3 s")
        assertCompatible("Cost: 48", "Cost: 10:00")
        assertCompatible("SWITCH_A: 7 s", "switch_a: 12 s")
        assertCompatible("Version 2 is available.", "Version 3 is available.")
        assertCompatible("See step 5.", "See step 9.")
        assertCompatible("Siehe Kapitel 5.", "Siehe Kapitel 6.")
        assertCompatible("See [3].", "See [7].")
        assertCompatible("Read #45.", "Read #46.")
        assertCompatible("See https://docs.example/items/4", "See https://docs.example/items/5")
        assertCompatible("See ADR-6.", "See ADR-7.")
        assertCompatible("Release 2028-07-14 is available.", "Release 2028-07-21 is available.")
        assertCompatible("Is the rent €70?", "Is the rent €80?")
        assertCompatible("If 8 people join, split the group.", "If 9 people join, split the group.")
        assertCompatible("If the page is not ready, wait.", "If the page is ready, wait.")
    }

    func testEmphasisAndNegationDoNotChangeScopeOrUnitCase() {
        assertConflict(.value, "Batch: **20 mg**", "Batch: _25_ mg")
        assertConflict(.value, "Power: **5** mW", "Power: 5 MW")
        assertConflict(.polarity, "Authors can sign proofs.", "Authors CAN **NOT** sign proofs.")
        assertConflict(.polarity, "Puede entrar.", "NO puede entrar.")
        assertConflict(.polarity, "È richiesto un biglietto.", "Non è richiesto un biglietto.")
        assertCompatible("Batch: **20** mg", "Batch: 0.02 g")
        assertCompatible("CAP_A: **12** kg", "CAP_B: 10 kg")
    }

    func testSharedLeadingConditionsOnlyCompareTheConsequence() {
        assertConflict(.polarity, "If it rains, guests may enter.", "If it rains, guests may not enter.")
        assertConflict(.value, "If there are 8 guests, the fee is €24.", "If there are 8 guests, the fee is €32.")
        assertCompatible("If it rains, guests may enter.", "If it snows, guests may not enter.")
        assertCompatible("If there are 8 guests, the fee is €24.", "If there are 9 guests, the fee is €32.")
        assertCompatible("If it rains, only staff may enter.", "Guests may also enter.")
    }

    func testCountsAndTrailingConditions() {
        assertConflict(.value, "作業台の数は3台です。", "作業台の数は5台です。")
        assertCompatible("作業台の数は3台です。", "作業台の数は5台以内です。")
        assertConflict(.polarity, "Se admite efectivo si hay conexión.", "No se admite efectivo si hay conexión.")
        assertCompatible("Se admite efectivo si hay conexión.", "No se admite efectivo si no hay conexión.")
        assertCompatible("Doors may open when the light is red.", "Doors may open when the light is not red.")
        assertConflict(.polarity, "Doors may open when the light is red.", "Doors may not open when the light is red.")
    }

    func testNegatedPredicatesPreserveTheVerbObjectAndAudience() {
        assertConflict(.polarity, "Authors can sign proofs.", "Authors cannot sign proofs.")
        assertConflict(.polarity, "Guests may camp here.", "Guests may not camp here.")
        assertConflict(.polarity, "Der Zugang ist offen.", "Der Zugang ist nicht offen.")
        assertConflict(.polarity, "La salle est accessible.", "La salle n’est pas accessible.")
        assertConflict(.polarity, "Los tutores pueden participar.", "Los tutores no pueden participar.")
        assertConflict(.polarity, "I docenti possono votare.", "I docenti non possono votare.")
        assertConflict(.polarity, "荷物を預けることができます。", "荷物を預けることができません。")
        assertConflict(.polarity, "会员可以带宠物。", "会员不可以带宠物。")
        assertCompatible("Authors can sign proofs.", "Editors cannot sign proofs.")
        assertCompatible("Authors can sign proofs.", "Authors cannot sign contracts.")
        assertCompatible("Visitors may take photos.", "Visitors may not only take photos.")
    }

    func testExclusiveAndAdditionalRolesNeedTheSameAction() {
        assertConflict(.permission, "Only nurses may enter the ward.", "Doctors may also enter the ward.")
        assertConflict(
            .permission, "Solo una autora puede revisar el plan.", "El editor también puede revisar el plan.")
        assertConflict(.permission, "Nur Eltern dürfen abstimmen.", "Auch Kinder dürfen abstimmen.")
        assertConflict(
            .permission, "Seules les enseignantes peuvent inscrire les élèves.",
            "Les parents peuvent aussi inscrire les élèves.")
        assertCompatible("Only nurses may enter the ward.", "Nurses may also enter the ward.")
        assertCompatible("Only nurses may enter the ward.", "Doctors may also enter the ward in emergencies.")
        assertCompatible("Nurses may enter the ward.", "Doctors may also enter the ward.")
        assertCompatible("Only nurses may enter the ward.", "Only nurses may leave the ward.")
    }

    func testIndexesMapBackToOriginalExcerptsEvenWithIdenticalRules() {
        let passages = ["?", "Dose: 1 g", "Dose: 1000 mg", "Dose: 4 g", "Label: 9 g"]
        XCTAssertEqual(
            PassageConflict.detect(in: passages),
            [.init(first: 1, second: 3, kind: .value)])
    }

    func testOneRepresentativeForEachDistinctAlternative() {
        let group = [
            "Mass: 1 kg", "Mass: 2 kg", "Mass: 3 kg", "Pets are welcome.", "Pets are not welcome.",
            "Children may also apply.", "Only adults may apply.",
        ]
        let repeated = Array(repeating: group, count: 100).flatMap { $0 }
        XCTAssertEqual(
            PassageConflict.detect(in: repeated),
            [
                .init(first: 0, second: 1, kind: .value), .init(first: 0, second: 2, kind: .value),
                .init(first: 3, second: 4, kind: .polarity), .init(first: 5, second: 6, kind: .permission),
            ])
    }

    private func assertCompatible(_ a: String, _ b: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(PassageConflict.detect(in: [a, b]), [], file: file, line: line)
    }

    private func assertConflict(
        _ kind: PassageConflict.Kind, _ a: String, _ b: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        for passages in [[a, b], [b, a]] {
            XCTAssertEqual(
                PassageConflict.detect(in: passages), [.init(first: 0, second: 1, kind: kind)], file: file, line: line)
        }
    }
}
