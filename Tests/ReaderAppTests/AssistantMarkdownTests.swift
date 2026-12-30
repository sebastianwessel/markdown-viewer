import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantMarkdownTests: XCTestCase {
    private func view(_ raw: String, context: String = "") -> AssistantTranscript {
        _ = NSApplication.shared
        let view = AssistantTranscript(frame: NSRect(x: 0, y: 0, width: 320, height: 245))
        let reply = AssistantEvidence.parse(raw, in: context)
        view.show(
            [.init(question: "What changed?", answer: reply.answer, evidence: reply.evidence)],
            provider: "On This Mac", pending: nil)
        return view
    }

    func testNestedListsHaveHangingIndentsAndKeepSourceLinks() throws {
        let reply = """
            ## **Release** plan

            1. **Timeout** 🕒
               - ~~30~~ → *60 seconds* [[cite:60 seconds]]
                 - Check `API_TIMEOUT`
            2. Roll back [1]
            """
        let chat = view(reply, context: "The timeout is 60 seconds.")
        let text = chat.textView.attributedString()
        let raw = text.string as NSString
        XCTAssertTrue(
            raw.contains("Release plan\n\n1. Timeout 🕒\n◦ 30 → 60 seconds [1]\n◦ Check API_TIMEOUT\n2. Roll back [1]"))
        func attribute<T>(_ key: NSAttributedString.Key, _ name: String) throws -> T {
            let range = try XCTUnwrap(text.string.range(of: name))
            let location = NSRange(range, in: text.string).location
            return try XCTUnwrap(text.attribute(key, at: location, effectiveRange: nil) as? T)
        }
        let parent: NSParagraphStyle = try attribute(.paragraphStyle, "1. Timeout")
        let child: NSParagraphStyle = try attribute(.paragraphStyle, "30")
        let nested: NSParagraphStyle = try attribute(.paragraphStyle, "Check")
        XCTAssertGreaterThan(child.firstLineHeadIndent, parent.firstLineHeadIndent)
        XCTAssertGreaterThan(nested.firstLineHeadIndent, child.firstLineHeadIndent)
        XCTAssertGreaterThan(nested.headIndent, nested.firstLineHeadIndent)
        let code: NSFont = try attribute(.font, "API_TIMEOUT")
        XCTAssertTrue(code.isFixedPitch)
        let emphasized: NSFont = try attribute(.font, "60 seconds")
        XCTAssertTrue(emphasized.fontDescriptor.symbolicTraits.contains(.italic))
        let strike: Int = try attribute(.strikethroughStyle, "30")
        XCTAssertEqual(strike, NSUnderlineStyle.single.rawValue)
        let token: Any = try attribute(.link, "[1]")
        var fired = false
        chat.onCitation = { fired = $0 == 0 && $1 == 1 }
        chat.textView.clicked(onLink: token, at: raw.range(of: "[1]").location)
        XCTAssertTrue(fired)
        XCTAssertNil(text.attribute(.link, at: raw.range(of: "[1]", options: .backwards).location, effectiveRange: nil))
    }

    func testLinksImagesAndHTMLStayPassiveAndCodeRemainsLiteral() {
        let reply = """
            > **Watch** the rollout
            > [action](myapp://command) ![photo](https://example.org/pixel.png)

            ~~~shell
            - **literal** [1] [[cite:example]]
            ~~~

            <img src='file:///tmp/x'>
            """
        let chat = view(reply, context: "example")
        let text = chat.textView.attributedString()
        XCTAssertTrue(text.string.contains("Watch the rollout"))
        XCTAssertTrue(text.string.contains("myapp://command"))
        XCTAssertTrue(text.string.contains("https://example.org/pixel.png"))
        XCTAssertTrue(text.string.contains("- **literal** [1] [[cite:example]]"))
        XCTAssertTrue(text.string.contains("<img src='file:///tmp/x'>"))
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, _ in
            XCTAssertNil(attributes[.link])
            XCTAssertNil(attributes[.attachment])
        }
    }

    func testReferenceLinksCannotExpandReplyUnboundedly() {
        let answer =
            String(repeating: "[source] ", count: 40) + "\n\n[source]: https://example.org/"
            + String(repeating: "a", count: 4050)
        let chat = view(answer)
        XCTAssertLessThan(chat.textView.string.count, 65 * 1024)
        XCTAssertTrue(chat.textView.string.contains("https://example.org/"))
    }

    func testLargeReplyFallsBackWithoutDroppingVerifiedMarkers() {
        let prefix = String(repeating: "**literal**", count: 6200)
        let chat = view(prefix + " [[cite:origin]]", context: "origin")
        let text = chat.textView.attributedString()
        XCTAssertTrue(text.string.hasSuffix(prefix + " [1]\n" + assistantString("View sources")))
        let marker = (text.string as NSString).range(of: "[1]")
        XCTAssertNotEqual(marker.location, NSNotFound)
        if marker.location != NSNotFound {
            XCTAssertNotNil(text.attribute(.link, at: marker.location, effectiveRange: nil))
        }
    }

    func testLongChangelogStaysFormattedAndNestedInputStaysBounded() {
        let changelog = (0..<400).map { "- Fixed foo.bar-\($0) (#12\($0)), see v1.2.\($0)." }.joined(separator: "\n")
        let rendered = AssistantMarkdown.render(NSAttributedString(string: "## Changes\n\n" + changelog))
        XCTAssertTrue(rendered.string.hasPrefix("Changes\n"))
        XCTAssertTrue(rendered.string.contains("• Fixed foo.bar-399"))

        for excessive in [
            String(repeating: "*a **b ", count: 9000), String(repeating: "> ", count: 1024) + "a",
            String(repeating: "- a\n", count: 4096),
            String(repeating: "|a", count: 9000) + "|\n" + String(repeating: "|-", count: 9000) + "|\n|b|",
        ] {
            XCTAssertEqual(AssistantMarkdown.render(NSAttributedString(string: excessive)).string, excessive)
        }
    }

    func testTaskItemsShowCheckboxesAndFencedCodeKeepsItsColors() throws {
        let raw =
            "- [ ] Check\n- [x] Done [1]\n1. [X] Numbered\n\n```swift\nlet value = 1\n```\n\n[x]: https://example.org"
        let original = NSMutableAttributedString(string: raw)
        let marker = (raw as NSString).range(of: "[1]")
        original.addAttribute(.link, value: "citation", range: marker)
        let text = AssistantMarkdown.render(original)
        XCTAssertTrue(text.string.hasPrefix("☐ Check\n☑ Done [1]\n1. ☑ Numbered\n"), text.string)
        let cited = (text.string as NSString).range(of: "[1]")
        XCTAssertEqual(text.attribute(.link, at: cited.location, effectiveRange: nil) as? String, "citation")
        XCTAssertFalse(text.string.contains("example.org"))
        let keyword = (text.string as NSString).range(of: "let")
        let value = (text.string as NSString).range(of: "value")
        XCTAssertNotEqual(
            text.attribute(.foregroundColor, at: keyword.location, effectiveRange: nil) as? NSColor,
            text.attribute(.foregroundColor, at: value.location, effectiveRange: nil) as? NSColor)
    }

    func testDeepListsAndOrdinaryTablesStayFormatted() throws {
        // Foundation stops at 100 nested lists, however many markers a line has.
        for marker in ["- ", "+ ", "1. "] {
            let source = String(repeating: marker, count: 60_000 / marker.utf8.count) + "a"
            let parsed = try AttributedString(markdown: source)
            XCTAssertLessThanOrEqual(parsed.runs.compactMap { $0.presentationIntent?.components.count }.max() ?? 0, 200)
        }
        let row = String(repeating: "| cell ", count: 10) + "|\n"
        let table = row + String(repeating: "|---", count: 10) + "|\n" + String(repeating: row, count: 150)
        let rendered = AssistantMarkdown.render(NSAttributedString(string: table))
        XCTAssertFalse(rendered.string.contains("|"))
    }
}
