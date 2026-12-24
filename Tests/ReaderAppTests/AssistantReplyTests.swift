import AppKit
import CoreGraphics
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
        XCTAssertEqual(Array(model.findings.items.dropFirst(3)), previous)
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

    func testReviewSurvivesApplyingBothOriginalAndRelatedDraftsBeforeSaving() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit sheets require a desktop session.")
        _ = NSApplication.shared
        let urls = try fixtures()
        let sessions = WritingSessions()
        func mounted(_ url: URL) throws -> ReaderWindow {
            let controller = try ReaderWindow(url: url)
            controller.writingSessions = sessions
            controller.onEditMarkdown = { _, _, _ in }
            let window = try XCTUnwrap(controller.window)
            window.setContentSize(NSSize(width: 1160, height: 700))
            window.makeKeyAndOrderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            return controller
        }
        let owner = try mounted(urls.first)
        var siblings = [ReaderWindow]()
        defer {
            owner.onOpenSourceTab = nil
            for sibling in siblings { sibling.close() }
            owner.close()
        }
        owner.onOpenSourceTab = { url in
            guard let target = try? mounted(url) else { return nil }
            siblings.append(target)
            return target
        }
        XCTAssertTrue(owner.performShortcut(.ask("")))
        let assistant = try XCTUnwrap(owner.activeAssistant)
        try await wait { assistant.panel.ready }
        try start(assistant)
        assistant.includeFilesInReply([urls.other])
        let project = try XCTUnwrap(assistant.project)
        let question = AssistantFindings.Item(kind: .question, text: "Which unit?", evidence: [])
        let reply = try XCTUnwrap(AssistantReply(question, source: project.source, canEdit: true))
        let output = try reply.review(
            json([change(1), change(2), change(2, before: "Café", after: "Café (seconds)")]),
            answer: answer, source: project.source, project: project)
        let model = assistant.analysis
        model.reviewProposals(output.turn, source: project.source, project: project, partial: output.partial)
        let revision = model.revision
        for (index, url) in [urls.first, urls.other].enumerated() {
            model.perform(.propose, at: index, revision: revision)
            XCTAssertEqual(siblings.count, index + 1)
            let target = try XCTUnwrap(siblings.last)
            XCTAssertEqual(target.documentURL, url)
            let window = try XCTUnwrap(target.window)
            try await wait { window.attachedSheet != nil }
            let sheet = try XCTUnwrap(window.attachedSheet)
            window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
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
        func testIncludingFilesNeedsFreshConsentAndRejectsReplacementDuringApproval() async throws {
            let urls = try fixtures()
            let chat = try await chat(urls.first, external: true)
            AssistantPermission(provider: .codex, defaults: chat.services.defaults).mode = .connected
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
            AssistantPermission(provider: .codex, defaults: assistant.services.defaults).mode = .connected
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

    func testCombinedPreviewAppliesOnlySelectedHunksToSiblingDrafts() async throws {
        try await reviewTogether(saveFirst: false)
    }

    func testCombinedPreviewCanSaveOneFileThenReviewTheRemainingProposal() async throws {
        try await reviewTogether(saveFirst: true)
    }

    func testAtlasPilotAnswerReviewSaveAndRecheckBothSources() async throws {
        try await reviewTogether(saveFirst: false, atlas: true)
    }

    private func reviewTogether(saveFirst: Bool, atlas: Bool = false) async throws {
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
        try start(assistant)
        assistant.includeFilesInReply([urls.other])
        let project = try XCTUnwrap(assistant.project)
        let original = "The request timeout is measured in seconds."
        let setting = "The request timeout is 30 seconds."
        let json = try json(
            atlas
                ? [
                    change(1), change(2, before: original, after: setting),
                    change(2, before: "Set the export timeout to 20 seconds.", after: "Hidden"),
                ] : [change(1), change(2), change(2, before: "Café", after: "Hidden")])
        assistant.services.localProposal = { _ in json }
        try send(assistant.panel.submit)
        try await wait { assistant.panel.ready }
        assistant.reviewProposals(at: 0)
        let cancelled = try XCTUnwrap(assistant.proposalReview)
        cancelled.close()
        try await wait { assistant.proposalReview == nil }
        XCTAssertTrue(siblings.isEmpty)
        assistant.reviewProposals(at: 0)
        let preview = try XCTUnwrap(assistant.proposalReview)
        XCTAssertEqual(preview.files.map(\.id), [urls.first, urls.other])
        XCTAssertEqual(preview.files[1].hunks.count, 2)
        XCTAssertTrue(preview.summary.contains(answer))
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
            for writer in [first, second] {
                var saved: Bool?
                writer.save(asCopy: false) { saved = $0 }
                try await wait { saved != nil }
                XCTAssertEqual(saved, true)
            }
            XCTAssertTrue(assistant.analysis.stale)
            try send(assistant.panel.recovery)
            let current = try XCTUnwrap(assistant.project)
            XCTAssertTrue(current.current)
            XCTAssertEqual(current.files.map(\.url), [urls.first, urls.other])
            var rechecked = false
            let expected = fix
            assistant.services.localAnswer = { prompt in
                XCTAssertTrue(prompt.contains(expected))
                XCTAssertTrue(prompt.contains(setting))
                XCTAssertFalse(prompt.contains(original))
                rechecked = true
                return "Both say 30 seconds. [[cite:" + expected + "]] [[cite:" + setting + "]]"
            }
            assistant.panel.question.string = "Did I fix both request timeout instructions?"
            assistant.textDidChange(Notification(name: NSText.didChangeNotification, object: assistant.panel.question))
            try send(assistant.panel.submit)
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
    }
}
