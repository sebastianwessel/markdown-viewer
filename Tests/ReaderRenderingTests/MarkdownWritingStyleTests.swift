import AppKit
import XCTest

@testable import ReaderRendering

@MainActor
final class MarkdownWritingStyleTests: XCTestCase {
    func testReviewRegressionReferenceStyleMatchesFreshParse() throws {
        for source in ["[a]\n\npara\n\n    [a]: /url", "[a b]\n\npara\n\n[a\nb]: /url"] {
            try check(source, [(NSRange(location: 0, length: 0), "z ")])
        }
    }

    func testComplexReferenceDefinitionsKeepParserSemanticsThroughEdits() throws {
        for (label, definition) in [
            ("a", "> [a]:\n> /url"), ("a", "\t[a]: /url"), ("a", "<div>\n[a]: /url\n</div>"),
            ("a", "[a]: /url\n[a]: /other"), ("a\\]b", "[a\\]b]: /url"),
            ("déjà lu", "[déjà\nlu]: /url"),
        ] {
            let source = "Read [\(label)] here.\n\nAnother paragraph.\n\n\(definition)"
            try check(source, [insertion("now ", before: "here", in: source)])
            try check(source, [((source as NSString).range(of: "/url"), "")])
        }
    }

    private func editor(_ source: String) -> NSTextView {
        _ = NSApplication.shared
        let view = NSTextView()
        view.isRichText = false
        view.allowsUndo = true
        view.string = source
        return view
    }

    private func attribute<T>(_ key: NSAttributedString.Key, _ token: String, in view: NSTextView) throws -> T {
        let location = (view.string as NSString).range(of: token).location
        let index = try XCTUnwrap(location == NSNotFound ? nil : location, token)
        return try XCTUnwrap(view.textStorage?.attribute(key, at: index, effectiveRange: nil) as? T, token)
    }

    func testLiveSelectionAndSourceSwitchPreserveExactTextAndSelection() throws {
        let source = "# Café 🧭\r\n\r\n**bold** and _italic_ ~~old~~ [Guide](a.md)\r\nEdit"
        let view = editor(source)
        let style = MarkdownWritingStyle()
        let edit = (source as NSString).range(of: "Edit")
        let bold = (source as NSString).range(of: "bold")
        view.setSelectedRange(edit)
        style.apply(to: view, selection: edit, live: true, textSize: .standard)
        XCTAssertEqual(try attribute(.foregroundColor, "#", in: view) as NSColor, .clear)
        XCTAssertEqual(try attribute(.foregroundColor, "**", in: view) as NSColor, .clear)
        XCTAssertEqual(try attribute(.foregroundColor, "a.md", in: view) as NSColor, .clear)
        XCTAssertEqual(try attribute(.foregroundColor, "Guide", in: view) as NSColor, .linkColor)
        let body: NSFont = try attribute(.font, "Edit", in: view)
        XCTAssertGreaterThan((try attribute(.font, "Café", in: view) as NSFont).pointSize, body.pointSize)
        XCTAssertTrue(NSFontManager.shared.traits(of: try attribute(.font, "bold", in: view)).contains(.boldFontMask))
        XCTAssertTrue(
            NSFontManager.shared.traits(of: try attribute(.font, "italic", in: view)).contains(.italicFontMask))
        XCTAssertEqual(try attribute(.strikethroughStyle, "old~~", in: view) as Int, NSUnderlineStyle.single.rawValue)
        XCTAssertEqual(view.selectedRange(), edit)
        view.setSelectedRange(bold)
        style.apply(to: view, selection: bold, live: true, textSize: .standard)
        XCTAssertNotEqual(try attribute(.foregroundColor, "**", in: view) as NSColor, .clear)
        style.apply(to: view, selection: bold, live: false, textSize: .large)
        XCTAssertTrue((try attribute(.font, "Café", in: view) as NSFont).isFixedPitch)
        XCTAssertNotEqual(try attribute(.foregroundColor, "#", in: view) as NSColor, .clear)
        XCTAssertEqual(view.selectedRange(), bold)
        XCTAssertEqual(Array(view.string.utf8), Array(source.utf8))
    }

