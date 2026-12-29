import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantLocalReviewTests: XCTestCase {
    private let source = "# Gateway\nSet the request timeout to 30."
    private let answer = "A gateway configuration.\n[question] Which unit? [[cite:Set the request timeout to 30.]]"

    private func fixture() throws -> (URL, UserDefaults) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appendingPathComponent("Gateway.md")
        try Data(source.utf8).write(to: file)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: folder)
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        return (file, defaults)
    }

    private func wait(file: StaticString = #filePath, line: UInt = #line, _ ready: () -> Bool) async throws {
        for _ in 0..<300 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("No update", file: file, line: line)
    }

    private func reader(for file: URL, defaults: UserDefaults, root: URL? = nil) throws -> ReaderWindow {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a window session.")
        _ = NSApplication.shared
        let reader = try ReaderWindow(root: root, document: file)
        reader.assistantServices.defaults = defaults
        reader.assistantServices.availability = { .available }
        #if !APP_STORE
            reader.assistantServices.discover = { [] }
        #endif
        reader.assistantServices.inference.analysis = { _, _ in
            XCTFail("Unexpected local analysis")
            return ""
        }
        let window = try XCTUnwrap(reader.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1120, height: 720))
        return reader
    }

    func testReviewScopeIsNotARiskAndLinkedPageIsCheckedOnlyOnRequest() async throws {
        let (file, defaults) = try fixture()
        let root = file.deletingLastPathComponent()
        let rule = root.appendingPathComponent("Vorgaben.md")
        let detail = "La salle ouvre à midi."
        let document = "# Salle\n[Horaires](Vorgaben.md)\nQuel jour ?"
        try Data(document.utf8).write(to: file)
        try Data(detail.utf8).write(to: rule)
        let reader = try reader(for: file, defaults: defaults, root: root)
        defer { reader.close() }
        var prompts = [String]()
        reader.assistantServices.inference.analysis = { prompt, _ in
            prompts.append(prompt)
            return """
                Opening hours.
                [scope] A separate document was not supplied. [[cite:[Horaires](Vorgaben.md)]] => Remove the link
                [question] Which day? [[cite:Quel jour ?]]
                """
        }
        let window = try XCTUnwrap(reader.window)
        window.makeKeyAndOrderFront(nil)
        reader.openAssistant(automatic: true)
        let chat = try XCTUnwrap(reader.activeAssistant)
        try await wait { chat.panel.ready }
        chat.summarizeDocument()
        try await wait { chat.panel.ready && !chat.analysis.loading && reader.reviewContent != nil }
        XCTAssertEqual(chat.analysis.findings.items.map(\.kind), [.question])
        XCTAssertEqual(chat.analysis.aiRemaining, 1)
        try await wait { chat.analysis.linkedPages == ["Vorgaben.md"] }
        XCTAssertEqual(prompts.count, 1)
        XCTAssertFalse(try XCTUnwrap(prompts.first).contains(detail))
        try await captureExploreWindow(window, named: "linked-review")
        try XCTUnwrap(chat.analysis.onCheckLink)("Vorgaben.md")
        try await wait { chat.panel.ready && prompts.count == 2 && !chat.analysis.loading }
        XCTAssertEqual(chat.project?.files.map(\.url), [file, rule])
        XCTAssertTrue(try XCTUnwrap(prompts.last).contains(detail))
        XCTAssertTrue(chat.analysis.linkedPages.isEmpty)
        XCTAssertNotNil(reader.reviewContent)

        reader.showWorkspace(.comments)
        XCTAssertEqual(reader.workspaceDestination, .comments)
        try Data("La salle ouvre à dix heures.".utf8).write(to: rule)
        reader.showWorkspace(.work)
        XCTAssertTrue(chat.analysis.stale)
        XCTAssertEqual(prompts.count, 2)
    }

    func testVisibleReviewDetectsAtomicReplacementWithoutRegenerating() async throws {
        let (file, defaults) = try fixture()
        let reader = try reader(for: file, defaults: defaults)
        defer { reader.close() }
        var sends = 0
        reader.assistantServices.localAnswer = { [answer] _ in
            sends += 1
            return answer
        }
        let window = try XCTUnwrap(reader.window)
        window.makeKeyAndOrderFront(nil)
        reader.showDocumentSummary()
        let chat = try XCTUnwrap(reader.activeAssistant)
        try await wait { chat.panel.ready && !chat.analysis.loading && reader.reviewContent != nil }
        XCTAssertTrue(chat.prepareDraft("Keep my question"))
        try Data(source.utf8).write(to: file.appendingPathExtension("copy"))
        try Data("Revised by another editor".utf8).write(to: file, options: .atomic)
        try await wait { chat.analysis.stale }
        XCTAssertFalse(chat.panel.submit.isEnabled)
        XCTAssertEqual(chat.panel.question.string, "Keep my question")
        XCTAssertEqual(sends, 1)
    }

    func testSameSizeExternalEditWithOriginalTimestampInvalidatesFoldedAnalysis() async throws {
        let (file, defaults) = try fixture()
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        let reader = try reader(for: file, defaults: defaults)
        defer { reader.close() }
        var sends = 0
        reader.assistantServices.localAnswer = { [answer] _ in
            sends += 1
            return answer
        }
        let window = try XCTUnwrap(reader.window)
        window.makeKeyAndOrderFront(nil)
        reader.showDocumentSummary()
        let chat = try XCTUnwrap(reader.activeAssistant)
        try await wait { chat.panel.ready && !chat.analysis.loading && reader.reviewContent != nil }
        chat.panel.reviewDisclosure.performClick(nil)
        XCTAssertNil(reader.reviewContent)
        XCTAssertTrue(chat.prepareDraft("Should this apply to weekends?"))

        let before = try XCTUnwrap(WorkspaceFile.Version(file))
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data(source.replacingOccurrences(of: "30", with: "45").utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        XCTAssertEqual(WorkspaceFile.Version(file), before)
        reader.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        XCTAssertTrue(chat.analysis.stale)
        XCTAssertFalse(chat.panel.submit.isEnabled)
        XCTAssertEqual(chat.panel.question.string, "Should this apply to weekends?")
        XCTAssertEqual(sends, 1)
    }

    func testWorkThroughFindingsWithCommentDraftBackSaveAndRecheck() async throws {
        let (file, defaults) = try fixture()
        _ = NSApplication.shared
        let app = Application()
        defer { withExtendedLifetime(app) {} }
        let result = try XCTUnwrap(app.open(file))
        defer { result.close() }
        let host = try XCTUnwrap(result.window)
        host.setContentSize(NSSize(width: 1320, height: 830))
        result.assistantServices.defaults = defaults
        result.assistantServices.availability = { .available }
        #if !APP_STORE
            result.assistantServices.discover = { [] }
        #endif
        var checks = 0
        let wording = "Set the gateway request timeout to 30."
        result.assistantServices.localAnswer = { prompt in
            checks += 1
            if checks == 1 {
                return """
                    Gateway configuration.
                    [question] Which timeout? [[cite:Set the request timeout to 30.]]
                    [risk] A duration needs a unit. [[cite:Gateway]] [[cite:Set the request timeout to 30.]]
                    [fact] Gateway. [[cite:Gateway]]
                    """
            }
            XCTAssertTrue(prompt.contains(wording))
            XCTAssertFalse(prompt.contains("Which timeout?"))
            return "Gateway identified.\n[question] Which unit? [[cite:\(wording)]]"
        }
        result.assistantServices.localProposal = { _ in
            """
            {"summary":"Specify the gateway.","changes":[{"file":1,"before":"Set the request timeout to 30.",
            "after":"\(wording)","reason":"Name the gateway."}]}
            """
        }
        result.fileBar.summary.performClick(nil)
        let chat = try XCTUnwrap(result.activeAssistant)
        try await wait { result.reviewContent != nil && chat.panel.ready && !chat.analysis.loading }
        let report = try XCTUnwrap(result.reviewContent)
        XCTAssertTrue(chat.panel.reviewDisclosure.title.contains(file.lastPathComponent))
        let original = try XCTUnwrap(result.findingsSource)
        defer { original.close() }
        let model = chat.analysis
        let question = try XCTUnwrap(model.findings.items.firstIndex { $0.kind == .question })
        let risk = try XCTUnwrap(model.findings.items.firstIndex { $0.kind == .risk })
        model.go(to: risk)
        XCTAssertEqual(model.findings.items[risk].evidence.count, 2)
        try await captureExploreWindow(host, named: "comment-sources")
        XCTAssertEqual(model.aiRemaining, 2)
        model.perform(.comment, at: risk, revision: model.revision)
        XCTAssertTrue(original.review?.isComposing == true)
        original.review?.dismissComposer()
        try await wait { original.review?.isComposing == false }
        original.goBack(nil)
        XCTAssertTrue(host.tabGroup?.selectedWindow === host)
        XCTAssertTrue(result.reviewContent === report)
        XCTAssertEqual(model.aiRemaining, 2)
        XCTAssertEqual(model.nextOpen, question)

        let store = ReviewStore(document: file)
        defer { _ = try? store.update { $0.removeAll() } }
        XCTAssertTrue(try store.load().isEmpty)
        model.perform(.comment, at: risk, citation: 1, revision: model.revision)
        func saveCommentButton(_ view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.target is CommentSheet,
                button.action == NSSelectorFromString("saveComment")
            {
                return button
            }
            return view.subviews.lazy.compactMap { saveCommentButton($0) }.first
        }
        let windows = NSApp.windows.filter { $0.isVisible }
        let save = try XCTUnwrap(windows.compactMap(\.contentView).compactMap { saveCommentButton($0) }.first)
        save.performClick(nil)
        try await wait { original.review?.isComposing == false }
        original.goBack(nil)
        XCTAssertEqual(try store.load().count, 1)
        XCTAssertEqual(model.aiRemaining, 1)
        XCTAssertEqual(model.selection, question)
        XCTAssertEqual(model.status[risk], .commented)
        XCTAssertEqual(model.justCommented, risk)
        let savedNote = try XCTUnwrap(model.comments[risk]?.note)
        XCTAssertEqual(try store.load(), [savedNote])
        XCTAssertEqual(model.comments[risk]?.passage, model.findings.items[risk].evidence[1])
        XCTAssertEqual(result.review?.notes, [savedNote])
        try await captureExploreWindow(host, named: "comment-saved")
        model.go(to: risk)
        XCTAssertNil(model.justCommented)
        try await captureExploreWindow(host, named: "comment-decision")
        model.editComment(at: risk, revision: model.revision)
        try await wait { result.review?.isComposing == true }
        XCTAssertTrue(result.reviewContent === report)
        let editorSave = try XCTUnwrap(
            NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
                .compactMap { saveCommentButton($0) }.first)
        func textEditor(_ view: NSView) -> NSTextView? {
            if let editor = view as? NSTextView, editor.isEditable, editor.string == savedNote.comment { return editor }
            return view.subviews.lazy.compactMap { textEditor($0) }.first
        }
        let editor = try XCTUnwrap(editorSave.window?.contentView.flatMap(textEditor))
        let revised = "Check the duration with the operations team."
        editor.insertText(revised, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        editorSave.performClick(nil)
        try await wait { result.review?.isComposing == false && model.comments[risk]?.note.comment == revised }
        XCTAssertEqual(try store.load().map(\.id), [savedNote.id])
        XCTAssertEqual(model.aiRemaining, 1)
        XCTAssertTrue(host.tabGroup?.selectedWindow === host)
        try await captureExploreWindow(host, named: "comment-edited")
        model.mark(risk, nil, revision: model.revision)
        XCTAssertEqual(model.comments[risk]?.note.comment, revised)
        XCTAssertEqual(model.aiRemaining, 2)
        model.go(to: question)
        result.showWorkspace(.comments)
        XCTAssertEqual(result.workspaceDestination, .comments)
        result.goBack(nil)
        XCTAssertTrue(result.reviewContent === report)
        XCTAssertEqual(model.selection, question)
        try await captureExploreWindow(host, named: "findings-before")
        let frame = host.frame
        host.setContentSize(NSSize(width: 780, height: 680))
        host.contentView?.layoutSubtreeIfNeeded()
        try await captureExploreWindow(host, named: "findings-narrow")
        XCTAssertTrue(result.reviewContent === report)
        XCTAssertTrue(result.activeAssistant === chat)
        XCTAssertEqual(model.selection, question)
        XCTAssertEqual(model.aiRemaining, 2)
        host.setFrame(frame, display: true)
        XCTAssertTrue(result.reviewContent === report)
        XCTAssertEqual(model.selection, question)
        let revision = model.revision
        model.perform(.suggest, at: question, revision: revision)
        try await wait { model.revision != revision && chat.panel.ready }
        XCTAssertEqual(model.aiRemaining, 2)
        let shifted = try XCTUnwrap(model.findings.items.firstIndex { $0.kind == .risk })
        XCTAssertEqual(model.comments[shifted]?.note.id, savedNote.id)
        let edit = try XCTUnwrap(model.findings.items.firstIndex { $0.isProposal })
        XCTAssertTrue(model.canOpenDraft(at: edit))
        model.openDraft(at: edit, revision: model.revision)
        XCTAssertNil(chat.proposalReview)
        try await wait { original.writer?.hasChanges == true }
        let writer = try XCTUnwrap(original.writer)
        XCTAssertEqual(host.tabGroup?.windows.count, 2)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), source)
        XCTAssertTrue(writer.editor.string.contains(wording))
        XCTAssertEqual(model.status[edit], .draftOpened)
        XCTAssertEqual(model.aiRemaining, 1)
        XCTAssertEqual(model.findings.items[model.selection].kind, .risk)
        original.goBack(nil)
        XCTAssertTrue(host.tabGroup?.selectedWindow === host)
        XCTAssertTrue(result.reviewContent === report)
        XCTAssertTrue(result.activeAssistant === chat)
        XCTAssertTrue(original.writer === writer)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(checks, 1)
        try await captureExploreWindow(host, named: "findings-return")
        original.window?.makeKeyAndOrderFront(nil)
        result.writingSessions?.onSave = { [weak result, weak original] url in
            result?.markdownSaved(at: url)
            original?.markdownSaved(at: url)
        }
        var saved: Bool?
        writer.save(asCopy: false) { saved = $0 }
        try await wait { saved != nil && model.stale }
        XCTAssertEqual(saved, true)
        XCTAssertTrue(original.findingsDestination === result)
        XCTAssertTrue(original.revealPairedFindings())
        XCTAssertTrue(result.reviewContent === report)
        XCTAssertEqual(checks, 1)
        try await captureExploreWindow(host, named: "findings-stale")
        chat.recheckReview()
        try await wait { checks == 2 && result.reviewContent != nil && chat.panel.ready && !chat.analysis.loading }
        XCTAssertFalse(chat.analysis.stale)
        XCTAssertTrue(chat.panel.transcript.textView.string.contains("Gateway configuration."))
        XCTAssertEqual(chat.analysis.aiRemaining, 1)
        XCTAssertEqual(host.tabGroup?.windows.count, 2)
        try await captureExploreWindow(host, named: "findings-checked")
    }

    func testSecondDecisionReusesVerifiedDraftAndRefusesManualChanges() async throws {
        let (file, defaults) = try fixture()
        _ = NSApplication.shared
        let app = Application()
        defer { withExtendedLifetime(app) {} }
        let text = "# Delivery 🚲\n\nCall Alex.\n\nLeave the box.\n\nClose the door."
        try Data(text.utf8).write(to: file)
        let result = try XCTUnwrap(app.open(file))
        defer { result.close() }
        result.assistantServices.defaults = defaults
        result.assistantServices.availability = { .available }
        #if !APP_STORE
            result.assistantServices.discover = { [] }
        #endif
        let lines = ["Call Alex.", "Leave the box.", "Close the door."]
        let after = ["Call Alex on arrival.", "Leave the box inside.", "Lock the door."]
        result.assistantServices.localAnswer = { _ in
            "Delivery.\n" + lines.map { "[question] When? [[cite:\($0)]]" }.joined(separator: "\n")
        }
        var attempt = 0
        result.assistantServices.localProposal = { prompt in
            XCTAssertTrue(prompt.contains(assistantDecisionString("request")))
            let i = attempt
            attempt += 1
            return """
                {"summary":"Specify delivery.","changes":[{"file":1,"before":"\(lines[i])",
                "after":"\(after[i])","reason":"Clarify the step."}]}
                """
        }
        result.showDocumentSummary()
        let chat = try XCTUnwrap(result.activeAssistant)
        try await wait { result.reviewContent != nil && chat.panel.ready && !chat.analysis.loading }
        let original = try XCTUnwrap(result.findingsSource)
        defer { original.close() }
        let model = chat.analysis
        func approve(_ i: Int) async throws {
            let question = try XCTUnwrap(
                model.findings.items.firstIndex {
                    $0.kind == .question && $0.evidence.first?.quote == lines[i]
                })
            let revision = model.revision
            model.perform(.suggest, at: question, revision: revision)
            try await wait { chat.panel.ready && model.revision != revision }
            chat.reviewProposals(at: 0)
            try XCTUnwrap(chat.proposalReview).close(.OK)
        }
        try await approve(0)
        try await wait { original.writer?.hasChanges == true }
        let writer = try XCTUnwrap(original.writer)
        original.goBack(nil)
        try await approve(1)
        try await wait { writer.editor.string.contains(after[1]) }
        XCTAssertEqual(model.aiRemaining, 1)
        XCTAssertEqual(result.window?.tabGroup?.windows.count, 2)
        XCTAssertTrue(writer.editor.string.contains(after[0]))
        XCTAssertTrue(writer.editor.insertLiteral("Manual note. ", replacing: NSRange(location: 0, length: 0)))
        let edited = writer.editor.string
        original.goBack(nil)
        try await approve(2)
        try await wait { chat.panel.status.stringValue == knowledgeFixString("unavailable") }
        XCTAssertEqual(model.aiRemaining, 1)
        XCTAssertEqual(writer.editor.string, edited)
        XCTAssertEqual(result.window?.tabGroup?.windows.count, 2)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
    }

    func testAnswerArrivingDuringCommentsWaitsForWork() async throws {
        let (file, defaults) = try fixture()
        _ = NSApplication.shared
        let app = Application()
        defer { withExtendedLifetime(app) {} }
        let result = try XCTUnwrap(app.open(file))
        defer { result.close() }
        result.assistantServices.defaults = defaults
        result.assistantServices.availability = { .available }
        #if !APP_STORE
            result.assistantServices.discover = { [] }
        #endif
        var pending: CheckedContinuation<String, Never>?
        defer { pending?.resume(returning: answer) }
        result.assistantServices.localAnswer = { _ in await withCheckedContinuation { pending = $0 } }
        result.showDocumentSummary()
        try await wait { pending != nil }
        result.showWorkspace(.comments)
        let comments = try XCTUnwrap(result.reviewContent)
        pending?.resume(returning: answer)
        pending = nil
        let chat = try XCTUnwrap(result.activeAssistant)
        try await wait { chat.panel.ready && !chat.analysis.loading }
        XCTAssertTrue(result.reviewContent === comments)
        XCTAssertEqual(result.workspaceDestination, .comments)
        result.showWorkspace(.work)
        XCTAssertTrue(chat.hasMountedSummary)
        let original = try XCTUnwrap(result.findingsSource)
        defer { original.close() }
        XCTAssertTrue(original.pairedFindings === result)
        let report = try XCTUnwrap(result.reviewContent)
        result.showWorkspace(.comments)
        XCTAssertTrue(original.revealPairedFindings())
        XCTAssertTrue(result.reviewContent === report)
        XCTAssertTrue(result.activeAssistant === chat)
    }

    func testFindingsAndOriginalAreSeparateTabsWithOneAnalysis() async throws {
        let (file, defaults) = try fixture()
        _ = NSApplication.shared
        let app = Application()
        defer { withExtendedLifetime(app) {} }
        let result = try XCTUnwrap(app.open(file))
        defer { result.close() }
        let host = try XCTUnwrap(result.window)
        let selection = (result.reader.textView.string as NSString).range(of: "timeout")
        result.reader.textView.setSelectedRange(selection)
        result.assistantServices.defaults = defaults
        result.assistantServices.availability = { .available }
        #if !APP_STORE
            result.assistantServices.discover = { [] }
        #endif
        var sends = 0
        result.assistantServices.localAnswer = { [answer] _ in
            sends += 1
            return answer
        }
        result.showDocumentSummary()
        try await wait { result.reviewContent != nil && result.activeAssistant?.analysis.loading == false }
        let original = try XCTUnwrap(result.findingsSource)
        defer { original.close() }
        XCTAssertEqual(host.tabGroup?.windows.count, 2)
        XCTAssertTrue(host.tabGroup?.selectedWindow === host)
        XCTAssertTrue(original.pairedFindings === result)
        XCTAssertNil(original.reviewContent)
        XCTAssertEqual(original.reader.textView.selectedRange(), selection)
        try await captureExploreWindow(host, named: "analysis-tab")
        original.window?.makeKeyAndOrderFront(nil)
        XCTAssertTrue(host.tabGroup?.selectedWindow === original.window)
        original.showDocumentSummary()
        XCTAssertTrue(host.tabGroup?.selectedWindow === host)
        XCTAssertEqual(host.tabGroup?.windows.count, 2)
        XCTAssertEqual(sends, 1)
        let assistant = try XCTUnwrap(result.activeAssistant)
        assistant.panel.reviewDisclosure.performClick(nil)
        XCTAssertNil(result.reviewContent)
        XCTAssertTrue(assistant.prepareDraft("Keep my question"))
        original.showDocumentSummary()
        XCTAssertNotNil(result.reviewContent)
        XCTAssertEqual(assistant.panel.question.string, "Keep my question")
        XCTAssertEqual(sends, 1)
        try Data((source + " seconds").utf8).write(to: file)
        assistant.revalidateSources()
        XCTAssertTrue(assistant.analysis.stale)
        XCTAssertNil(original.pairedFindings)
        assistant.recheckReview()
        XCTAssertEqual(assistant.panel.question.string, "Keep my question")
        XCTAssertEqual(sends, 1)
    }

    func testClarityMenuFinishesInItsOwnTabWithoutInterruptingAnotherFile() async throws {
        let (file, defaults) = try fixture()
        _ = NSApplication.shared
        let app = Application()
        defer { withExtendedLifetime(app) {} }
        let result = try XCTUnwrap(app.open(file))
        defer { result.close() }
        result.assistantServices.defaults = defaults
        result.assistantServices.availability = { .available }
        #if !APP_STORE
            result.assistantServices.discover = { [] }
        #endif
        var pending: CheckedContinuation<String, Never>?
        defer { pending?.resume(returning: answer) }
        result.assistantServices.localAnswer = { _ in
            await withCheckedContinuation { pending = $0 }
        }
        result.openAssistant(automatic: true)
        let chat = try XCTUnwrap(result.activeAssistant)
        try await wait { chat.panel.ready }
        let menu = try XCTUnwrap(chat.panel.scopeMenu.menu)
        chat.menuNeedsUpdate(menu)
        let item = try XCTUnwrap(menu.item(withTitle: assistantString("Check clarity and consistency")))
        XCTAssertTrue(item.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        try await wait { pending != nil }
        let otherURL = file.deletingLastPathComponent().appendingPathComponent("Other.md")
        try Data("# Another document".utf8).write(to: otherURL)
        let other = try XCTUnwrap(app.open(otherURL, replacing: result))
        defer { other.close() }
        let group = try XCTUnwrap(result.window?.tabGroup)
        XCTAssertTrue(group.selectedWindow === other.window)
        pending?.resume(returning: answer)
        pending = nil
        try await wait { result.reviewContent != nil && chat.analysis.loading == false }
        let original = try XCTUnwrap(result.findingsSource)
        defer { original.close() }
        XCTAssertEqual(group.windows.count, 3)
        XCTAssertTrue(group.selectedWindow === other.window)
        XCTAssertEqual(original.documentURL, file)
        XCTAssertTrue(original.pairedFindings === result)
        original.close()
        result.window?.makeKeyAndOrderFront(nil)
        chat.panel.reviewDisclosure.performClick(nil)
        chat.panel.reviewDisclosure.performClick(nil)
        XCTAssertNotNil(result.reviewContent)
        XCTAssertEqual(group.windows.count, 2)
    }

    func testReadingWaitsForSummaryCommandAndReopensWithoutSendingAgain() async throws {
        let (file, defaults) = try fixture()
        let reader = try reader(for: file, defaults: defaults)
        defer { reader.close() }
        var prompts = [String]()
        reader.assistantServices.localAnswer = { [answer] prompt in
            prompts.append(prompt)
            return answer
        }
        let window = try XCTUnwrap(reader.window)
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let button = reader.fileBar.summary
        XCTAssertTrue(reader.fileBar.showsSummary)
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(button.title, assistantString("Analyze Document"))
        XCTAssertNil(reader.activeAssistant)
        XCTAssertTrue(prompts.isEmpty)
        try await captureExploreWindow(window, named: "document-summary-ready")
        button.performClick(nil)
        let chat = try XCTUnwrap(reader.activeAssistant)
        try await wait { chat.panel.ready && !chat.analysis.loading && reader.reviewContent != nil }
        XCTAssertEqual(prompts.count, 1)
        XCTAssertTrue(prompts.first?.contains(source) == true)
        XCTAssertTrue(chat.analysis.requestedReviewActions)
        XCTAssertTrue(chat.panel.transcript.textView.string.contains("A gateway configuration."))
        try await captureExploreWindow(window, named: "document-summary-open")
        chat.panel.reviewDisclosure.performClick(nil)
        XCTAssertNil(reader.reviewContent)
        XCTAssertFalse(reader.fileBar.showsSummary)
        chat.setChatVisible(false)
        XCTAssertTrue(reader.fileBar.showsSummary)
        XCTAssertEqual(button.title, assistantString("Findings"))
        button.performClick(nil)
        XCTAssertNotNil(reader.reviewContent)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertTrue(chat.prepareDraft("Unsent"))
        XCTAssertFalse(reader.fileBar.showsSummary)
        reader.showDocumentSummary()
        XCTAssertEqual(chat.panel.question.string, "Unsent")
        XCTAssertEqual(prompts.count, 1)
    }

    #if !APP_STORE
        func testAtlasOverviewChecksLinkedSettingsWithConnectedProviderAndKeepsUnsentText() async throws {
            let (placeholder, defaults) = try fixture()
            let root = placeholder.deletingLastPathComponent()
            let atlas = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas/product")
            let file = root.appendingPathComponent("clarity.md")
            let rule = root.appendingPathComponent("settings.md")
            for url in [file, rule] {
                try FileManager.default.copyItem(at: atlas.appendingPathComponent(url.lastPathComponent), to: url)
            }
            defaults.set("codex", forKey: AssistantModel.defaultKey)
            AssistantPermission(provider: .codex, defaults: defaults).mode = .connected
            let reader = try reader(for: file, defaults: defaults, root: root)
            defer { reader.close() }
            reader.assistantServices.discover = {
                [.init(provider: .codex, executable: URL(fileURLWithPath: "/stub"))]
            }
            reader.assistantServices.confirm = { _, _ in
                XCTFail("Already connected")
                return .cancel
            }
            let definition = "The request timeout is measured in seconds."
            var prompts = [String]()
            reader.assistantServices.answer = { prompt, _ in
                prompts.append(prompt)
                if prompt.contains(definition) { return "Timeout.\n[fact] Seconds. [[cite:\(definition)]]" }
                return "Pilot.\n[question] Which unit? [[cite:Set the request timeout to 30.]]"
            }
            let window = try XCTUnwrap(reader.window)
            window.setContentSize(NSSize(width: 1320, height: 780))
            window.makeKeyAndOrderFront(nil)
            reader.fileBar.summary.performClick(nil)
            let chat = try XCTUnwrap(reader.activeAssistant)
            try await wait { chat.panel.ready && chat.analysis.linkedPages == ["settings.md"] }
            let review = try XCTUnwrap(chat.analysis.onCheckLink)
            XCTAssertEqual(prompts.count, 1)
            XCTAssertFalse(try XCTUnwrap(prompts.first).contains(definition))
            XCTAssertTrue(chat.prepareDraft("Keep my question"))
            review("settings.md")
            XCTAssertEqual(chat.panel.question.string, "Keep my question")
            XCTAssertEqual(prompts.count, 1)
            chat.panel.question.string = ""
            chat.textDidChange(Notification(name: NSText.didChangeNotification, object: chat.panel.question))
            try await wait { !chat.analysis.linkedPages.isEmpty }
            review("settings.md")
            try await wait { chat.panel.ready && prompts.count == 2 && !chat.analysis.loading }
            XCTAssertEqual(chat.project?.files.map(\.url), [file, rule])
            XCTAssertTrue(try XCTUnwrap(prompts.last).contains(definition))
            XCTAssertEqual(chat.analysis.aiRemaining, 0)
            XCTAssertEqual(chat.analysis.findings.items.first?.evidence.first?.quote, definition)
            try Data("Changed definition.".utf8).write(to: rule, options: .atomic)
            try await wait { chat.analysis.stale }
            XCTAssertEqual(prompts.count, 2)
        }

        func testLinkedReviewRechecksIgnoreRulesAfterApproval() async throws {
            try await checkIgnoredLink(duringGeneration: false)
        }

        func testLinkedReviewDiscardsAnswerWhenIgnoreRulesChangeDuringGeneration() async throws {
            try await checkIgnoredLink(duringGeneration: true)
        }

        private func checkIgnoredLink(duringGeneration: Bool) async throws {
            let (file, defaults) = try fixture()
            let root = file.deletingLastPathComponent()
            _ = try GitInspection().run(["init", "--quiet", "--template="], in: root)
            try Data("Read [the handbook](details.md).".utf8).write(to: file)
            try Data("Office hours start at noon.".utf8).write(to: root.appendingPathComponent("details.md"))
            defaults.set("codex", forKey: AssistantModel.defaultKey)
            AssistantPermission(provider: .codex, defaults: defaults).mode = .ask
            let reader = try reader(for: file, defaults: defaults, root: root)
            defer { reader.close() }
            reader.assistantServices.discover = {
                [.init(provider: .codex, executable: URL(fileURLWithPath: "/stub"))]
            }
            func excludeDetails() {
                do {
                    try Data("details.md\n".utf8).write(to: root.appendingPathComponent(".gitignore"))
                } catch { XCTFail(error.localizedDescription) }
            }
            var approvals = 0
            reader.assistantServices.confirm = { _, _ in
                approvals += 1
                if approvals == 2, !duringGeneration { excludeDetails() }
                return .alertFirstButtonReturn
            }
            var sends = 0
            reader.assistantServices.answer = { prompt, _ in
                sends += 1
                if sends == 2, duringGeneration {
                    XCTAssertTrue(prompt.contains("Office hours start at noon."))
                    excludeDetails()
                    return "Opening time.\n[fact] Noon. [[cite:Office hours start at noon.]]"
                }
                XCTAssertFalse(prompt.contains("Office hours start at noon."))
                return "Handbook.\n[question] When? [[cite:Read [the handbook](details.md).]]"
            }
            let window = try XCTUnwrap(reader.window)
            window.makeKeyAndOrderFront(nil)
            reader.fileBar.summary.performClick(nil)
            let chat = try XCTUnwrap(reader.activeAssistant)
            try await wait { chat.panel.ready && chat.analysis.linkedPages == ["details.md"] }
            try XCTUnwrap(chat.analysis.onCheckLink)("details.md")
            try await wait { chat.analysis.stale }
            XCTAssertEqual(approvals, 2)
            XCTAssertEqual(sends, duringGeneration ? 2 : 1)
            XCTAssertFalse(chat.analysis.isAnalysis)
        }

        func testDocumentSummaryUsesPreferredConnectedProvider() async throws {
            let (file, defaults) = try fixture()
            defaults.set("codex", forKey: AssistantModel.defaultKey)
            AssistantPermission(provider: .codex, defaults: defaults).mode = .connected
            let reader = try reader(for: file, defaults: defaults)
            defer { reader.close() }
            reader.assistantServices.discover = {
                [.init(provider: .codex, executable: URL(fileURLWithPath: "/stub"))]
            }
            var prompts = [String]()
            reader.assistantServices.answer = { [answer] prompt, installation in
                XCTAssertEqual(installation.provider, .codex)
                prompts.append(prompt)
                return answer
            }
            let window = try XCTUnwrap(reader.window)
            window.makeKeyAndOrderFront(nil)
            reader.fileBar.summary.performClick(nil)
            let chat = try XCTUnwrap(reader.activeAssistant)
            try await wait { chat.panel.ready && reader.reviewContent != nil }
            XCTAssertEqual(prompts.count, 1)
            XCTAssertTrue(prompts.first?.contains(source) == true)
            XCTAssertEqual(chat.panel.providers.titleOfSelectedItem, AssistantProvider.codex.title)
            XCTAssertTrue(chat.analysis.requestedReviewActions)
        }
    #endif

    func testProposalReplacesQuestionInQueueUntilDeclinedAndRefinementWaitsForInput() async throws {
        let (file, defaults) = try fixture()
        let reader = try reader(for: file, defaults: defaults)
        defer { reader.close() }
        var requests = 0
        reader.assistantServices.localAnswer = { _ in
            "Configuration.\n[question] Which timeout? [[cite:Set the request timeout to 30.]]"
        }
        let wording = "Set the gateway request timeout to 30."
        reader.assistantServices.localProposal = { prompt in
            requests += 1
            XCTAssertTrue(prompt.contains("Which timeout?"))
            let proposal = requests == 1 ? wording : "Set the request timeout on this gateway to 30."
            return """
                {"summary":"Specify the gateway.","changes":[{"file":1,"before":"Set the request timeout to 30.",
                "after":"\(proposal)","reason":"Name the gateway."}]}
                """
        }
        let window = try XCTUnwrap(reader.window)
        window.makeKeyAndOrderFront(nil)
        reader.fileBar.summary.performClick(nil)
        let chat = try XCTUnwrap(reader.activeAssistant)
        try await wait { chat.panel.ready && !chat.analysis.loading && reader.reviewContent != nil }
        let model = chat.analysis
        let initial = model.revision
        let question = try XCTUnwrap(model.findings.items.firstIndex { $0.kind == .question })
        XCTAssertTrue(model.canSuggest(model.findings.items[question]))
        model.perform(.suggest, at: question, revision: initial)
        try await wait { chat.panel.ready && model.revision != initial }
        XCTAssertEqual(model.aiRemaining, 1)
        XCTAssertEqual(model.findings.items.first?.replacement, wording)
        let revision = model.revision
        model.mark(0, .dismissed, revision: revision)
        XCTAssertEqual(model.aiRemaining, 1)
        XCTAssertEqual(model.findings.items[model.selection].text, "Which timeout?")
        model.mark(0, nil, revision: revision)
        XCTAssertTrue(model.canAdjust(0))
        model.perform(.adjust, at: 0, revision: initial)
        XCTAssertTrue(chat.panel.replyBanner.isHidden)
        model.perform(.adjust, at: 0, revision: revision)
        XCTAssertFalse(chat.panel.replyBanner.isHidden)
        XCTAssertTrue(chat.panel.replyTitle.stringValue.contains(wording))
        XCTAssertEqual(requests, 1)
        chat.panel.question.string = "Use the words on this gateway."
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: chat.panel.question))
        chat.panel.submit.performClick(nil)
        try await wait { chat.panel.ready && model.revision != revision }
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(model.aiRemaining, 1)
        let retained = try XCTUnwrap(model.findings.items.first { $0.kind == .question })
        XCTAssertEqual(model.pendingProposal(for: retained), 0)
        XCTAssertFalse(model.canSuggest(retained))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), source)
    }

    func testSummaryOnlyIncludesApprovedPagesAndExplicitComments() async throws {
        let (file, defaults) = try fixture()
        let other = file.deletingLastPathComponent().appendingPathComponent("Limits.md")
        try Data("The timeout is in seconds.".utf8).write(to: other)
        let reader = try reader(for: file, defaults: defaults)
        defer { reader.close() }
        var prompts = [String]()
        var evidence = [String]()
        reader.assistantServices.inference.analysis = { [answer] prompt, documents in
            evidence.append(documents)
            prompts.append(prompt)
            return answer
        }
        let window = try XCTUnwrap(reader.window)
        window.makeKeyAndOrderFront(nil)
        reader.openAssistant(automatic: true)
        let chat = try XCTUnwrap(reader.activeAssistant)
        try await wait { chat.panel.ready }
        var comment = "Check the longest supported delay."
        chat.currentSource = { [source] scope in scope == .notes ? comment : scope == .document ? source : nil }
        XCTAssertFalse(reader.fileBar.showsSummary)
        let primary = try XCTUnwrap(chat.panel.suggestions.arrangedSubviews.first as? NSButton)
        XCTAssertEqual(primary.title, assistantString("Analyze Document"))
        primary.performClick(nil)
        try await wait { chat.panel.ready && !chat.analysis.loading && reader.reviewContent != nil }
        let first = try XCTUnwrap(prompts.first)
        XCTAssertFalse(first.contains(comment))
        XCTAssertFalse(first.contains("The timeout is in seconds."))
        XCTAssertTrue(chat.panel.related.onInclude?([other], false) == true)
        XCTAssertEqual(primary.title, assistantString("Check Consistency"))
        let menu = try XCTUnwrap(chat.panel.scopeMenu.menu)
        chat.menuNeedsUpdate(menu)
        let command = try XCTUnwrap(menu.item(withTitle: knowledgeFixString("summarizeComments")))
        XCTAssertFalse(command.isHidden)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(command.action), to: command.target, from: command))
        try await wait { chat.panel.ready && !chat.analysis.loading && prompts.count == 2 }
        let combined = try XCTUnwrap(prompts.last)
        XCTAssertEqual(evidence, [source, source + "\n\nThe timeout is in seconds."])
        XCTAssertTrue(combined.contains(comment))
        XCTAssertTrue(combined.contains(AssistantConversation.Scope.project.summaryQuestion))
        XCTAssertTrue(combined.contains("Cite only the documents."))
        chat.menuNeedsUpdate(menu)
        XCTAssertTrue(command.isHidden)
        XCTAssertEqual(primary.title, knowledgeFixString("summarizeComments"))
        XCTAssertTrue(combined.contains(source))
        XCTAssertTrue(combined.contains("The timeout is in seconds."))
        XCTAssertFalse(try XCTUnwrap(chat.project).source.contains(comment))
        XCTAssertTrue(chat.analysis.requestedReviewActions)
        comment = "A revised private comment."
        chat.revalidateSources()
        XCTAssertTrue(chat.analysis.stale)
    }

    func testFocusedContextRejectsUnsentEvidenceAndStaleOrForeignProjection() throws {
        let original = "🚦 Secret.\nPublic gateway limit.\nSecret remainder."
        let range = (original as NSString).range(of: "Public gateway limit.")
        let match = try XCTUnwrap(AssistantDocumentContext(source: original, ranges: [range]))
        var chat = AssistantConversation(markdown: original, diff: nil, selection: original)
        let model = AssistantModel.onDevice
        let reply = "Answer [[cite:Secret remainder.]] [[cite:Public gateway limit.]]"
        XCTAssertTrue(chat.prompt("?", scope: .selection, provider: model, focused: match).isEmpty)
        let prompt = chat.prompt("?", scope: .document, provider: model, focused: match)
        XCTAssertTrue(prompt.contains(match.text))
        let preview = chat.prompt("?", scope: .document, provider: model, contentOnly: true, focused: match)
        XCTAssertTrue(preview.hasSuffix(match.text))
        XCTAssertFalse(preview.contains("Secret"))
        XCTAssertFalse(prompt.contains("Secret"))
        let turn = try XCTUnwrap(
            chat.append(question: "?", answer: reply, scope: .document, provider: model, focused: match))
        XCTAssertEqual(turn.evidence.map(\.sourceRange), [range])
        XCTAssertTrue(turn.focused)
        XCTAssertNil(chat.append(question: "?", answer: " ", scope: .document, provider: model, analysis: true))
        chat.setContext(original.replacingOccurrences(of: "Public", with: "Private"), for: .document)
        XCTAssertTrue(chat.prompt("?", scope: .document, provider: model, focused: match).isEmpty)
        XCTAssertNil(chat.append(question: "?", answer: reply, scope: .document, provider: model, focused: match))
    }

    #if !APP_STORE
        private func preview(_ item: NSMenuItem, in chat: ReviewAssistant) throws -> String {
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            let popover = try XCTUnwrap(chat.sharingPreview)
            defer { popover.close() }
            let stack = try XCTUnwrap(popover.contentViewController?.view as? NSStackView)
            let transcript = try XCTUnwrap(stack.arrangedSubviews.last as? AssistantTranscript)
            return transcript.textView.string
        }

        func testStoppedFocusedDraftRetainsProviderAndPermissionBoundaryWhenReopened() async throws {
            _ = NSApplication.shared
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas/operations/rollback.md")
            let document = try String(contentsOf: url, encoding: .utf8)
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let host = NSWindow(
                contentRect: .init(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled],
                backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            defer {
                host.close()
                defaults.removePersistentDomain(forName: suite)
            }
            for provider in [AssistantProvider.codex, .claude] {
                AssistantPermission(provider: provider, defaults: defaults).mode = .connected
            }
            func make() throws -> ReviewAssistant {
                let chat = try XCTUnwrap(ReviewAssistant(document: url, markdown: document, diff: nil, selection: nil))
                chat.services.defaults = defaults
                chat.services.availability = { .unsupported }
                chat.services.discover = {
                    [AssistantProvider.codex, .claude].map {
                        AssistantInstallation(provider: $0, executable: URL(fileURLWithPath: "/stub"))
                    }
                }
                chat.services.answer = { _, _ in
                    XCTFail("No full document should be sent")
                    return ""
                }
                return chat
            }
            let original = try make()
            defer { original.close() }
            defaults.set(AssistantModel.external(.codex).preference, forKey: AssistantModel.defaultKey)
            original.present(in: host)
            var started = false
            original.services.answer = { text, _ in
                XCTAssertFalse(text.contains("## Restore service"))
                started = true
                try await Task.sleep(for: .seconds(15))
                return "Late answer"
            }
            original.services.confirm = { _, _ in
                XCTFail("Already connected")
                return .cancel
            }
            try await wait { original.panel.ready }
            XCTAssertTrue(original.prepareDraft("When does the alarm fire above 2% in eu-west?"))
            let action = try XCTUnwrap(original.panel.suggestions.arrangedSubviews.first as? NSButton)
            try await wait { action.title == assistantString("focused.ask") && action.isEnabled }
            action.performClick(nil)
            try await wait { started }
            original.panel.submit.performClick(nil)
            try await wait { original.panel.ready }
            let saved = try XCTUnwrap(original.unsentQuestion)
            XCTAssertTrue(saved.confirmScope)
            original.close()

            defaults.set(AssistantModel.external(.claude).preference, forKey: AssistantModel.defaultKey)
            let reopened = try make()
            defer { reopened.close() }
            reopened.restoreQuestion(saved)
            reopened.present(in: host)
            try await wait { reopened.panel.ready }
            XCTAssertEqual(reopened.panel.providers.titleOfSelectedItem, AssistantProvider.codex.title)
            let providers = reopened.panel.providers
            providers.selectItem(withTitle: AssistantProvider.claude.title)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(providers.action), to: providers.target, from: providers))
            AssistantPermission(provider: .claude, defaults: defaults).mode = .ask
            var asked = false
            reopened.services.confirm = { [weak reopened] alert, _ in
                XCTAssertTrue(reopened?.sharedContent.contains("## Restore service") == true)
                XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                asked = true
                return .cancel
            }
            reopened.panel.submit.performClick(nil)
            try await wait { asked && reopened.panel.ready }
            XCTAssertEqual(reopened.panel.question.string, saved.text)
        }

        func testFocusedAtlasQuestionPreviewAndSendStayIdenticalForBothProviders() async throws {
            _ = NSApplication.shared
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas/operations/rollback.md")
            let document = try String(contentsOf: url, encoding: .utf8)
            let question = "When does the alarm fire above 2% in eu-west?"
            for provider in [AssistantProvider.codex, .claude] {
                let chat = try XCTUnwrap(ReviewAssistant(document: url, markdown: document, diff: nil, selection: nil))
                let suite = UUID().uuidString
                let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
                chat.services.defaults = defaults
                chat.services.availability = { .unsupported }
                chat.services.discover = {
                    [AssistantInstallation(provider: provider, executable: URL(fileURLWithPath: "/stub"))]
                }
                AssistantPermission(provider: provider, defaults: defaults).mode = .always
                var confirmed = 0
                var sent = 0
                var approvedExcerpt = ""
                chat.services.confirm = { [weak chat] alert, _ in
                    confirmed += 1
                    let content = chat?.sharedContent ?? ""
                    XCTAssertTrue(content.contains("09:07 UTC"))
                    XCTAssertEqual(content.contains("## Restore service"), confirmed == 2 || confirmed == 4)
                    if confirmed == 3 { approvedExcerpt = content }
                    XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                    return confirmed == 3 ? .alertFirstButtonReturn : .cancel
                }
                chat.services.answer = { prompt, selected in
                    sent += 1
                    XCTAssertEqual(provider, selected.provider)
                    XCTAssertTrue(prompt.contains("09:07 UTC"))
                    XCTAssertFalse(prompt.contains("## Restore service"))
                    let prefix = question + "\n\n" + assistantString("focused.label") + "\n\n"
                    XCTAssertTrue(approvedExcerpt.hasPrefix(prefix))
                    XCTAssertTrue(prompt.contains(String(approvedExcerpt.dropFirst(prefix.count))))
                    XCTAssertLessThan(prompt.utf8.count, document.utf8.count)
                    return "Wait. [[cite:09:07 UTC]]"
                }
                let host = NSWindow(
                    contentRect: .init(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered,
                    defer: false)
                host.isReleasedWhenClosed = false
                defer {
                    chat.close()
                    host.close()
                    defaults.removePersistentDomain(forName: suite)
                }
                chat.present(in: host)
                let panel = chat.panel
                try await wait { panel.ready }
                XCTAssertTrue(chat.prepareDraft(question))
                let action = try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton)
                try await wait { !panel.suggestions.isHidden && action.title == assistantString("focused.ask") }
                XCTAssertEqual(sent, 0)
                action.performClick(nil)
                try await wait { confirmed == 1 && panel.ready }
                panel.submit.performClick(nil)
                try await wait { confirmed == 2 && panel.ready }
                XCTAssertEqual(sent, 0)
                try await wait { !panel.suggestions.isHidden && action.title == assistantString("focused.ask") }
                action.performClick(nil)
                try await wait { sent == 1 && panel.ready }
                XCTAssertTrue(panel.transcript.textView.string.contains(assistantString("focused.label")))
                XCTAssertTrue(chat.prepareDraft("Tell me more."))
                panel.submit.performClick(nil)
                try await wait { confirmed == 4 && panel.ready }
                XCTAssertEqual(sent, 1)

                // Connect covers the focused send only. A plain Return after
                // that still asks before replacing excerpts with the document.
                XCTAssertTrue(
                    NSApp.sendAction(try XCTUnwrap(panel.reset.action), to: panel.reset.target, from: panel.reset))
                AssistantPermission(provider: provider, defaults: defaults).mode = .connected
                XCTAssertTrue(chat.prepareDraft(question))
                try await wait { !panel.suggestions.isHidden && action.title == assistantString("focused.ask") }
                let menu = try XCTUnwrap(chat.sharingMenu())
                let normal = try XCTUnwrap(menu.item(withTitle: assistantString("Review Shared Content")))
                let matches = try XCTUnwrap(menu.item(withTitle: assistantString("focused.review")))
                XCTAssertEqual(try preview(matches, in: chat), approvedExcerpt)
                XCTAssertTrue(chat.sharedContent.contains("## Restore service"))
                XCTAssertEqual(try preview(normal, in: chat), chat.sharedContent)
                XCTAssertEqual(sent, 1)
                action.performClick(nil)
                try await wait { sent == 2 && panel.ready }
                XCTAssertEqual(confirmed, 4)
                XCTAssertTrue(chat.prepareDraft("Tell me more."))
                XCTAssertNil(chat.sharingMenu()?.item(withTitle: assistantString("focused.review")))
                // The old popover can still be animating out. A stale action
                // must never create a new popover for the full document.
                let previousPreview = chat.sharingPreview
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(matches.action), to: matches.target, from: matches))
                XCTAssertTrue(chat.sharingPreview === previousPreview)
                chat.services.answer = { request, selected in
                    XCTAssertEqual(selected.provider, provider)
                    XCTAssertTrue(request.contains("## Restore service"))
                    XCTAssertTrue(request.contains("Tell me more."))
                    sent += 1
                    return "Checked the full text."
                }
                panel.submit.performClick(nil)
                try await wait { panel.ready }
                XCTAssertEqual(confirmed, 4)
                XCTAssertEqual(sent, 3)
                XCTAssertTrue(panel.question.string.isEmpty)
            }
        }
    #endif
}
