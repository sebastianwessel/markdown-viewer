import Foundation
import XCTest

@testable import ReaderApp

final class RelatedPassageSuggestionTests: XCTestCase {
    private func passage(
        _ file: String, _ quote: String, _ reason: RelatedPassage.Reason, _ score: Int,
        source: String? = nil, evidence: String? = nil
    ) -> RelatedPassage {
        let text = source ?? quote
        return RelatedPassage(
            url: URL(fileURLWithPath: "/not-read/" + file + ".md"), bytes: Data(text.utf8),
            range: (text as NSString).range(of: quote), quote: quote, heading: nil, metadata: "",
            reason: reason, score: score, evidence: evidence)
    }

    func testWideningCannotReinstateARejectedMeasurementOrContextLabel() {
        let pin = passage("lens", "The lens settings are 15% and 80%.", .selection, 0)
        let unrelated = passage("tax", "Tax bands are 15% and 80%.", .semantic, 13, evidence: "15%")
        let label = passage("other", "Lens settings for photography", .context, 20)
        XCTAssertTrue(RelatedPassageIndex.exploreRows(in: [pin, unrelated, label]).isEmpty)
    }

    func testArchivedSelectionCanBeCorroboratedByOneCurrentCopy() {
        let text = "Keep the return slip with the receipt."
        var pin = passage("pin", text, .selection, 0)
        pin.isRetired = true
        var archive = passage("old", text, .possible, 26)
        archive.isRetired = true
        let live = passage("guide", text, .possible, 21)
        XCTAssertEqual(RelatedPassageIndex.exploreRows(in: [pin, archive, live]), [2])
        XCTAssertTrue(RelatedPassageIndex.exploreRows(in: [pin, archive]).isEmpty)
    }

    func testAnAdditionalSourceDoesNotChangeWhichSiblingRuleIsRelevant() {
        let first = "The south pier opens at noon for visitors."
        let second = "The north hall opens at dawn for visitors."
        let hours = first + "\n" + second
        let rows = [
            passage("pin", "Where do visitors check in and when does it open?", .selection, 0),
            passage("map", "Visitors check in at the south pier.", .possible, 19),
            passage("hours", first, .possible, 17, source: hours),
            passage("hours", second, .possible, 19, source: hours),
            passage("fees", "Visitors pay no admission at check in.", .possible, 21),
        ]
        XCTAssertEqual(RelatedPassageIndex.exploreRows(in: rows), [1, 2, 4])
    }

    func testRepeatingOneValueCannotSuppressADifferentAnswer() {
        let first = "The red barrel holds exactly one hundred liters."
        let second = "The red barrel holds exactly sixty seven liters."
        for pair in [[first, second], [second, first]] {
            let source = pair.joined(separator: "\n")
            let rows = [
                passage("pin", "What capacity does the red barrel have?", .selection, 0),
                passage("guide", "The red barrel capacity is one hundred liters.", .possible, 22),
                passage("rules", pair[0], .possible, 17, source: source),
                passage("rules", pair[1], .possible, 17, source: source),
            ]
            XCTAssertEqual(RelatedPassageIndex.exploreRows(in: rows), [1, 2, 3])
        }
    }

    func testFirstAnswerCanIdentifyWhichParallelRuleApplies() {
        let question = "Which desk handles winter permits and when does it open?"
        let instruction = "Pick up winter permits at the mountain lodge."
        let same = "The mountain lodge opens at 08:00 during winter."
        let different = "The village hall opens at 09:00 during winter."
        let conflict = "The mountain lodge opens at 09:00 during winter."
        func suggestions(_ first: String, _ second: String, for pin: String) -> Set<Int> {
            let source = first + "\n" + second
            return RelatedPassageIndex.exploreRows(in: [
                passage("question", pin, .selection, 0),
                passage("permits", instruction, .possible, 28),
                passage("hours", first, .possible, 20, source: source),
                passage("hours", second, .possible, 17, source: source),
            ])
        }
        XCTAssertEqual(suggestions(same, different, for: question), [1, 2])
        XCTAssertEqual(suggestions(different, same, for: question), [1, 3])
        XCTAssertEqual(suggestions(same, conflict, for: question), [1, 2, 3])
        XCTAssertEqual(suggestions(same, different, for: question + " Compare with the village hall."), [1, 2, 3])
    }

