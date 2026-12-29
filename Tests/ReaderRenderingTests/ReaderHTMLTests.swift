import AppKit
import XCTest

@testable import ReaderRendering

final class ReaderHTMLTests: XCTestCase {
    @MainActor
    func testReviewRegressionQuotedEndTagDoesNotExposeContentOrImages() throws {
        let doc = try rendered("<iframe srcdoc=\"fallback </iframe>\">should be hidden</iframe>\n\n# After")
        XCTAssertEqual(doc.text.string.trimmingCharacters(in: .newlines), "After")
        XCTAssertEqual(doc.headings.map(\.title), ["After"])
        let media = try rendered(
            "<iframe srcdoc=\"fallback </iframe>\"><img src=\"https://example.com/image.png\"></iframe>\n\n# After")
        XCTAssertTrue(media.downloads.isEmpty)
    }

    @MainActor
    func testReviewRegressionListDoesNotLeakAcrossBlocks() throws {
        XCTAssertEqual(try rendered("<li>\n\nGoodbye").text.string.trimmingCharacters(in: .newlines), "Goodbye")
    }

    @MainActor
    func testQuotedTagInsideHiddenFallbackDoesNotEndItOrHideNextHeading() throws {
        for name in ["iframe", "object"] {
            let source = """
                <\(name)><span title='</\(name)>'>secret</span>

                # Private

                ![Hidden](https://example.com/image.png)

                </\(name)>

                # Public
                """
            let doc = try rendered(source)
            XCTAssertTrue(doc.downloads.isEmpty)
            XCTAssertEqual(doc.text.string.trimmingCharacters(in: .newlines), "Public")
            XCTAssertEqual(doc.headings.map(\.title), ["Public"])
            XCTAssertEqual(ReaderDraftOutline(source: source).headings, doc.headings)
        }
    }

    @MainActor
    func testUnclosedPreformattedBlockDoesNotStyleFollowingProse() throws {
        let doc = try rendered("<div><pre>Example\n\nPlain")
        let plain = try XCTUnwrap(doc.text.string.range(of: "Plain"))
        let offset = NSRange(plain, in: doc.text.string).location
        let font = try XCTUnwrap(doc.text.attribute(.font, at: offset, effectiveRange: nil) as? NSFont)
        XCTAssertFalse(font.isFixedPitch)
        XCTAssertNil(doc.text.attribute(.backgroundColor, at: offset, effectiveRange: nil))
    }

    @MainActor
    func testReleaseDetailsKeepSummaryEntitiesAndPictureFallbackMapped() throws {
        let url = GitHubMarkdownTests.example
        let source = try String(contentsOf: url, encoding: .utf8)
        let doc = try MarkdownDocument(source: source, directory: url.deletingLastPathComponent())
        XCTAssertEqual(doc.disclosures.map(\.initiallyOpen), [false, true])
        let summary = try XCTUnwrap(doc.disclosures.first?.summary)
        XCTAssertTrue(doc.text.mutableString.substring(with: summary).contains("Route marker & keyboard checks"))
        XCTAssertEqual(
            doc.sourceRange(for: doc.text.mutableString.range(of: "&")), (source as NSString).range(of: "&amp;"))
        let (picture, range) = try XCTUnwrap(doc.themedMedia.first)
        XCTAssertEqual(picture.title, "Route marker")
        XCTAssertEqual(picture.displayWidth, 240)
        XCTAssertEqual(picture.appearanceImages.count, 2)
        XCTAssertTrue(NSLocationInRange(range.location, try XCTUnwrap(doc.disclosures.first?.body)))
        XCTAssertTrue(doc.downloads.isEmpty)

        let offline = try MarkdownDocument(source: source, directory: nil)
        let alt = offline.text.mutableString.range(of: "Route marker", options: .backwards)
        let spelling = (source as NSString).range(of: "Route marker", options: .backwards)
        XCTAssertEqual(offline.sourceRange(for: alt), spelling)
        XCTAssertEqual(offline.displayRange(forSourceRange: spelling), alt)
    }

    @MainActor
    func testMissingImageMapsDecodedAltTextWithoutExposingTheSourcePath() throws {
        let source = #"<p>🗺️ <img src="unavailable.svg" alt="Trail &amp; summit"></p>"#
        let doc = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
        for (visible, raw) in [("Trail", "Trail"), ("&", "&amp;"), ("summit", "summit")] {
            let selection = doc.text.mutableString.range(of: visible)
            let origin = (source as NSString).range(of: raw)
            XCTAssertEqual(doc.sourceRange(for: selection), origin)
            XCTAssertEqual(doc.displayRange(forSourceRange: origin), selection)
        }
        XCTAssertNil(
            doc.displayRange(
                forSourceRange: (source as NSString).range(of: "unavailable.svg"),
                clippingToVisibleText: true))
    }

