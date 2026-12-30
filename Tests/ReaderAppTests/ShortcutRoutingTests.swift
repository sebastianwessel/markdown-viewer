import AppIntents
import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ShortcutRoutingTests: XCTestCase {
    private func reader(width: CGFloat = 1160) throws -> ReaderWindow {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Release.md")
        try "# Release\n\nDeploy on Friday.".write(to: url, atomically: true, encoding: .utf8)
        let controller = try ReaderWindow(root: root, document: url)
        let host = try XCTUnwrap(controller.window)
        host.setContentSize(NSSize(width: width, height: 700))
        host.contentView?.layoutSubtreeIfNeeded()
        return controller
    }

    func testDraftCacheIsBoundedAndFollowsOnlyTheMatchingVersionAndRevision() throws {
        let reader = try reader()
        defer { reader.close() }
        let url = try XCTUnwrap(reader.documentURL)
        let version = try XCTUnwrap(WorkspaceFile.Version(url))
        var drafts = AssistantDrafts()
        let question = ReviewAssistant.QuestionDraft(
            text: "What happens on Friday?", scope: .document, destination: "onDevice", confirmScope: true)
        for index in 0..<8 {
            drafts.save(question, at: url, version: version, revisions: "pair-\(index)")
        }
        drafts.save(question, at: url, version: version, revisions: nil)
        XCTAssertNil(drafts.take(at: url, version: version, revisions: "pair-0"))
        let moved = url.deletingLastPathComponent().appendingPathComponent("Calendar.md")
        drafts.move(url, to: moved)
        XCTAssertNil(drafts.take(at: url, version: version, revisions: nil))
        XCTAssertEqual(drafts.take(at: moved, version: version, revisions: nil)?.destination, "onDevice")
        XCTAssertNil(drafts.take(at: moved, version: version, revisions: nil))
        XCTAssertNil(drafts.take(at: moved, version: nil, revisions: "pair-1"))
        XCTAssertNil(drafts.take(at: moved, version: version, revisions: "pair-1"))
        XCTAssertEqual(drafts.take(at: moved, version: version, revisions: "pair-2")?.confirmScope, true)
        drafts.move(moved, to: nil)
        XCTAssertNil(drafts.take(at: moved, version: version, revisions: "pair-3"))
    }

    func testAskTargetsOneReaderAndPreservesAnUnsentSelectionDraft() throws {
        let first = try reader()
        defer { first.close() }
        let second = try reader()
        defer { second.close() }
        let host = try XCTUnwrap(second.window)
        let view = second.reader.textView
        view.setSelectedRange((view.string as NSString).range(of: "Friday"))
        XCTAssertTrue(Application.routeShortcut(.ask("Which day?"), in: host))
        XCTAssertNil(first.activeAssistant)
        let chat = try XCTUnwrap(second.activeAssistant)
        XCTAssertTrue(chat.isDocked)
        XCTAssertEqual(chat.panel.source.titleOfSelectedItem, assistantString("Selection"))
        XCTAssertEqual(chat.panel.question.string, "Which day?")
        let split = try XCTUnwrap(host.contentViewController as? NSSplitViewController)
        let inspector = try XCTUnwrap(split.splitViewItems.last)
        let sidebar = try XCTUnwrap(inspector.viewController as? ContentsSidebar)
        XCTAssertTrue(sidebar.showsChat)
        XCTAssertEqual(inspector.minimumThickness, 400)
        inspector.isCollapsed = true
        XCTAssertTrue(Application.routeShortcut(.outline, in: host))
        XCTAssertFalse(inspector.isCollapsed)
        XCTAssertFalse(sidebar.showsChat)
        XCTAssertEqual(inspector.minimumThickness, 180)
        XCTAssertNil(chat.panel.question.window)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertFalse(Application.routeShortcut(.summarize, in: host))
        XCTAssertTrue(sidebar.showsChat)
        XCTAssertEqual(inspector.minimumThickness, 400)
        XCTAssertTrue(chat.panel.question.window === host)
        XCTAssertTrue(Application.routeShortcut(.ask(""), in: host))
        XCTAssertTrue(second.activeAssistant === chat)
        XCTAssertEqual(chat.panel.source.titleOfSelectedItem, assistantString("Selection"))
        XCTAssertEqual(chat.panel.question.string, "Which day?")
        XCTAssertTrue(chat.panel.question.isEditable)
    }

    func testEmptyChatFollowsBothChangedAndClearedSelections() throws {
        let controller = try reader()
        defer { controller.close() }
        let host = try XCTUnwrap(controller.window)
        let text = controller.reader.textView
        text.setSelectedRange((text.string as NSString).range(of: "Friday"))
        XCTAssertTrue(Application.routeShortcut(.ask(""), in: host))
        let panel = try XCTUnwrap(controller.activeAssistant?.panel)
        XCTAssertTrue(panel.transcript.textView.string.isEmpty)
        XCTAssertTrue(try XCTUnwrap(controller.activeAssistant?.sharedContent).hasSuffix("Friday"))
        text.setSelectedRange((text.string as NSString).range(of: "Deploy"))
        XCTAssertTrue(Application.routeShortcut(.ask(""), in: host))
        XCTAssertTrue(try XCTUnwrap(controller.activeAssistant?.sharedContent).hasSuffix("Deploy"))
        text.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertTrue(Application.routeShortcut(.summarize, in: host))
        XCTAssertEqual(panel.source.titleOfSelectedItem, assistantString("Document"))
        XCTAssertTrue(try XCTUnwrap(controller.activeAssistant?.sharedContent).hasSuffix("Deploy on Friday."))
    }

    func testNavigationRestoresOnlyTheUnsentQuestionInItsOriginalTab() throws {
        let reader = try reader()
        defer { reader.close() }
        let file = try XCTUnwrap(reader.documentURL)
        let other = file.deletingLastPathComponent().appendingPathComponent("Other.md")
        try Data("Another file".utf8).write(to: other)
        let text = reader.reader.textView
        text.setSelectedRange((text.string as NSString).range(of: "Friday"))
        XCTAssertTrue(reader.performShortcut(.ask("")))
        let first = try XCTUnwrap(reader.activeAssistant)
        let question = "Which day?\n    Give an example. 🦊 "
        first.panel.question.insertText(question, replacementRange: NSRange(location: 0, length: 0))
        reader.navigate(to: other)
        XCTAssertNil(reader.activeAssistant)
        XCTAssertTrue(reader.performShortcut(.ask("Other question")))
        let sibling = try ReaderWindow(url: file)
        defer { sibling.close() }
        XCTAssertTrue(sibling.performShortcut(.ask("")))
        XCTAssertEqual(sibling.activeAssistant?.panel.question.string, "")
        reader.goBack(nil)
        XCTAssertFalse(reader.performShortcut(.summarize))
        let restored = try XCTUnwrap(reader.activeAssistant)
        XCTAssertFalse(restored === first)
        // Back restored a matching revision and the reader's selection. Rebuild
        // the scope from that selection, without broadening to the whole file.
        XCTAssertEqual((text.string as NSString).substring(with: text.selectedRange()), "Friday")
        XCTAssertEqual(restored.panel.source.titleOfSelectedItem, assistantString("Selection"))
        XCTAssertTrue(restored.sharedContent.hasSuffix("Friday"))
        XCTAssertFalse(restored.sharedContent.contains("Deploy on Friday."))
        XCTAssertEqual(restored.panel.question.string, question)
        XCTAssertEqual(restored.panel.question.undoManager?.canUndo, false)
        XCTAssertEqual(
            restored.panel.status.stringValue, assistantString("Question restored. Check the context before sending."))
        XCTAssertTrue(restored.panel.transcript.textView.string.isEmpty)
        restored.close()
        XCTAssertTrue(reader.performShortcut(.ask("")))
        XCTAssertEqual(reader.activeAssistant?.panel.question.string, "")
        reader.goForward(nil)
        XCTAssertTrue(reader.performShortcut(.ask("")))
        XCTAssertEqual(reader.activeAssistant?.panel.question.string, "Other question")
    }

    func testCompactChatForgetsRemovedOrReplacedFiles() throws {
        let reader = try reader(width: 640)
        defer { reader.close() }
        let file = try XCTUnwrap(reader.documentURL)
        let other = file.deletingLastPathComponent().appendingPathComponent("Other.md")
        try Data("Another file".utf8).write(to: other)
        for replace in [false, true] {
            XCTAssertTrue(reader.performShortcut(.ask("Private question")))
            reader.navigate(to: other)
            if replace {
                try Data("Unrelated replacement".utf8).write(to: file, options: .atomic)
            } else {
                reader.forgetChatDraft(for: file)
            }
            reader.goBack(nil)
            XCTAssertTrue(reader.performShortcut(.ask("")))
            XCTAssertEqual(reader.activeAssistant?.panel.question.string, "")
        }
    }

    func testEditSaveReadRestoresTheQuestionAgainstTheSavedMarkdown() async throws {
        let reader = try reader()
        defer { reader.close() }
        let file = try XCTUnwrap(reader.documentURL)
        let sessions = WritingSessions()
        sessions.onSave = { [weak reader] in reader?.markdownSaved(at: $0) }
        XCTAssertTrue(reader.performShortcut(.ask("Which day?")))
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), owner: reader)
        writer.editor.insertText("Monday", replacementRange: (writer.editor.string as NSString).range(of: "Friday"))
        XCTAssertTrue(reader.performShortcut(.ask("")))
        XCTAssertEqual(reader.activeAssistant?.panel.question.string, "")
        XCTAssertEqual(reader.activeAssistant?.panel.source.titleOfSelectedItem, assistantString("Draft"))
        let saved = await withCheckedContinuation { result in
            writer.write(to: file) { result.resume(returning: $0) }
        }
        XCTAssertTrue(saved)
        reader.editMarkdown(nil)
        XCTAssertNil(reader.activeAssistant)
        XCTAssertTrue(reader.performShortcut(.ask("")))
        let panel = try XCTUnwrap(reader.activeAssistant?.panel)
        XCTAssertEqual(panel.question.string, "Which day?")
        XCTAssertTrue(panel.transcript.textView.string.isEmpty)
        XCTAssertTrue(try XCTUnwrap(reader.activeAssistant?.sharedContent).contains("Monday"))
        XCTAssertFalse(try XCTUnwrap(reader.activeAssistant?.sharedContent).contains("Friday"))
    }

    #if !APP_STORE
        func testSavedSharingPermissionNeverSendsShortcutDraft() async throws {
            let controller = try reader()
            defer { controller.close() }
            let host = try XCTUnwrap(controller.window)
            let previous = ReaderShortcutRouter.handle
            defer { ReaderShortcutRouter.handle = previous }
            ReaderShortcutRouter.handle = { Application.routeShortcut($0, in: host) }
            _ = try await AskAboutDocumentIntent().perform()
            let chat = try XCTUnwrap(controller.activeAssistant)
            let panel = chat.panel
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            chat.services.defaults = defaults
            AssistantPermission(provider: .codex, defaults: defaults).mode = .always
            chat.services.availability = { .unsupported }
            chat.services.discover = {
                [AssistantInstallation(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))]
            }
            chat.services.answer = { _, _ in
                XCTFail("Shortcuts must never send a draft")
                return ""
            }
            for _ in 0..<200 where !panel.ready { try await Task.sleep(for: .milliseconds(10)) }
            chat.rescan()
            for _ in 0..<200 where !panel.ready { try await Task.sleep(for: .milliseconds(10)) }
            panel.providers.selectItem(withTitle: "Codex")
            XCTAssertTrue(
                NSApp.sendAction(
                    try XCTUnwrap(panel.providers.action), to: panel.providers.target, from: panel.providers))
            XCTAssertEqual(panel.providers.titleOfSelectedItem, "Codex")
            let ask = AskAboutDocumentIntent()
            ask.question = "  When is release day?  "
            _ = try await ask.perform()
            await Task.yield()
            XCTAssertTrue(panel.submit.isEnabled)
            XCTAssertTrue(panel.question.isEditable)
            XCTAssertTrue(panel.transcript.textView.string.isEmpty)
            XCTAssertEqual(panel.question.string, "When is release day?")
        }
    #endif

    func testFloatingChatUsesParentAndSummaryStaysADraft() throws {
        let controller = try reader(width: 640)
        defer { controller.close() }
        let host = try XCTUnwrap(controller.window)
        XCTAssertTrue(Application.routeShortcut(.ask(""), in: host))
        let chat = try XCTUnwrap(controller.activeAssistant)
        XCTAssertFalse(chat.isDocked)
        XCTAssertTrue(chat.panel.parent === host)
        XCTAssertTrue(chat.panel.question.string.isEmpty)
        XCTAssertTrue(Application.routeShortcut(.summarize, in: chat.panel))
        XCTAssertEqual(
            chat.panel.question.string,
            assistantString("Summarize the main points, decisions and open questions."))
        XCTAssertTrue(chat.panel.question.isEditable)
        XCTAssertTrue(Application.routeShortcut(.outline, in: chat.panel))
        XCTAssertFalse(chat.panel.isVisible)
        XCTAssertTrue(Application.routeShortcut(.ask(""), in: host))
        XCTAssertTrue(controller.activeAssistant === chat)
        XCTAssertTrue(chat.panel.parent === host)
        XCTAssertFalse(chat.panel.question.string.isEmpty)
    }

    func testNoDocumentOrUnrelatedWindowCannotTargetAnotherReader() throws {
        let controller = try reader()
        defer { controller.close() }
        let empty = try ReaderWindow(root: controller.root)
        defer { empty.close() }
        let unrelated = NSPanel()
        let host = try XCTUnwrap(controller.window)
        host.addChildWindow(unrelated, ordered: .above)
        defer { host.removeChildWindow(unrelated) }
        for action in [ReaderShortcutAction.outline, .ask("Hello"), .summarize] {
            XCTAssertFalse(Application.routeShortcut(action, in: nil))
            XCTAssertFalse(Application.routeShortcut(action, in: unrelated))
            XCTAssertFalse(Application.routeShortcut(action, in: empty.window))
        }
        XCTAssertNil(controller.activeAssistant)
        XCTAssertNil(empty.activeAssistant)
    }

    func testShortcutsLeaveCommentsAndItsInspectorAlone() throws {
        let controller = try reader()
        defer { controller.close() }
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let inspector = try XCTUnwrap(split.splitViewItems.last)
        controller.showWorkspace(.comments)
        XCTAssertEqual(controller.workspaceDestination, .comments)
        XCTAssertTrue(inspector.isCollapsed)
        for action in [ReaderShortcutAction.outline, .ask("Hello"), .summarize] {
            XCTAssertFalse(Application.routeShortcut(action, in: controller.window))
        }
        XCTAssertTrue(inspector.isCollapsed)
        XCTAssertNil(controller.activeAssistant)
        controller.showWorkspace(.work)
        XCTAssertTrue(Application.routeShortcut(.outline, in: controller.window))
        XCTAssertFalse(inspector.isCollapsed)
    }

    func testReaderWithOpenSheetRejectsShortcuts() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a logged-in macOS desktop.")
        let controller = try reader()
        defer { controller.close() }
        let host = try XCTUnwrap(controller.window)
        let dialog = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 240),
            styleMask: [.titled], backing: .buffered, defer: false)
        host.makeKeyAndOrderFront(nil)
        host.beginSheet(dialog, completionHandler: nil)
        defer { host.endSheet(dialog) }
        for _ in 0..<200 where host.attachedSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(host.attachedSheet === dialog)
        XCTAssertFalse(Application.routeShortcut(.ask("Hello"), in: dialog))
        XCTAssertFalse(Application.routeShortcut(.summarize, in: host))
        XCTAssertNil(controller.activeAssistant)
    }
}