    func testSuggestsOnlyDistinctEvidenceIncludingIndependentPassagesInOneDocument() {
        let policy = "Remove the packing film before cutting.\nCut the panel on a stable bench."
        let rows = [
            passage("pin", "Prepare the panel for cutting.", .selection, 0),
            passage("check", "Cut only after checking the panel thickness.", .semantic, 10),
            passage("policy", "Remove the packing film before cutting.", .linked, 42, source: policy),
            passage("policy", "Cut the panel on a stable bench.", .linked, 38, source: policy),
            passage("copy", "  Remove  the packing film before cutting.  ", .possible, 32),
            passage("template", "Use the cutting template for this panel.", .backlink, 19),
            passage("another", "Prepare the panel for cutting.", .linked, 58),
        ]
        XCTAssertEqual(RelatedPassageIndex.suggestedRows(in: rows), [1, 2, 3, 5])
        XCTAssertEqual(RelatedPassageIndex.suggestedRows(in: Array(rows.prefix(4))), [1, 2, 3])
        XCTAssertTrue(RelatedPassageIndex.suggestedRows(in: Array(rows.dropFirst())).isEmpty)
    }

    func testLeavesAmbiguityNavigationAndWeakCoincidencesForManualReview() {
        let rows = [
            passage("pin", "The second camera has 15% charge.", .selection, 0),
            passage("title", "# Camera", .linked, 55),
            passage("nav", "[Camera](camera.md)", .backlink, 28),
            passage("index", "See [camera](lens.md) or [charge](guide.md).", .linked, 33),
            passage("ambiguous", "The second camera uses a flash.", .ambiguous, 72),
            passage("numeric", "Add 15% tax on delivery.", .possible, 25, evidence: "15%"),
            passage("weak", "Record the second session.", .possible, 6),
            passage("pin", "Check the camera.", .linked, 50),
        ]
        XCTAssertTrue(RelatedPassageIndex.suggestedRows(in: rows).isEmpty)
        XCTAssertTrue(RelatedPassageIndex.exploreRows(in: rows).isEmpty)
    }

    func testCountsEachFileOnceAgainstPinnedBudgetAndSkipsOversizedCandidates() {
        let first = "The gate opens at noon."
        let second = "The gate closes at sunset."
        let guide = first + "\n" + second + String(repeating: " ", count: 300 * 1024)
        let pin = "Which gate is open?"
        let rows = [
            passage("pin", pin, .selection, 0, source: pin + String(repeating: " ", count: 200 * 1024)),
            passage("guide", first, .linked, 36, source: guide),
            passage("guide", second, .linked, 31, source: guide),
            passage("other", first, .linked, 72, source: first + String(repeating: " ", count: 320 * 1024)),
            passage("shift", "The gate supervisor arrives before noon.", .semantic, 9),
        ]
        XCTAssertEqual(RelatedPassageIndex.suggestedRows(in: rows), [1, 2, 4])
        XCTAssertEqual(RelatedPassageIndex.exploreRows(in: rows), [1, 2, 4])
    }

