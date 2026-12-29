import AppKit
import CoreGraphics
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantReplyTests: XCTestCase {
    let line = "Set the request timeout to 30."
    let fix = "Set the request timeout to 30 seconds."
    let answer = "Use seconds for the request timer."
    private typealias Change = AssistantReply.Response.Change

    private func fixtures() throws -> (first: URL, other: URL) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        let child = root.appendingPathComponent("Operations")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("Timer.md")
        let other = child.appendingPathComponent("Timer.md")
        try Data(line.utf8).write(to: first)
        try Data("# 🟢 Café\r\n\r\n\(line)\r\nCommon\r\nCommon\r\n".utf8).write(to: other)
        return (first, other)
    }

    private func json(_ changes: [Change]) throws -> String {
        String(
            decoding: try JSONEncoder().encode(AssistantReply.Response(summary: "Timer review", changes: changes)),
            as: UTF8.self)
    }

    private func change(_ file: Int, before: String? = nil, after: String? = nil) -> Change {
        Change(file: file, before: before ?? line, after: after ?? fix, reason: "Make the duration explicit.")
    }

    func testReviewAndPreviewPreserveAllApprovedEditsAndTheirCompleteConditions() throws {
        let reply = try XCTUnwrap(AssistantReply(question: "What changed?", anchor: line, canEdit: true))
        let summary = String(repeating: "各作業の注意事項を確認してください。", count: 25) + "本文のみ変更する。"
        let reason = String(repeating: "Preserve the previous version for reference. ", count: 15) + "Leave the index."
        let paragraph = String(repeating: "Grüße aus der Bibliothek. ", count: 350)
        let changes = (1...30).map { number in
            Change(
                file: 1, before: "Rule (\(number))", after: number == 1 ? paragraph : "Regel (\(number))",
                reason: number == 1 ? reason : "Translate the wording.")
        }
        let source = changes.map(\.before).joined(separator: "\n")
        let response = AssistantReply.Response(summary: summary, changes: changes)
        let output = String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
        let preview = AssistantPreview.edits(output, names: ["Guide.md"])
        XCTAssertTrue(preview.hasPrefix(summary))
        XCTAssertTrue(preview.contains(reason))
        XCTAssertTrue(preview.contains(paragraph))
        XCTAssertTrue(preview.hasSuffix("Regel (30)"))
        let result = try reply.review(output, answer: answer, source: source, project: nil)
        XCTAssertFalse(result.partial)
        XCTAssertTrue(result.turn.answer.hasPrefix(summary))
        XCTAssertTrue(result.turn.answer.contains(reason))
        XCTAssertEqual(result.turn.evidence.map(\.quote), changes.map(\.before))
        let findings = AssistantFindings.analysis(result.turn, source: source)
        XCTAssertEqual(findings.items.compactMap(\.replacement), changes.map(\.after))
        let edits = zip(result.turn.evidence, changes.map(\.after))
        let verified = try XCTUnwrap(
            AssistantFileEdit(
                edits: Array(edits), source: source, number: 1, markerRange: .init(location: 0, length: 0)))
        XCTAssertEqual(verified.replacement, changes.map(\.after).joined(separator: "\n"))
    }

    func testStoppedPreviewDoesNotCutOffTheCompletedResponse() throws {
        let reply = try XCTUnwrap(AssistantReply(question: "Which version?", anchor: line, canEdit: true))
        let text = String(repeating: "資料", count: AssistantStream.previewByteBudget / 6 + 1)
        let output = try json([change(1, after: text)])
        XCTAssertTrue(AssistantPreview.edits(output, names: ["Guide.md"]).isEmpty)
        let result = try reply.review(output, answer: answer, source: line, project: nil)
        XCTAssertFalse(result.partial)
        XCTAssertEqual(result.turn.proposals[1], text)
    }

    func testRevisingOneProposalKeepsEveryUnrelatedSuggestionFromEarlierAnswers() throws {
        let reply = try XCTUnwrap(AssistantReply(question: "Translate?", anchor: line, canEdit: true))
        let edits = (1...300).map { change(1, before: "Item (\($0))", after: "Artikel (\($0))") }
        let source = edits.map(\.before).joined(separator: "\n")
        let model = AssistantOverview()
        for batch in [edits, [change(1, before: "Item (1)", after: "Eintrag (1)")]] {
            let result = try reply.review(json(batch), answer: answer, source: source, project: nil)
            model.reviewProposals(result.turn, source: source, project: nil, partial: result.partial)
        }
        XCTAssertFalse(model.findings.partial)
        XCTAssertEqual(model.findings.items.compactMap(\.replacement), ["Eintrag (1)"] + edits.dropFirst().map(\.after))
    }

    func testReplyResolvesIdenticalLinesWithinTheChosenFileAndRejectsUnsafeSuggestions() throws {
        let urls = try fixtures()
        let project = try XCTUnwrap(AssistantProject([urls.first, urls.other]))
        let source = project.source
        let question = AssistantFindings.Item(kind: .question, text: "Which unit?", evidence: [])
        let reply = try XCTUnwrap(AssistantReply(question, source: source, canEdit: true))
        let batch = try json([
            change(1), change(2), change(1, before: "timeout"), change(2, before: "Common"),
            change(0), change(-1), change(3), change(2, before: "## 2 · Timer.md"),
            change(1, after: line), change(1, after: "bad\0text"),
        ])
        let result = try reply.review(batch, answer: answer, source: source, project: project)
        XCTAssertTrue(result.partial)
        XCTAssertEqual(result.turn.unmatchedEdits, [1, 2, 0, 0, 0, 2, 1, 1])
        XCTAssertTrue(result.turn.answer.hasPrefix(flowString("ready", 2, 10)))
        XCTAssertFalse(result.turn.answer.contains("Timer review"))
        for citation in result.turn.evidence {
            XCTAssertEqual(
                (result.turn.answer as NSString).substring(with: citation.markerRange), "[\(citation.number)]")
        }
        let model = AssistantOverview()
        model.canEdit = true
        model.reviewProposals(result.turn, source: source, project: project, partial: result.partial)
        let review = try XCTUnwrap(
            AssistantProposalReview(model: model, index: 0, project: project, document: urls.first, source: source))
        let notice = try XCTUnwrap(review.unmatchedNotice)
        XCTAssertTrue(notice.contains(assistantDecisionString("unknown")))
        XCTAssertTrue(notice.contains("Operations/Timer.md"))
        XCTAssertEqual(review.selected.count, 2)
        let findings = AssistantFindings.analysis(result.turn, source: source, project: project)
        XCTAssertEqual(findings.items.map(\.replacement), [fix, fix])
        XCTAssertTrue(result.turn.evidence.allSatisfy { $0.projectRevision == project.revision })
        XCTAssertEqual(result.turn.evidence.compactMap { project.resolve($0)?.0 }, [urls.first, urls.other])
        XCTAssertEqual(
            result.turn.evidence.compactMap { findings.fileLabel(for: $0) }, ["1 · Timer.md", "2 · Timer.md"])
        XCTAssertEqual(
            result.turn.evidence.compactMap { project.resolve($0)?.1.location }, [0, "# 🟢 Café\r\n\r\n".utf16.count])
        XCTAssertThrowsError(try reply.review("Apply this directly", answer: answer, source: source, project: project))
        XCTAssertThrowsError(try reply.review(batch, answer: answer, source: source + "new", project: project))
        try Data("Changed".utf8).write(to: urls.other)
        XCTAssertNil(project.resolve(result.turn.evidence[1]))
    }

    func testReplyDoesNotInterpretEmbeddedCitationsPathsOrCommandsAsActions() throws {
        let question = AssistantFindings.Item(kind: .question, text: "Which unit?", evidence: [])
        let reply = try XCTUnwrap(AssistantReply(question, source: line, canEdit: true))
        let response = try json([
            Change(
                file: 1, before: line, after: fix,
                reason: "[risk] [1] [[cite:other]] => Other change [apply](file:///another.md)")
        ])
        let result = try reply.review(response, answer: answer, source: line, project: nil)
        let findings = AssistantFindings.analysis(result.turn, source: line)
        XCTAssertEqual(findings.items.count, 1)
        let item = try XCTUnwrap(findings.items.first)
        XCTAssertEqual(item.evidence.map(\.quote), [line])
        XCTAssertEqual(item.replacement, fix)
        XCTAssertNil(item.displayText.link)
        XCTAssertEqual(item.kind, .interpretation)
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<200 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(done())
    }

    private func send(_ sender: NSControl) throws {
        XCTAssertTrue(sender.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(sender.action), to: sender.target, from: sender))
    }

    private func chat(_ url: URL, external: Bool = false) async throws -> ReviewAssistant {
        _ = NSApplication.shared
        let reader = try XCTUnwrap(ReviewAssistant(document: url, markdown: line, diff: nil, selection: nil))
        reader.services.defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        reader.services.availability = { external ? .unsupported : .available }
        reader.services.localAnswer = { _ in
            XCTFail("Unexpected generation")
            return ""
        }
        #if !APP_STORE
            reader.services.discover = {
                external ? [.init(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))] : []
            }
            reader.services.answer = { _, _ in
                XCTFail("Unexpected external request")
                return ""
            }
        #endif
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        reader.present(in: host)
        addTeardownBlock { @MainActor in
            reader.close()
            host.close()
        }
        try await wait { reader.panel.ready }
        return reader
    }

    private func start(_ chat: ReviewAssistant) throws {
        let model = chat.analysis
        let question = localized("unit.question", table: "AssistantClarity")
        model.load(source: line, turn: .init(question: "Review", answer: "Pilot\n[question] " + question, evidence: []))
        model.perform(.reply, at: 0, revision: model.revision)
        XCTAssertFalse(chat.panel.replyBanner.isHidden)
        XCTAssertEqual(chat.panel.replyTitle.stringValue, localized("unit.question", table: "AssistantClarity"))
        XCTAssertEqual(chat.panel.question.string, "")
        chat.panel.question.string = answer
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: chat.panel.question))
        XCTAssertNil(chat.unsentQuestion)
    }

    func testClarificationKeepsItsFilesAndASecondAnswerCanProduceReviewableEdits() async throws {
        let urls = try fixtures()
        let chat = try await chat(urls.first)
        try start(chat)
        chat.includeFilesInReply([urls.other])
        let panel = chat.panel
        let question = "Which wording is approved for both editions?"
        let response = try json([change(1), change(2)])
        var calls = 0
        chat.services.localProposal = { prompt in
            calls += 1
            if calls == 1 { return #"{"summary":"Which wording is approved for both editions?","changes":[]}"# }
            XCTAssertTrue(prompt.contains(question))
            XCTAssertTrue(prompt.contains(self.answer))
            XCTAssertTrue(prompt.contains("Use the full form in both editions."))
            if calls == 2 { return #"{"summary":"Which environments?","changes":[]}"# }
            XCTAssertTrue(prompt.contains("Which environments?"))
            XCTAssertTrue(prompt.contains("Production only."))
            return response
        }
        try send(panel.submit)
        try await wait { panel.ready }
        XCTAssertFalse(panel.replyBanner.isHidden)
        XCTAssertEqual(panel.replyTitle.stringValue, question)
        XCTAssertTrue(panel.transcript.textView.string.contains(question))
        XCTAssertEqual(chat.project?.files.map(\.url), [urls.first, urls.other])
        XCTAssertTrue(panel.question.string.isEmpty)
        XCTAssertTrue(panel.recovery.isHidden)
        XCTAssertNil(chat.proposalReview)
        try await captureExploreWindow(panel, named: "assistant-clarification")
        panel.question.string = "Use the full form in both editions."
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
        try send(panel.submit)
        try await wait { panel.ready }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(panel.replyTitle.stringValue, "Which environments?")
        panel.question.string = "Production only."
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
        XCTAssertTrue(chat.sharedContent.contains(answer))
        try send(panel.submit)
        try await wait { panel.ready }
        XCTAssertEqual(calls, 3)
        XCTAssertTrue(panel.replyBanner.isHidden)
        XCTAssertEqual(chat.analysis.findings.items.filter(\.isProposal).count, 2)
        XCTAssertEqual(try Data(contentsOf: urls.first), Data(line.utf8))
    }

    func testUnmatchedSuggestionPreservesAnswerAndRetriesOnlyOnRequest() async throws {
        let urls = try fixtures()
        let chat = try await chat(urls.first)
        try start(chat)
        let rejected = try json([change(1, before: "a passage that does not exist")])
        let accepted = try json([change(1)])
        var calls = 0
        chat.services.localProposal = { _ in
            calls += 1
            return calls == 1 ? rejected : accepted
        }
        let panel = chat.panel
        try send(panel.submit)
        try await wait { panel.ready }
        XCTAssertEqual(panel.question.string, answer)
        XCTAssertEqual(panel.status.stringValue, replyString("unverified"))
        XCTAssertFalse(panel.recovery.isHidden)
        XCTAssertFalse(panel.recovery.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(panel.recovery.isDescendant(of: panel.welcome))
        XCTAssertFalse(panel.replyTitle.isHiddenOrHasHiddenAncestor)
        try await captureExploreWindow(panel, named: "assistant-unverified-edit")
        XCTAssertEqual(calls, 1)
        XCTAssertNil(chat.proposalReview)
        try send(panel.recovery)
        try await wait { panel.ready }
        XCTAssertEqual(calls, 2)
        XCTAssertTrue(panel.recovery.isHidden)
        XCTAssertTrue(panel.welcome.isHidden)
        XCTAssertEqual(chat.analysis.findings.items.filter(\.isProposal).count, 1)
        XCTAssertEqual(try Data(contentsOf: urls.first), Data(line.utf8))
    }

    func testAnswerThenAddFilesAndReviewBothChangesWithoutWriting() async throws {
        let urls = try fixtures()
        let chat = try await chat(urls.first)
        try start(chat)
        let panel = chat.panel
        chat.includeFilesInReply([urls.first, urls.other])
        XCTAssertEqual(panel.question.string, answer)
        XCTAssertFalse(panel.replyBanner.isHidden)
        XCTAssertEqual(chat.project?.files.count, 2)
        XCTAssertFalse(panel.welcome.isHidden)
        XCTAssertEqual(panel.heading.stringValue, assistantString("Selected files"))
        XCTAssertTrue(panel.detail.stringValue.contains("Operations/Timer.md"))
        XCTAssertTrue(panel.replyFiles.toolTip?.contains(urls.first.path) == true)
        XCTAssertTrue(panel.replyFiles.toolTip?.contains(urls.other.path) == true)
        XCTAssertFalse(panel.transcript.textView.string.contains(replyString("propose")))
        var prompts = [String]()
        let result = try json([change(1), change(2)])
        chat.services.localProposal = {
            prompts.append($0)
            return result
        }
        try send(panel.submit)
        try await wait { panel.ready }
        let prompt = try XCTUnwrap(prompts.first)
        XCTAssertTrue(prompt.contains(localized("unit.question", table: "AssistantClarity")))
        XCTAssertTrue(prompt.contains(answer))
        XCTAssertTrue(prompt.contains("Café"))
        XCTAssertFalse(prompt.contains(urls.other.path))
        XCTAssertTrue(panel.replyBanner.isHidden)
        XCTAssertTrue(panel.transcript.textView.string.contains(answer))
        XCTAssertFalse(panel.transcript.textView.string.contains("\"changes\""))
        let model = chat.analysis
        XCTAssertEqual(model.findings.items.map(\.replacement), [fix, fix])
        var files = [URL]()
        chat.onAction = { [weak chat] scope, action, _ in
            guard scope == .project, case .replace(let evidence, _) = action,
                let url = chat?.project?.resolve(evidence)?.0
            else { return XCTFail() }
            files.append(url)
        }
        model.perform(.propose, at: 1, revision: model.revision)
        model.perform(.propose, at: 0, revision: model.revision)
        XCTAssertEqual(files, [urls.other, urls.first])
        XCTAssertTrue(chat.project?.current == true)
        try Data("Stale".utf8).write(to: urls.other)
        model.perform(.propose, at: 1, revision: model.revision)
        XCTAssertTrue(model.stale)
        XCTAssertEqual(files.count, 2)
        try FileManager.default.removeItem(at: urls.other)
        XCTAssertFalse(panel.recovery.isHidden)
        try send(panel.recovery)
        XCTAssertEqual(panel.recovery.title, assistantString("Choose Markdown Files…"))
        XCTAssertFalse(panel.submit.isEnabled)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertEqual(chat.project?.files.count, 2, "Never silently drop a missing file from approved scope")
    }

    func testUnreadableAnswerAllowsRetryAndScopeSwitchClearsReply() async throws {
        let urls = try fixtures()
        let chat = try await chat(urls.first)
        try start(chat)
        chat.services.localProposal = { _ in "invalid" }
        try send(chat.panel.submit)
        try await wait { chat.panel.ready }
        XCTAssertFalse(chat.panel.replyBanner.isHidden)
        XCTAssertEqual(chat.panel.question.string, answer)
        XCTAssertTrue(chat.analysis.isAnalysis)
        XCTAssertTrue(chat.analysis.findings.items.allSatisfy { !$0.isProposal })
        chat.useContext("Private", for: .notes)
        XCTAssertTrue(chat.panel.replyBanner.isHidden)
        XCTAssertTrue(chat.panel.question.string.isEmpty)
        XCTAssertNil(chat.unsentQuestion)
    }

    func testReplyFromAnalysisRetainsUnrelatedFindingsStatusAndSourceLabels() async throws {
        let urls = try fixtures()
        let chat = try await chat(urls.first)
        try start(chat)
        chat.includeFilesInReply([urls.other])
        try send(chat.panel.replyCancel)
        let project = try XCTUnwrap(chat.project)
        let model = chat.analysis
        let body =
            "Original overview\n[question] When is rollout?\n[decision] Wait for approval.\n[question] Which timer? [1]"
        let reference = AssistantEvidence(
            number: 1, quote: "Café", sourceRange: (project.source as NSString).range(of: "Café"),
            markerRange: (body as NSString).range(of: "[1]"))
        let analysis = AssistantConversation.Turn(question: "Analyze", answer: body, evidence: [reference])
        model.load(source: project.source, turn: analysis, project: project)
        let previous = model.findings.items
        let original = model.revision
        let answered = try XCTUnwrap(previous.firstIndex { $0.evidence.first == reference })
        let dismissed = try XCTUnwrap(previous.firstIndex { $0.kind == .decision })
        let reviewed = try XCTUnwrap(previous.firstIndex { $0.kind == .question })
        model.mark(dismissed, .dismissed, revision: original)
        model.mark(reviewed, .reviewed, revision: original)
        chat.panel.question.string = ""
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: chat.panel.question))
        model.perform(.reply, at: answered, revision: original)
        XCTAssertFalse(chat.panel.replyBanner.isHidden)
        chat.panel.question.string = answer
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: chat.panel.question))
        let response = try json([change(1), change(2), change(2, before: "Café", after: "Café (seconds)")])
        chat.services.localProposal = { prompt in
            XCTAssertTrue(prompt.contains(String(format: replyString("origin"), 2)))
            return response
        }
        try send(chat.panel.submit)
        try await wait { chat.panel.ready }
        XCTAssertNotEqual(model.revision, original)
        XCTAssertEqual(model.findings.summary, "Original overview")
        var expected = previous
        expected[answered].suggestedResolution = try XCTUnwrap(model.findings.items.first?.proposalBatch)
        XCTAssertEqual(Array(model.findings.items.dropFirst(3)), expected)
        XCTAssertEqual(model.status, [dismissed + 3: .dismissed, reviewed + 3: .reviewed])
        XCTAssertEqual(model.visible.count, model.total)
        XCTAssertEqual(model.selection, 0)
        let first = try XCTUnwrap(model.findings.items.first?.evidence.first)
        let second = try XCTUnwrap(model.findings.items.dropFirst().first?.evidence.first)
        XCTAssertEqual(model.proposals(for: first).count, 1)
        XCTAssertEqual(model.proposals(for: second).count, 2)
        XCTAssertEqual(model.findings.fileLabel(for: first), "1 · Timer.md")
        XCTAssertEqual(model.findings.fileLabel(for: second), "2 · Timer.md")
        XCTAssertEqual(model.findings.fileLabel(for: reference), "2 · Timer.md")
        model.mark(2, .dismissed, revision: model.revision)
        XCTAssertEqual(model.proposals(for: second).count, 1)
        model.mark(1, .reviewed, revision: model.revision)
        XCTAssertTrue(model.proposals(for: second).isEmpty)
    }

    func testCancellingNeverTransfersTheTypedAnswerToAnotherSource() async throws {
        let urls = try fixtures()
        let chat = try await chat(urls.first)
        try start(chat)
        try send(chat.panel.replyCancel)
        XCTAssertTrue(chat.panel.replyBanner.isHidden)
        XCTAssertEqual(chat.panel.question.string, answer)
        XCTAssertNil(chat.unsentQuestion)
        chat.useContext("Other notes", for: .notes)
        XCTAssertTrue(chat.panel.question.string.isEmpty)
        XCTAssertFalse(chat.panel.transcript.textView.string.contains(answer))
    }

    private func mounted(_ url: URL, sessions: WritingSessions) throws -> ReaderWindow {
        let controller = try ReaderWindow(url: url)
        controller.writingSessions = sessions
        controller.onEditMarkdown = { _, _, _ in }
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1160, height: 700))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return controller
    }

    private func reviewEdits(in owner: ReaderWindow, including other: URL) async throws -> ReviewAssistant {
        // The review below supplies its own proposals. An initial provider scan
        // must not change the active review while its approval sheet is open.
        let suite = UUID().uuidString
        owner.assistantServices.defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        owner.assistantServices.availability = { .available }
        #if !APP_STORE
            owner.assistantServices.discover = { [] }
        #endif
        XCTAssertTrue(owner.performShortcut(.ask("")))
        let assistant = try XCTUnwrap(owner.activeAssistant)
        try await wait { assistant.panel.ready }
        try start(assistant)
        assistant.includeFilesInReply([other])
        let project = try XCTUnwrap(assistant.project)
        let question = AssistantFindings.Item(kind: .question, text: "Which unit?", evidence: [])
        let reply = try XCTUnwrap(AssistantReply(question, source: project.source, canEdit: true))
        let output = try reply.review(
            json([change(1), change(2), change(2, before: "Café", after: "Café (seconds)")]),
            answer: answer, source: project.source, project: project)
        let model = assistant.analysis
        model.reviewProposals(output.turn, source: project.source, project: project, partial: output.partial)
        return assistant
    }

    func testChangingAnotherSourceWhileReviewingAnEditKeepsTheWarningVisible() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit sheets require a desktop session.")
        _ = NSApplication.shared
        let urls = try fixtures()
        let sessions = WritingSessions()
        let owner = try mounted(urls.first, sessions: sessions)
        var sibling: ReaderWindow?
        defer {
            owner.onOpenSourceTab = nil
            sibling?.close()
            owner.close()
        }
        owner.onOpenSourceTab = { [weak self] url in
            sibling = try? self?.mounted(url, sessions: sessions)
            return sibling
        }
        let assistant = try await reviewEdits(in: owner, including: urls.other)
        let model = assistant.analysis
        model.perform(.propose, at: 0, revision: model.revision)
        let target = try XCTUnwrap(sibling)
        let window = try XCTUnwrap(target.window)
        try await wait { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let controls = descendants(try XCTUnwrap(sheet.contentView))
        let apply = try XCTUnwrap(
            controls.compactMap { $0 as? NSButton }.first { $0.title == assistantString("Apply Edit") })
        let changed = Data("La durée doit être confirmée.".utf8)
        try changed.write(to: urls.other)
        apply.performClick(nil)
        XCTAssertTrue(model.stale)
        XCTAssertTrue(window.attachedSheet === sheet)
        XCTAssertFalse(apply.isEnabled)
        XCTAssertTrue(
            controls.compactMap { $0 as? NSTextField }.contains {
                !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == overviewString("staleHint")
            })
        try await captureExploreWindow(sheet, named: "assistant-apply-stale")
        let cancel = try XCTUnwrap(
            controls.compactMap { $0 as? NSButton }.first { $0.title == assistantString("Cancel") })
        cancel.performClick(nil)
        try await wait { window.attachedSheet == nil }
        XCTAssertNil(target.writer)
        XCTAssertEqual(try Data(contentsOf: urls.first), Data(line.utf8))
        XCTAssertEqual(try Data(contentsOf: urls.other), changed)
    }

    func testReviewSurvivesApplyingBothOriginalAndRelatedDraftsBeforeSaving() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit sheets require a desktop session.")
        _ = NSApplication.shared
        let urls = try fixtures()
        let sessions = WritingSessions()
        let owner = try mounted(urls.first, sessions: sessions)
        var siblings = [ReaderWindow]()
        defer {
            owner.onOpenSourceTab = nil
            for sibling in siblings { sibling.close() }
            owner.close()
        }
        owner.onOpenSourceTab = { [weak self] url in
            guard let target = try? self?.mounted(url, sessions: sessions) else { return nil }
            siblings.append(target)
            return target
        }
        let assistant = try await reviewEdits(in: owner, including: urls.other)
        let project = try XCTUnwrap(assistant.project)
        let model = assistant.analysis
        let revision = model.revision
        for (index, url) in [urls.first, urls.other].enumerated() {
            model.perform(.propose, at: index, revision: revision)
            XCTAssertEqual(siblings.count, index + 1)
            let target = try XCTUnwrap(siblings.last)
            XCTAssertEqual(target.documentURL, url)
            let window = try XCTUnwrap(target.window)
            try await wait { window.attachedSheet != nil }
            let sheet = try XCTUnwrap(window.attachedSheet)
            try await captureExploreWindow(sheet, named: "assistant-apply-\(index)")
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let controls = descendants(try XCTUnwrap(sheet.contentView))
            sheet.contentView?.layoutSubtreeIfNeeded()
            let preview = try XCTUnwrap(controls.compactMap { $0 as? NSTextView }.first)
            XCTAssertTrue(preview.string.contains(fix))
            XCTAssertGreaterThanOrEqual(
                preview.visibleRect.maxY, preview.bounds.maxY - preview.textContainerInset.height,
                "The last replacement of a short edit must be visible when the sheet opens.")
            let labels = controls.compactMap { ($0 as? NSTextField)?.stringValue }
            XCTAssertTrue(labels.contains(index == 0 ? "Timer.md" : "Operations/Timer.md"))
            XCTAssertFalse(labels.contains(where: { $0.contains(urls.first.deletingLastPathComponent().path) }))
            let button = try XCTUnwrap(
                controls.compactMap { $0 as? NSButton }.first { $0.title == assistantString("Apply Edit") })
            button.performClick(nil)
            try await wait { target.writer?.hasChanges == true }
            XCTAssertTrue(target.writer?.editor.string.contains(fix) == true)
            if url == urls.other {
                XCTAssertTrue(target.writer?.editor.string.contains("🟢 Café (seconds)") == true)
            }
            XCTAssertNil(owner.writer)
            XCTAssertTrue(owner.activeAssistant === assistant)
            XCTAssertTrue(project.current)
        }
        sessions.onSave = { [weak owner] url in owner?.markdownSaved(at: url) }
        for sibling in siblings {
            let editor = try XCTUnwrap(sibling.writer)
            let undo = try XCTUnwrap(editor.editor.undoManager)
            XCTAssertTrue(undo.canUndo)
            undo.undo()
            XCTAssertFalse(editor.hasChanges)
            XCTAssertTrue(editor.editor.string.contains(line))
            XCTAssertFalse(editor.editor.string.contains("Café (seconds)"))
            undo.redo()
            XCTAssertTrue(editor.hasChanges)
        }
        XCTAssertTrue(project.current)
        for sibling in siblings.reversed() {
            let editor = try XCTUnwrap(sibling.writer)
            var saved: Bool?
            editor.save(asCopy: false) { saved = $0 }
            try await wait { saved != nil }
            XCTAssertEqual(saved, true)
            XCTAssertTrue(owner.activeAssistant === assistant)
            XCTAssertTrue(model.stale)
            XCTAssertFalse(assistant.panel.recovery.isHidden)
        }
        XCTAssertFalse(project.current)
        try send(assistant.panel.recovery)
        let fresh = try XCTUnwrap(assistant.project)
        XCTAssertTrue(fresh.current)
        XCTAssertEqual(fresh.files.count, 2)
        XCTAssertTrue(fresh.files.allSatisfy { String(decoding: $0.bytes, as: UTF8.self).contains(fix) })
        XCTAssertFalse(assistant.analysis.isAnalysis)
        XCTAssertTrue(assistant.panel.modes.isHidden)
    }

    #if !APP_STORE
        func testPrepareChangesFromCitedAnswerKeepsScopeAndOpensReview() async throws {
            try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a window session.")
            _ = NSApplication.shared
            let urls = try fixtures()
            let reader = try XCTUnwrap(ReviewAssistant(document: urls.first, markdown: nil, diff: nil, selection: line))
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            reader.services.defaults = defaults
            reader.services.availability = { .unsupported }
            reader.services.discover = { [.init(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))] }
            defaults.set(AssistantModel.external(.codex).preference, forKey: AssistantModel.defaultKey)
            reader.services.confirm = { _, _ in .alertFirstButtonReturn }
            let input = try AssistantPassage(
                url: urls.first, bytes: Data(contentsOf: urls.first), range: NSRange(0..<line.utf16.count))
            let selection = try XCTUnwrap(AssistantProject(passages: [input]))
            let host = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 420, height: 640), styleMask: [.titled], backing: .buffered,
                defer: false)
            host.isReleasedWhenClosed = false
            defer {
                reader.proposalReview?.close()
                reader.close()
                host.close()
                defaults.removePersistentDomain(forName: suite)
            }
            let view = try XCTUnwrap(reader.embedExploration(selection, question: nil, validate: { true }))
            reader.validateExploreFiles = { $0.revision == selection.revision }
            host.contentView = view
            host.setContentSize(NSSize(width: 420, height: 640))
            host.orderBack(nil)
            reader.setChatVisible(true)
            let panel = reader.panel
            let document = RelatedPassage(
                url: urls.first, bytes: input.bytes, range: input.range,
                quote: line, heading: nil, metadata: "", reason: .selection, score: 0)
            panel.transcript.setEvidence(
                EvidencePages(
                    source: document, related: [], widget: true, embedded: true,
                    presentCanvas: { _ in true }, onOpen: { _ in }))
            try await wait { panel.ready }
            let result = try json([change(1)])
            var requests = [String]()
            reader.services.answer = { prompt, _ in
                requests.append(prompt)
                if requests.count == 1 { return "A duration needs a unit. [[cite:\(self.line)]]" }
                XCTAssertFalse(panel.transcript.offersPreparation)
                XCTAssertTrue(panel.suggestEdits.isHiddenOrHasHiddenAncestor)
                XCTAssertFalse(panel.progress.isHiddenOrHasHiddenAncestor)
                XCTAssertTrue(panel.status.stringValue.contains(assistantString("proposal.progress")))
                XCTAssertEqual(panel.submit.title, assistantString("Stop"))
                try await captureExploreWindow(host, named: "explore-preparing-edits")
                return result
            }
            XCTAssertTrue(reader.prepareDraft("We use seconds. Why might this instruction confuse the cashier?"))
            try send(panel.submit)
            try await wait { panel.ready }
            XCTAssertTrue(panel.transcript.offersPreparation)
            XCTAssertFalse(panel.transcript.textView.string.contains(assistantString("View sources")))
            view.layoutSubtreeIfNeeded()
            let transcript = panel.transcript
            let text = transcript.textView
            let marker = (text.string as NSString).range(of: "[1]")
            guard marker.location != NSNotFound else { return XCTFail("The checked citation is missing") }
            let token = try XCTUnwrap(text.textStorage?.attribute(.link, at: marker.location, effectiveRange: nil))
            var navigated = false
            transcript.onCitation = { _, _ in navigated = true }
            XCTAssertTrue(transcript.textView(text, clickedOnLink: token, at: marker.location))
            XCTAssertFalse(navigated)
            let peek = try XCTUnwrap(transcript.citationPreview)
            XCTAssertTrue(peek.isShown)
            if let window = peek.contentViewController?.view.window {
                try await captureExploreWindow(window, named: "citation-preview")
            }
            peek.close()
            XCTAssertTrue(reader.prepareDraft("Don't overwrite this"))
            reader.prepareFromExplanation()
            XCTAssertEqual(panel.question.string, "Don't overwrite this")
            XCTAssertEqual(requests.count, 1)
            panel.question.string = ""
            reader.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
            reader.prepareFromExplanation()
            try await wait { panel.ready }
            XCTAssertEqual(requests.count, 2)
            let sent = try XCTUnwrap(requests.last)
            XCTAssertTrue(sent.contains("A duration needs a unit."))
            XCTAssertTrue(sent.contains("We use seconds."))
            XCTAssertTrue(sent.contains("Why might this instruction confuse the cashier?"))
            XCTAssertFalse(sent.contains("Don't overwrite this"))
            XCTAssertFalse(sent.contains("Common"))
            XCTAssertEqual(reader.proposalReview?.files.map(\.id), [urls.first])
            XCTAssertEqual(try Data(contentsOf: urls.first), input.bytes)
        }

        func testConnectedClarificationContinuesWithoutPromptForDocumentAndAdditionalFiles() async throws {
            for includeFile in [false, true] {
                let urls = try fixtures()
                let chat = try await chat(urls.first, external: true)
                let permission = AssistantPermission(provider: .codex, defaults: chat.services.defaults)
                permission.mode = .connected
                chat.services.confirm = { _, _ in
                    XCTFail("Already allowed in all chats")
                    return .cancel
                }
                try start(chat)
                if includeFile { chat.includeFilesInReply([urls.other]) }
                var prompts = [String]()
                chat.services.answer = { prompt, selected in
                    XCTAssertEqual(selected.provider, .codex)
                    prompts.append(prompt)
                    return #"{"summary":"Which environments?","changes":[]}"#
                }
                try send(chat.panel.submit)
                try await wait { chat.panel.ready }
                XCTAssertEqual(chat.panel.replyTitle.stringValue, "Which environments?")
                XCTAssertEqual(chat.panel.sharing.accessibilityValue() as? String, permission.mode.title)
                chat.panel.question.string = "Production only."
                chat.textDidChange(Notification(name: NSText.didChangeNotification, object: chat.panel.question))
                try send(chat.panel.submit)
                try await wait { chat.panel.ready }
                XCTAssertEqual(prompts.count, 2)
                let followup = try XCTUnwrap(prompts.last)
                XCTAssertTrue(followup.contains("Which environments?"))
                XCTAssertTrue(followup.contains("Production only."))
            }
        }

        func testIncludingFilesNeedsFreshConsentAndRejectsReplacementDuringApproval() async throws {
            let urls = try fixtures()
            let chat = try await chat(urls.first, external: true)
            AssistantPermission(provider: .codex, defaults: chat.services.defaults).mode = .always
            try start(chat)
            chat.includeFilesInReply([urls.other])
            var count = 0
            chat.services.confirm = { _, _ in
                count += 1
                if count == 1 { return .cancel }
                try? Data("Replaced".utf8).write(to: urls.other)
                return .alertFirstButtonReturn
            }
            try send(chat.panel.submit)
            try await wait { chat.panel.ready }
            XCTAssertEqual(count, 1)
            XCTAssertEqual(chat.panel.question.string, answer)
            try send(chat.panel.submit)
            try await wait { chat.panel.ready }
            XCTAssertEqual(count, 2)
            XCTAssertTrue(chat.analysis.stale)
            XCTAssertFalse(chat.analysis.isAnalysis)
        }

        func testExcerptApprovalCannotExpandToFullFilesOrSurviveAFileReplacement() async throws {
            let urls = try fixtures()
            let assistant = try await chat(urls.first, external: true)
            assistant.relatedRoot = { urls.first.deletingLastPathComponent() }
            AssistantPermission(provider: .codex, defaults: assistant.services.defaults).mode = .always
            let bytes = try Data(contentsOf: urls.other)
            let range = (String(decoding: bytes, as: UTF8.self) as NSString).range(of: line)
            XCTAssertTrue(assistant.includePassages([.init(url: urls.other, bytes: bytes, range: range)]))
            let panel = assistant.panel
            XCTAssertEqual(panel.heading.stringValue, proposalReviewString("excerpts"))
            var confirmations = 0
            var sent = 0
            assistant.services.confirm = { _, _ in
                confirmations += 1
                if confirmations == 1 { return .cancel }
                if confirmations == 3 { try? Data("Changed".utf8).write(to: urls.other) }
                return .alertFirstButtonReturn
            }
            assistant.services.answer = { prompt, _ in
                sent += 1
                XCTAssertTrue(prompt.contains(self.line))
                XCTAssertFalse(prompt.contains("Common"))
                XCTAssertFalse(prompt.contains("Café"))
                return "Please specify the unit."
            }
            XCTAssertTrue(assistant.prepareDraft("Check this setting"))
            try send(panel.submit)
            try await wait { panel.ready }
            XCTAssertEqual(panel.question.string, "Check this setting")
            XCTAssertEqual(sent, 0)
            try send(panel.submit)
            try await wait { panel.ready }
            XCTAssertEqual(sent, 1)
            XCTAssertTrue(assistant.prepareDraft("Any other issues?"))
            try send(panel.submit)
            try await wait { panel.ready }
            XCTAssertEqual(confirmations, 3)
            XCTAssertEqual(sent, 1)
            XCTAssertTrue(assistant.analysis.stale)
            XCTAssertTrue(panel.recovery.isHidden)
        }
    #endif

    func testDocumentApprovalIsBoundToOneDispatchAndExactWording() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit sheets require a desktop session.")
        _ = NSApplication.shared
        let urls = try fixtures()
        let sessions = WritingSessions()
        defer { withExtendedLifetime(sessions) {} }
        let owner = try mounted(urls.first, sessions: sessions)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        let reply = try XCTUnwrap(AssistantReply(question: "Which unit?", anchor: line, canEdit: true))
        let result = try reply.review(json([change(1)]), answer: answer, source: line, project: nil)
        let model = AssistantOverview()
        model.canEdit = true
        model.reviewProposals(result.turn, source: line, project: nil, partial: false)
        let session = AssistantProposalSession()
        var dispatched = false
        model.onAction = { action in
            guard case .replace(let passage, let replacement) = action else { return XCTFail("Unexpected action") }
            XCTAssertFalse(session.approvedSelection(at: urls.other, item: passage, replacement: replacement))
            XCTAssertFalse(session.approvedSelection(at: urls.first, item: passage, replacement: replacement + "!"))
            XCTAssertTrue(session.approvedSelection(at: urls.first, item: passage, replacement: replacement))
            XCTAssertFalse(session.approvedSelection(at: urls.first, item: passage, replacement: replacement))
            dispatched = true
        }
        session.review(
            model: model, index: 0, project: nil, document: urls.first, source: line, provider: .onDevice, on: window
        ) { _ in true }
        let preview = try XCTUnwrap(session.sheet)
        XCTAssertFalse(preview.allowsSelection)
        XCTAssertTrue(preview.canConfirm)
        XCTAssertFalse(dispatched)
        preview.close(.OK)
        try await wait { dispatched }
    }

    func testCombinedPreviewAppliesOnlySelectedHunksToSiblingDrafts() async throws {
        try await reviewTogether(saveFirst: false)
    }

    func testCombinedPreviewCanSaveOneFileThenReviewTheRemainingProposal() async throws {
        try await reviewTogether(saveFirst: true)
    }

    func testAtlasPilotAnswerReviewSaveAndRecheckBothSources() async throws {
        try await reviewTogether(saveFirst: false, atlas: true)
    }

    func testAtlasCommentsToReviewedDraftsAndRecheck() async throws {
        try await reviewTogether(saveFirst: false, atlas: true, fromComments: true)
    }

    private func reviewTogether(saveFirst: Bool, atlas: Bool = false, fromComments: Bool = false) async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit sheets require a desktop session.")
        _ = NSApplication.shared
        var urls = try fixtures()
        if atlas {
            let origin = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas/product")
            let folder = urls.first.deletingLastPathComponent()
            urls = (folder.appendingPathComponent("clarity.md"), folder.appendingPathComponent("settings.md"))
            for file in [urls.first, urls.other] {
                try FileManager.default.copyItem(at: origin.appendingPathComponent(file.lastPathComponent), to: file)
            }
        }
        let sessions = WritingSessions()
        func mounted(_ url: URL) throws -> ReaderWindow {
            let controller = try ReaderWindow(url: url)
            controller.writingSessions = sessions
            controller.onEditMarkdown = { _, _, _ in }
            let window = try XCTUnwrap(controller.window)
            window.setContentSize(NSSize(width: 1080, height: 675))
            window.makeKeyAndOrderFront(nil)
            return controller
        }
        let owner = try mounted(urls.first)
        var siblings = [ReaderWindow]()
        defer {
            owner.onOpenSourceTab = nil
            for sibling in siblings { sibling.close() }
            owner.close()
        }
        sessions.onSave = { [weak owner] url in owner?.markdownSaved(at: url) }
        owner.onOpenSourceTab = { url in
            guard let target = try? mounted(url) else { return nil }
            siblings.append(target)
            return target
        }
        XCTAssertTrue(owner.performShortcut(.ask("")))
        let assistant = try XCTUnwrap(owner.activeAssistant)
        try await wait { assistant.panel.ready }
        assistant.services.defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        assistant.services.availability = { .available }
        #if !APP_STORE
            assistant.services.discover = { [] }
        #endif
        assistant.rescan()
        try await wait { assistant.panel.ready }
        assistant.panel.providers.selectItem(withTitle: AssistantModel.onDevice.title)
        try send(assistant.panel.providers)
        let original = "The request timeout is measured in seconds."
        let setting = "The request timeout is 30 seconds."
        let json = try json(
            atlas
                ? [
                    change(1), change(2, before: original, after: setting),
                    change(2, before: "Set the export timeout to 20 seconds.", after: "Hidden"),
                ] : [change(1), change(2), change(2, before: "Café", after: "Hidden")])
        if fromComments {
            owner.openedProjectRoot = urls.first.deletingLastPathComponent()
            for (file, question) in [
                (urls.first, "Which unit does the gateway use?"), (urls.other, "State the approved duration."),
            ] {
                let text = try String(contentsOf: file, encoding: .utf8)
                let source = ReviewSource(digest: PassageAnchor.fingerprint(text), range: nil)
                var note = ReviewNote(anchor: .document, comment: question, source: source, isDocument: true)
                note.author = .local
                let store = ReviewStore(document: file)
                let hidden = ReviewNote(
                    anchor: .document, comment: "Not shared with the provider", source: source, isDocument: true)
                try store.update { $0 = [note, hidden] }
                addTeardownBlock { _ = try? store.update { $0.removeAll() } }
            }
            assistant.services.localProposal = { prompt in
                XCTAssertTrue(prompt.contains("Which unit does the gateway use?"))
                XCTAssertTrue(prompt.contains("State the approved duration."))
                XCTAssertFalse(prompt.contains("Not shared with the provider"))
                return json
            }
            owner.showWorkspace(.comments)
            let collection = owner.commentsWorkspace
            try await wait { collection.items.count == 4 }
            try await captureExploreWindow(try XCTUnwrap(owner.window), named: "atlas-comment-review")
            let items = collection.items.filter { !$0.note.comment.hasPrefix("Not shared") }
            XCTAssertEqual(items.count, 2)
            try XCTUnwrap(collection.onAssistant)(items)
            XCTAssertEqual(owner.workspaceDestination, .work)
            try await wait { assistant.proposalReview != nil }
        } else {
            try start(assistant)
            assistant.includeFilesInReply([urls.other])
            assistant.services.localProposal = { _ in json }
            try send(assistant.panel.submit)
            try await wait { assistant.panel.ready }
            assistant.reviewProposals(at: 0)
        }
        let project = try XCTUnwrap(assistant.project)
        let cancelled = try XCTUnwrap(assistant.proposalReview)
        XCTAssertTrue(cancelled.allowsSelection)
        cancelled.selected = [1]
        if fromComments {
            XCTAssertEqual(cancelled.commentTopic, "")
            cancelled.commentTopic = "Discarded private topic"
        } else {
            XCTAssertNil(cancelled.commentTopic)
        }
        cancelled.close()
        try await wait { assistant.proposalReview == nil }
        XCTAssertTrue(siblings.isEmpty)
        assistant.reviewProposals(at: 0)
        let preview = try XCTUnwrap(assistant.proposalReview)
        XCTAssertEqual(preview.selected, [1], "Coming back must not silently select rejected edits")
        XCTAssertEqual(preview.files.map(\.id), [urls.first, urls.other])
        XCTAssertEqual(preview.files[1].hunks.count, 2)
        if fromComments {
            XCTAssertEqual(preview.commentTopic, "")
            preview.commentTopic = "Gateway timing discussion"
            let discussion = try XCTUnwrap(preview.discussion)
            XCTAssertEqual(discussion.title, ReaderWorkspaceDestination.comments.title)
            XCTAssertTrue(discussion.text.contains("Which unit does the gateway use?"))
            XCTAssertTrue(discussion.text.contains("State the approved duration."))
            XCTAssertFalse(discussion.text.contains("Not shared with the provider"))
        } else {
            XCTAssertTrue(preview.summary.contains(answer))
        }
        preview.selected = saveFirst ? [0] : [0, 1]
        preview.close(.OK)
        try await wait { siblings.first?.writer?.hasChanges == true }
        if saveFirst {
            XCTAssertEqual(siblings.count, 1)
            let writer = try XCTUnwrap(siblings.first?.writer)
            var saved: Bool?
            writer.save(asCopy: false) { saved = $0 }
            try await wait { saved != nil }
            XCTAssertEqual(saved, true)
            XCTAssertTrue(assistant.project?.current == true)
            XCTAssertFalse(assistant.analysis.stale)
            XCTAssertNotNil(owner.reviewContent, "Saving a sibling draft keeps the remaining proposals open")
            assistant.reviewProposals(at: 0)
            let remaining = try XCTUnwrap(assistant.proposalReview)
            XCTAssertEqual(remaining.files.map(\.id), [urls.other])
            XCTAssertEqual(remaining.selected, [0, 1], "A different revision must not inherit unrelated indices")
            remaining.selected = [0]
            remaining.close(.OK)
        }
        try await wait { siblings.count == 2 && siblings[1].writer?.hasChanges == true }
        let second = try XCTUnwrap(siblings[1].writer)
        if atlas {
            let first = try XCTUnwrap(siblings[0].writer)
            XCTAssertTrue(first.editor.string.contains(fix))
            XCTAssertTrue(second.editor.string.contains(setting))
            XCTAssertTrue(second.editor.string.contains("Set the export timeout to 20 seconds."))
            XCTAssertFalse(second.editor.string.contains("Hidden"))
            if fromComments {
                for (file, replacement) in [(urls.first, fix), (urls.other, setting)] {
                    let notes = try ReviewStore(document: file).load()
                    XCTAssertEqual(notes.count, 2)
                    XCTAssertEqual(notes.first?.author, .local)
                    XCTAssertEqual(notes.first?.topic, "Gateway timing discussion")
                    XCTAssertEqual(notes.first?.acceptedEdits.map(\.after), [replacement])
                    XCTAssertNil(notes.last?.acceptedSuggestion)
                    XCTAssertNil(notes.last?.topic)
                }
            }
            if fromComments {
                let group = try XCTUnwrap(first.guidance?.group)
                XCTAssertTrue(second.guidance?.group === group)
                XCTAssertEqual(Set(group.pending), [urls.first, urls.other])
                XCTAssertTrue(group.checked.isEmpty)
                let bar = try XCTUnwrap(
                    first.host?.titlebarAccessoryViewControllers.compactMap { $0.view as? NSStackView }
                        .flatMap(\.arrangedSubviews).first { $0.identifier?.rawValue == "DraftGuidanceAction" }
                        as? NSButton)
                XCTAssertFalse(bar.isHidden)
                XCTAssertEqual(bar.title, assistantDecisionString("save", 2))
                try send(bar)
                try await wait { !group.busy }
                XCTAssertEqual(group.checked, [urls.first, urls.other])
                XCTAssertTrue(group.pending.isEmpty)
                XCTAssertTrue(group.skipped.isEmpty)
                let approvedBytes = try Data(contentsOf: urls.other)
                let undo = try XCTUnwrap(second.editor.undoManager)
                second.editor.breakUndoCoalescing()
                XCTAssertTrue(
                    second.editor.insertLiteral(
                        "!", replacing: NSRange(location: second.editor.string.utf16.count, length: 0)))
                second.editor.breakUndoCoalescing()
                XCTAssertEqual(group.checked, [urls.first])
                XCTAssertEqual(group.skipped, [urls.other])
                undo.undo()
                try await wait { !group.busy }
                XCTAssertFalse(second.hasChanges)
                XCTAssertEqual(group.checked, [urls.first, urls.other])
                XCTAssertTrue(group.skipped.isEmpty)
                XCTAssertEqual(second.guidance?.status, .saved)
                XCTAssertEqual(try Data(contentsOf: urls.other), approvedBytes)
                try await checkReturningToSavedDraft(
                    first, action: bar, sibling: urls.other, approvedBytes: approvedBytes)
            } else {
                for writer in [first, second] {
                    var saved: Bool?
                    writer.save(asCopy: false) { saved = $0 }
                    try await wait { saved != nil }
                    XCTAssertEqual(saved, true)
                }
            }
            XCTAssertTrue(assistant.analysis.stale)
            try send(assistant.panel.recovery)
            let current = try XCTUnwrap(assistant.project)
            XCTAssertTrue(current.current)
            XCTAssertEqual(current.files.map(\.url), [urls.first, urls.other])
            if fromComments {
                let root = urls.first.deletingLastPathComponent()
                let files = zip(project.files, current.files).map { old, saved in
                    PullUpdateFile(
                        path: old.url.lastPathComponent, original: String(decoding: old.bytes, as: UTF8.self),
                        current: String(decoding: saved.bytes, as: UTF8.self))
                }
                let publish = PullUpdatePreview(
                    root: root, files: files, selection: [0], repository: "team/guide", number: 5, branch: "docs",
                    head: String(repeating: "a", count: 40), login: "alex", email: "alex@example.invalid",
                    pendingCommit: nil, pendingMessage: nil,
                    base: .init(ref: "main", sha: String(repeating: "b", count: 40), repo: .init(name: "team/guide")))
                let scope = CommitTopics.Scope(folder: root, requested: "Gateway timing discussion")
                let selection = CommitTopics(publish, scope: scope).applying(to: publish)
                XCTAssertEqual(selection.topics.count, 1)
                XCTAssertEqual(selection.topics.first?.edits.map(\.replacement), [fix, setting])
                XCTAssertFalse(selection.message.contains("Gateway timing discussion"))
                XCTAssertEqual(try selection.topicFiles().map(\.current), files.map(\.current))
            }
            var rechecked = false
            let expected = fix
            assistant.services.localAnswer = { prompt in
                XCTAssertTrue(prompt.contains(expected))
                XCTAssertTrue(prompt.contains(setting))
                XCTAssertFalse(prompt.contains(original))
                XCTAssertFalse(prompt.contains("Gateway timing discussion"))
                XCTAssertEqual(prompt.contains("> " + expected), fromComments)
                XCTAssertEqual(prompt.contains("> " + setting), fromComments)
                rechecked = true
                return "Both say 30 seconds. [[cite:" + expected + "]] [[cite:" + setting + "]]"
            }
            if fromComments {
                let recheck = try XCTUnwrap(assistant.panel.suggestions.arrangedSubviews.first as? NSButton)
                XCTAssertEqual(recheck.title, assistantDecisionString("recheck"))
                XCTAssertFalse(rechecked)
                try send(recheck)
            } else {
                assistant.panel.question.string = "Did I fix both request timeout instructions?"
                assistant.textDidChange(
                    Notification(name: NSText.didChangeNotification, object: assistant.panel.question))
                try send(assistant.panel.submit)
            }
            try await wait { assistant.panel.ready }
            XCTAssertTrue(rechecked)
            XCTAssertTrue(assistant.panel.transcript.textView.string.contains("Both say 30 seconds."))
            return
        }
        XCTAssertTrue(second.editor.string.contains(fix))
        XCTAssertTrue(second.editor.string.contains("Café"))
        XCTAssertFalse(second.editor.string.contains("Hidden"))
        XCTAssertEqual(try Data(contentsOf: urls.other), project.files[1].bytes)
        second.editor.undoManager?.undo()
        XCTAssertFalse(second.hasChanges)
        XCTAssertTrue(second.editor.string.contains(line))
        if !saveFirst {
            let first = try XCTUnwrap(siblings[0].writer)
            let group = try XCTUnwrap(first.guidance?.group)
            XCTAssertEqual(group.skipped, [urls.other])
            XCTAssertEqual(group.pending, [urls.first])
            try Data("Changed on disk".utf8).write(to: urls.other)
            group.advance(from: first, review: false)
            try await wait { !group.busy }
            XCTAssertEqual(group.conflicts, [urls.other])
            XCTAssertEqual(try Data(contentsOf: urls.first), project.files[0].bytes)
            try project.files[1].bytes.write(to: urls.other)
            group.advance(from: first, review: false)
            try await wait { !group.busy }
            XCTAssertEqual(group.checked, [urls.first])
            XCTAssertEqual(group.skipped, [urls.other])
            XCTAssertEqual(try Data(contentsOf: urls.other), project.files[1].bytes)
            XCTAssertEqual(try Data(contentsOf: urls.first), Data(fix.utf8))
        }
    }

    private func checkReturningToSavedDraft(
        _ writer: WritingWindow, action: NSButton, sibling: URL, approvedBytes: Data
    ) async throws {
        let guidance = try XCTUnwrap(writer.guidance)
        let group = try XCTUnwrap(guidance.group)
        let saved = group.checked
        let external = Data("Edited outside the app.".utf8)
        try external.write(to: sibling)
        guidance.revalidateSavedFiles()
        XCTAssertEqual(guidance.status, .saved, "Returning to the tab should not flash a progress bar")
        try await wait { group.conflicts == [sibling] }
        XCTAssertEqual(group.checked, saved.subtracting([sibling]))
        XCTAssertFalse(action.isHidden)
        XCTAssertEqual(action.title, decisionString("retry"))

        // A foreground retry supersedes any still-running focus check. It
        // must never overwrite the new text to make the check pass.
        guidance.revalidateSavedFiles()
        try send(action)
        try await wait { !group.busy }
        XCTAssertEqual(group.conflicts, [sibling])
        XCTAssertEqual(try Data(contentsOf: sibling), external)
        try approvedBytes.write(to: sibling)
        guidance.revalidateSavedFiles()
        try await wait { group.conflicts.isEmpty && group.checked == saved }
        XCTAssertTrue(action.isHidden || action.title != decisionString("retry"))
    }
}
