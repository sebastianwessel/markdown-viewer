import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantTranscriptTests: XCTestCase {
    private typealias Turn = AssistantConversation.Turn

    private func makeTranscript() -> AssistantTranscript {
        _ = NSApplication.shared
        return AssistantTranscript(frame: NSRect(x: 0, y: 0, width: 430, height: 245))
    }

    private func checkPassive(_ text: NSTextView) {
        XCTAssertFalse(text.isEditable)
        XCTAssertTrue(text.isSelectable)
        XCTAssertFalse(text.importsGraphics)
        XCTAssertFalse(text.isAutomaticLinkDetectionEnabled)
        XCTAssertFalse(text.isAutomaticDataDetectionEnabled)
        let actual = text.attributedString()
        actual.enumerateAttributes(in: NSRange(location: 0, length: actual.length)) { attributes, _, _ in
            XCTAssertNil(attributes[.link])
            XCTAssertNil(attributes[.attachment])
        }
    }

    func testPartialRecheckNamesTheMissingDocumentOutsideTheAnswer() {
        let view = makeTranscript()
        var turn = Turn(question: "Both?", answer: "They agree.")
        turn.uncitedFiles = ["2 · Handbuch.md"]
        view.show([turn], provider: "Test", pending: nil)
        XCTAssertTrue(view.textView.string.contains(String(format: overviewString("uncitedFiles"), "2 · Handbuch.md")))
        XCTAssertFalse(turn.answer.contains("Handbuch.md"))
        turn.uncitedFiles = []
        view.show([turn], provider: "Test", pending: nil)
        XCTAssertFalse(view.textView.string.contains("Handbuch.md"))
    }

    func testSpeakerLabelsRemainOppositeForMixedDirectionConversations() throws {
        for rtl in [true, false] {
            let view = makeTranscript()
            view.userInterfaceLayoutDirection = rtl ? .rightToLeft : .leftToRight
            let question = "ما الذي تغيّر في Terms.md؟"
            view.show([Turn(question: question, answer: "The price changed.")], provider: "Test", pending: nil)
            let text = view.textView.attributedString()
            func alignment(_ value: String) throws -> NSTextAlignment {
                let start = (text.string as NSString).range(of: value).location
                let index = try XCTUnwrap(start == NSNotFound ? nil : start)
                return try XCTUnwrap(
                    text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
                ).alignment
            }
            XCTAssertEqual(try alignment(assistantString("You")), rtl ? .left : .right)
            XCTAssertEqual(try alignment(question), rtl ? .left : .right)
            XCTAssertEqual(try alignment("Test"), rtl ? .right : .left)
        }
    }

    func testFocusedTranscriptRoutesReaderFindCommandsToNativeFindBar() throws {
        let view = makeTranscript()
        let panel = NSPanel(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        panel.contentView = view
        let find = NSMenuItem(title: "", action: #selector(ReaderWindow.findInDocument(_:)), keyEquivalent: "f")
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        XCTAssertFalse(view.validateMenuItem(find))
        view.showSharedContent("Inspect a prompt.")
        XCTAssertTrue(view.validateMenuItem(find))
        XCTAssertTrue(view.textView.tryToPerform(try XCTUnwrap(find.action), with: find))
        XCTAssertTrue(view.isFindBarVisible)
        find.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        XCTAssertFalse(view.validateMenuItem(find))
        find.tag = NSTextFinder.Action.setSearchString.rawValue
        XCTAssertFalse(view.validateMenuItem(find))
        view.textView.setSelectedRange(NSRange(location: 0, length: 7))
        XCTAssertTrue(view.validateMenuItem(find))
    }

    func testSharedContentIsExactAndInert() throws {
        let view = makeTranscript()
        let input = "  ## 🦊\r\n\n**Literal**\t`command`\n![image](https://example.org/a.png)\n\n"
        view.showSharedContent(input)
        let text = view.textView
        XCTAssertEqual(text.accessibilityLabel(), assistantString("Review Shared Content"))
        XCTAssertEqual(Array(text.string.utf8), Array(input.utf8))
        checkPassive(text)
        let font = try XCTUnwrap(text.attributedString().attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertFalse(font.isFixedPitch)
        let word = (input as NSString).range(of: "Literal")
        text.setSelectedRange(word)
        view.showSharedContent(input)
        XCTAssertEqual(text.selectedRange(), word)
    }

    func testReplyStylesOnlyExplicitTextAndPreservesCode() throws {
        let view = makeTranscript()
        let question = "What does **this** mean?"
        let answer =
            "**Start** with `region`.\n\n```swift\nprint(\"**literal**\")\n```  \n[Link](https://example.org)\n<img src='file:///tmp/x'>"
        view.show([Turn(question: question, answer: answer)], provider: "Claude Code", pending: nil)
        let text = view.textView
        XCTAssertEqual(text.accessibilityLabel(), assistantString("Conversation"))
        XCTAssertEqual(
            text.string,
            "\(assistantString("You"))\n\(question)\nClaude Code\nStart with region.\n\nprint(\"**literal**\")\n[Link](https://example.org)\n<img src='file:///tmp/x'>"
        )
        checkPassive(text)
        for word in ["region", "print"] {
            let location = (text.string as NSString).range(of: word).location
            let font = try XCTUnwrap(
                text.attributedString().attribute(.font, at: location, effectiveRange: nil) as? NSFont)
            XCTAssertTrue(font.isFixedPitch)
        }
    }

    func testCodexReplyStylesHeadingAndBulletsWithoutRewritingSourceOrFencedText() throws {
        let view = makeTranscript()
        let reply = "### Amber\n\n- Run a **search**.\n- Compare results.\n\n```md\n# Literal\n- Example\n```"
        view.show([Turn(question: "What is open?", answer: reply)], provider: "Codex", pending: nil)
        let text = view.textView.attributedString()
        XCTAssertTrue(text.string.hasSuffix("Amber\n\n• Run a search.\n• Compare results.\n\n# Literal\n- Example"))
        let start = (text.string as NSString).range(of: "Amber").location
        let font = try XCTUnwrap(text.attribute(.font, at: start, effectiveRange: nil) as? NSFont)
        let body = (text.string as NSString).range(of: "Run a search.").location
        let bodyFont = try XCTUnwrap(text.attribute(.font, at: body, effectiveRange: nil) as? NSFont)
        XCTAssertGreaterThan(font.pointSize, bodyFont.pointSize)
        view.showSharedContent(reply)
        XCTAssertEqual(view.textView.string, reply)
    }

    func testReplySizeIsStableFromPreviewToFormattedAnswerAndPlainFollowUp() throws {
        let view = makeTranscript()
        func font(_ fragment: String) throws -> NSFont {
            let text = view.textView.attributedString()
            let range = try XCTUnwrap(text.string.range(of: fragment))
            let index = NSRange(range, in: text.string).location
            return try XCTUnwrap(text.attribute(.font, at: index, effectiveRange: nil) as? NSFont)
        }
        let first = Turn(question: "What changed?", answer: "**Heading** and `timeout`")
        view.show([], provider: "Test", pending: first.question)
        view.preview(first.answer)
        let size = try font("Heading").pointSize
        XCTAssertGreaterThan(size, NSFont.systemFontSize)
        XCTAssertEqual(try font("What changed?").pointSize, size)
        view.show([first, Turn(question: "Why?", answer: "Answer")], provider: "Test", pending: nil)
        XCTAssertEqual(try font("Heading").pointSize, size)
        XCTAssertEqual(try font("Answer").pointSize, size)
        XCTAssertTrue(try font("timeout").isFixedPitch)
        XCTAssertGreaterThanOrEqual(try font("timeout").pointSize, NSFont.systemFontSize)
    }

    func testPreviousVersionIsInertWhileNewAnswersKeepTheirOwnCitationIndices() throws {
        let view = makeTranscript()
        func cited(_ answer: String) -> Turn {
            let citation = AssistantEvidence(
                number: 1, quote: "Source only", sourceRange: NSRange(location: 0, length: 11),
                markerRange: (answer as NSString).range(of: "[1]"))
            return Turn(question: "What changed?", answer: answer, evidence: [citation])
        }
        let old = cited("🪴 Earlier wording [1]. Literal [1] and [web](https://example.org).")
        var oldReview = Turn(question: "Hidden instruction", answer: "Review complete\n[question] Private detail")
        oldReview.analysis = true
        let previous = [old, oldReview]
        view.show([old], provider: "Test", pending: nil)
        view.show([], provider: "Test", pending: nil, previous: previous)
        let text = view.textView
        checkPassive(text)
        XCTAssertTrue(text.string.hasPrefix(timelineString("earlier")))
        XCTAssertTrue(text.string.contains("🪴 Earlier wording"))
        XCTAssertTrue(text.string.contains("Literal [1]"))
        XCTAssertFalse(text.string.contains("wording [1]"))
        XCTAssertTrue(text.string.contains("Review complete"))
        XCTAssertFalse(text.string.contains("Hidden instruction"))
        XCTAssertFalse(text.string.contains("Private detail"))
        XCTAssertFalse(text.string.contains("Source only"))

        let current = cited("New wording [1]")
        view.show([], provider: "Test", pending: current.question, previous: previous)
        view.preview("Working")
        view.show([current], provider: "Test", pending: nil, previous: previous)
        XCTAssertFalse(text.string.contains("Working"))
        XCTAssertTrue(text.string.contains(summaryString("after")))
        let latest = try XCTUnwrap(text.string.range(of: "[1]", options: .backwards))
        let location = NSRange(latest, in: text.string).location
        let link = try XCTUnwrap(text.attributedString().attribute(.link, at: location, effectiveRange: nil))
        var clicks = [Int]()
        view.onCitation = { index, _ in clicks.append(index) }
        text.clicked(onLink: link, at: location)
        XCTAssertEqual(clicks, [0])
        view.show([current], provider: "Test", pending: nil)
        XCTAssertFalse(text.string.contains("Earlier wording"))
        XCTAssertFalse(text.string.contains(timelineString("earlier")))
    }

    func testCitationsPreserveMarkdownOffsetsAndActivateEarlierTurns() throws {
        let view = makeTranscript()
        let raw = "### 🧭 Amber\n\n- **Rollback** [1]\n- Check `service` [2]. Plain [1] and [web](https://example.org)."
        let first = Turn(
            question: "What changed? [1]", answer: raw,
            evidence: ["Rollback after five minutes", "Compare results"].enumerated().map { index, quote in
                AssistantEvidence(
                    number: index + 1, quote: quote, sourceRange: NSRange(location: 0, length: quote.utf16.count),
                    markerRange: (raw as NSString).range(of: "[\(index + 1)]"))
            })
        let second = Turn(
            question: "Why?", answer: "Risk [1]",
            evidence: [
                AssistantEvidence(
                    number: 1, quote: "Risk", sourceRange: NSRange(location: 10, length: 4),
                    markerRange: NSRange(location: 5, length: 3))
            ])
        var clicks = [String]()
        view.onCitation = { turn, marker in clicks.append("\(turn).\(marker)") }
        view.show([first], provider: "Codex", pending: second.question)
        view.show([first, second], provider: "Codex", pending: nil)
        let text = view.textView
        let formatted = text.attributedString()
        XCTAssertTrue(formatted.string.contains("🧭 Amber\n\n• Rollback [1]\n• Check service [2]."))
        var links = [(Any, NSRange)]()
        formatted.enumerateAttribute(.link, in: NSRange(location: 0, length: formatted.length)) { link, range, _ in
            guard let link else { return }
            if (formatted.string as NSString).substring(with: range) != assistantString("View sources") {
                links.append((link, range))
            }
        }
        XCTAssertEqual(links.count, 3)
        guard links.count == 3 else { return }
        let source = try XCTUnwrap(
            formatted.attribute(.toolTip, at: links[0].1.location, effectiveRange: nil) as? String)
        XCTAssertTrue(source.contains("Rollback after five minutes"))
        for index in [2, 0, 1] {
            let (token, range) = links[index]
            XCTAssertEqual(range.length, 3)
            XCTAssertFalse(token is URL)
            text.clicked(onLink: token, at: range.location + 1)
        }
        XCTAssertEqual(clicks, ["1.1", "0.1", "0.2"])
        XCTAssertTrue(view.textView(text, clickedOnLink: URL(fileURLWithPath: "/invalid"), at: links[0].1.location))
        XCTAssertTrue(view.textView(text, clickedOnLink: "https://example.org", at: links[0].1.location))
        XCTAssertTrue(view.textView(text, clickedOnLink: links[0].0, at: links[2].1.location))
        view.show([first], provider: "Claude Code", pending: nil)
        text.clicked(onLink: links[0].0, at: links[0].1.location)
        view.showSharedContent(raw)
        checkPassive(text)
        text.clicked(onLink: links[0].0, at: links[0].1.location)
        XCTAssertEqual(clicks, ["1.1", "0.1", "0.2"])
    }

    func testBubbleLayoutKeepsLinksWhenResizedOrScrolled() throws {
        let view = makeTranscript()
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { withExtendedLifetime(window) {} }
        let marker = AssistantEvidence(
            number: 1, quote: "Sample", sourceRange: NSRange(location: 0, length: 6),
            markerRange: NSRange(location: 7, length: 3))
        let turn = Turn(
            question: "Question?", answer: "Sample [1]\n" + String(repeating: "A long answer.\n", count: 50),
            evidence: [marker])
        view.show([turn], provider: "Codex", pending: nil)
        let text = view.textView
        let formatted = text.attributedString()
        let location = (formatted.string as NSString).range(of: "[1]").location
        let token = try XCTUnwrap(formatted.attribute(.link, at: location, effectiveRange: nil))
        var clicks = 0
        view.onCitation = { _, _ in clicks += 1 }
        for width in [340.0, 480.0] {
            window.setContentSize(NSSize(width: width, height: 220))
            for top in [0.0, 360.0, 0.0] {
                text.scroll(NSPoint(x: 0, y: top))
                view.layoutSubtreeIfNeeded()
                text.textLayoutManager?.textViewportLayoutController.layoutViewport()
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
            }
            text.clicked(onLink: token, at: location)
        }
        XCTAssertEqual(clicks, 2)
    }

    func testSourcePreviewKeepsQuotesLiteralAndPreservesStreamingFollowUp() async throws {
        let view = makeTranscript()
        let window = NSWindow(contentRect: view.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.orderOut(nil) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Refunds.md")
        let quote = "Retour sous **14 jours**. [Formulaire](https://example.org)"
        try quote.write(to: url, atomically: true, encoding: .utf8)
        let project = try XCTUnwrap(AssistantProject([url]))
        let answer = "Customers have **14 days** to return the item. [1]"
        let item = AssistantEvidence(
            number: 1, quote: quote, sourceRange: (project.source as NSString).range(of: quote),
            markerRange: (answer as NSString).range(of: "[1]"))
        let turn = Turn(question: "How long do customers have?", answer: answer, evidence: [item])
        let text = view.textView
        var opened = [Int]()
        view.onCitation = { _, number in opened.append(number) }
        func click(_ label: String) throws {
            let at = (text.string as NSString).range(of: label).location
            guard at != NSNotFound else { return XCTFail("Missing " + label) }
            let link = try XCTUnwrap(text.attributedString().attribute(.link, at: at, effectiveRange: nil))
            text.clicked(onLink: link, at: at)
        }
        view.show([turn], provider: "Codex", pending: nil, project: project)
        XCTAssertFalse(text.string.contains(quote))
        try click(assistantString("View sources"))
        XCTAssertTrue(text.string.contains(quote))
        XCTAssertNil(
            text.attributedString().attribute(
                .link, at: (text.string as NSString).range(of: "https").location, effectiveRange: nil))
        XCTAssertTrue(opened.isEmpty)
        try await captureExploreWindow(window, named: "answer-sources")
        try click("Refunds.md")
        XCTAssertEqual(opened, [1])
        view.show([turn], provider: "Codex", pending: "Are there exceptions?", project: project)
        view.preview("Partial")
        try click(assistantString("Hide sources"))
        view.preview("Complete")
        XCTAssertTrue(text.string.hasSuffix("Complete"))
        XCTAssertFalse(text.string.contains("Partial"))
        XCTAssertFalse(text.string.contains(quote))
        view.show([], provider: "Claude Code", pending: nil)
        XCTAssertTrue(text.string.isEmpty)
    }

    func testInvalidRangesCannotTurnOrdinaryTextIntoActions() {
        let view = makeTranscript()
        let turn = Turn(
            question: "[1]", answer: "Look [2]",
            evidence: [
                NSRange(location: 5, length: 3), NSRange(location: NSNotFound, length: 3),
                NSRange(location: -1, length: 3),
            ].map {
                AssistantEvidence(
                    number: 1, quote: "Look", sourceRange: NSRange(location: 0, length: 4), markerRange: $0)
            })
        view.show([turn], provider: "Codex", pending: nil)
        checkPassive(view.textView)
    }

    func testPendingDeliveryCancellationAndSwitchingKeepIndependentContent() {
        let view = makeTranscript()
        let first = Turn(question: "Question 1", answer: "Answer 1")
        let second = Turn(question: "Question 2", answer: "Answer 2")
        view.show([first], provider: "Claude Code", pending: second.question)
        let text = view.textView
        XCTAssertTrue(text.string.contains(second.question + "\nClaude Code"))
        let word = (text.string as NSString).range(of: first.answer)
        text.setSelectedRange(word)
        view.show([first, second], provider: "Claude Code", pending: nil)
        XCTAssertEqual(text.selectedRange(), word)
        XCTAssertEqual(text.string.components(separatedBy: second.question).count, 2)
        XCTAssertTrue(text.string.hasSuffix(second.answer))
        view.show([first, second], provider: "Claude Code", pending: "Cancelled")
        view.show([first, second], provider: "Claude Code", pending: nil)
        XCTAssertFalse(text.string.contains("Cancelled"))
        view.showSharedContent("Confidential prompt")
        view.show([second], provider: "Codex", pending: nil)
        XCTAssertFalse(text.string.contains("Confidential"))
        XCTAssertFalse(text.string.contains("Claude Code"))
        XCTAssertTrue(text.string.contains("Codex"))
        view.show([], provider: "Codex", pending: nil)
        XCTAssertTrue(text.string.isEmpty)
    }

    func testStopAndAnalysisKeepExpandedSourcesAndSelectionInEarlierReplies() throws {
        let view = makeTranscript()
        let text = view.textView
        let quote = "Exclure les jours fériés."
        let answer = "Skip holidays. [1]"
        let evidence = AssistantEvidence(
            number: 1, quote: quote, sourceRange: NSRange(location: 0, length: quote.utf16.count),
            markerRange: (answer as NSString).range(of: "[1]"))
        let first = Turn(question: "What counts?", answer: answer, evidence: [evidence])
        view.show([first], provider: "Test", pending: "What about Sundays?")
        view.preview("An incomplete reply")
        let source = (text.string as NSString).range(of: assistantString("View sources"))
        XCTAssertNotEqual(source.location, NSNotFound)
        guard source.location != NSNotFound else { return }
        let disclosure = try XCTUnwrap(
            text.attributedString().attribute(.link, at: source.location, effectiveRange: nil))
        text.clicked(onLink: disclosure, at: source.location)
        let selected = try XCTUnwrap(text.string.range(of: quote))
        let range = NSRange(selected, in: text.string)
        text.setSelectedRange(range)
        view.show([first], provider: "Test", pending: nil)
        XCTAssertTrue(text.string.contains(quote))
        XCTAssertEqual(text.selectedRange(), range)
        XCTAssertFalse(text.string.contains("Sundays"))
        XCTAssertFalse(text.string.contains("incomplete"))

        var summary = Turn(question: "Analyze", answer: "The returns policy needs clarification.")
        summary.analysis = true
        view.show([first], provider: "Test", pending: "")
        XCTAssertTrue(view.progress.superview === text)
        XCTAssertFalse(view.progress.isHidden)
        view.preview("A provisional summary")
        XCTAssertFalse(view.progress.isHidden)
        view.show([first, summary], provider: "Test", pending: nil)
        XCTAssertTrue(text.string.contains(quote))
        XCTAssertEqual(text.selectedRange(), range)
        XCTAssertFalse(text.string.contains("provisional"))
        XCTAssertTrue(text.string.hasSuffix(summary.answer))
    }

    func testReplyProgressSurvivesStreamingAndClearsOnAnswerOrCancellation() throws {
        let view = makeTranscript()
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { withExtendedLifetime(window) {} }
        let turn = Turn(question: "Quand faut-il partir ?", answer: "Am Sonntag.")
        let text = view.textView
        view.show([], provider: "Test", pending: turn.question)
        view.layoutSubtreeIfNeeded()
        let spinner = view.progress
        XCTAssertTrue(spinner.superview === text)
        XCTAssertEqual(spinner.accessibilityLabel(), assistantString("Waiting for a reply…"))
        XCTAssertEqual(view.accessibilityChildren()?.filter { $0 as AnyObject === spinner }.count, 1)
        XCTAssertEqual(spinner.frame.size, spinner.intrinsicContentSize)
        XCTAssertTrue(view.documentVisibleRect.contains(spinner.frame))
        let question = (text.string as NSString).range(of: turn.question)
        let rect = window.convertFromScreen(text.firstRect(forCharacterRange: question, actualRange: nil))
        XCTAssertGreaterThan(spinner.frame.minY, text.convert(rect, from: nil).maxY)
        view.preview("Vorläufig")
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(spinner.isHidden)
        XCTAssertEqual(spinner.controlSize, .regular)
        XCTAssertTrue(spinner.superview === text)
        XCTAssertEqual(spinner.frame.size, spinner.intrinsicContentSize)
        XCTAssertTrue(view.documentVisibleRect.contains(spinner.frame))
        view.preview("")
        XCTAssertTrue(spinner.superview === text)
        XCTAssertFalse(spinner.isHidden)
        view.show([], provider: "Test", pending: nil)
        XCTAssertTrue(text.string.isEmpty)
        XCTAssertTrue(spinner.isHidden)
        view.preview("Late reply")
        XCTAssertTrue(text.string.isEmpty)
        view.show([], provider: "Test", pending: turn.question)
        view.show([turn], provider: "Test", pending: nil)
        XCTAssertTrue(spinner.isHidden)
        XCTAssertEqual(text.string, "\(assistantString("You"))\n\(turn.question)\nTest\n\(turn.answer)")
        checkPassive(text)
    }

    func testRepeatedPartialTextPreservesSelectionAndRevisedReplyReplacesIt() throws {
        let view = makeTranscript()
        view.show([], provider: "Test", pending: "Which port?")
        let text = view.textView
        view.preview("The port is **Ålesund**.")
        let name = try XCTUnwrap(text.string.range(of: "Ålesund"))
        let selection = NSRange(name, in: text.string)
        text.setSelectedRange(selection)
        view.preview("The port is **Ålesund**.")
        XCTAssertEqual(text.selectedRange(), selection)
        view.preview("The port is **Bergen**.")
        XCTAssertTrue(text.string.hasSuffix("The port is Bergen."))
        XCTAssertFalse(text.string.contains("Ålesund"))
        view.show([], provider: "Test", pending: nil)
        XCTAssertTrue(text.string.isEmpty)
    }

    func testStreamingReplacesOnlyTheChangedTailAndKeepsAnEarlierSelection() throws {
        let view = makeTranscript()
        view.show([], provider: "Test", pending: "Which port?")
        let text = view.textView
        let storage = try XCTUnwrap(text.textStorage)
        let opening = "## Ports\n\nThe port is **Ålesund**.\n\n- First 🧭\n"
        view.preview(opening)
        let selection = (text.string as NSString).range(of: "Ålesund")
        text.setSelectedRange(selection)
        var edits = [NSRange]()
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil
        ) { notification in
            guard let edited = notification.object as? NSTextStorage else { return }
            let range = edited.editedRange
            MainActor.assumeIsolated { edits.append(range) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        for next in [
            "- Second", "- Second **ba", "- Second **bar**", "- Second **bar**\n- 👩",
            "- Second **bar**\n- 👩‍💻 x",
        ] {
            edits.removeAll()
            view.preview(opening + next)
            XCTAssertEqual(text.selectedRange(), selection, next)
            XCTAssertFalse(edits.isEmpty, next)
            let first = (text.string as NSString).range(of: "First").location
            XCTAssertTrue(edits.allSatisfy { $0.location > first }, next)
            let fresh = makeTranscript()
            fresh.show([], provider: "Test", pending: "Which port?")
            fresh.preview(opening + next)
            XCTAssertEqual(text.attributedString(), fresh.textView.attributedString(), next)
        }
        view.preview("")
        XCTAssertFalse(text.string.contains("Ålesund"))
        XCTAssertTrue(text.string.contains("Which port?\nTest"))
        XCTAssertTrue(view.progress.superview === text)
    }

    func testReceivingAnAnswerPreservesAReadersPositionInHistory() {
        let view = makeTranscript()
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { withExtendedLifetime(window) {} }
        let history = [Turn(question: "Earlier", answer: String(repeating: "Earlier context\n", count: 60))]
        let new = Turn(question: "Question", answer: "Answer")
        view.show(history, provider: "Codex", pending: new.question)
        view.layoutSubtreeIfNeeded()
        view.textView.scrollToBeginningOfDocument(nil)
        view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(view.textView.bounds.height, view.documentVisibleRect.height)
        view.show(history + [new], provider: "Codex", pending: nil)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.documentVisibleRect.minY, 0, accuracy: 1)
    }

    func testLongAnswerStartsWithNewestQuestionAndOpeningLines() throws {
        let view = makeTranscript()
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { withExtendedLifetime(window) {} }
        let history = [Turn(question: "Earlier", answer: String(repeating: "Earlier context\n", count: 45))]
        let new = Turn(
            question: "Next question",
            answer: "Opening line\n" + String(repeating: "More details.\n", count: 80) + "Last line")
        func position(_ key: String) throws -> CGFloat {
            view.layoutSubtreeIfNeeded()
            let layout = try XCTUnwrap(view.textView.textLayoutManager)
            let content = try XCTUnwrap(layout.textContentManager)
            layout.textViewportLayoutController.layoutViewport()
            let index = (view.textView.string as NSString).range(of: key).location
            let location = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: index))
            let rect = try XCTUnwrap(layout.textLayoutFragment(for: location)).layoutFragmentFrame
            return view.textView.textContainerOrigin.y + rect.midY
        }
        view.show(history, provider: "Codex", pending: new.question)
        let pending = try position(new.question)
        XCTAssertGreaterThan(pending, view.documentVisibleRect.minY)
        XCTAssertLessThan(pending, view.documentVisibleRect.maxY)
        view.show(history + [new], provider: "Codex", pending: nil)
        let question = try position(new.question)
        let opening = try position("Opening line")
        XCTAssertGreaterThan(question, view.documentVisibleRect.minY)
        XCTAssertLessThan(opening, view.documentVisibleRect.maxY)
        XCTAssertGreaterThan(opening, question)
        XCTAssertLessThan(try position("More details."), view.documentVisibleRect.maxY)
        let long = Turn(
            question: String(repeating: "Long question\n", count: 120),
            answer: "Next answer\n" + String(repeating: "Reply\n", count: 30))
        view.show(history + [new], provider: "Codex", pending: long.question)
        view.layoutSubtreeIfNeeded()
        view.show(history + [new, long], provider: "Codex", pending: nil)
        let next = try position("Next answer")
        XCTAssertGreaterThan(next, view.documentVisibleRect.minY)
        XCTAssertLessThan(next, view.documentVisibleRect.maxY)
        view.showSharedContent("Plain text")
        XCTAssertEqual(view.documentVisibleRect.minY, 0, accuracy: 1)
    }
}
