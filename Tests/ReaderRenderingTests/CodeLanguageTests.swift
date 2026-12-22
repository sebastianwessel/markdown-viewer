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

    func testEveryFenceAliasColorsRepresentativeSourceInReadAndBothEditors() throws {
        _ = NSApplication.shared
        let cases = [
            ("swift", "let value = 12"),
            (
                "js javascript jsx mjs cjs javascriptreact javascript-react js-react react node nodejs",
                "const value = 12"
            ),
            (
                "ts typescript tsx mts cts typescriptreact typescript-react ts-react ts-node",
                "interface User { id: number }"
            ),
            ("python python3 py py3", "def greet(user):"),
            ("shell sh bash zsh console shell-session bash-session", "export VAR=12"),
            ("env .env .env.local dotenv shellenv", "PORT=8080"),
            ("json jsonl ndjson", #"{"ready":true}"#),
            ("json5 jsonc json-with-comments", "// note"),
            ("yaml yml", "title: hello"),
            ("sql sqlite mysql pgsql postgres postgresql", "SELECT 12"),
            ("c h", "int main()"),
            ("c++ cpp cxx cc hh hxx hpp", "constexpr int count = 12;"),
            ("c# cs csharp", "public record Book(string Title);"),
            ("objective-c objc objectivec obj-c", "@interface View : NSView"),
            ("kotlin kt kts", "fun greet(user: User)"),
            ("scala sc", "def greet(user: User)"),
            ("dart", "final size = 10;"),
            ("php php8", "echo $name;"),
            ("ruby rb", "def greet(name)"),
            ("lua luau", "local size = 2"),
            ("r rscript", "function(count)"),
            ("powershell pwsh ps1 psm1", "Write-Host $name"),
            ("graphql gql", "query User($id: ID!)"),
            ("hcl terraform tf tfvars", #"resource "demo" "test" {"#),
            ("java", "public class Book"),
            ("rust rs", "fn read()"),
            ("go golang", "func run()"),
            ("html html5 xml xhtml svg", "<title>hello</title>"),
            ("diff patch udiff", "+ value"),
            ("css", ".card { width: 12px; }"),
            ("scss", "$brand: #fff;"),
            ("toml", "[server]"),
            ("ini cfg dosini", "port=8888"),
            ("dockerfile docker containerfile", "FROM scratch"),
        ]
        let editor = NSTextView()
        editor.isRichText = false
        let style = MarkdownWritingStyle()
        for (aliases, example) in cases {
            for alias in aliases.split(separator: " ") {
                let hint = alias.uppercased()
                let rendered = try render(example, as: hint)
                func palette(_ text: NSAttributedString) throws -> [NSColor] {
                    try (0..<example.utf16.count).map { try color(example, in: text, offset: $0) }
                }
                let expected = try palette(rendered)
                XCTAssertTrue(expected.contains { $0 != .labelColor }, hint)
                let source = "🦊\n\n~~~\(hint)\n\(example)\n~~~"
                editor.string = source
                for live in [true, false] {
                    style.apply(to: editor, selection: NSRange(), live: live, textSize: .standard)
                    let storage = try XCTUnwrap(editor.textStorage)
                    XCTAssertEqual(try palette(storage), expected, hint)
                    XCTAssertEqual(Array(storage.string.utf8), Array(source.utf8))
                }
            }
        }
    }

    func testTSXInLiveAndSourcePreservesBodyWhenChangingTheFenceHint() throws {
        _ = NSApplication.shared
        let snippet = #"export const greet = (user: string) => <span data-id={user.id}>{user.name}</span>; // note"#
        let source = "> ```{.TSX .numberLines}\r\n> \(snippet)\r\n> ```\r\n\r\nAfter"
        let editor = NSTextView()
        editor.isRichText = false
        let style = MarkdownWritingStyle()
        for live in [true, false] {
            editor.string = source
            style.apply(to: editor, selection: NSRange(), live: live, textSize: .standard)
            let storage = try XCTUnwrap(editor.textStorage)
            let tokens: [(String, CodeHighlighter.Ink)] = [
                ("export", .keyword), ("greet", .function), ("user:", .field), ("string", .type),
                ("span ", .type), ("data-id", .field), ("id}", .field), ("name}", .field), ("// note", .comment),
            ]
            for (token, ink) in tokens {
                XCTAssertEqual(try color(token, in: storage), CodeHighlighter.Ink.colors[ink], token)
            }
            XCTAssertEqual(try color("After", in: storage), .labelColor)
            XCTAssertEqual(try color("```\r\n", in: storage), live ? .clear : .labelColor)
            XCTAssertEqual(Array(storage.string.utf8), Array(source.utf8))
            for (old, new) in [("TSX", "unsupported"), ("unsupported", "typescript-react")] {
                let range = storage.mutableString.range(of: old)
                storage.replaceCharacters(in: range, with: new)
                style.apply(to: editor, selection: NSRange(), live: live, textSize: .standard)
                XCTAssertEqual(
                    try color("export", in: storage),
                    new == "unsupported" ? .labelColor : CodeHighlighter.Ink.colors[.keyword])
                XCTAssertTrue(storage.string.contains(snippet))
            }
        }
    }

    func testAdditionalGrammarsDistinguishStringsCommentsAndValues() throws {
        let cases = [
            ("cs", #"var path = @"C:\docs"; // note"#, "var", "docs", "//"),
            ("objc", #"@property NSString *title; // note"#, "@property", "NSString", "//"),
            ("kotlin", #"val text = "hello $name" // note"#, "val", "hello", "//"),
            ("scala", #"val text = "hello" // note"#, "val", "hello", "//"),
            ("dart", #"final text = "hello" // note"#, "final", "hello", "//"),
            ("php", #"echo "hello $name"; // note"#, "echo", "hello", "//"),
            ("rb", #"puts "hello #{name}" # note"#, "puts", "hello", "# note"),
            ("lua", #"local text = [[hello -- literal]] -- note"#, "local", "hello", "-- note"),
            ("r", #"value <- "hello" # note"#, "<-", "hello", "# note"),
            ("pwsh", #"Write-Host "hello $name" # note"#, "Write-Host", "hello", "# note"),
            ("graphql", #"query User($id: ID!) # note"#, "query", "$id", "# note"),
            ("terraform", #"resource "hello" "service" { # note"#, "resource", "hello", "# note"),
            ("scss", #"$brand: #abc; // note"#, "$brand", "#abc", "// note"),
        ]
        for (hint, code, first, second, comment) in cases {
            let text = try render(code, as: hint)
            let inks = try [first, second, comment].map { try color($0, in: text) }
            XCTAssertEqual(Set(inks).count, 3, hint)
            XCTAssertFalse(inks.contains(.labelColor), hint)
            XCTAssertEqual(inks.last, CodeHighlighter.Ink.colors[.comment], hint)
        }
    }
}
