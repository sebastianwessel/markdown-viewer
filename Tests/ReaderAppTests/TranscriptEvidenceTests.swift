import AppKit
import SwiftUI
import XCTest

@testable import ReaderApp

@MainActor
final class TranscriptEvidenceTests: XCTestCase {
    private typealias Turn = AssistantConversation.Turn
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private func cited(_ question: String, _ prefix: String = "") -> Turn {
        let reply = prefix + "Check the timeout [1]."
        let evidence = AssistantEvidence(
            number: 1, quote: "30", sourceRange: NSRange(0..<2),
            markerRange: (reply as NSString).range(of: "[1]"))
        return Turn(question: question, answer: reply, evidence: [evidence])
    }

    private func pages(_ action: EvidenceAction? = nil, open: @escaping (EvidencePages) -> Bool = { _ in true })
        -> EvidencePages
    {
        func passage(_ name: String, _ quote: String) -> RelatedPassage {
            RelatedPassage(
                url: URL(fileURLWithPath: "/sample/" + name), bytes: Data(quote.utf8),
                range: NSRange(0..<quote.utf16.count),
                quote: quote, heading: nil, metadata: "", reason: .possible, score: 0)
        }
        let source = passage("rollout.md", "Set the request timeout to 30.")
        let definition = passage("schema.md", "The request timeout is measured in seconds.")
        let fix = KnowledgeFix(
            source: source, evidence: definition, replacement: "Set the request timeout to 30 seconds.")
        return EvidencePages(
            source: source, related: [definition], fix: action == nil ? nil : fix, widget: true, embedded: true,
            fixAction: action, presentCanvas: open, onOpen: { _ in })
    }

    func testOneCardFollowsLastCitedAnswerThroughStreamingScopeAndStaleChanges() throws {
        _ = NSApplication.shared
        let view = AssistantTranscript(frame: CGRect(x: 0, y: 0, width: 380, height: 440))
        let text = view.textView
        let first = cited("First?")
        let next = cited("Second?")
        view.setEvidence(pages())
        view.show([], provider: "Test", pending: first.question)
        view.preview("Unverified [1]")
        // A pending reply reserves space for progress, never for unverified sources.
        XCTAssertTrue(view.progress.superview === text)
        XCTAssertFalse(text.subviews.contains { $0.identifier?.rawValue == "ExploreEvidenceWidget" })
        XCTAssertFalse(text.string.contains(assistantString("View sources")))
        view.show([first], provider: "Test", pending: next.question)
        XCTAssertFalse(text.string.contains(suggestionString("heading")))
        view.preview("Initial")
        let disclosure = (text.string as NSString).range(of: assistantString("View sources"))
        let link = try XCTUnwrap(text.attributedString().attribute(.link, at: disclosure.location, effectiveRange: nil))
        text.clicked(onLink: link, at: disclosure.location)
        view.setEvidence(pages(EvidenceAction(title: "Edit", symbol: "pencil", perform: {})))
        XCTAssertTrue(text.string.contains(suggestionString("heading")))
        XCTAssertTrue(text.string.contains(suggestionString("before") + "\nSet the request timeout to 30."))
        XCTAssertTrue(text.string.contains(suggestionString("after") + "\nSet the request timeout to 30 seconds."))
        view.preview("Revised")
        XCTAssertTrue(text.string.hasSuffix("Revised"))
        XCTAssertFalse(text.string.contains("Initial"))
        XCTAssertTrue(text.string.contains("30 seconds.\n\u{fffc}\n"))
        view.show([first, next], provider: "Test", pending: nil)
        XCTAssertEqual(text.string.filter { $0 == "\u{fffc}" }.count, 1)
        XCTAssertTrue(text.string.hasSuffix("30 seconds.\n\u{fffc}"))
        view.show([first, next, Turn(question: "More?", answer: "Uncited")], provider: "Test", pending: nil)
        XCTAssertTrue(text.string.hasSuffix("Uncited"))
        XCTAssertEqual(text.string.filter { $0 == "\u{fffc}" }.count, 1)
        view.show([first, next], provider: "Test", pending: nil, stale: true)
        XCTAssertFalse(text.string.contains("30 seconds."))
        XCTAssertFalse(text.string.contains("\u{fffc}"))
        view.showSharedContent("Exact preview")
        XCTAssertEqual(text.string, "Exact preview")
        view.show([], provider: "Other", pending: nil)
        XCTAssertTrue(text.string.isEmpty)
    }

    func testLateSuggestionClearsComposerWithoutManualScrollingOrLosingHistory() throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session.")
        _ = NSApplication.shared
        let panel = AssistantPanel(document: URL(fileURLWithPath: "/sample.md"))
        defer { panel.close() }
        panel.welcome.isHidden = true
        panel.setContentSize(NSSize(width: 440, height: 660))
        panel.orderBack(nil)
        let root = try XCTUnwrap(panel.contentView)
        let view = panel.transcript
        let text = view.textView
        let composer = try XCTUnwrap(root.subviews.first { panel.question.isDescendant(of: $0) })
        func settle() {
            root.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
        }
        settle()
        let history = Turn(question: "What changed?", answer: String(repeating: "Earlier context.\n", count: 60))
        let reply = cited("How would you make the unit explicit?", "Use seconds. ")
        view.setEvidence(pages())
        view.show([history], provider: "Test", pending: reply.question)
        settle()
        view.show([history, reply], provider: "Test", pending: nil)
        settle()
        // The local check finishes after the answer and extends the final attachment.
        let suggestion = pages(EvidenceAction(title: "Edit passage", symbol: "pencil", perform: {}))
        view.setEvidence(suggestion)
        settle()
        let card = try XCTUnwrap(text.subviews.first { $0.identifier?.rawValue == "ExploreEvidenceWidget" })
        XCTAssertFalse(card.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(card.visibleRect.contains(card.bounds))
        XCTAssertGreaterThanOrEqual(card.convert(card.bounds, to: root).minY, composer.frame.maxY)
        text.scrollToBeginningOfDocument(nil)
        settle()
        view.setEvidence(pages())
        view.setEvidence(suggestion)
        settle()
        XCTAssertEqual(view.documentVisibleRect.minY, 0, accuracy: 1)
    }