    func testEditingFrontMatterDelimiterRedrawsFollowingLinesWithTheNewFont() throws {
        let view = editor("---\ntitle: Atlas rollout\nrelease: 2.4\n---\n\n# Atlas")
        let style = MarkdownWritingStyle()
        let layout = try XCTUnwrap(view.layoutManager)
        func titleGlyphs() -> [NSGlyph] {
            let title = (view.string as NSString).range(of: "title: Atlas rollout")
            layout.ensureLayout(forCharacterRange: title)
            let glyphs = layout.glyphRange(forCharacterRange: title, actualCharacterRange: nil)
            return (glyphs.location..<glyphs.upperBound).map { layout.glyph(at: $0) }
        }
        style.apply(to: view, selection: NSRange(), live: true, textSize: .standard)
        XCTAssertFalse(titleGlyphs().isEmpty)
        XCTAssertTrue((try attribute(.font, "title", in: view) as NSFont).isFixedPitch)
        view.insertText("Revised ", replacementRange: NSRange(2..<2))
        style.apply(to: view, selection: view.selectedRange(), live: true, textSize: .standard)
        XCTAssertFalse((try attribute(.font, "title", in: view) as NSFont).isFixedPitch)
        let immediately = titleGlyphs()
        layout.invalidateGlyphs(
            forCharacterRange: NSRange(0..<view.string.utf16.count), changeInLength: 0, actualCharacterRange: nil)
        XCTAssertEqual(immediately, titleGlyphs())
    }

    func testSetextTitleAndUnderlineReparseTogether() throws {
        for marker in ["===", "--"] {
            let view = editor("Intro\r\n\r\nTitle\r\nSubtitle\r\n\(marker)\r\n\r\nBody")
            let text = try XCTUnwrap(view.textStorage)
            let style = MarkdownWritingStyle()
            func check(_ heading: Bool) throws {
                style.apply(to: view, selection: NSRange(), live: true, textSize: .standard)
                let body: NSFont = try attribute(.font, "Body", in: view)
                for token in ["Title", "Subtitle"] {
                    let font: NSFont = try attribute(.font, token, in: view)
                    XCTAssertEqual(font.pointSize > body.pointSize, heading, token)
                }
            }
            try check(true)
            text.replaceCharacters(in: text.mutableString.range(of: "Title"), with: "New Title")
            try check(true)
            let underline = text.mutableString.range(of: marker)
            text.replaceCharacters(in: underline, with: "")
            try check(false)
            text.replaceCharacters(in: NSRange(location: underline.location, length: 0), with: marker)
            try check(true)
        }
    }

    func testCaretAtEndAndLiteralMarkdownInCodeAndProperties() throws {
        let source = [
            "---", "title: '**metadata**'", "---", "# Heading", "",
            #"\*escaped\* and `**example**`"#, "", "```swift", "let name = \"**sample**\"", "```", "Last",
        ].joined(separator: "\n")
        let view = editor(source)
        let style = MarkdownWritingStyle()
        let caret = NSRange(location: source.utf16.count, length: 0)
        style.foldsHeader = true
        style.apply(to: view, selection: caret, live: true, textSize: .standard)
        XCTAssertEqual(try attribute(.foregroundColor, "#", in: view) as NSColor, .clear)
        XCTAssertEqual(try attribute(.foregroundColor, "**metadata", in: view) as NSColor, .clear)
        let insideHeader = (source as NSString).range(of: "metadata")
        style.apply(to: view, selection: insideHeader, live: true, textSize: .standard)
        for token in ["**metadata", #"\*escaped"#, "**example", "**sample"] {
            XCTAssertNotEqual(try attribute(.foregroundColor, token, in: view) as NSColor, .clear)
            XCTAssertFalse(
                NSFontManager.shared.traits(of: try attribute(.font, token, in: view)).contains(.boldFontMask))
        }
        XCTAssertTrue((try attribute(.font, "let", in: view) as NSFont).isFixedPitch)
        XCTAssertNotEqual(try attribute(.foregroundColor, "let", in: view) as NSColor, .labelColor)
        XCTAssertEqual(view.string, source)
    }

