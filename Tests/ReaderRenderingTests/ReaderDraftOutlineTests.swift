import AppKit
import XCTest

@testable import ReaderRendering

final class ReaderDraftOutlineTests: XCTestCase {
    @MainActor
    func testReviewRegressionHeadingAliasWithEarlierCollision() throws {
        let doc = try MarkdownDocument(source: "# Foo Bar\n\n# Foo & Bar", directory: nil)
        XCTAssertEqual(doc.destination(forFragment: "foo--bar"), doc.headings.last?.id)
    }

    @MainActor
    func testGitHubAliasesCountTheirOwnDuplicatesAndAvoidAmbiguousGuesses() throws {
        let source = "# Foo Bar\n\n# Foo & Bar\n\n# Foo & Bar"
        let doc = try MarkdownDocument(source: source, directory: nil)
        let outline = ReaderDraftOutline(source: source)
        XCTAssertEqual(doc.headings.map(\.id), ["foo-bar", "foo-bar-1", "foo-bar-2"])
        for (fragment, id) in [
            ("foo-bar", "foo-bar"), ("foo--bar", "foo-bar-1"), ("Foo--Bar-1", "foo-bar-2"),
            ("foo-bar-1", "foo-bar-1"), ("foo---bar", nil),
        ] {
            XCTAssertEqual(doc.destination(forFragment: fragment), id, fragment)
            XCTAssertEqual(outline.heading(named: fragment)?.id, id, fragment)
        }
    }

    @MainActor
    func testBackgroundDraftMatchesRenderedHeadingsAndDisambiguatesIDs() async throws {
        _ = NSApplication.shared
        let source = """
            ---
            title: Example
            # Not a heading
            ---

            # **Café 🦊** and [links](example.md)  ##
            ## Setup
            ## Setup-1
            ## Setup
            > ### <kbd>⌘</kbd> and `#`

            ```markdown
            # Code
            ```

            ~~~
            Hidden
            ===
            ~~~

            [^note]: # Hidden
                ## More hidden text

            ## :fox_face: Trail
            # 🦊
            # 🙂
            """
        let outline = await Task.detached { ReaderDraftOutline(source: source) }.value
        let document = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
        XCTAssertEqual(outline.headings, document.headings)
        XCTAssertEqual(
            outline.headings.map(\.id),
            ["café-and-links", "setup", "setup-1", "setup-2", "and", "trail", "heading", "heading-1"])
        XCTAssertNil(outline.range(for: "code"))
        XCTAssertNil(outline.headingID(at: 0))
    }

    func testSourceRangesAndFollowCaretAcrossUnicodeAndSetext() throws {
        let sections = ["# First 🧭", "Résumé *next*\r\nline\r\n---", "> 終わり\r\n> ===", "## Final ##"]
        let source = "📚\r\n\r\n" + sections.joined(separator: "\r\n\r\n") + "\r\n---"
        let outline = ReaderDraftOutline(source: source)
        XCTAssertEqual(outline.headings.map(\.title), ["First 🧭", "Résumé next line", "終わり", "Final"])
        XCTAssertEqual(outline.headings.map(\.level), [1, 2, 1, 2])
        var previous: String?
        for (heading, text) in zip(outline.headings, sections) {
            let range = try XCTUnwrap(outline.range(for: heading.id))
            XCTAssertEqual(range, (source as NSString).range(of: text))
            XCTAssertEqual(outline.headingID(at: range.location - 1), previous)
            XCTAssertEqual(outline.headingID(at: range.location), heading.id)
            XCTAssertEqual(outline.headingID(at: range.upperBound), heading.id)
            previous = heading.id
        }
        XCTAssertEqual(outline.headingID(at: source.utf16.count), "final")
        XCTAssertNil(ReaderDraftOutline(source: "").headingID(at: 0))
    }

    @MainActor
    func testOutlineTitlesMatchRenderedReferencesMathAndTags() throws {
        let source = """
            Text[^a] and

            - item
              more[^c]

            # Second [^b]
            # Price $x_1$ and $y_1$
            # A List<Object> value
            # Hidden <script>code</script> word
            # Write a@b.com :fox_face: today

            [^a]: One
            [^b]: Two
            [^c]: Three
            """
        let document = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
        XCTAssertEqual(ReaderDraftOutline(source: source).headings, document.headings)
        XCTAssertEqual(
            document.headings.map(\.title),
            [
                "Second 3", "Price $x_1$ and $y_1$", "A List<Object> value", "Hidden  word", "Write a@b.com 🦊 today",
            ])
    }

    @MainActor
    func testGitHubFragmentsReachHeadingsWithRemovedSymbols() throws {
        let source = "# Foo & Bar\n\n# :rocket: Getting started\n\n# Foo Bar\n\n<a name=\"Custom--id\"></a>Text"
        let doc = try MarkdownDocument(source: source, directory: nil)
        XCTAssertEqual(doc.headings.map(\.id), ["foo-bar", "getting-started", "foo-bar-1"])
        for (fragment, id) in [
            ("foo-bar", "foo-bar"), ("foo--bar", "foo-bar"), ("Foo--Bar", "foo-bar"),
            ("Foo-Bar", "foo-bar"), ("foo-bar-1", "foo-bar-1"),
            ("-getting-started", "getting-started"), ("Custom--id", "Custom--id"), ("missing", nil), ("-", nil),
        ] {
            XCTAssertEqual(doc.destination(forFragment: fragment), id, fragment)
        }
        let reader = ReaderView()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Guide.md")
        try reader.showDocument(source, at: file)
        XCTAssertEqual(reader.headingAnchor(for: "foo--bar"), reader.headingAnchor(for: "foo-bar"))
        var opened: [String] = []
        reader.onHeadingLink = { opened.append($0) }
        _ = reader.textView(reader.textView, clickedOnLink: try XCTUnwrap(URL(string: "#-getting-started")), at: 0)
        XCTAssertEqual(opened, ["getting-started"])
    }
}
