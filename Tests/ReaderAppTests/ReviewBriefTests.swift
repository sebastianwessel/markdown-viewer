import ReaderRendering
import XCTest

@testable import ReaderApp

final class ReviewBriefTests: XCTestCase {
    private func brief(_ before: String, _ current: String) -> ReviewBrief {
        ReviewBrief(before: before, current: current, path: "docs/guide.md")
    }

    private func passage(_ source: String, _ range: NSRange?) throws -> String {
        let span = try XCTUnwrap(range)
        XCTAssertGreaterThan(span.length, 0)
        return String(source[try XCTUnwrap(Range(span, in: source))])
    }

    func testKeepsSourceOrderAndPreciseAnchorsAcrossCRLFAndEmoji() throws {
        let old =
            "# 🧭 Start\r\nAn   example\r\n\r\n## Retry\r\nWait 2 minutes.\r\n\r\n## Access\r\nYou may sign in.\r\n"
        let new = "# 🧭 Start\r\nAn example\r\n\r\n## Retry\r\nWait 5 minutes.\r\n\r\n## Access\r\nYou must sign in.\r\n"
        let result = brief(old, new)
        XCTAssertEqual(result, brief(old, new))
        XCTAssertEqual(result.items.map(\.section), ["🧭 Start", "Retry", "Access"])
        XCTAssertEqual(
            result.items.map(\.title),
            ["Spacing or emphasis", "Value changed", "Text changed"].map(reviewBriefString))
        XCTAssertEqual(result.omittedCount, 0)
        for item in result.items {
            XCTAssertEqual(try passage(old, item.beforeRange), item.before)
            XCTAssertEqual(try passage(new, item.currentRange), item.current)
        }
    }

    func testUnchangedValuesAndLinksDoNotOverstateProseChanges() throws {
        let old = "See [these 3 steps](guide.md) for details."
        let changedLabel = "See [the 3 steps](guide.md) for details."
        let changedURL = "See [these 3 steps](new.md) for details."
        XCTAssertEqual(brief(old, changedLabel).items.first?.title, reviewBriefString("Text changed"))
        let item = try XCTUnwrap(brief(old, changedURL).items.first)
        XCTAssertEqual(item.title, reviewBriefString("Link target"))
        XCTAssertEqual(try passage(changedURL, item.currentRange), changedURL)
    }

    func testValueLabelPreservesTheSettingOrSurroundingInstruction() {
        let config = brief("export ATLAS_TIMEOUT=20", "export ATLAS_TIMEOUT=30").items.first
        XCTAssertEqual(config?.changeTitle, "ATLAS_TIMEOUT · 20 → 30")
        let sentence = brief("Timeout: 20 seconds", "Timeout: 30 seconds").items.first
        XCTAssertEqual(sentence?.changeTitle, "Timeout: 20 → 30 seconds")
        XCTAssertTrue(brief("Zeitlimit 20", "Zeitlimit 30").items.first?.changeTitle.contains("Zeitlimit") == true)
    }

    func testCompactTransitionOnlyPairsTheSameValueInContext() {
        XCTAssertEqual(
            brief("Wait 30 seconds.", "Wait 90 seconds.").items.first?.changeTitle, "Wait 30 → 90 seconds.")
        XCTAssertEqual(brief("Rate 2% for 5 min", "Rate 5% for 5 min").items.first?.transition, "2% → 5%")
        XCTAssertNil(brief("Errors 2%", "Failures 5%").items.first?.transition)
        XCTAssertNil(brief("Wait 2 minutes.", "After 1 retry wait 2 minutes.").items.first?.transition)
    }

    func testNoKeywordOrUnitGuessesInLocalChangeLabels() throws {
        for (old, new) in [
            ("May", "June"), ("Ready?", "Not ready"), ("Muss es sein?", "Nein."),
            ("待ち時間", "待ち時間は？"), ("Status: enabled", "Status: disabled"),
            ("Wait 1 second.", "Wait 5 minutes."), ("Espera 20 segundos.", "Espera 30 minutos."),
        ] {
            let item = try XCTUnwrap(brief(old, new).items.first)
            XCTAssertEqual(item.title, reviewBriefString("Text changed"))
            XCTAssertNil(item.transition)
            XCTAssertEqual(item.current, new)
        }
        let title = brief("Espera 20 segundos.", "Espera 30 segundos.").items.first?.changeTitle
        XCTAssertEqual(title, "Espera 20 → 30 segundos.")
    }

    func testOnlyAvailableRevisionCarriesARange() throws {
        let text = "\r\n## Additional help\r\nContact us.\r\n"
        let added = try XCTUnwrap(brief("", text).items.first)
        XCTAssertEqual(added.title, reviewBriefString("Section added"))
        XCTAssertNil(added.beforeRange)
        XCTAssertNil(added.before)
        XCTAssertEqual(try passage(text, added.currentRange), "Contact us.")
        let removed = try XCTUnwrap(brief(text, "").items.first)
        XCTAssertEqual(removed.title, reviewBriefString("Section removed"))
        XCTAssertEqual(removed.section, "Additional help")
        XCTAssertNil(removed.current)
        XCTAssertNil(removed.currentRange)
        XCTAssertEqual(try passage(text, removed.beforeRange), "Contact us.")
        let deletion = ReviewBrief(before: "Earlier", current: "", path: "other.md", oldPath: "docs/first.md")
        XCTAssertEqual(deletion.items.first?.section, "first.md")
        XCTAssertEqual(deletion.items.first?.title, reviewBriefString("Text removed"))
        XCTAssertEqual(brief("", "Later").items.first?.title, reviewBriefString("Text added"))
    }

