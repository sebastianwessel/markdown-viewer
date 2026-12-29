import AppKit
import XCTest

@testable import ReaderApp

final class AssistantPreviewTests: XCTestCase {
    func testProposalPreviewToleratesIncompleteFieldsAndEscapedDelimiters() {
        let first = #"{"file":1,"before":"a","after":"a\"}]b","reason":"Clarify 🧭"}"#
        let prefix = #"{"summary":"Two files","changes":["# + first
        for partial in [",", ",{", #",{"file":2,"before":"incomplete"#, ",{}]}"] {
            let preview = AssistantPreview.edits(prefix + partial, names: ["One.md", "Two.md"])
            XCTAssertEqual(preview, "Two files\n\n**One.md** · Clarify 🧭\n− a\n＋ a\"}]b")
        }
        let second = #"{"file":2,"before":"c","after":"d","reason":"A second edit"}"#
        let both = AssistantPreview.edits(prefix + "," + second, names: ["One.md", "Two.md"])
        XCTAssertTrue(both.contains("**Two.md** · A second edit"))
        XCTAssertEqual(AssistantPreview.edits(#"{"changes":[{}],"summary":"Writing"}"#, names: []), "Writing")
        XCTAssertEqual(AssistantPreview.edits(#"{"summary":"Two files","changes":"#, names: []), "Two files")
        XCTAssertTrue(AssistantPreview.edits("diagnostic { }", names: []).isEmpty)
        XCTAssertTrue(AssistantPreview.edits(#"{"changes":["# + first, names: []).isEmpty)
    }

    func testPartialProseNeverLinksAnUnverifiedPassage() {
        let prefix = "[risk] Risk [[cite:old]]\n- [question] Unit?"
        for suffix in [
            " [[exc", " [[excerpt:A quote]]", " [", " [[ci", " [[cite:abc\nnext", " [[cite:abc]]", "\n[ques",
        ] {
            XCTAssertEqual(AssistantPreview.prose(prefix + suffix, analysis: true), "• Risk\n• Unit?")
        }
        XCTAssertEqual(
            AssistantPreview.prose("**Original** [link](file.md)", analysis: false), "**Original** [link](file.md)")
    }

    @MainActor
    func testScopedSuggestionOpensTheReplyAndStreamsOnlyReadOnlyEdits() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("pilot.md")
        let linked = root.appendingPathComponent("settings.md")
        let source = "Read [settings](settings.md)\nSet timeout to 30."
        try Data(source.utf8).write(to: file)
        try Data("Related private setting".utf8).write(to: linked)
        let chat = try XCTUnwrap(ReviewAssistant(document: file, markdown: source, diff: nil, selection: nil))
        let window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 720, height: 520), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer {
            chat.close()
            window.close()
        }
        chat.services.defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        chat.services.availability = { .available }
        #if !APP_STORE
            chat.services.discover = { [] }
        #endif
        let panel = chat.panel
        chat.services.inference.analysis = { [weak panel] prompt, _ in
            let panel = try XCTUnwrap(panel)
            XCTAssertTrue(panel.progress.superview === panel.transcript.textView)
            XCTAssertFalse(panel.progress.isHiddenOrHasHiddenAncestor)
            try await captureExploreWindow(panel, named: "analysis-waiting")
            XCTAssertFalse(prompt.contains("Related private setting"))
            return "Pilot\n[fact] Detail\n[question] Which unit? [[cite:Set timeout to 30.]]"
        }
        chat.present(in: window)
        func wait(_ done: () -> Bool) async throws {
            for _ in 0..<300 {
                if done() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("No UI update")
        }
        try await wait { panel.ready && !panel.related.isHidden }
        let include = try XCTUnwrap(panel.related.arrangedSubviews.first as? NSButton)
        XCTAssertNil(chat.project)
        let analyze = try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton)
        analyze.performClick(nil)
        try await wait { panel.ready && chat.analysis.total == 2 }
        XCTAssertEqual(chat.analysis.findings.items.first?.kind, .question)
        XCTAssertEqual(include.title, String(format: localized("replyWith", table: "AssistantRelated"), "settings.md"))
        include.performClick(nil)
        try await wait { chat.project != nil }
        XCTAssertEqual(chat.project?.files.map(\.url), [file, linked])
        XCTAssertEqual(panel.replyTitle.stringValue, "Which unit?")
        XCTAssertFalse(panel.replyBanner.isHidden)
        let partial =
            #"{"summary":"Two edits","changes":[{"file":1,"before":"30","after":"30 seconds","reason":"Add unit"},"#
        chat.services.localProposal = { prompt in
            XCTAssertTrue(prompt.contains("Related private setting"))
            XCTAssertTrue(prompt.contains("Which unit?"))
            AssistantStream.onPartial?(partial)
            try await Task.sleep(for: .seconds(30))
            return ""
        }
        panel.question.string = "Seconds."
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
        panel.submit.performClick(nil)
        try await wait { panel.transcript.textView.string.contains("30 seconds") }
        XCTAssertFalse(panel.transcript.textView.string.contains("changes"))
        XCTAssertTrue(panel.progress.superview === panel.transcript.textView)
        XCTAssertFalse(panel.progress.isHiddenOrHasHiddenAncestor)
        try await captureExploreWindow(panel, named: "proposal-streaming")
        XCTAssertFalse(chat.analysis.isAnalysis)
        XCTAssertEqual(chat.analysis.total, 0)
        panel.submit.performClick(nil)
        XCTAssertTrue(panel.ready)
        XCTAssertTrue(panel.progress.isHidden)
        XCTAssertEqual(panel.question.string, "Seconds.")
        XCTAssertFalse(panel.transcript.textView.string.contains("30 seconds"))
        XCTAssertEqual(try Data(contentsOf: file), Data(source.utf8))
    }
}