    func testTaskAndQuoteStylesRespondToSameLengthAndStructuralEdits() throws {
        let view = editor("- [x] Done ~~obsolete~~\n> Quoted\n- More\nLast")
        let text = try XCTUnwrap(view.textStorage)
        let style = MarkdownWritingStyle()
        func refresh() {
            style.apply(to: view, selection: NSRange(location: text.length, length: 0), live: true, textSize: .large)
        }
        refresh()
        XCTAssertTrue(try attribute(MarkdownWritingStyle.taskState, "x", in: view) as Bool)
        XCTAssertNil(
            text.attribute(.strikethroughStyle, at: text.mutableString.range(of: "Done").location, effectiveRange: nil))
        XCTAssertEqual(
            try attribute(.strikethroughStyle, "obsolete", in: view) as Int, NSUnderlineStyle.single.rawValue)
        XCTAssertGreaterThan((try attribute(.paragraphStyle, "Quoted", in: view) as NSParagraphStyle).headIndent, 0)
        XCTAssertGreaterThan((try attribute(.paragraphStyle, "More", in: view) as NSParagraphStyle).headIndent, 0)
        text.replaceCharacters(in: text.mutableString.range(of: "x"), with: " ")
        refresh()
        XCTAssertEqual(text.attribute(MarkdownWritingStyle.taskState, at: 3, effectiveRange: nil) as? Bool, false)
        XCTAssertEqual(
            try attribute(.strikethroughStyle, "obsolete", in: view) as Int, NSUnderlineStyle.single.rawValue)
        XCTAssertNil(
            text.attribute(.strikethroughStyle, at: text.mutableString.range(of: "Done").location, effectiveRange: nil))
        text.replaceCharacters(in: NSRange(), with: "```\n")
        refresh()
        XCTAssertTrue((try attribute(.font, "Quoted", in: view) as NSFont).isFixedPitch)
        text.replaceCharacters(in: NSRange(0..<4), with: "")
        refresh()
        XCTAssertFalse((try attribute(.font, "Quoted", in: view) as NSFont).isFixedPitch)
    }

    private typealias Change = (range: NSRange, text: String)

    /// The attributes of each character. Object identities, e.g. of a table,
    /// only matter by presence because every parse creates new ones.
    private func styles(_ view: NSTextView) throws -> [[NSAttributedString.Key: NSObject]] {
        let text = try XCTUnwrap(view.textStorage)
        return (0..<text.length).map { index in
            // TextKit substitutes fonts for other scripts at its own pace.
            var values = text.attributes(at: index, effectiveRange: nil)
            if let font = values.removeValue(forKey: .init("NSOriginalFont")) { values[.font] = font }
            return values.compactMapValues { value in
                let object = value as? NSObject
                let kind: AnyClass = Swift.type(of: value as AnyObject)
                return kind == NSObject.self || Bundle(for: kind) == Bundle(for: MarkdownWritingStyle.self)
                    ? NSNull() : object
            }
        }
    }

