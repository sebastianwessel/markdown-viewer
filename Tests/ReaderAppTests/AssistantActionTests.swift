import AppKit
import CoreGraphics
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantActionTests: XCTestCase {
    private let source = "# Release 🟢\r\n\r\n- [ ] Verify notes\r\n- [ ] Verify **Café**\r\n"

    private func reader(_ sessions: WritingSessions, content: String? = nil) throws -> ReaderWindow {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit sheets and popovers require a desktop session.")
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Checklist.md")
        try Data((content ?? source).utf8).write(to: url)
        let reader = try ReaderWindow(url: url)
        reader.writingSessions = sessions
        reader.onEditMarkdown = { _, _, _ in }
        let window = try XCTUnwrap(reader.window)
        window.setContentSize(NSSize(width: 1160, height: 700))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(reader.performShortcut(.ask("")))
        return reader
    }

    private func wait(for condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<250 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    private func review(_ response: String, source: String) -> AssistantConversation.Turn {
        let reply = AssistantEvidence.parse(response, in: source)
        return .init(question: "Review", answer: reply.answer, evidence: reply.evidence)
    }

    private func task(in reader: ReaderWindow) async throws -> AssistantOverview {
        let assistant = try XCTUnwrap(reader.activeAssistant)
        XCTAssertTrue(assistant.isDocked)
        try await wait { assistant.panel.ready }
        let model = assistant.analysis
        let reply =
            "[task] Notes [[cite:- [ ] Verify notes]]\n[task] Verify Café [[cite:- [ ] Verify **Café**]] => - [x] Verify **Café**"
        model.load(source: source, turn: review(reply, source: source))
        XCTAssertTrue(model.isAnalysis)
        XCTAssertFalse(model.stale)
        XCTAssertEqual(model.findings.items.prefix(2).map(\.kind), [.task, .task])
        XCTAssertEqual(
            model.findings.items.dropFirst().first?.evidence.first?.sourceRange,
            (source as NSString).range(of: "- [ ] Verify **Café**", options: .backwards))
        return model
    }

    private func views(_ root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(views)
    }

    private func confirm(_ model: AssistantOverview, in window: NSWindow, apply: Bool) async throws {
        model.perform(.propose, at: 1, revision: model.revision)
        try await wait { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        let contents = views(try XCTUnwrap(sheet.contentView))
        XCTAssertTrue(
            contents.compactMap { $0 as? NSTextView }.contains {
                !$0.isEditable && $0.isSelectable && $0.string.contains("\n- [ ] Verify **Café**\n")
                    && $0.string.hasSuffix("\n- [x] Verify **Café**")
            })
        if !apply { try await captureExploreWindow(sheet, named: "assistant-edit") }
        let title = assistantString(apply ? "Apply Edit" : "Cancel")
        let button = try XCTUnwrap(contents.compactMap { $0 as? NSButton }.first { $0.title == title })
        XCTAssertTrue(button.isEnabled)
        button.performClick(nil)
        try await wait { window.attachedSheet == nil }
    }

    func testReadTaskCancelThenApplyAndUndoTouchesOnlyTheChosenLineInTheDraft() async throws {
        let sessions = WritingSessions()
        let owner = try reader(sessions)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        let url = try XCTUnwrap(owner.documentURL)
        let model = try await task(in: owner)
        XCTAssertTrue(model.canEdit)
        try await confirm(model, in: window, apply: false)
        XCTAssertNil(owner.writer)
        XCTAssertFalse(sessions.isReserved(url))
        XCTAssertEqual(try Data(contentsOf: url), Data(source.utf8))
        try await confirm(model, in: window, apply: true)
        try await wait { owner.writer != nil && !sessions.isReserved(url) }
        let writer = try XCTUnwrap(owner.writer)
        XCTAssertTrue(writer === sessions.existing(for: url))
        XCTAssertTrue(writer.editor.window === window)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(writer.editor.string, "# Release 🟢\n\n- [ ] Verify notes\n- [x] Verify **Café**\n")
        XCTAssertEqual(try Data(contentsOf: url), Data(source.utf8))
        let undo = try XCTUnwrap(writer.editor.undoManager)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertFalse(writer.hasChanges)
        XCTAssertEqual(writer.editor.string, MarkdownDraft.normalized(source))
        XCTAssertEqual(try Data(contentsOf: url), Data(source.utf8))
    }

    private var composer: NSView? {
        for window in NSApp.windows where window.isVisible {
            if let root = window.contentView,
                let editor = views(root).first(where: { $0.identifier == CommentSheet.editorID })
            {
                return editor
            }
        }
        return nil
    }

    func testReadTaskCommentUsesTheSecondFormattedPassageAndCancelLeavesNoNote() async throws {
        let sessions = WritingSessions()
        let owner = try reader(sessions)
        defer { owner.close() }
        let url = try XCTUnwrap(owner.documentURL)
        let model = try await task(in: owner)
        XCTAssertTrue(model.canComment)
        model.perform(.comment, at: 1, revision: model.revision)
        try await wait { self.composer != nil }
        let ui = views(try XCTUnwrap(composer))
        let field = try XCTUnwrap(ui.compactMap { $0 as? NSTextView }.first)
        XCTAssertEqual(field.string, "Verify Café")
        let text = owner.reader.textView
        XCTAssertEqual(text.selectedRange(), (text.string as NSString).range(of: "Verify Café", options: .backwards))
        XCTAssertTrue(ui.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Verify Café" })
        field.insertText("Please verify the order.", replacementRange: field.selectedRange())
        XCTAssertTrue(try ReviewStore(document: url).load().isEmpty)
        let cancel = try XCTUnwrap(ui.compactMap { $0 as? NSButton }.first { $0.title == reviewString("Cancel") })
        cancel.performClick(nil)
        let host = try XCTUnwrap(owner.window)
        let parent = field.window?.sheetParent == nil ? host : try XCTUnwrap(field.window)
        try await wait { parent.attachedSheet != nil }
        let confirmation = views(try XCTUnwrap(parent.attachedSheet?.contentView))
        let discard = try XCTUnwrap(
            confirmation.compactMap { $0 as? NSButton }.first {
                $0.title == localized("Discard", table: "Composer")
            })
        discard.performClick(nil)
        try await wait { self.composer == nil }
        XCTAssertTrue(try ReviewStore(document: url).load().isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), Data(source.utf8))
    }

    func testMissingUnitDraftCanBeSavedAsAQuestionWithoutRetyping() async throws {
        let sessions = WritingSessions()
        let instruction = "Set the request timeout to 30."
        let owner = try reader(sessions, content: instruction)
        defer { owner.close() }
        let url = try XCTUnwrap(owner.documentURL)
        let assistant = try XCTUnwrap(owner.activeAssistant)
        try await wait { assistant.panel.ready }
        let overview = assistant.analysis
        let question = localized("unit.question", table: "AssistantClarity")
        overview.load(
            source: instruction, turn: review("[question] \(question) [[cite:\(instruction)]]", source: instruction))
        XCTAssertEqual(overview.findings.items.first?.text, question)
        overview.perform(.comment, at: 0, revision: overview.revision)
        try await wait { self.composer != nil }
        let controls = views(try XCTUnwrap(composer))
        XCTAssertTrue(controls.compactMap { $0 as? NSTextView }.contains { $0.string == question })
        XCTAssertTrue(try ReviewStore(document: url).load().isEmpty)
        let save = try XCTUnwrap(controls.compactMap { $0 as? NSButton }.first { $0.title == reviewString("Save") })
        XCTAssertTrue(save.isEnabled)
        save.performClick(nil)
        try await wait { self.composer == nil }
        let saved = try XCTUnwrap(try ReviewStore(document: url).load().first)
        XCTAssertEqual(saved.intent, .question)
        XCTAssertEqual(saved.comment, question)
        XCTAssertEqual(saved.anchor.quote, instruction)
        XCTAssertEqual(try Data(contentsOf: url), Data(instruction.utf8))
    }

    func testTimeoutEditUsesBothVerifiedReferencesAndUndoKeepsTheReviewSourceUnchanged() async throws {
        let instruction = "Set the request timeout to 30."
        let definition = "The request timeout is measured in seconds."
        let content = "# Rollout 🔎\r\n\r\n" + definition + "\r\n\r\n" + instruction + "\r\n"
        let sessions = WritingSessions()
        let owner = try reader(sessions, content: content)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        let url = try XCTUnwrap(owner.documentURL)
        let assistant = try XCTUnwrap(owner.activeAssistant)
        try await wait { assistant.panel.ready }
        let model = assistant.analysis
        let response =
            "[task] Add units [[cite:\(instruction)]] => Set the request timeout to 30 seconds.\n[fact] Units [[cite:\(definition)]]"
        model.load(source: content, turn: review(response, source: content))
        let issue = try XCTUnwrap(model.findings.items.first)
        XCTAssertEqual(model.findings.items.flatMap(\.evidence).map(\.quote), [instruction, definition])
        XCTAssertEqual(issue.replacement, "Set the request timeout to 30 seconds.")
        model.perform(.propose, at: 0, citation: 1, revision: model.revision)
        XCTAssertNil(window.attachedSheet)
        model.perform(.propose, at: 0, revision: model.revision)
        try await wait { window.attachedSheet != nil }
        let sheet = views(try XCTUnwrap(window.attachedSheet?.contentView))
        XCTAssertTrue(
            sheet.compactMap { $0 as? NSTextView }.contains {
                !$0.isEditable && $0.string.contains("\nSet the request timeout to 30.\n")
                    && $0.string.hasSuffix("\nSet the request timeout to 30 seconds.")
            })
        let apply = try XCTUnwrap(
            sheet.compactMap { $0 as? NSButton }.first { $0.title == assistantString("Apply Edit") })
        apply.performClick(nil)
        try await wait { owner.writer != nil && !sessions.isReserved(url) }
        let writer = try XCTUnwrap(owner.writer)
        let normalized = MarkdownDraft.normalized(content)
        XCTAssertEqual(writer.editor.string, normalized.replacing("to 30.", with: "to 30 seconds."))
        let undo = try XCTUnwrap(writer.editor.undoManager)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(writer.editor.string, normalized)
        XCTAssertFalse(writer.hasChanges)
        XCTAssertEqual(try Data(contentsOf: url), Data(content.utf8))
    }
}
