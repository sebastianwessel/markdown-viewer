import XCTest

@testable import ReaderApp

final class PassageFactsTests: XCTestCase {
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

    func testNumbersAndPlainWordsDoNotBecomeAnchors() {
        XCTAssertEqual(PassageFacts.extract("The app uses a time limit of 30. Next try `42` and `x`."), [])
        XCTAssertEqual(PassageFacts.extract("2026-01-03 25:45, 99:67, 30 settings, 2nd, 30 mse, data30ms"), [])
        XCTAssertEqual(PassageFacts.extract("The quick brown fox."), [])
    }

    func testBoundedExtractionDoesNotPromoteTruncatedTokens() {
        let input = (1...120).map { "ADR-\($0)" }
        XCTAssertEqual(PassageFacts.extract(input.joined(separator: " ")), Array(input.prefix(32)))
        XCTAssertEqual(PassageFacts.extract(String(repeating: "A", count: 1000) + "_TIMEOUT"), [])
    }
}
