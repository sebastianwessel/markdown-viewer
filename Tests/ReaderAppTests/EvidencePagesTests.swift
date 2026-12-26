import AppKit
import SwiftUI
import XCTest

@testable import ReaderApp

@MainActor
final class EvidencePagesTests: XCTestCase {
    private func passage(_ source: String, _ quote: String, range: NSRange? = nil, file: String = "pilot.md")
        -> RelatedPassage
    {
        RelatedPassage(
            url: URL(fileURLWithPath: "/sample/" + file), bytes: Data(source.utf8),
            range: range ?? (source as NSString).range(of: quote), quote: quote,
            heading: nil, metadata: "", reason: .possible, score: 0)
    }

    func testPinUsesExactSecondOccurrenceWithUnicodeAndStaysInsideSection() throws {
        let quote = "Für A 30, für B 30 Sekunden."
        let source = "🧭\r\n## Regeln\r\n\r\n" + quote + "\r\n\r\n## Archiv\r\nVorgänger 40"
        let row = passage(source, quote)
        let focus = (source as NSString).range(of: "30", options: .backwards)
        let preview = try XCTUnwrap(EvidenceExcerpt(row, expanded: true, focus: focus))
        XCTAssertEqual(preview.line, 4)
        XCTAssertEqual(String(preview.before.characters), "Für A 30, für B")
        XCTAssertEqual(String(preview.marked.characters), "30")
        XCTAssertEqual(String(preview.after.characters), "Sekunden.")
        XCTAssertNil(EvidenceExcerpt(row, expanded: true, focus: (source as NSString).range(of: "40")))
        XCTAssertTrue(try XCTUnwrap(EvidenceExcerpt(row, expanded: true)).after.characters.isEmpty)
    }

    func testInvalidRevisionOffsetAndInventedQuoteNeverMoveTheMark() {
        let source = "🧭\nEast: 10 s\nWest: 20 s"
        let east = (source as NSString).range(of: "East: 10 s")
        XCTAssertNil(EvidenceExcerpt(passage(source, "West: 20 s", range: east), expanded: false))
        XCTAssertNil(EvidenceExcerpt(passage(source, "East: 20 s"), expanded: false))
        let compass = passage(source, "🧭")
        XCTAssertNotNil(EvidenceExcerpt(compass, expanded: false))
        XCTAssertNil(EvidenceExcerpt(compass, expanded: false, focus: NSRange(1..<2)))
        for range in [
            NSRange(1..<2), NSRange(0..<0), NSRange(location: Int.max, length: 1),
            NSRange(location: 1, length: Int.max),
        ] {
            XCTAssertNil(EvidenceExcerpt(passage(source, "🧭", range: range), expanded: true))
        }
    }

