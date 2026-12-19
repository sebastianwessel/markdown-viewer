import AppKit
import XCTest

@testable import ReaderRendering

@MainActor
final class CodeLanguageTests: XCTestCase {
    private func render(_ code: String, as language: String) throws -> NSAttributedString {
        let doc = try MarkdownDocument(
            source: "```\(language)\n\(code)\n```",
            directory: FileManager.default.temporaryDirectory)
        XCTAssertEqual(doc.text.string, code + "\n")
        return doc.text
    }

    private func color(_ phrase: String, in text: NSAttributedString, offset: Int = 0) throws -> NSColor {
        let range = (text.string as NSString).range(of: phrase)
        let start = try XCTUnwrap(range.location == NSNotFound ? nil : range.location, "Missing token \(phrase)")
        return try XCTUnwrap(text.attribute(.foregroundColor, at: start + offset, effectiveRange: nil) as? NSColor)
    }

    func testShellCommandsArgumentsAndVariableExpansions() throws {
        let snippet = #"""
            # Build the package
            export RELEASE="winter"
            target=${RELEASE:-local}
            tar -czf "🗂️ pack-$RELEASE.tar.gz" app | gzip --best
            echo 'literal $UNCHANGED # text' "escaped \$NOT_SET" "${target} # kept" # note
            $ curl --silent --url https://example.test/a#section && jq -r '.name'
            """#
        for hint in ["bash", "Sh", "shell", "zsh", "console", "shell-session", "BASH title=build", "{.bash}"] {
            let text = try render(snippet, as: hint)
            let tokens = try ["# Build", "export", "RELEASE=", "winter", "tar -", "-czf"].map {
                try color($0, in: text)
            }
            XCTAssertEqual(Set(tokens).count, 6, hint)
            XCTAssertFalse(tokens.contains(.labelColor), hint)
            for variable in ["target=", "${RELEASE:-local}", "$RELEASE", "${target}"] {
                XCTAssertEqual(try color(variable, in: text), tokens[2], hint)
            }
            for word in ["gzip", "echo", "curl", "jq"] {
                XCTAssertEqual(try color(word, in: text), tokens[4], hint)
            }
            for flag in ["--best", "--silent", "--url", "-r "] {
                XCTAssertEqual(try color(flag, in: text), tokens[5], hint)
            }
            for literal in ["$UNCHANGED", "# text", "$NOT_SET", "# kept"] {
                XCTAssertEqual(try color(literal, in: text), tokens[3], hint)
            }
            XCTAssertEqual(try color("# note", in: text), tokens[0])
            XCTAssertNotEqual(try color("#section", in: text), tokens[0])
        }
    }

    func testCodeCallsFieldsTypesAndStringBoundaries() throws {
        let examples = [
            (
                "TypeScript {1,2}", "const client = new Client(); client.get<Result>({ path: \"ok\" }); // get()",
                "const", "client =", "Client", "get<", "// get"
            ),
            (
                "JavascriptReact", "const value = new Client(); value.get(\"ok\"); // get()", "const", "value =",
                "Client", "get(", "// get"
            ),
            ("Swift", "let user: User = try load(\"ok\") // load()", "let", "user:", "User", "load(", "// load"),
            ("python3", "def greet(user: User): print(\"ok\") # greet()", "def", "user:", "User", "greet(", "# greet"),
        ]
        for (language, snippet, keyword, field, type, function, comment) in examples {
            let text = try render(snippet, as: language)
            let tokens = try [keyword, field, type, function, "ok", comment].map { try color($0, in: text) }
            XCTAssertEqual(Set(tokens).count, 6, language)
            XCTAssertFalse(tokens.contains(.labelColor), language)
            XCTAssertEqual(try color(comment, in: text, offset: 3), tokens.last)
        }
        let template = try render(#"const url = `https://example.test/${slug}`; log('${unused}')"#, as: "jsx")
        XCTAssertEqual(try color("${slug}", in: template), try color("url =", in: template))
        XCTAssertEqual(try color("${unused}", in: template), try color("https", in: template))
    }

    func testHintsPaletteAndJSONWithComments() throws {
        XCTAssertEqual(CodeHighlighter.normalizedHint("  {.TSX .numberLines}"), "tsx")
        XCTAssertEqual(CodeHighlighter.normalizedHint("language-Python:script.py"), "python")
        XCTAssertEqual(CodeHighlighter.normalizedHint(".ENV.Local"), ".env.local")
        XCTAssertEqual(CodeHighlighter.normalizedHint("bash{1,2}"), "bash")
        XCTAssertNil(CodeHighlighter.normalizedHint("  "))
        let json = try render(#"{"name": "https://local", "active": true} // example"#, as: "JSONC")
        let tokens = try ["name", "https:", "true", "// example"].map { try color($0, in: json) }
        XCTAssertEqual(Set(tokens).count, 4)
        XCTAssertFalse(tokens.contains(.labelColor))
        XCTAssertEqual(try color("//local", in: json), tokens[1])
        for ink in CodeHighlighter.Ink.colors.values {
            try assertContrast(ink, on: ReaderTextStyle.codeBackground)
        }
    }

    func testUnifiedDiffColorsWholeLinesAndPreservesContextAcrossAliases() throws {
        let lines = [
            "diff --git a/file b/file", "--- a/file", "+++ b/file", "@@ -1,2 +1,2 @@ fn",
            " context", "-old 🐈 value", "+new 🦊 value",
        ]
        for language in ["diff", "patch", "udiff"] {
            let text = try render(lines.joined(separator: "\n"), as: language)
            let colors = try lines.map { try color($0, in: text) }
            XCTAssertEqual(colors[0], colors[1])
            XCTAssertEqual(colors[1], colors[2])
            XCTAssertEqual(Set(colors).count, 5)
            XCTAssertEqual(colors[4], .labelColor)
            for index in [3, 5, 6] {
                XCTAssertEqual(
                    try color(lines[index], in: text, offset: (lines[index] as NSString).length - 1), colors[index])
            }
            for ink in Set(colors) { try assertContrast(ink, on: ReaderTextStyle.codeBackground) }
        }
    }

    func testCSSSelectorsPropertiesDimensionsColorsAndQuotedCommentMarkers() throws {
        let text = try render(
            #"""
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
        let toml = try render(
            #"""
            [[jobs.build]]
            build."max-count" = 12
            notes = """
            # inside a string
            """
            ready = true # outside
            """#, as: "toml")
        let values = try ["[[jobs.build]]", #"build."max-count""#, "12", "# inside", "# outside"].map {
            try color($0, in: toml)
        }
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
            let text = try render(
                #"""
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