    func testIndependentRulesInOneHandbookKeepTheirRangesAndShareOneSnapshot() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let agenda = root.appendingPathComponent("agenda.md")
        let question = "Which stations offer bicycle repair appointments?"
        let pinBytes = Data(question.utf8)
        try pinBytes.write(to: agenda)
        let handbook = root.appendingPathComponent("stations.md")
        let rules = (1...16).map { "Station \($0) offers bicycle repair appointments on Thursdays." }
        let bytes = Data(rules.joined(separator: "\n\n").utf8)
        try bytes.write(to: handbook)
        let span = NSRange(location: 0, length: question.utf16.count)
        let index = try RelatedPassageIndex.scan(
            root: root, document: agenda, source: question, focus: question, focusRange: span,
            includeAdditional: true)
        let pin = index.selection(in: agenda, range: span, text: question, bytes: pinBytes)
        let rows = [pin] + index.matches
        let checked = RelatedPassageIndex.exploreRows(in: rows)
        XCTAssertEqual(Set(checked.map { rows[$0].quote }), Set(rules))
        let passages = checked.sorted(by: >).map {
            AssistantPassage(url: handbook, bytes: bytes, range: rows[$0].range)
        }
        let project = try XCTUnwrap(AssistantProject(passages: passages))
        XCTAssertEqual(project.files.compactMap(\.excerpt), passages.map(\.range))
        XCTAssertNil(AssistantProject(passages: passages + [try XCTUnwrap(passages.first)]))
        try Data("Revised".utf8).write(to: handbook)
        XCTAssertNil(AssistantProject(passages: passages))
    }

    func testExploreAddsCurrentSupportWithoutFillingSpareSpaceWithArchivedRules() throws {
        let quote = "At the pier, keep the beacon key in the safe."
        let source = "---\nstatus: archived\n---\n" + quote
        let page = try PassageLibrary.Page(
            file: URL(fileURLWithPath: "/archive.md"), bytes: Data(source.utf8), source: source)
        var archived = page.excerpt(try XCTUnwrap(page.lines.last))
        archived.score = 6
        let rows = [
            passage("pin", "Where is the beacon key for the pier kept?", .selection, 0),
            archived,
            passage("current", "The pier office keeps the beacon key.", .possible, 6),
        ]
        XCTAssertTrue(RelatedPassageIndex.suggestedRows(in: rows).isEmpty)
        XCTAssertEqual(RelatedPassageIndex.exploreRows(in: rows), [2])
        archived.score = 20
        var current = passage("current", quote, .possible, 15)
        XCTAssertEqual(RelatedPassageIndex.exploreRows(in: [rows[0], archived, current]), [2])
        XCTAssertEqual(RelatedPassageIndex.exploreRows(in: [rows[0], current, archived]), [1])
        current.score = 9
        XCTAssertEqual(RelatedPassageIndex.exploreRows(in: [rows[0], archived, current]), [2])
        XCTAssertEqual(RelatedPassageIndex.exploreRows(in: [rows[0], archived]), [1])
    }

    func testExploreSkipsHiddenLinesAndKeepsIndependentDetails() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = """
            <!--
            The assembly desk opens at dawn.
            -->
            The assembly desk opens at noon. <!-- internal -->
            The assembly desk opens at sunset.
            """
        let reference = root.appendingPathComponent("hours.md")
        try Data(text.utf8).write(to: reference)
        let file = root.appendingPathComponent("agenda.md")
        let question = "When does the assembly desk open?"
        let bytes = Data(question.utf8)
        try bytes.write(to: file)
        let range = NSRange(location: 0, length: question.utf16.count)
        let index = try RelatedPassageIndex.scan(
            root: root, document: file, source: question, focus: question, focusRange: range, includeAdditional: true)
        let pin = index.selection(in: file, range: range, text: question, bytes: bytes)
        let page = try XCTUnwrap(index.library.pages[reference.resolvingSymlinksInPath()])
        let rows =
            [pin]
            + page.lines.map { line in
                var item = page.excerpt(line)
                item.score = 25
                return item
            }
        let checked = RelatedPassageIndex.exploreRows(in: rows)
        XCTAssertEqual(checked.map { rows[$0].quote }, ["The assembly desk opens at sunset."])
    }

    func testOneDirectLinkToASinglePassageCanBridgeDifferentLanguages() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let selection = "入場券は？"
        let source = selection + "\n\n[Guía](visitas.md)\n"
        let file = root.appendingPathComponent("agenda.md")
        let reference = root.appendingPathComponent("visitas.md")
        let detail = "La entrada se recoge en la taquilla."
        try Data(source.utf8).write(to: file)
        func suggestions(_ body: String) throws -> [String] {
            try Data(("# Visitas\n\n" + body).utf8).write(to: reference)
            let range = (source as NSString).range(of: selection)
            let index = try RelatedPassageIndex.scan(
                root: root, document: file, source: source, focus: selection, focusRange: range, includeAdditional: true
            )
            let pin = index.selection(in: file, range: range, text: selection, bytes: Data(source.utf8))
            let rows = [pin] + index.matches
            return RelatedPassageIndex.suggestedRows(in: rows).map { rows[$0].quote }
        }
        XCTAssertEqual(try suggestions(detail), [detail])
        XCTAssertTrue(try suggestions(detail + "\n\nLa terraza está abierta.").isEmpty)
    }

    func testWeakLinkRequiresTheSameSectionOrAnAdjacentLineWithoutHeadings() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("handbook.md")
        let policy = root.appendingPathComponent("payroll.md")
        let reference = "Salary payments are made on Fridays."
        try Data(reference.utf8).write(to: policy)
        let pin = "何曜日？"
        let link = "[Payroll](payroll.md)"
        func suggestions(_ source: String) throws -> Set<Int> {
            try Data(source.utf8).write(to: file)
            let range = (source as NSString).range(of: pin)
            let index = try RelatedPassageIndex.scan(
                root: root, document: file, source: source, focus: pin, focusRange: range, includeAdditional: true)
            XCTAssertEqual(index.matches.map(\.quote), [reference], "Manual lookup should retain the link")
            let selection = index.selection(in: file, range: range, text: pin, bytes: Data(source.utf8))
            return RelatedPassageIndex.suggestedRows(in: [selection] + index.matches)
        }
        XCTAssertTrue(try suggestions("# 予約\n\n\(pin)\n\n# 給与\n\n\(link)").isEmpty)
        XCTAssertTrue(try suggestions("\(pin)\n\n別の話題\n\n\(link)").isEmpty)
        XCTAssertEqual(try suggestions("\(link)\n\n\(pin)"), [1])
        XCTAssertEqual(try suggestions("# 給与\n\n\(pin)\n\n備考\n\n\(link)"), [1])
    }
}
