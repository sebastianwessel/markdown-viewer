import AppKit
import XCTest
@testable import ReaderRendering

@MainActor
final class CodeLanguageTests: XCTestCase {
    private func render(_ code: String, as language: String) throws -> NSAttributedString {
        let doc = try MarkdownDocument(source: "```\(language)\n\(code)\n```",
                                       directory: FileManager.default.temporaryDirectory)
        XCTAssertEqual(doc.text.string, code + "\n")
        return doc.text
    }

    private func color(_ phrase: String, in text: NSAttributedString, offset: Int = 0) throws -> NSColor {
        let range = (text.string as NSString).range(of: phrase)
        let start = try XCTUnwrap(range.location == NSNotFound ? nil : range.location, "Missing token \(phrase)")
        return try XCTUnwrap(text.attribute(.foregroundColor, at: start + offset, effectiveRange: nil) as? NSColor)
    }

    func testUnifiedDiffColorsWholeLinesAndPreservesContextAcrossAliases() throws {
        let lines = ["diff --git a/file b/file", "--- a/file", "+++ b/file", "@@ -1,2 +1,2 @@ fn",
                     " context", "-old 🐈 value", "+new 🦊 value"]
        for language in ["diff", "patch", "udiff"] {
            let text = try render(lines.joined(separator: "\n"), as: language)
            let colors = try lines.map { try color($0, in: text) }
            XCTAssertEqual(colors[0], colors[1])
            XCTAssertEqual(colors[1], colors[2])
            XCTAssertEqual(Set(colors).count, 5)
            XCTAssertEqual(colors[4], .labelColor)
            for index in [3, 5, 6] {
                XCTAssertEqual(try color(lines[index], in: text, offset: (lines[index] as NSString).length - 1), colors[index])
            }
            for ink in Set(colors) { try assertContrast(ink, on: ReaderTextStyle.codeBackground) }
        }
    }

    func testCSSSelectorsPropertiesDimensionsColorsAndQuotedCommentMarkers() throws {
        let text = try render(#"""
        @media screen {
          .card { --brand: #abc; margin: -1.5rem; content: "/* literal */"; }
        }
        /* .card { color: red } */
        """#, as: "css")
        let tokens = try [".card", "--brand", "#abc", #""/* literal */""#, "/* .card"].map { try color($0, in: text) }
        XCTAssertEqual(Set(tokens).count, 5)
        XCTAssertEqual(try color("@media", in: text), tokens[0])
        XCTAssertEqual(try color("-1.5rem", in: text, offset: 6), tokens[2])
        XCTAssertEqual(try color("literal", in: text), tokens[3])
        XCTAssertEqual(try color("color: red", in: text), tokens[4])
        for ink in tokens { try assertContrast(ink, on: ReaderTextStyle.codeBackground) }
    }

    func testTOMLAndINIStructures() throws {
        let toml = try render(#"""
        [[jobs.build]]
        build."max-count" = 12
        notes = """
        # inside a string
        """
        ready = true # outside
        """#, as: "toml")
        let values = try ["[[jobs.build]]", #"build."max-count""#, "12", "# inside", "# outside"].map { try color($0, in: toml) }
        XCTAssertEqual(Set(values).count, 5)
        XCTAssertEqual(try color("max-count", in: toml), values[1])
        XCTAssertEqual(try color("true", in: toml), values[2])
        for language in ["ini", "cfg", "dosini"] {
            let ini = try render("[server]\n; port below\nport: 42\nname=\"web;1\"", as: language)
            let tokens = try ["[server]", "; port", "port:", "42", "web;1"].map { try color($0, in: ini) }
            XCTAssertEqual(Set(tokens).count, 5)
        }
    }

    func testDockerfileAliasesAndCaseInsensitiveLineInstructions() throws {
        for language in ["Dockerfile", "docker", "Containerfile"] {
            let text = try render(#"""
            # syntax=docker/dockerfile:1
            from alpine
            ARG IMAGE
            COPY --from=build /out /app
            RUN echo "$IMAGE # literal"
            ENV PATH=${PATH}
            EXPOSE 8080
            """#, as: language)
            let inks = try ["# syntax", "from alpine", "--from", "$IMAGE", "8080"].map { try color($0, in: text) }
            XCTAssertEqual(Set(inks).count, 5)
            XCTAssertEqual(try color("COPY", in: text), inks[1])
            XCTAssertEqual(try color("${PATH}", in: text), inks[2])
            XCTAssertEqual(try color("# literal", in: text), inks[3])
        }
    }
}
