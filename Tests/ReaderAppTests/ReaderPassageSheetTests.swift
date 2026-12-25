import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class ReaderPassageSheetTests: XCTestCase {
    private func host() -> NSWindow {
        _ = NSApplication.shared
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 540), styleMask: [.titled],
            backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.makeKeyAndOrderFront(nil)
        return host
    }

    private func views(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { views(in: $0) }
    }

    private func key(_ key: String, in panel: NSWindow, command: Bool = false) throws -> Bool {
        let event = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: command ? [.command] : [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: key == "\r" ? 36 : 53))
        return panel.performKeyEquivalent(with: event)
    }

    func testQuestionIsEditableButOnlyExplicitCopyCanUseTheClipboard() async throws {
        let host = host()
        defer { host.close() }
        let source = String(repeating: "Leave route 7 before the final pickup.\n", count: 30)
        let item = AssistantEvidence(
            number: 1, quote: source, sourceRange: NSRange(0..<source.utf16.count), markerRange: NSRange())
        var requests: [String] = []
        ReaderPassageSheet.copyQuestion("When is the last pickup?", about: item, name: "Night shift.md", in: host) {
            requests.append($0)
            return requests.count > 1
        }
        let panel = try XCTUnwrap(host.attachedSheet)
        let root = try XCTUnwrap(panel.contentView)
        panel.setContentSize(panel.contentMinSize)
        root.layoutSubtreeIfNeeded()
        let controls = views(in: root)
        let input = try XCTUnwrap(controls.compactMap { $0 as? ReviewDraftTextView }.first)
        let button = try XCTUnwrap(
            controls.compactMap { $0 as? NSButton }.first { $0.title == assistantString("Copy Question") })
        let original = try XCTUnwrap(controls.compactMap { $0 as? NSTextView }.first { !$0.isEditable })
        XCTAssertEqual(original.string, source)
        XCTAssertEqual(input.string, "When is the last pickup?")
        XCTAssertTrue(input.isEditable)
        XCTAssertTrue(root.bounds.contains(button.convert(button.bounds, to: root)))
        XCTAssertGreaterThan(original.frame.height, try XCTUnwrap(original.enclosingScrollView).contentSize.height)
        XCTAssertFalse(try key("\r", in: panel))
        input.string = " \n"
        input.didChangeText()
        XCTAssertFalse(button.isEnabled)
        XCTAssertFalse(try key("\r", in: panel, command: true))
        XCTAssertTrue(requests.isEmpty)
        let question = "Which time zone applies?\nPlease confirm."
        input.string = question
        input.didChangeText()
        XCTAssertTrue(button.isEnabled)
        button.performClick(nil)
        XCTAssertTrue(host.attachedSheet === panel)
        XCTAssertEqual(input.string, question)
        XCTAssertEqual(requests, [question])
        XCTAssertTrue(
            controls.compactMap { $0 as? NSTextField }.contains {
                !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == assistantString("Could not copy the text.")
            })
        try await captureExploreWindow(panel, named: "question-copy-retry")
        XCTAssertTrue(try key("\r", in: panel, command: true))
        XCTAssertEqual(requests, [question, question])
        XCTAssertFalse(requests.joined().contains("route 7"))
    }

    func testQuoteUsesAReadOnlySheetThatEscapeDismisses() async throws {
        let host = host()
        defer { host.close() }
        let source = "Only the regional coordinator can approve the change."
        XCTAssertTrue(ReaderPassageSheet.showQuote(source, title: "Changes.md", in: host))
        XCTAssertFalse(ReaderPassageSheet.showQuote("Other", title: "Other", in: host))
        let panel = try XCTUnwrap(host.attachedSheet)
        let content = views(in: try XCTUnwrap(panel.contentView))
        let field = try XCTUnwrap(content.compactMap { $0 as? NSTextView }.first)
        XCTAssertTrue(field.isSelectable)
        XCTAssertFalse(field.isEditable)
        XCTAssertEqual(field.string, source)
        try await captureExploreWindow(panel, named: "quoted-passage")
        XCTAssertTrue(try key("\u{1b}", in: panel))
    }

    func testEveryExcerptUsesItsOriginalLineAndShortestDistinctName() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func passage(_ folder: String, _ text: String, _ quote: String) throws -> AssistantPassage {
            let directory = root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("README.md")
            let bytes = Data(text.utf8)
            try bytes.write(to: url)
            return AssistantPassage(url: url, bytes: bytes, range: (text as NSString).range(of: quote))
        }
        let dispatch = "# 📦\r\n\r\nCollect before noon.\r\n\r\nWait until Monday."
        let excerpts = [
            try passage("Delivery", dispatch, "Collect before noon."),
            try passage("Returns", "# 受付\nCollect after noon.", "Collect after noon."),
            try passage("Delivery", dispatch, "Wait until Monday."),
        ]
        let project = try XCTUnwrap(AssistantProject(passages: excerpts))
        let reply = "Compare [[cite:Collect before noon.]] [[cite:Collect after noon.]] [[cite:Wait until Monday.]]"
        let items = AssistantEvidence.parse(reply, in: project.source, project: project).evidence
        XCTAssertEqual(items.count, 3)
        func view() -> NSScrollView? {
            ReaderPassageSheet.comparisonView(items, in: project.source, scope: .project, project: project)
        }
        let scroll = try XCTUnwrap(view())
        let text = try XCTUnwrap(scroll.documentView as? NSTextView)
        XCTAssertTrue(scroll.hasVerticalScroller)
        XCTAssertTrue(text.isSelectable)
        XCTAssertFalse(text.isEditable)
        XCTAssertEqual(text.accessibilityLabel(), assistantString("Compare passages"))
        XCTAssertFalse(text.string.contains(root.lastPathComponent))
        for (index, line) in [3, 2, 5].enumerated() {
            let file = index == 1 ? "Returns/README.md" : "Delivery/README.md"
            XCTAssertTrue(text.string.contains(file + " · " + proposalReviewString("line", line)))
            XCTAssertTrue(text.string.contains(try XCTUnwrap(items.dropFirst(index).first).quote))
        }
        let host = host()
        defer { host.close() }
        ReaderPassageSheet.compare(items, in: project.source, scope: .project, project: project, window: host)
        let panel = try XCTUnwrap(host.attachedSheet)
        try await captureExploreWindow(panel, named: "compare-quoted-passages")
        XCTAssertTrue(try key("\u{1b}", in: panel))
        try Data("Revised".utf8).write(to: excerpts[1].url)
        XCTAssertNil(view())
    }

    func testSameDocumentAndSameLineKeepCitationNumbersButSelectionDoesNotClaimFileLines() throws {
        _ = NSApplication.shared
        let source = "# Review\nApprove every return. Reject damaged items.\nSend the receipt."
        let reply = "Check [[cite:Approve every return.]] [[cite:Reject damaged items.]] [[cite:Send the receipt.]]"
        let items = AssistantEvidence.parse(reply, in: source).evidence
        XCTAssertEqual(items.count, 3)
        func view(_ scope: ReviewAssistant.Scope, text: String) -> NSTextView? {
            ReaderPassageSheet.comparisonView(items, in: text, scope: scope, project: nil)?.documentView as? NSTextView
        }
        let document = try XCTUnwrap(view(.document, text: source))
        for (index, line) in [2, 2, 3].enumerated() {
            let label = String(format: overviewString("source"), index + 1)
            XCTAssertTrue(
                document.string.contains(
                    label + " · " + assistantString("Document") + " · " + proposalReviewString("line", line)))
        }
        let selection = try XCTUnwrap(view(.selection, text: source))
        XCTAssertFalse(selection.string.contains(proposalReviewString("line", 2)))
        XCTAssertNil(view(.document, text: source.replacingOccurrences(of: "receipt", with: "invoice")))
    }
}