    func testTextOnlyProjectionPreservesListNumbersAndEmphasisWithoutActiveDestinations() throws {
        let quote = "3. Select **East Quay**. Check `START`."
        let text = "[remote](https://example.invalid/)\n" + quote + "\n![photo](file:///tmp/no.png)"
        let row = passage(text, quote)
        let preview = try XCTUnwrap(EvidenceExcerpt(row, expanded: true))
        XCTAssertEqual(String(preview.marked.characters), "3. Select East Quay. Check START.")
        XCTAssertTrue(
            preview.marked.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        XCTAssertTrue(preview.marked.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
        for excerpt in [preview.before, preview.marked, preview.after] {
            XCTAssertFalse(excerpt.runs.contains { $0.link != nil || $0.imageURL != nil })
        }
        let edge = "  A[Go] --> B[Wait]"
        let diagram = try XCTUnwrap(EvidenceExcerpt(passage(edge, edge, file: "path.mmd"), expanded: true))
        XCTAssertEqual(String(diagram.marked.characters), edge)
        XCTAssertEqual(diagram.marked.inlinePresentationIntent, .code)
    }

    func testComparedInstructionsKeepTheOriginalWordsAndEmphasizeOnlyDifferences() throws {
        for (text, reference, expected) in [
            ("🔑 Accès pendant 15 jours.", "🔑 Accès pendant 10 jours.", "15"),
            ("入場は午後３時まで", "入場は午後５時まで", "３"),
            ("Use the side entrance.", "Use the entrance.", "side "),
        ] {
            let actual = AttributedString(text)
            let span = try XCTUnwrap(actual.differingSpan(from: AttributedString(reference)))
            XCTAssertEqual(String(actual[span].characters), expected)
            XCTAssertNil(actual.differingSpan(from: actual))
        }
    }

    func testAtlasComparisonMarksOnlyTheWholeDifferingNumberAndKeepsContextLocal() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas/product")
        func sample(_ file: String, _ timeout: Int) throws -> EvidenceExcerpt {
            let text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
            let row = passage(text, "Set the export timeout to \(timeout) seconds.")
            return try XCTUnwrap(EvidenceExcerpt(row, expanded: true))
        }
        let a = try sample("clarity.md", 10)
        let b = try sample("settings.md", 20)
        XCTAssertEqual(a.line, 30)
        XCTAssertEqual(b.line, 42)
        XCTAssertTrue(String(a.after.characters).contains("Generate"))
        XCTAssertTrue(String(b.after.characters).contains("five minute buckets"))
        for (page, other, expected) in [(a, b, "10"), (b, a, "20")] {
            let mark = page.highlight(comparedWith: other, dark: false)
            let differences = mark.runs.filter { $0.underlineStyle == .single }
            XCTAssertEqual(differences.map { String(mark[$0.range].characters) }, [expected])
            XCTAssertNotNil(mark.backgroundColor)
            XCTAssertFalse(String(mark.characters).contains("Generate"))
        }
    }

    func testSameDocumentKeepsDistinctExactMarksAndIsolatesRevisionsAndInvalidQuotes() throws {
        let text = "🧭\r\nCheck 30.\r\nCheck 30.\r\n![image](https://example.invalid/ignore)"
        let first = passage(text, "Check 30.")
        let second = passage(text, "Check 30.", range: (text as NSString).range(of: "Check 30.", options: .backwards))
        let focus = (text as NSString).range(of: "30")
        let older = passage("Earlier: 40.", "40")
        let invalid = passage(text, "40", range: focus)
        let papers = EvidencePapers(source: first, related: [older, second, invalid], focus: focus, revision: nil)
        XCTAssertEqual(papers.pages, [[0, 2], [1], [3]])
        let document = try XCTUnwrap(papers.document(at: 2))
        XCTAssertEqual(document.marks, [focus, second.range])
        XCTAssertEqual(document.active, second.range)
        XCTAssertEqual(document.text, text)
        XCTAssertEqual(papers.document(at: 1)?.marks, [older.range])
        XCTAssertNil(papers.document(at: 3))
        XCTAssertNil(papers.document(at: Int.max))
        let historical = EvidencePapers(source: first, related: [second], focus: focus, revision: "Previous")
        XCTAssertEqual(historical.pages, [[0], [1]])
    }

    func testSteppingReusesOnlyVerifiedPapers() throws {
        let lens = EvidenceLens()
        let current = passage("Plan: 30.", "30")
        let older = passage("Plan: 20.", "20")
        let wrongQuote = passage("Plan: 30.", "20", range: current.range)
        func snapshot(_ row: RelatedPassage) -> EvidencePapers {
            lens.papers(source: row, related: [], focus: nil, revision: nil)
        }
        let board = snapshot(current)
        XCTAssertEqual(board.id, snapshot(current).id)
        XCTAssertNil(snapshot(wrongQuote).document(at: 0))
        XCTAssertNotEqual(board.id, snapshot(older).id)
        XCTAssertEqual(snapshot(older).document(at: 0)?.text, "Plan: 20.")
    }

    func testConnectorTracksMarkedLineAfterReflowAndMirrorsItsGutter() {
        let first = CGRect(x: 12, y: 58, width: 222, height: 34)
        let second = CGRect(x: 12, y: 340, width: 222, height: 16)
        let narrow = EvidenceConnector.path(from: first, to: second, wide: false, width: 266)
        XCTAssertEqual(narrow.boundingRect.minY, first.midY - 4)
        XCTAssertEqual(narrow.boundingRect.maxY, second.midY + 4)
        XCTAssertGreaterThan(narrow.boundingRect.minX, first.maxX)
        let definition = EvidenceConnector.path(
            from: first, to: second, wide: false, width: 266, suppliesDefinition: true)
        XCTAssertEqual(definition.boundingRect.minY, first.midY - 4)
        XCTAssertEqual(definition.boundingRect.maxY, second.midY)
        let rtl = EvidenceConnector.path(
            from: first.offsetBy(dx: 20, dy: 0), to: second.offsetBy(dx: 20, dy: 0), wide: false, width: 266)
        XCTAssertLessThan(rtl.boundingRect.maxX, 32)
        let right = second.offsetBy(dx: 320, dy: -250)
        for (a, b) in [(first, right), (right, first)] {
            let connector = EvidenceConnector.path(from: a, to: b, wide: true, width: 590)
            XCTAssertGreaterThan(connector.boundingRect.minX, first.maxX)
            XCTAssertLessThan(connector.boundingRect.maxX, right.minX)
        }
    }

    func testExplorePreviewDoesNotExpandAssistantScopeAndIgnoresStaleCallbacks() throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit requires a desktop session.")
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = "Configure EDIT_LIMIT in [settings](settings.md)."
        let file = root.appendingPathComponent("main.md")
        try Data(text.utf8).write(to: file)
        try Data("Use EDIT_LIMIT in production.".utf8).write(to: root.appendingPathComponent("settings.md"))
        let index = try RelatedPassageIndex.scan(root: root, document: file, source: text, focus: "EDIT_LIMIT")
        let selection = index.selection(
            in: file, range: NSRange(0..<text.utf16.count), text: text, bytes: Data(text.utf8))
        let list = RelatedPassageList()
        list.configure(root: root, impact: false, canAttach: true, document: file)
        let window = NSWindow(contentViewController: list)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 290, height: 460))
        list.display(index, selection: selection)
        var opened = [URL]()
        list.open = { opened.append($0.url) }
        list.scopeChanged = { _ in XCTFail("Viewing evidence must not change sharing scope") }
        list.view.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let host = try XCTUnwrap(
            descendants(list.view).first { $0.identifier?.rawValue == "ExploreEvidence" }
                as? NSHostingView<EvidencePages?>)
        let pages = try XCTUnwrap(host.rootView)
        XCTAssertTrue(pages.source.sameSource(as: selection))
        let match = try XCTUnwrap(pages.related.first)
        XCTAssertFalse(host.visibleRect.isEmpty)
        pages.onOpen(match)
        XCTAssertEqual(opened, [match.url])
        XCTAssertTrue(list.selected.isEmpty)
        list.wait()
        XCTAssertTrue(host.isHidden)
        XCTAssertNil(host.rootView)
        pages.onOpen(match)
        XCTAssertEqual(opened, [match.url])
    }
}