    /// Styling after an edit must equal opening the resulting text from scratch.
    @discardableResult
    private func check(
        _ source: String, _ changes: [Change], live: Bool = true, separately: Bool = false,
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> Int {
        let view = editor(source)
        let text = try XCTUnwrap(view.textStorage)
        let style = MarkdownWritingStyle()
        style.apply(to: view, selection: NSRange(), live: live, textSize: .standard)
        for change in changes {
            text.replaceCharacters(in: change.range, with: change.text)
            if separately { style.apply(to: view, selection: NSRange(), live: live, textSize: .standard) }
        }
        style.apply(to: view, selection: NSRange(), live: live, textSize: .standard)
        let fresh = editor(view.string)
        MarkdownWritingStyle().apply(to: fresh, selection: NSRange(), live: live, textSize: .standard)
        let difference = try zip(styles(view), styles(fresh)).enumerated().first { $1.0 != $1.1 }
        if let (index, (actual, expected)) = difference {
            XCTFail(
                """
                \(source.debugDescription) \(changes) -> \(view.string.debugDescription) at \(index): \
                \(actual.filter { expected[$0.key] != $0.value }) instead of \
                \(expected.filter { actual[$0.key] != $0.value })
                """, file: file, line: line)
        }
        return style.restyled?.length ?? 0
    }

    private func insertion(_ text: String, before token: String, in source: String) -> Change {
        let start = (source as NSString).range(of: token).location
        return (NSRange(location: start, length: 0), text)
    }

    func testConsecutiveEditsBeforeStylingStayLocal() throws {
        let filler = String(repeating: "Some *plain* prose.\n\n", count: 40)
        let source = filler + "Edit **here** now.\n\n" + filler
        let start = (source as NSString).range(of: "here").location
        func at(_ offset: Int, _ length: Int, _ text: String) -> Change {
            (NSRange(location: start + offset, length: length), text)
        }
        // An input method replaces its own marked text until it commits.
        for changes in [
            [at(0, 0, "´"), at(0, 1, "é")],
            [at(0, 0, "n"), at(0, 1, "に"), at(0, 1, ""), at(0, 0, "に")],
            [at(0, 1, ""), at(-1, 1, "")],
            [at(0, 0, "\n\n"), at(2, 0, "x")],
        ] {
            XCTAssertLessThan(try check(source, changes), 200)
        }
        // Replace All edits distant ranges in one transaction, in either order.
        let words = [at(0, 4, "*there*"), (NSRange(location: 5, length: 7), "`code`"), (NSRange(), "# ")]
        try check(source, words)
        try check(source, words.reversed())
    }

    func testEveryLineOfAWrappedParagraphRestylesTogether() throws {
        for source in [
            "one **two\nthree** four", "a [link\ntext](b.md) c", "a ~~old\nstill old\nold~~ b", "a `x\ny` b",
            "- one **two\nthree** four\n- five", "> one **two\nthree** four", "1. a **b\n   c** d\n2. e",
            "one\n\ntwo **three\nfour\nfive** six\n\nseven", "one **two\n2. three** four\n3. five",
        ] {
            let full = source as NSString
            for index in 0...full.length {
                for text in ["x", "\n", "\n\n", " ", "- ", "# ", "*"] {
                    try check(source, [(NSRange(location: index, length: 0), text)])
                }
                if index < full.length { try check(source, [(NSRange(location: index, length: 1), "")]) }
            }
        }
    }

    func testOrderedMarkerRenumberingAfterLocalAndStructuralChanges() throws {
        for source in ["1. A\n1. B\n1. C\n1. D\n1. E", "1. A\n2. B\n3. C\n4. D\n5. E"] {
            try check(source, [insertion("new ", before: "C", in: source)])
            try check(source, [insertion("\n1. Next", before: "C", in: source)])
            try check(source, [(NSRange(5..<10), "")])
            try check(source, [(NSRange(0..<1), "8")])
        }
    }

    func testAnEditInALongListStaysLocal() throws {
        for marker in ["- ", "- [ ] ", "* ", "#. "] {
            let source = (1...300).map {
                marker.replacingOccurrences(of: "#", with: "\($0)") + "Entry number \($0) **bold**"
            }.joined(separator: "\n")
            XCTAssertLessThan(try check(source, [insertion("x", before: "number 150 ", in: source)]), 200, marker)
        }
    }

    func testOrdinaryPunctuationDoesNotRestyleTheDocument() throws {
        let filler = String(repeating: "Some *plain* prose.\n\n", count: 40)
        for line in [
            "Wait... what about here?", "One --- two here", "Costs $x$ here", "A note[^1] here", "a --> here",
            "Example here:\n```swift\nlet x = 1\n```", "```swift\nlet x = 1\n```\n\nBelow here",
        ] {
            let source = filler + line + "\n\n" + filler + "[^1]: The **note**"
            XCTAssertLessThan(try check(source, [insertion("x", before: "here", in: source)]), 200, line)
        }
    }

    func testRulesTitlesAndFrontMatterFollowDelimiters() throws {
        for (source, change) in [
            ("Title\n\nBody", (NSRange(location: 6, length: 0), "---")),
            ("Title\n---\n\nBody", (NSRange(location: 6, length: 3), "")),
            ("Title\n---\n\nBody", (NSRange(location: 5, length: 1), "\n\n")),
            ("Title\n\n---\n\nBody", (NSRange(location: 6, length: 1), "")),
            ("\n---\nBody", (NSRange(), "Title")),
            ("title: a\n---\n# Body", (NSRange(), "---\n")),
            ("---\ntitle: a\n\n# Body", (NSRange(location: 13, length: 0), "...\n")),
            ("---\ntitle: a\n---\n# Body", (NSRange(location: 13, length: 1), "")),
            ("---\ntitle: a\n---\n# Body", (NSRange(location: 0, length: 4), "")),
            ("---\ntitle: a\n---\n\n# Body\n\n---\n\nEnd", (NSRange(location: 32, length: 0), "x")),
        ] as [(String, Change)] {
            for live in [true, false] { try check(source, [change], live: live) }
        }
    }

    func testResizedTableMatchesAFreshLayout() throws {
        let source = "| **One** | Two |\n| :-- | --: |\n| [a](b.md) | Some longer text |\n\n| x |\n| - |\n| y |"
        let text = source as NSString
        for token in ["One", "[a]", "-- |", "longer", "y"] {
            func open(_ width: CGFloat) -> NSTextView {
                let view = editor(source)
                view.textContainer?.widthTracksTextView = false
                view.textContainer?.size.width = width
                view.setSelectedRange(text.range(of: token))
                return view
            }
            for (from, to) in [(500, 700), (700, 160), (160, 500)] as [(CGFloat, CGFloat)] {
                let view = open(from)
                let style = MarkdownWritingStyle()
                style.apply(to: view, selection: NSRange(), live: true, textSize: .standard)
                style.apply(to: view, selection: view.selectedRange(), live: true, textSize: .standard)
                view.textContainer?.size.width = to
                style.resizeTables(in: view)
                let fresh = open(to)
                MarkdownWritingStyle().apply(
                    to: fresh, selection: fresh.selectedRange(), live: true, textSize: .standard)
                XCTAssertEqual(try styles(view), try styles(fresh), token)
            }
        }
    }

    func testRuleAfterATitleIsNotItsUnderline() throws {
        for source in ["Title\n---\n\n***", "Two\nlines\n---\n***", "# Title\n***"] {
            let view = editor(source)
            MarkdownWritingStyle().apply(to: view, selection: NSRange(), live: true, textSize: .standard)
            XCTAssertNotNil(try attribute(MarkdownWritingBlocks.divider, "***", in: view) as Bool, source)
            let underline = (source as NSString).range(of: "---").location
            guard underline != NSNotFound else { continue }
            XCTAssertNil(
                view.textStorage?.attribute(MarkdownWritingBlocks.divider, at: underline, effectiveRange: nil), source)
        }
    }

    func testReferencesResolveWhileTypingBesideThem() throws {
        let source = """
            See [the guide][Guide] and [other] or [^1] here.

            More **text** here.

            [guide]: https://example.com "Title"
            [Other]: <b.md>
            [^1]: A note

            ```
            [code]: c.md
            ```

            Not a [code] link.
            """
        for token in ["here.", "the guide", "link."] {
            for text in ["x", "\n\n", "**"] { try check(source, [insertion(text, before: token, in: source)]) }
        }
        let text = source as NSString
        for token in ["[guide]:", "https://example", "[Other]: <b.md>\n", "[^1]: A note\n", "```\n", "See "] {
            try check(source, [(text.range(of: token), "")])
        }
        try check("a [b] c\n\nd", [(NSRange(location: 9, length: 1), "[b]: e.md")])
    }

    func testCodeEditsRestyleOnlyTheirBlock() throws {
        let filler = String(repeating: "Some *plain* prose.\n\n", count: 40)
        let source = filler + "```swift\nlet a = \"one\"\n\nlet b = 2\n```\n\n" + filler
        let text = source as NSString
        for (token, value) in [
            ("one", "two"), ("let b", ""), ("\n\nlet", "\nlet"), ("one", "\"\n/*"), ("= 2", "= 2\nlet c = 3"),
        ] {
            XCTAssertLessThan(try check(source, [(text.range(of: token), value)]), 200, token)
        }
        for (token, value) in [
            ("swift\n", "json\n"), ("```swift\n", ""), ("```\n\n", "\n"), ("let b", "```"), ("```\n", "```x\n"),
            ("one", "`"), ("\nlet a", "let a"), ("2\n```", "2```"),
        ] {
            try check(source, [(text.range(of: token), value)])
        }
        try check("```\na\n\n```\n- b\n- c", [(NSRange(location: 7, length: 6), "")])
        for open in ["```\na\n\nb", "<!--\na\n\nb", "- $$\n  x\n  $$\n\nb"] {
            try check(open, [(NSRange(location: open.utf16.count, length: 0), "x")])
        }
    }

    func testRuleBelowFrontMatterIsNotItsClosingLine() throws {
        let view = editor("---\ntitle: a\n---\n***\n")
        MarkdownWritingStyle().apply(to: view, selection: NSRange(), live: true, textSize: .standard)
        XCTAssertNotNil(try attribute(MarkdownWritingBlocks.divider, "***", in: view) as Bool)
        XCTAssertNil(view.textStorage?.attribute(MarkdownWritingBlocks.divider, at: 13, effectiveRange: nil))
    }

    func testRemovingTheClosingFrontMatterLineRestylesTheHeader() throws {
        for source in ["---\ntitle: a\n\n---\n# Body", "---\ntitle: a\n\n---\n\nBody"] {
            for live in [true, false] {
                try check(source, [((source as NSString).range(of: "---\n", options: .backwards), "")], live: live)
            }
        }
        let header = "---\ntitle: a\n---\n"
        let local = header + "\nSome *plain* prose.\n\nAnother paragraph.\n\nLast paragraph."
        let restyled = try check(local, [insertion("x", before: "Some", in: local)])
        XCTAssertLessThan(restyled, (local as NSString).range(of: "Last paragraph").location)
        try check(local, [(NSRange(location: header.utf16.count, length: 1), "")])
    }

    func testListItemTakesInTheIndentedFenceBelowIt() throws {
        for tail in ["   more", "    code"] {
            let source = "Step one\n\n   ```sh\n   cmd\n   ```\n\n" + tail
            try check(source, [(NSRange(), "1. ")])
            try check("1. " + source, [(NSRange(location: 0, length: 3), "")])
        }
    }

    func testDefinitionsInQuotesAndListsResolveWhileTyping() throws {
        for definition in [
            "> [ref]: a.md", "- [ref]: a.md", "> - [ref]: <a.md> \"Title\"", "1. Item\n\n   [ref]: a.md",
            "[ref]: a.md\nText", "[ref]: a.md\n[b]: c.md\nText\nmore",
        ] {
            let source = "See [ref] here\n\n" + definition
            let text = source as NSString
            try check(source, [insertion("x", before: "here", in: source)])
            try check(source, [(text.range(of: "[ref]:"), "[new]:")])
        }
        // These only look like definitions.
        for definition in ["Text\n[ref]: a.md", "[ref]: a.md b", "    [ref]: a.md", "> Text\n> [ref]: a.md"] {
            let source = "See [ref] here\n\n" + definition
            try check(source, [insertion("x", before: "here", in: source)])
        }
    }

    func testRandomEditsMatchAFreshParse() throws {
        var generator = Generator(state: 7)
        let blocks = [
            "one **two\nthree** four", "# Head", "Title\n---", "Title\n===", "- a\n- b **c\nd** e", "1. a\n2. b\n3. c",
            "- a\n  - b\n\n  c", "> quote **x\ny** z\n> end", "> [!NOTE]\n> Body", "---", "***",
            "```swift\nlet a = 1\n```",
            "~~~\ntext", "| a | b |\n| - | - |\n| c | d |", "[ref]: a.md", "a [ref] b [x][ref] c[^1]",
            "[^1]: Note\n    more",
            "$x$ and $$y$$", "<div>\n- a\n</div>", "<!-- a\n\nb -->", "    code", "text\n2. two\n3. three", "Wait...",
            "- [ ] task\n- [x] done", "a <kbd>K</kbd> `b\nc` d", "1. a\n   more\n2. b",
            "> [ref]: a.md", "- [ref]: a.md", "Step\n\n   ```sh\n   cmd\n   ```\n\n   more",
        ]
        let edits = [
            "x", "x", " ", "\n", "\n\n", "**", "- ", "# ", "> ", "```", "---", "...", "|", "1. ", "[ref]", "$", "<",
            "    ",
            "=", "`", "\n---\n",
        ]
        for round in 0..<400 {
            let count = Int.random(in: 1...6, using: &generator)
            let header = round % 7 == 0 ? "---\ntitle: a\n\n---\n" : ""
            let source =
                header
                + (0..<count).map { _ in
                    blocks.randomElement(using: &generator)!
                        + ["\n", "\n\n", "\n\n"].randomElement(using: &generator)!
                }.joined()
            var length = source.utf16.count
            let changes = (0..<[1, 1, 1, 2, 3][round % 5]).map { _ -> Change in
                let start = Int.random(in: 0...length, using: &generator)
                let removed = min(length - start, [0, 0, 0, 1, 1, 4, 12].randomElement(using: &generator)!)
                let text = removed > 0 && Bool.random(using: &generator) ? "" : edits.randomElement(using: &generator)!
                length += text.utf16.count - removed
                return (NSRange(location: start, length: removed), text)
            }
            // Foundation reports lines of a paragraph wrongly when a definition
            // precedes it or a table interrupts it, even in a complete parse.
            var result = source as NSString
            let states =
                [source]
                + changes.map { change in
                    result = result.replacingCharacters(in: change.range, with: change.text) as NSString
                    return result as String
                }
            let shifted = #"(?m)\]: .*\n[^\n]|^[^|\n]+\n.*\n\|"#
            guard states.allSatisfy({ $0.range(of: shifted, options: .regularExpression) == nil }) else { continue }
            try check(source, changes, live: round % 4 != 3, separately: round % 3 == 0)
        }
    }

    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (state ^ (state >> 33)) &* 0xff51_afd7_ed55_8ccd
        }
    }
}
