import XCTest

@testable import ReaderApp

final class PassageFactsTests: XCTestCase {
    func testLocalizedCurrencyRetainsAmountAndCannotChangeTheUnitOrGuessGrouping() {
        let amount = ["Prix 37,45 €"]
        XCTAssertTrue(PassageFacts.supportsQuantities(in: "Cost €37.45", excerpts: amount))
        XCTAssertFalse(PassageFacts.supportsQuantities(in: "$37.45", excerpts: amount))
        XCTAssertFalse(PassageFacts.supportsQuantities(in: "€37.54", excerpts: amount))
        XCTAssertFalse(PassageFacts.supportsQuantities(in: "€37.450", excerpts: ["37,450 €"]))
    }

    func testDurationAdjectivesKeepTheOriginalUnitAndSign() {
        for separator in ["-", "‐", "‑"] {
            let rule = "A 17" + separator + "hour hold"
            XCTAssertTrue(PassageFacts.supportsQuantities(in: rule, excerpts: ["Hold for 17 hours"]))
            XCTAssertTrue(PassageFacts.supportsQuantities(in: "17 Stunden", excerpts: [rule]))
            XCTAssertFalse(PassageFacts.supportsQuantities(in: "17 minutes", excerpts: [rule]))
            XCTAssertFalse(PassageFacts.supportsQuantities(in: rule, excerpts: ["-17 hours"]))
            XCTAssertFalse(PassageFacts.supportsQuantities(in: rule, excerpts: ["17-H"]))
        }
    }

    func testDurationEvidenceRequiresBothAmountAndUnit() throws {
        let duration = try XCTUnwrap(PassageFacts.durationQualifier("38-minute"))
        XCTAssertTrue(PassageFacts.mentionsAny([duration], in: "Rest for 38 minutes."))
        XCTAssertFalse(PassageFacts.mentionsAny([duration], in: "Count 38 items."))
        XCTAssertFalse(PassageFacts.mentionsAny([duration], in: "Rest for 38 seconds."))
        XCTAssertNil(PassageFacts.durationQualifier("38-B"))
        XCTAssertEqual(PassageFacts.measurementLabels("€14"), PassageFacts.measurementLabels("14 €"))
    }

    func testTechnicalAnchorsAreVerbatimUniqueAndOrdered() {
        let snippet =
            "🌿 **ADR-002** routes from us-east to eu-west. `ATLAS_TIMEOUT`, X-Request-ID and `timeoutMs`. ADR-002, ATLAS_TIMEOUT."
        XCTAssertEqual(
            PassageFacts.extract(snippet),
            ["ADR-002", "us-east", "eu-west", "ATLAS_TIMEOUT", "X-Request-ID", "timeoutMs"])
    }

    func testValuesKeepUnitsAndSourceSpelling() {
        let snippet = "At **09:07 UTC** check 2% and 2,5 %. Then 09:07, 30 ms, 30 seconds, 0.03s, 30 Sekunden, 250毫秒."
        XCTAssertEqual(
            PassageFacts.extract(snippet),
            ["09:07 UTC", "2%", "2,5 %", "09:07", "30 ms", "30 seconds", "0.03s", "30 Sekunden", "250毫秒"])
    }

    func testTranslatedDurationsStillRequireTheSameUnitOnTheSameValue() {
        XCTAssertTrue(PassageFacts.supportsQuantities(in: "5天", excerpts: ["5 days"]))
        XCTAssertFalse(PassageFacts.supportsQuantities(in: "5天", excerpts: ["5 hours"]))
        for source in ["11 godzin", "11 heures", "11 Stunden", "11 horas", "11時間", "11小时", "11 ore", "11 uur"] {
            XCTAssertTrue(PassageFacts.supportsQuantities(in: "11 hours", excerpts: [source]), source)
            XCTAssertFalse(PassageFacts.supportsQuantities(in: "11 minutes", excerpts: [source, "12 minutes"]))
            XCTAssertFalse(PassageFacts.supportsQuantities(in: "10 hours", excerpts: [source]))
        }
        XCTAssertFalse(PassageFacts.supportsQuantities(in: "9 Stunden", excerpts: ["9", "8 h"]))
        XCTAssertFalse(PassageFacts.supportsQuantities(in: "9 hours", excerpts: ["9 hourglass designs"]))
    }

    func testClockNotationRespectsMinutesPeriodAndZone() {
        for source in ["午前7時04分", "7 h 04", "07:04", "7：04", "上午7点4分", "오전 7시04분"] {
            XCTAssertTrue(PassageFacts.supportsQuantities(in: "7:04", excerpts: [source]), source)
            XCTAssertFalse(PassageFacts.supportsQuantities(in: "7:40", excerpts: [source]))
            XCTAssertFalse(PassageFacts.supportsQuantities(in: "7:04 UTC", excerpts: [source]))
        }
        XCTAssertFalse(PassageFacts.supportsQuantities(in: "07:04", excerpts: ["午後7時04分"]))
        XCTAssertTrue(PassageFacts.supportsQuantities(in: "19:04", excerpts: ["午後7時04分"]))
        XCTAssertFalse(PassageFacts.supportsQuantities(in: "07:04", excerpts: ["7時間04分"]))
    }

    func testNumbersAndPlainWordsDoNotBecomeAnchors() {
        XCTAssertEqual(PassageFacts.extract("The app uses a time limit of 30. Next try `42` and `x`."), [])
        XCTAssertEqual(PassageFacts.extract("2026-01-03 25:45, 99:67, 30 settings, 2nd, 30 mse, data30ms"), [])
        XCTAssertEqual(PassageFacts.extract("The quick brown fox."), [])
    }

    func testExtractionKeepsLateFactsAndWholeIdentifiers() {
        let input = (1...120).map { "ADR-\($0)" }
        XCTAssertEqual(PassageFacts.extract(input.joined(separator: " ")), input)
        let identifier = String(repeating: "A", count: 1000) + "_TIMEOUT"
        let prose = String(repeating: "🍂 ", count: 5000)
        XCTAssertEqual(PassageFacts.extract(prose + identifier), [identifier])
    }
}