    @MainActor
    func testReadmeInlineMarkupAndBadgePreserveTextSourcesAndLink() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples")
        let source = """
            # Use <kbd>⌘</kbd>

            Formula H<sub>2</sub>O<br>10<sup>3</sup>. `<kbd>` and \\<kbd> stay literal.

            <p align="center"><a href='https://example.org'><img alt="Build &amp; tests" src='Assets/Trail%20profile.svg'></a></p>

            <a name="overview"></a>Overview

            <script>ignore this</script>

            After
            """
        let doc = try MarkdownDocument(source: source, directory: directory)
        XCTAssertEqual(doc.headings.map(\.title), ["Use ⌘"])
        XCTAssertTrue(doc.text.string.contains("H2O\u{2028}103. <kbd> and <kbd> stay literal."))
        XCTAssertFalse(doc.text.string.contains("ignore this"))
        let key = doc.text.mutableString.range(of: "⌘")
        XCTAssertTrue(
            (doc.text.attribute(.font, at: key.location, effectiveRange: nil) as? NSFont)?.isFixedPitch == true)
        XCTAssertEqual(doc.sourceRange(for: key), (source as NSString).range(of: "⌘"))
        let subscriptRange = doc.text.mutableString.range(of: "2")
        let superscriptRange = doc.text.mutableString.range(of: "3")
        XCTAssertLessThan(
            try XCTUnwrap(
                doc.text.attribute(.baselineOffset, at: subscriptRange.location, effectiveRange: nil) as? CGFloat), 0)
        XCTAssertGreaterThan(
            try XCTUnwrap(
                doc.text.attribute(.baselineOffset, at: superscriptRange.location, effectiveRange: nil) as? CGFloat), 0)
        let badge = doc.text.mutableString.range(of: "\u{fffc}")
        let media = try XCTUnwrap(
            doc.text.attribute(.attachment, at: badge.location, effectiveRange: nil) as? MediaAttachment)
        XCTAssertEqual(media.title, "Build & tests")
        XCTAssertEqual(media.image?.size.width, 1000)
        XCTAssertEqual(
            (doc.text.attribute(.link, at: badge.location, effectiveRange: nil) as? URL)?.absoluteString,
            "https://example.org")
        XCTAssertEqual(doc.destinations["overview"]?.location, doc.text.mutableString.range(of: "Overview").location)
    }

    @MainActor
    func testPictureUsesLocalAppearanceVariantsExplicitSizeAndFallback() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (name, width) in [("day", 240), ("night", 480)] {
            let svg =
                "<svg xmlns='http://www.w3.org/2000/svg' width='\(width)' height='\(width/2)'><rect width='100%' height='100%' fill='blue'/></svg>"
            try svg.write(to: directory.appendingPathComponent(name + ".svg"), atomically: true, encoding: .utf8)
        }
        let source = """
            <p align="center"><picture>
              <source media="(prefers-color-scheme: dark)" srcset="night.svg">
              <img alt="Logo" width=120 src="day.svg">
            </picture></p>
            """
        for mode in [NSAppearance.Name.darkAqua, .aqua] {
            let appearance = NSAppearance(named: mode)!
            let doc = try MarkdownDocument(source: source, directory: directory, appearance: appearance)
            let (attachment, range) = try XCTUnwrap(doc.themedMedia.first)
            XCTAssertEqual(attachment.resolvedImage?.size.width, mode == .aqua ? 240 : 480)
            XCTAssertEqual(attachment.title, "Logo")
            XCTAssertEqual(
                (doc.text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?
                    .alignment, .center)
            for width in [CGFloat(80), 380] {
                let frame = attachment.attachmentBounds(
                    for: nil, proposedLineFragment: NSRect(x: 0, y: 0, width: width, height: 600),
                    glyphPosition: .zero, characterIndex: range.location)
                XCTAssertEqual(frame.size, CGSize(width: min(120, width), height: min(120, width) / 2))
            }
        }
        let missing = source.replacingOccurrences(of: "night.svg", with: "../outside.svg")
        let fallback = try MarkdownDocument(
            source: missing, directory: directory, appearance: NSAppearance(named: .darkAqua)!)
        XCTAssertEqual(fallback.themedMedia.first?.attachment.resolvedImage?.size.width, 240)

        let reversed = source.replacingOccurrences(of: "scheme: dark", with: "scheme: light")
        let reader = ReaderView()
        reader.appearance = NSAppearance(named: .aqua)
        try reader.showDocument(reversed, at: directory.appendingPathComponent("Guide.md"))
        let storage = try XCTUnwrap(reader.textView.textStorage)
        let index = try XCTUnwrap(storage.string.firstIndex(of: "\u{fffc}"))
        let picture = try XCTUnwrap(
            storage.attribute(.attachment, at: index.utf16Offset(in: storage.string), effectiveRange: nil)
                as? MediaAttachment)
        XCTAssertEqual(picture.resolvedImage?.size.width, 480)
        reader.appearance = NSAppearance(named: .darkAqua)
        XCTAssertEqual(picture.resolvedImage?.size.width, 240)
        reader.appearance = NSAppearance(named: .aqua)
        XCTAssertEqual(picture.resolvedImage?.size.width, 480)
    }

    @MainActor
    func testLocalPictureSourcesSurviveMissingBlockedAndRemoteFallbacks() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Rendering/SVG")
        let day = try XCTUnwrap(NSAppearance(named: .aqua))
        let night = try XCTUnwrap(NSAppearance(named: .darkAqua))
        for fallback in ["missing.svg", "external.svg", "https://example.invalid/map.svg"] {
            let source = """
                <picture>
                  <source media="(prefers-color-scheme: dark)" srcset="dark.svg">
                  <source media="(prefers-color-scheme: light)" srcset="transparent.svg">
                  <img src="\(fallback)" alt="Route" width="120">
                </picture>
                """
            let doc = try MarkdownDocument(source: source, directory: directory, appearance: night)
            XCTAssertTrue(doc.downloads.isEmpty)
            let picture = try XCTUnwrap(doc.themedMedia.first?.attachment, fallback)
            XCTAssertEqual(picture.title, "Route")
            XCTAssertEqual(picture.displayWidth, 120)
            XCTAssertEqual(picture.resolvedImage?.size.height, 96)
            XCTAssertEqual(picture.media?.image(for: day).size.height, 120)
            XCTAssertEqual(picture.media?.image(for: night).size.height, 96)

            let single = source.replacingOccurrences(of: "transparent.svg", with: "../missing.svg")
            let offline = try MarkdownDocument(source: single, directory: directory, appearance: day)
            XCTAssertTrue(offline.downloads.isEmpty)
            XCTAssertEqual(offline.themedMedia.first?.attachment.resolvedImage?.size.height, 96)
        }
    }

    @MainActor
    func testDisclosureHidesTextKitParagraphsAndNavigationRevealsNestedHeading() throws {
        _ = NSApplication.shared
        let source = """
            # Guide

            <details><summary>Setup 🧪</summary>

            First step

            <details open><summary>Internals</summary>

            ## Inside

            Body

            </details>

            </details>

            After
            """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try source.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = ReaderView()
        reader.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
        try reader.openDocument(at: url)
        let text = reader.textView
        let backing = text.string
        let summary = (backing as NSString).range(of: "Setup 🧪")
        XCTAssertTrue(text.accessibilityCustomActions()?.contains { $0.name.contains("Setup 🧪") } == true)
        XCTAssertEqual(reader.sourceRange(for: summary), (source as NSString).range(of: "Setup 🧪"))
        func paragraphs() -> [String] {
            let layout = text.textLayoutManager!
            layout.ensureLayout(for: layout.documentRange)
            var found: [String] = []
            layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) {
                fragment in
                if let p = fragment.textElement as? NSTextParagraph { found.append(p.attributedString.string) }
                return true
            }
            return found
        }
        XCTAssertFalse(paragraphs().joined().contains("First step"))
        XCTAssertTrue(paragraphs().joined().contains("After"))
        let link = try XCTUnwrap(text.textStorage?.attribute(.link, at: summary.location, effectiveRange: nil))
        XCTAssertTrue(reader.textView(text, clickedOnLink: link, at: summary.location))
        XCTAssertTrue(paragraphs().joined().contains("First step"))
        XCTAssertTrue(paragraphs().joined().contains("Inside"))
        text.setSelectedRange(NSRange(location: summary.location, length: 0))
        let window = NSWindow(contentViewController: NSViewController())
        window.contentView = reader
        window.makeFirstResponder(text)
        let event = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
        text.keyDown(with: event)
        XCTAssertFalse(paragraphs().joined().contains("Inside"))
        reader.scrollToHeading(id: "inside")
        XCTAssertTrue(paragraphs().joined().contains("Inside"))
        XCTAssertEqual(text.string, backing)
        XCTAssertEqual(
            reader.sourceRange(for: (backing as NSString).range(of: "First step")),
            (source as NSString).range(of: "First step"))
    }

    @MainActor
    private func rendered(_ source: String) throws -> MarkdownDocument {
        try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
    }

    @MainActor
    func testUnclosedTagsInProseStayVisibleAndNeverHideLaterText() throws {
        for sentence in [
            "Returns a List<Object> value.", "Put it in the <script> tag.", "Close it with </script> or </table>.",
            "A Map<Table> type.",
        ] {
            let source = sentence + "\n\nNext *paragraph*.\n"
            let doc = try rendered(source)
            XCTAssertTrue(doc.text.string.contains(sentence), doc.text.string)
            XCTAssertTrue(doc.text.string.contains("\nNext paragraph."), doc.text.string)
        }
        // This tag starts a raw block that only ends with the document.
        let raw = try rendered("<script> starts a page.\n\nNext *paragraph*.")
        XCTAssertEqual(raw.text.string, "<script> starts a page.\n\nNext *paragraph*.\n")
        let doc = try rendered("Returns a List<Object> value.")
        let tag = doc.text.mutableString.range(of: "<Object>")
        XCTAssertEqual(doc.sourceRange(for: tag), NSRange(location: 14, length: 8))
    }

    @MainActor
    func testClosedHiddenElementsEndWithTheirOwnBlock() throws {
        let source = """
            A <script>secret</script> word.

            <script>
            secret

            if (a < b) secret = "</p>"
            </script>

            <object data="secret">

            Fallback

            </object>

            Last
            """
        XCTAssertEqual(try rendered(source).text.string, "A  word.\nLast\n")
    }

    @MainActor
    func testHTMLHeadingsUseHeadingTypeAndTheirOwnLines() throws {
        let source = "<h1 align=\"center\">Title</h1>\n<h3>Sub</h3>\n\nBody"
        let doc = try rendered(source)
        XCTAssertEqual(doc.text.string, "Title\nSub\nBody\n")
        for (text, level, size) in [("Title", 1, 32), ("Sub", 3, 20), ("Body", 0, 16)] as [(String, Int, CGFloat)] {
            let range = doc.text.mutableString.range(of: text)
            let attributes = doc.text.attributes(at: range.location, effectiveRange: nil)
            let paragraph = try XCTUnwrap(attributes[.paragraphStyle] as? NSParagraphStyle)
            XCTAssertEqual((attributes[.font] as? NSFont)?.pointSize, size)
            XCTAssertEqual(paragraph.headerLevel, level)
            XCTAssertEqual(paragraph.alignment == .center, level == 1)
            XCTAssertEqual(doc.sourceRange(for: range), (source as NSString).range(of: text))
        }
        let summary = try rendered("<details><summary><h3>Setup</h3></summary>\n\nBody\n\n</details>")
        XCTAssertEqual(summary.text.string, "\u{fffc} Setup\nBody\n")
    }

    @MainActor
    func testHTMLListsAndTablesKeepTheirStructure() throws {
        for (source, expected) in [
            ("<ul>\n<li>One</li>\n<li>Two</li>\n</ul>", "•\tOne\n•\tTwo\n"),
            ("<ol start=\"3\"><li>One<li>Two<ul><li>Nested</li></ul></li></ol>", "3.\tOne\n4.\tTwo\n•\tNested\n"),
            ("<ul>\n<li>\n\n**One**\n\n</li>\n</ul>\n\nNext", "•\tOne\nNext\n"),
            ("<table><tr><td>a</td><td>b</td></tr><tr><td></td><td>c</td></tr></table>", "a\tb\n\tc\n"),
            ("<table>\n<tr>\n  <td>a</td>\n  <td>b</td>\n</tr>\n</table>\n\nNext", "a\tb\nNext\n"),
            ("<blockquote>One</blockquote>Two<center>Three</center>", "One\nTwo\nThree\n"),
            ("<pre>a\n  b</pre>\n\nNext", "a\n  b\nNext\n"),
            ("One\n\n<hr>\n\nTwo", "One\n\u{2e3b}\nTwo\n"),
        ] {
            XCTAssertEqual(try rendered(source).text.string, expected, source)
        }
        let doc = try rendered("<ul><li>One</li></ul>\n\nNext")
        func style(_ text: String) -> NSParagraphStyle? {
            doc.text.attribute(
                .paragraphStyle, at: doc.text.mutableString.range(of: text).location, effectiveRange: nil)
                as? NSParagraphStyle
        }
        XCTAssertEqual(style("One")?.headIndent, 27)
        XCTAssertEqual(style("Next")?.headIndent, 0)
    }

    @MainActor
    func testNestedAlignmentReturnsToTheEnclosingElement() throws {
        let source = "<div align=\"center\">\n<p>badges</p>\n<p align=\"right\">date</p>\n text </div>\n\nAfter"
        let doc = try rendered(source)
        for (text, alignment) in [
            ("badges", .center), ("date", .right), ("text", .center), ("After", .natural),
        ] as [(String, NSTextAlignment)] {
            let location = doc.text.mutableString.range(of: text).location
            let style = doc.text.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
            XCTAssertEqual(style?.alignment, alignment, text)
        }
    }

    @MainActor
    func testHiddenElementsStayHiddenAcrossBlankLinesAndNeverLoadImages() throws {
        for tag in ["style", "script", "iframe", "object"] {
            for body in [
                ".a{}\n\n.b{}", "a\n\n![Secret](https://example.com/a.png)\n\nb", "a\n\n# Secret\n\n- b\n\n> c",
                "a\n\n<img src=\"https://example.com/a.png\">\n\n| a |\n|---|\n| b |",
            ] {
                let source = "Before\n\n<div>\n<\(tag)>\n\(body)\n</\(tag)>\n</div>\n\n# After\n"
                let doc = try rendered(source)
                XCTAssertEqual(doc.text.string, "Before\nAfter\n", source)
                XCTAssertTrue(doc.downloads.isEmpty, source)
                XCTAssertEqual(doc.headings.map(\.title), ["After"], source)
                XCTAssertEqual(ReaderDraftOutline(source: source).headings, doc.headings, source)
            }
        }
        // The rest of an indented script is an indented code block.
        let indented = "<div>\n    <script>\n        a\n\n        secret\n    </script>\n</div>\n\nAfter"
        XCTAssertEqual(try rendered(indented).text.string, "After\n")
        let nested = """
            <div>
            <object data="a">

            <object data="b"></object>

            ![Secret](https://example.com/a.png)

            </object>
            </div>

            After
            """
        XCTAssertEqual(try rendered(nested).text.string, "After\n")
        XCTAssertTrue(try rendered(nested).downloads.isEmpty)
        let comment = "<script>x = \"<!--\"</script><p>Shown</p>\n\nAfter"
        XCTAssertEqual(try rendered(comment).text.string, "Shown\nAfter\n")
    }

    @MainActor
    func testExamplesAndCommentsDoNotCloseATagInProse() throws {
        for later in [
            "```html\n<object></object>\n```", "```html\n</object>\n```", "`</object>`", "<!-- </object> -->",
            "    <object></object>", "<object data=\"x\"></object>",
        ] {
            let source = "<p>Returns List<Object> values.</p>\n\nMiddle\n\n\(later)\n"
            let text = try rendered(source).text.string
            XCTAssertTrue(text.hasPrefix("Returns List<Object> values.\nMiddle\n"), text)
        }
        let script = "<p>Use the <script> tag.</p>\n\n    <script src=x></script>\n"
        XCTAssertTrue(try rendered(script).text.string.hasPrefix("Use the <script> tag.\n"))
    }

    @MainActor
    func testRepeatedTagsArePairedInOnePass() throws {
        let count = 20_000
        for source in [
            String(repeating: "a <td> ", count: count) + "</td>",
            "<table>" + String(repeating: "<td>", count: count) + "\n\n</td>",
            String(repeating: "a <object> ", count: count), String(repeating: "a <td> ", count: count),
        ] {
            let parsed = try AttributedString(
                markdown: source, options: .init(appliesSourcePositionAttributes: true))
            let tags = ReaderHTMLTags(parsed, source: source, lines: MarkdownSourceLines(source))
            XCTAssertGreaterThanOrEqual(tags.steps, count)
            XCTAssertLessThanOrEqual(tags.steps, count + 2)
        }
        // The count covers pairing. A generous limit covers its use while rendering.
        let start = ContinuousClock.now
        let source = String(repeating: "a <td> ", count: count) + "</td>"
        _ = try MarkdownDocument(source: source, directory: nil)
        _ = ReaderDraftOutline(source: "# " + source)
        XCTAssertLessThan(start.duration(to: .now), .seconds(20))
    }
}
