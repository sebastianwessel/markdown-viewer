import AppKit
import XCTest

@testable import ReaderRendering

final class ReaderDraftOutlineTests: XCTestCase {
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
}
