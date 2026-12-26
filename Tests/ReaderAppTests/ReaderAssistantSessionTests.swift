import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class ReaderAssistantSessionTests: XCTestCase {
    func testSelectionIsBoundToOneViewAndRangeEvenWithIdenticalText() throws {
        _ = NSApplication.shared
        let first = NSTextView()
        let other = NSTextView()
        let phrase = "🟠 30 ms"
        for text in [first, other] {
            text.string = phrase + " or " + phrase
            text.setSelectedRange((text.string as NSString).range(of: phrase))
        }
        let selection = try XCTUnwrap(ReaderAssistantCitations.Selection(first))
        XCTAssertEqual(selection.current(in: first), phrase)
        XCTAssertNil(selection.current(in: other))
        first.setSelectedRange((first.string as NSString).range(of: phrase, options: .backwards))
        XCTAssertNil(selection.current(in: first))
        first.setSelectedRange(NSRange())
        XCTAssertNil(ReaderAssistantCitations.Selection(first))
    }

    func testRetiredCallbacksCannotReadOrReopenAnotherDocumentOrDismissItsQuestion() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("pilot.md")
        let second = root.appendingPathComponent("production.md")
        let phrase = "Wait 30 seconds."
        try Data((phrase + "\n\nPilot only.").utf8).write(to: first)
        try Data((phrase + "\n\nProduction only.").utf8).write(to: second)
        let owner = try ReaderWindow(root: root, document: first)
        defer { owner.close() }
        owner.localReview.cancel()
        owner.localReview.ready = { false }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1200, height: 720))
        window.contentView?.layoutSubtreeIfNeeded()

        let toolbar = try XCTUnwrap(window.toolbar)
        let item = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == ReaderToolbar.assistantID })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        let original = try XCTUnwrap(owner.activeAssistant)
        XCTAssertTrue(original.isDocked)
        let source = try XCTUnwrap(original.currentSource?(.document))
        let evidence = AssistantEvidence.parse("[[cite:\(phrase)]]", in: source).evidence
        XCTAssertEqual(evidence.count, 1)
        XCTAssertTrue(original.prepareDraft("When does the pilot end?"))
        owner.navigate(to: second)
        XCTAssertNil(owner.activeAssistant)
        original.onRefreshDocument?()
        XCTAssertNil(owner.activeAssistant)
        XCTAssertNil(original.currentSource?(.document))
        XCTAssertNil(original.relatedRoot?())
        XCTAssertFalse(original.allowsProjectSuggestions())
        XCTAssertTrue(owner.performShortcut(.ask("Which deployment?")))
        let next = try XCTUnwrap(owner.activeAssistant)
        XCTAssertFalse(next === original)
        XCTAssertEqual(original.onEvidence?(.document, evidence, 0, true), false)
        original.onClose?()
        XCTAssertTrue(owner.activeAssistant === next)
        XCTAssertEqual(next.panel.question.string, "Which deployment?")
        XCTAssertTrue(window.toolbar === toolbar)
        owner.goBack(nil)
        XCTAssertEqual(owner.documentURL, first)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertEqual(owner.activeAssistant?.panel.question.string, "When does the pilot end?")
    }
}
