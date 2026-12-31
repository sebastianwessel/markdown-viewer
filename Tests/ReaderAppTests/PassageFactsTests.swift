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

    func testJapaneseDurationNeedsTemporalContext() {
        for text in ["所要時間は12分です。", "乗車時間は12分です。", "最短12分。", "12分ごとに通知します。", "12分経過"] {
            XCTAssertTrue(PassageFacts.supportsQuantities(in: "12 minutes", excerpts: [text]))
            XCTAssertTrue(PassageFacts.supportsQuantities(in: "12分です。", excerpts: [text]))
            XCTAssertTrue(PassageFacts.supportsQuantities(in: "12分", excerpts: [text]))
            XCTAssertFalse(PassageFacts.supportsQuantities(in: "12", excerpts: [text]))
            XCTAssertFalse(PassageFacts.supportsQuantities(in: "12 seconds", excerpts: [text]))
        }
        for text in ["7時間12分", "12分の1", "午前9時12分", "得分12分", "12分"] {
            XCTAssertFalse(PassageFacts.supportsQuantities(in: "12 minutes", excerpts: [text]))
        }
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

extension PassageFactsTests {
    func testOrderedRangesKeepBothSignsAndSharedUnit() {
        func matches(_ claim: String, _ sources: String...) -> Bool {
            PassageFacts.supportsQuantities(in: claim, excerpts: sources)
        }
        for interval in ["10-20 seconds", "10–20 s", "10 to 20 seconds", "10 bis 20 Sekunden", "10 s – 20 s"] {
            XCTAssertTrue(matches("10–20 seconds", interval), interval)
            XCTAssertTrue(matches(interval, "10-20 s"), interval)
            XCTAssertFalse(matches("-20 seconds", interval), interval)
            XCTAssertFalse(matches("20–10 seconds", interval), interval)
            XCTAssertFalse(matches("10–20 ms", interval), interval)
        }
        XCTAssertFalse(matches("10–20 attempts", "10 attempts", "20 attempts"))
        XCTAssertFalse(matches("10–20 attempts", "20–10 attempts"))
        XCTAssertFalse(matches("-5 to 2 °C", "−5–−2 °C"))
        XCTAssertTrue(matches("-5 to -2 °C", "−5–−2 °C"))
        XCTAssertTrue(matches("-5 to -2 °C", "-5--2 °C"))
        XCTAssertTrue(matches("8–12 €", "€8 to €12"))
        XCTAssertTrue(matches("٣٠–٤٥ ثانية", "30-45 ثانية"))
        XCTAssertTrue(matches("3 to 5 hours", "3–5 heures"))
        XCTAssertFalse(matches("10 to 20 seconds", "10 ms to 20 s"))
        XCTAssertFalse(matches("10–20 seconds", "10\n-20 seconds"))
        XCTAssertTrue(matches("−20 seconds", "-20s"))
        XCTAssertFalse(matches("20 seconds", "-20s"))
        XCTAssertTrue(matches("2026-03-19", "Released on 2026-03-19"))
        XCTAssertFalse(matches("2026 to 03", "Released on 2026-03-19"))
        XCTAssertFalse(matches("-19", "Released on 2026-03-19"))
        for setting in ["RATE_2", "timeout2", "v2"] {
            let text = "Set \(setting) to 30 seconds."
            XCTAssertTrue(matches("30 s", text))
            XCTAssertFalse(matches("2–30 seconds", text))
        }
        XCTAssertFalse(matches("1000 seats", "1,000 seats"))
    }

    func testCaseSensitiveEngineeringUnits() {
        for (lhs, rhs) in [
            ("mW", "MW"), ("Mb", "MB"), ("kWh", "Wh"), ("kHz", "MHz"), ("mA", "A"), ("S", "s"), ("mS", "ms"),
            ("H", "h"),
        ] {
            XCTAssertFalse(PassageFacts.supportsQuantities(in: "12 " + lhs, excerpts: ["12 " + rhs]), lhs)
            XCTAssertTrue(PassageFacts.supportsQuantities(in: "12 " + lhs, excerpts: ["12" + lhs]), lhs)
        }
    }
}