    func testMountedCardScrollsWithTextAndInvokesCanvasAndAction() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session.")
        _ = NSApplication.shared
        let view = AssistantTranscript(frame: CGRect(x: 0, y: 0, width: 380, height: 440))
        let window = NSPanel(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        window.orderBack(nil)
        var opened = 0
        var edits = 0
        let action = EvidenceAction(title: "Edit passage", symbol: "pencil") { edits += 1 }
        view.setEvidence(
            pages(action) { _ in
                opened += 1
                return true
            })
        let turn = cited("Missing unit?", String(repeating: "Context.\n", count: 60))
        view.show([turn], provider: "Test", pending: nil)
        let text = view.textView
        let card = try XCTUnwrap(descendants(text).first { $0.identifier?.rawValue == "ExploreEvidenceWidget" })
        for width in [310.0, 480.0] {
            window.setContentSize(NSSize(width: width, height: 360))
            text.scrollToEndOfDocument(nil)
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            for _ in 0..<100 {
                if !card.isHiddenOrHasHiddenAncestor && card.visibleRect.contains(card.bounds),
                    descendants(card).contains(where: { $0.identifier?.rawValue == "EvidenceReviewFix" })
                {
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertFalse(card.isHiddenOrHasHiddenAncestor)
            XCTAssertFalse(card.visibleRect.isEmpty)
            XCTAssertTrue(view.accessibilityChildren()?.contains { $0 as AnyObject === card } == true)
            XCTAssertLessThanOrEqual(card.frame.maxX, text.bounds.width)
            XCTAssertGreaterThan(card.bounds.width, width - 65)
            try sendEvidenceClick(
                at: card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil), in: window)
            let button = try XCTUnwrap(
                descendants(card).first { $0.identifier?.rawValue == "EvidenceReviewFix" } as? NSButton)
            try sendEvidenceClick(
                at: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil), in: window)
            view.contentView.scroll(to: .zero)
            view.reflectScrolledClipView(view.contentView)
            view.layoutSubtreeIfNeeded()
            XCTAssertFalse(
                card.frame.intersects(view.documentVisibleRect), "\(card.frame) in \(view.documentVisibleRect)")
        }
        XCTAssertEqual(opened, 2)
        XCTAssertEqual(edits, 2)
        view.setEvidence(nil)
        XCTAssertNil(card.superview)
    }

    func testDecliningCollapsesOnlyTheLocalSuggestionAndDoesNotAuthorizeAnEdit() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session.")
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("pilot.md")
        try Data("Set the request timeout to 30.".utf8).write(to: url)
        let reader = try ReaderWindow(root: root, document: url)
        defer { reader.close() }
        var card = pages(ReviewDestination.local.action({}))
        let fix = try XCTUnwrap(card.fix)
        let decision = SuggestionDecision(fix, destination: .local, owner: reader, current: { true })
        card.fixAction = decision.bind(current: { true })
        let panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 1080, height: 560),
            styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let canvas = NSHostingView(rootView: card.canvas(close: { XCTFail("Canvas closed") }, open: { _ in }))
        canvas.sizingOptions = []
        canvas.frame = CGRect(x: 0, y: 0, width: 720, height: 560)
        let view = AssistantTranscript(frame: CGRect(x: 720, y: 0, width: 360, height: 560))
        panel.contentView?.addSubview(canvas)
        panel.contentView?.addSubview(view)
        panel.orderBack(nil)
        func expectCanvasAction(_ visible: Bool, line: UInt = #line) async throws {
            for _ in 0..<100 {
                canvas.layoutSubtreeIfNeeded()
                let available = descendants(canvas).contains {
                    $0.identifier?.rawValue == "EvidenceReviewFix" && !$0.isHiddenOrHasHiddenAncestor
                }
                if available == visible { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("Canvas action should be visible: \(visible)", line: line)
        }
        view.setEvidence(card)
        view.show([cited("Which unit?")], provider: "Test", pending: nil)
        XCTAssertTrue(view.textView.string.contains(fix.replacement))
        try await expectCanvasAction(true)
        decision.toggleDeclined()
        try await expectCanvasAction(false)
        try await captureExploreWindow(panel, named: "canvas-declined")
        XCTAssertFalse(view.textView.string.contains(fix.replacement))
        XCTAssertTrue(view.textView.string.contains("Check the timeout"))
        XCTAssertTrue(view.textView.string.contains(assistantString("View sources")))
        decision.toggleDeclined()
        try await expectCanvasAction(true)
        XCTAssertTrue(view.textView.string.contains(fix.replacement))
        view.setEvidence(nil)
        decision.toggleDeclined()
        XCTAssertFalse(view.textView.string.contains("\u{fffc}"))
        XCTAssertNil(reader.writer)
    }
}