    func testIgnoresHeadingsInMetadataAndCodeExamples() throws {
        let original =
            "---\n# Metadata note\ntitle: First\n---\n## Setup\n~~~bash\n# Not a heading\nPORT=8080\n~~~\nContinue."
        let updated = original.replacing("First", with: "Second").replacing("8080", with: "9000")
        let result = brief(original, updated)
        XCTAssertEqual(result.items.map(\.section), ["guide.md", "Setup"])
        XCTAssertEqual(try passage(updated, result.items.last?.currentRange), "PORT=9000")
    }

    func testLongRepeatedParagraphShowsTheActualChangeWithoutLosingItsPosition() throws {
        let repeated = String(repeating: "🌊 tide ", count: 40)
        let a = repeated + "blue" + repeated
        let b = repeated + "green" + repeated
        let old = a + "\n# Second\n" + a
        let new = a + "\n# Second\n" + b
        let item = try XCTUnwrap(brief(old, new).items.first)
        XCTAssertTrue(try XCTUnwrap(item.before).contains("blue"))
        XCTAssertTrue(try XCTUnwrap(item.current).contains("green"))
        XCTAssertFalse(try XCTUnwrap(item.current).contains(repeated))
        XCTAssertFalse(try XCTUnwrap(item.before).contains(repeated))
        XCTAssertGreaterThan(try XCTUnwrap(item.beforeRange).location, a.utf16.count)
        XCTAssertTrue(try passage(new, item.currentRange).contains("green"))
    }

    func testLongLinkShowsTheChangedDestination() throws {
        let prefix = "[Guide](https://example.org/" + String(repeating: "chapter/", count: 25)
        let old = prefix + "setup.md)"
        let new = prefix + "deploy.md)"
        let item = try XCTUnwrap(brief(old, new).items.first)
        XCTAssertEqual(item.title, reviewBriefString("Link target"))
        XCTAssertTrue(try XCTUnwrap(item.before).contains("setup.md"))
        XCTAssertTrue(try XCTUnwrap(item.current).contains("deploy.md"))
        XCTAssertTrue(try passage(new, item.currentRange).contains("deploy.md"))
    }

    func testRequirementWordsDoNotReorderOrInterpretLocalExcerpts() {
        let old = (0..<11).map { "## Step \($0)\nEarlier text.\n" }.joined() + "Finish\nAnmeldung ist optional."
        let new = old.replacing("Earlier", with: "Later").replacing("optional", with: "erforderlich")
        let result = brief(old, new)
        XCTAssertEqual(result.totalCount, SnapshotEdit.markdown(before: old, current: new).count)
        XCTAssertEqual(result.items.count, 12)
        XCTAssertEqual(result.omittedCount, 0)
        XCTAssertEqual(result.items.dropLast().map(\.section), (0..<11).map { "Step \($0)" })
        XCTAssertEqual(result.items.last?.title, reviewBriefString("Text changed"))
        XCTAssertEqual(result.items.last?.current, "Anmeldung ist erforderlich.")
    }

    func testLargeGeneratedParagraphCanSurfaceALateChange() throws {
        let text = String(repeating: "A random sentence in a large document. ", count: 2500)
        let item = try XCTUnwrap(brief(text + "It may.", text + "It must.").items.first)
        XCTAssertTrue(try XCTUnwrap(item.current).contains("must"))
    }

    func testChangedConfigurationValuesForTheSameKey() throws {
        let assignments = [
            "sdk.region = \"us-east\"", "const region = 'us-east';", "export REGION=us-east",
            "REGION=us-east", "  \"region\": \"us-east\",", "region: 'us-east'", "{\"region\":\"us-east\"}",
        ]
        for assignment in assignments {
            let old = "## Client\n" + assignment + "\r\n"
            let new = old.replacing("us-east", with: "eu-west")
            let item = try XCTUnwrap(brief(old, new).items.first)
            XCTAssertEqual(item.title, reviewBriefString("Value changed"), assignment)
            XCTAssertEqual(item.transition, "us-east → eu-west", assignment)
            XCTAssertEqual(try passage(new, item.currentRange), item.current)
        }
    }

    func testDoesNotInferSettingChangesFromProseOrDifferentKeys() throws {
        let examples = [
            ("Note: east", "Note: west"),
            ("Use region = east.", "Use region = west."),
            ("REGION=us-east", "LOCATION=eu-west"),
            ("sdk.region == east", "sdk.region == west"),
            ("region: 'east'", "region: \"east\""),
        ]
        for (old, new) in examples {
            XCTAssertEqual(try XCTUnwrap(brief(old, new).items.first).title, reviewBriefString("Text changed"), old)
        }
    }

    func testNoFabricatedHighlightsForEmptyOrWhitespaceOnlyEdits() {
        XCTAssertEqual(brief("same", "same").totalCount, 0)
        let result = brief("same\n", "same\n \n")
        XCTAssertEqual(result.omittedCount, 1)
        XCTAssertTrue(result.items.isEmpty)
    }
}
