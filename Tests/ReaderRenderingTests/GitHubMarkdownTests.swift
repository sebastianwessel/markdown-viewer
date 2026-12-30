import AppKit
import XCTest

@testable import ReaderRendering

final class GitHubMarkdownTests: XCTestCase {
    static let example = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Examples/Rendering/GitHub.md")

    @MainActor
    func testReleaseChecklistPreservesSelectionsAnnotationsAndCitations() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        reader.frame = NSRect(x: 0, y: 0, width: 760, height: 550)
        let source = try String(contentsOf: Self.example, encoding: .utf8)
        try reader.openDocument(at: Self.example)
        reader.layoutSubtreeIfNeeded()
        let text = reader.textView.string as NSString
        let task = "Review the rollout plan."
        XCTAssertTrue(text.contains("☑\tPackage the signed build.\n☐\t" + task + "\n☑\tVerify the German"))
        let pipe = text.range(of: "walk|cycle")
        XCTAssertNotEqual(pipe.location, NSNotFound)
        XCTAssertEqual(reader.sourceRange(for: pipe), (source as NSString).range(of: #"walk\|cycle"#))
        XCTAssertTrue(text.contains("- [ ] Attach a screenshot.\n> [!NOTE]"))
        XCTAssertTrue(text.contains("↩ ↩2"))
        for alert in GitHubAlert.allCases {
            XCTAssertTrue(text.contains(alert.title + "\n"), alert.title)
        }
        for phrase in [
            task, "German", "offline routing", "Reopen without Wi-Fi.", "cycle", "filter test", "Cached maps",
            "previous build", "next waypoint", "support desk", "support@example.org",
        ] {
            let display = text.range(of: phrase)
            let raw = (source as NSString).range(of: phrase)
            XCTAssertNotEqual(display.location, NSNotFound, phrase)
            XCTAssertEqual(reader.sourceRange(for: display), raw, phrase)
            XCTAssertEqual(reader.displayRange(forSourceRange: raw), display, phrase)
        }
        let citation = (source as NSString).range(of: "  - [ ] " + task)
        let selection = text.range(of: task)
        XCTAssertEqual(reader.assistantDisplayRange(forSourceRange: citation), selection)
        XCTAssertNil(reader.displayRange(forSourceRange: citation))
        let note = try XCTUnwrap(
            PassageAnchor(
                text: text as String, selection: selection, sourceRange: reader.sourceRange(for: selection),
                digest: PassageAnchor.fingerprint(text as String)))
        let revised = "Updated after review.\n\n" + source.replacingOccurrences(of: "\n", with: "\r\n")
        reader.frame.size.width = 340
        try reader.showDocument(revised, at: Self.example)
        reader.layoutSubtreeIfNeeded()
        let body = reader.textView.string
        let restored = try XCTUnwrap(note.resolve(in: body, digest: PassageAnchor.fingerprint(body)))
        XCTAssertEqual(reader.sourceRange(for: restored), (revised as NSString).range(of: task))
        XCTAssertEqual(
            reader.assistantDisplayRange(forSourceRange: (revised as NSString).range(of: "**offline routing**")),
            (body as NSString).range(of: "offline routing"))
    }

    @MainActor
    func testEscapedPipesKeepInlineAndFollowingCellOffsets() throws {
        let source = #"""
            | Route | Status | Owner |
            | :---- | :----: | ----: |
            | `\|🚲\|walk` **ready**<br>Set[^go] | A\|B | Zoë |

            [^go]: Test route.
            """#
        let doc = try MarkdownDocument(source: source, directory: nil)
        let row = try XCTUnwrap(doc.tableRanges.first)
        let text = doc.text.mutableString
        XCTAssertTrue(text.substring(with: row).contains("\t|🚲|walk ready\u{2028}Set1\tA|B\tZoë"))
        let reference = try XCTUnwrap(doc.destinations["footnote:1:ref:1"])
        XCTAssertEqual(doc.sourceRange(for: reference), (source as NSString).range(of: "[^go]"))
        for (visible, raw) in [("|🚲|", #"\|🚲\|"#), ("🚲", "🚲"), ("ready", "ready"), ("A|B", #"A\|B"#), ("Zoë", "Zoë")] {
            let display = text.range(of: visible)
            let origin = (source as NSString).range(of: raw)
            XCTAssertEqual(doc.sourceRange(for: display), origin, visible)
            XCTAssertEqual(doc.displayRange(forSourceRange: origin), display, visible)
        }
    }

    @MainActor
    func testFootnoteAutolinksStayInsideTheirOwnDefinitions() throws {
        let source = """
            Read the report[^report] before the summary[^summary]. Email team@example.org.

            [^summary]: Short version from team@example.org.
            [^report]: Full version from team@example.org.
            """
        let doc = try MarkdownDocument(source: source, directory: nil)
        for prefix in ["Email ", "Short version from ", "Full version from "] {
            let phrase = prefix + "team@example.org"
            let raw = (source as NSString).range(of: phrase)
            let display = doc.text.mutableString.range(of: phrase)
            XCTAssertEqual(doc.sourceRange(for: display), raw)
            XCTAssertEqual(doc.displayRange(forSourceRange: raw), display)
        }
    }

    @MainActor
    func testTopLevelGitHubAlertKindsAndLiteralExamples() throws {
        for kind in GitHubAlert.allCases {
            let marker = "[!\(kind.rawValue.uppercased())]"
            let source =
                "> \(marker)\n> Important **body**.\n>\n> More detail.\n\n\(marker) outside\n\n> Ordinary \(marker)\n\n> > \(marker)\n> > Nested\n\n> \\"
                + marker + "\n> Escaped"
            let doc = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
            let value = doc.text.string as NSString
            XCTAssertTrue(value.contains(kind.title + "\nImportant body."), doc.text.string)
            let title = value.range(of: kind.title)
            let color = try XCTUnwrap(
                doc.text.attribute(.foregroundColor, at: title.location, effectiveRange: nil) as? NSColor)
            try assertContrast(color, on: .textBackgroundColor)
            let more = value.range(of: "More detail.")
            XCTAssertEqual(
                doc.text.attribute(ReaderTextStyle.quoteTint, at: more.location, effectiveRange: nil) as? NSColor,
                kind.color)
            XCTAssertTrue(value.contains(marker + " outside"))
            XCTAssertTrue(value.contains("Ordinary " + marker))
            XCTAssertTrue(value.contains(marker + " Nested"))
            XCTAssertTrue(value.contains(marker + " Escaped"))
            XCTAssertEqual(doc.sourceRange(for: value.range(of: "body")), (source as NSString).range(of: "body"))
        }
    }

    @MainActor
    func testInlineCodeWithThreeBackticksDoesNotHideFootnotes() throws {
        let doc = try MarkdownDocument(
            source: "```foo```\n\nText[^1]\n\n[^1]: Note", directory: FileManager.default.temporaryDirectory)
        XCTAssertFalse(doc.text.string.contains("[^1]"), doc.text.string)
        XCTAssertNotNil(doc.destinations["footnote:1"])
    }

    @MainActor
    func testFootnoteDefinitionsAfterBodyWithReferenceOrderFormattingAndBacklinks() throws {
        let source = #"""
            # Start 🦊
            First[^a], then[^b], repeat[^a]. Unknown[^c], escaped \[^a], and literal `[^b]`.

            [^b]: Single.
            [^a]: An **important** note with [link](https://example.org).
                Continuation 🦅.

            # End

            ```txt
            [^c]: inside fence
            ```
            """#.replacingOccurrences(of: "\n", with: "\r\n")
        let doc = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
        let text = doc.text.string as NSString
        XCTAssertTrue(
            text.contains("First1, then2, repeat1. Unknown[^c], escaped [^a], and literal [^b]."), doc.text.string)
        XCTAssertTrue(text.contains("1.\tAn important note with link. Continuation 🦅. ↩ ↩2\n2.\tSingle. ↩"))
        XCTAssertTrue(text.contains("[^c]: inside fence"))
        XCTAssertEqual(doc.headings.map(\.title), ["Start 🦊", "End"])
        for word in ["important", "Continuation 🦅.", "End"] {
            XCTAssertEqual(doc.sourceRange(for: text.range(of: word)), (source as NSString).range(of: word))
        }
        let first = try XCTUnwrap(doc.destinations["footnote:1:ref:1"])
        let secondReference = try XCTUnwrap(doc.destinations["footnote:1:ref:2"])
        XCTAssertEqual(doc.sourceRange(for: first), (source as NSString).range(of: "[^a]"))
        XCTAssertGreaterThan(secondReference.location, first.location)
        let note = try XCTUnwrap(doc.destinations["footnote:1"])
        XCTAssertGreaterThan(note.location, try XCTUnwrap(doc.destinations["end"]).location)
        XCTAssertEqual(
            (doc.text.attribute(.link, at: first.location, effectiveRange: nil) as? URL)?.fragment, "footnote:1")
        XCTAssertEqual(
            (doc.text.attribute(.link, at: text.range(of: "↩2").location, effectiveRange: nil) as? URL)?.fragment,
            "footnote:1:ref:2")
    }

    @MainActor
    func testFootnoteLinksScrollTheReaderAndReturnToTheirOwnOccurrence() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        reader.frame = NSRect(x: 0, y: 0, width: 540, height: 190)
        let window = NSWindow(contentRect: reader.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = reader
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: url) }
        let paragraphs = (1...30).map { "Paragraph \($0) for scrolling." }.joined(separator: "\n\n")
        try ("First[^a].\n\n" + paragraphs + "\n\n[^a]: Definition.").write(to: url, atomically: true, encoding: .utf8)
        try reader.openDocument(at: url)
        reader.layoutSubtreeIfNeeded()
        let text = reader.textView.attributedString()
        let layout = try XCTUnwrap(reader.textView.textLayoutManager)
        let content = try XCTUnwrap(layout.textContentManager)
        layout.ensureLayout(for: content.documentRange)
        func click(at index: Int) throws {
            let link = try XCTUnwrap(text.attribute(.link, at: index, effectiveRange: nil) as? URL)
            XCTAssertTrue(reader.textView(reader.textView, clickedOnLink: link, at: index))
        }
        let reference = (text.string as NSString).range(of: "First1")
        let definition = (text.string as NSString).range(of: "Definition.")
        func visible(_ range: NSRange) throws -> Bool {
            let y = try XCTUnwrap(reader.verticalPosition(for: range))
            return (reader.documentVisibleRect.minY...reader.documentVisibleRect.maxY).contains(y)
        }
        XCTAssertFalse(try visible(definition))
        try click(at: NSMaxRange(reference) - 1)
        XCTAssertTrue(try visible(definition))
        XCTAssertFalse(try visible(reference))
        try click(at: (text.string as NSString).range(of: "↩").location)
        XCTAssertTrue(try visible(reference))
    }

    @MainActor
    func testExtendedAutolinksKeepTargetsPunctuationAndUnicodeOffsets() throws {
        let source =
            "🦊 Visit www.example.org/a, email person@example.org or see (https://example.org/a_(b)).\n\n`www.example.org/code`"
        let doc = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
        let value = doc.text.string as NSString
        for (spelling, target) in [
            ("www.example.org/a", "http://www.example.org/a"),
            ("person@example.org", "mailto:person@example.org"),
            ("https://example.org/a_(b)", "https://example.org/a_(b)"),
        ] {
            let range = value.range(of: spelling)
            var linkSpan = NSRange()
            let link = doc.text.attribute(.link, at: range.location, effectiveRange: &linkSpan) as? URL
            XCTAssertEqual(link?.absoluteString, target)
            XCTAssertEqual(range, linkSpan)
            XCTAssertEqual(doc.sourceRange(for: range), (source as NSString).range(of: spelling))
        }
        XCTAssertNil(
            doc.text.attribute(.link, at: value.range(of: "www.example.org/code").location, effectiveRange: nil))
        let repeated = "---\nahref: www.example.org\n---\n\n[^a]: www.example.org\n\nwww.example.org"
        let duplicate = try MarkdownDocument(source: repeated, directory: FileManager.default.temporaryDirectory)
        let shown = duplicate.text.mutableString.range(of: "www.example.org", options: .backwards)
        XCTAssertEqual(
            duplicate.sourceRange(for: shown), (repeated as NSString).range(of: "www.example.org", options: .backwards))
    }
}
