import AppKit
import CryptoKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ReviewAssistantTests: XCTestCase {
    private let document = URL(fileURLWithPath: "/private/project/Example.md")

    private func press(_ control: NSControl) throws {
        XCTAssertTrue(control.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
    }

    private func press(_ control: NSMenuItem) throws {
        XCTAssertTrue(control.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
    }

    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<200 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("No UI update")
    }

    private func type(_ text: String, in chat: ReviewAssistant) {
        chat.panel.question.string = text
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: chat.panel.question))
    }

    func testAnalysisRequiresAnExplicitRequestAndKeepsASeparateReview() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        var prompts = [String]()
        chat.services.localAnswer = { text in
            prompts.append(text)
            return "[task] Ship [[cite:Deploy Friday.]]"
        }
        let panel = chat.panel
        type("Which day?", in: chat)
        try press(panel.submit)
        try await wait { panel.ready }
        XCTAssertFalse(chat.analysis.isAnalysis)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertFalse(prompts[0].contains("Private document"))
        XCTAssertFalse(panel.transcript.textView.string.contains(assistantString("local.analysis")))
        XCTAssertFalse(panel.transcript.textView.string.contains("[[cite:"))
        try press(try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton))
        try await wait { panel.ready }
        XCTAssertEqual(prompts.count, 2)
        XCTAssertTrue(prompts[1].contains(assistantString("local.analysis")))
        XCTAssertFalse(prompts[1].contains("Which day?"))
        XCTAssertTrue(chat.analysis.isAnalysis)
        XCTAssertEqual(chat.analysis.total, 1)
        XCTAssertEqual(chat.analysis.findings.items.first?.evidence.first?.quote, "Deploy Friday.")
        chat.analysis.mark(0, .reviewed, revision: chat.analysis.revision)
        type("Any more?", in: chat)
        try press(panel.submit)
        try await wait { panel.ready }
        XCTAssertTrue(
            prompts.last?.contains(String(format: assistantString("Remaining findings: %ld of %ld."), 0, 1)) == true)
        XCTAssertTrue(chat.analysis.isAnalysis)
        XCTAssertEqual(chat.analysis.remaining, 0)
    }

    func testSwitchingScopeRestoresOnlyTheExactSelectionReview() async throws {
        let chat = try await localChat(markdown: "Pilot: Deploy Friday.\nMain: Deploy Friday.")
        defer { chat.close() }
        var calls = 0
        chat.services.localAnswer = { _ in
            calls += 1
            return "[task] Pilot [[cite:Deploy Friday.]]"
        }
        let panel = chat.panel
        try press(XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton))
        try await wait { panel.ready && chat.analysis.total == 1 }
        chat.analysis.mark(0, .reviewed, revision: chat.analysis.revision)
        panel.source.selectItem(withTitle: assistantString("Document"))
        try press(panel.source)
        XCTAssertFalse(chat.analysis.isAnalysis)
        chat.preferSelection()
        XCTAssertEqual(chat.analysis.total, 1)
        XCTAssertEqual(chat.analysis.remaining, 0)
        // A new range with identical text is a different passage.
        XCTAssertTrue(chat.replaceSelection("Deploy Friday."))
        XCTAssertFalse(chat.analysis.isAnalysis)
        XCTAssertTrue(panel.reviewDisclosure.isHidden)
        XCTAssertFalse(chat.sharedContent.contains("Pilot"))
        XCTAssertEqual(calls, 1)
    }

    func testOnDeviceRequestRechecksTheSelectionBeforeGenerationStarts() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        var selection = "Deploy Friday."
        chat.currentSource = { _ in selection }
        type("Which day?", in: chat)
        try press(chat.panel.submit)
        selection = "Deploy Monday."
        try await wait { chat.panel.ready }
        XCTAssertTrue(chat.analysis.stale)
        XCTAssertEqual(chat.panel.question.string, "Which day?")
        XCTAssertFalse(chat.panel.submit.isEnabled)
    }

    func testRetryAfterSourceChangeCannotReuseTheFailedTurn() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        var selection = "Deploy Friday."
        var calls = 0
        chat.currentSource = { _ in selection }
        chat.services.localAnswer = { _ in
            calls += 1
            throw AppleAssistant.Failure.busy
        }
        type("Which day?", in: chat)
        try press(chat.panel.submit)
        try await wait { chat.panel.ready }
        XCTAssertEqual(chat.panel.recovery.title, pullRequestString("retry"))
        selection = "Deploy Monday."
        try press(chat.panel.recovery)
        try await wait { chat.panel.ready }
        XCTAssertTrue(chat.analysis.stale)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(chat.panel.question.string, "Which day?")
    }

    func testStaleTeamDecisionDirectsReaderBackToTheDiscussionWithoutSending() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: file) }
        try "Ask the duty manager.".write(to: file, atomically: true, encoding: .utf8)
        let project = try XCTUnwrap(AssistantProject([file]))
        let chat = try await localChat()
        defer { chat.close() }
        let panel = chat.panel
        var checked = false
        chat.proposeDecision(question: "Who signs?", answer: "The regional manager.", project: project) {
            checked = true
            XCTAssertEqual(panel.status.stringValue, decisionString("waiting"))
            XCTAssertEqual(panel.progress.accessibilityLabel(), panel.status.stringValue)
            return false
        }
        try await wait { checked && panel.ready }
        XCTAssertTrue(chat.analysis.stale)
        XCTAssertEqual(panel.status.stringValue, decisionString("stale"))
        XCTAssertTrue(panel.recovery.isHidden)
        XCTAssertTrue(panel.progress.isHidden)
        XCTAssertFalse(panel.submit.isEnabled)
        XCTAssertTrue(panel.question.string.isEmpty)
        XCTAssertTrue(panel.transcript.textView.string.isEmpty)
    }

    func testStaleSelectedCommentsCannotRefreshToEveryComment() async throws {
        for scope in [ReviewAssistant.Scope.notes, .feedback] {
            let chat = try await localChat()
            defer { chat.close() }
            var current = true
            var calls = 0
            chat.currentSource = { $0 == scope ? "Unrelated comment" : nil }
            chat.services.localAnswer = { prompt in
                calls += 1
                XCTAssertTrue(prompt.contains("Which timer?"))
                XCTAssertFalse(prompt.contains("Unrelated comment"))
                return "Please name the timer."
            }
            chat.discussFeedback("Which timer?", scope: scope) { current }
            try await wait { calls == 1 && chat.panel.ready }
            type("What changed?", in: chat)
            current = false
            chat.revalidateSources()
            XCTAssertTrue(chat.analysis.stale)
            XCTAssertTrue(chat.panel.recovery.isHidden)
            XCTAssertEqual(chat.panel.status.stringValue, workspaceAction("changed"))
            XCTAssertEqual(chat.panel.question.string, "What changed?")
            XCTAssertFalse(chat.panel.submit.isEnabled)
            XCTAssertFalse(chat.sharedContent.contains("Unrelated comment"))
            XCTAssertEqual(calls, 1)
        }
    }

    func testEditedDecisionSurvivesInvalidationOnlyInItsOriginalChat() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let policy = directory.appendingPathComponent("Policy.md")
        let schedule = directory.appendingPathComponent("Schedule.md")
        try "Contact the deputy on weekends.".write(to: schedule, atomically: true, encoding: .utf8)

        for staleDuringGeneration in [false, true] {
            try "Ask the duty manager.".write(to: policy, atomically: true, encoding: .utf8)
            let project = try XCTUnwrap(AssistantProject([policy]))
            let chat = try await localChat()
            defer { chat.close() }
            let panel = chat.panel
            var requests = 0
            chat.services.localProposal = { _ in
                requests += 1
                try await Task.sleep(for: .seconds(30))
                return "Unexpected completion"
            }
            chat.proposeDecision(question: "Who signs?", answer: "The regional manager.", project: project) {
                requests == 0 || staleDuringGeneration
            }
            try await wait { requests == 1 }
            try press(panel.submit)
            XCTAssertEqual(panel.question.string, "The regional manager.")
            let text = "    - 📆 Et le week-end ?\n"
            let selection = (text as NSString).range(of: "week-end")
            type(text, in: chat)
            panel.question.setSelectedRange(selection)
            chat.includeFilesInReply([schedule])
            XCTAssertTrue(chat.sharedContent.contains("Contact the deputy on weekends."))
            try press(panel.submit)
            if staleDuringGeneration {
                try await wait { requests == 2 }
                try "Ask the director.".write(to: policy, atomically: true, encoding: .utf8)
                chat.savedProjectFile(policy)
            }
            try await wait { panel.ready }
            XCTAssertTrue(chat.analysis.stale)
            XCTAssertEqual(requests, staleDuringGeneration ? 2 : 1)
            XCTAssertEqual(panel.question.string, text)
            XCTAssertEqual(panel.question.selectedRange(), selection)
            XCTAssertFalse(panel.submit.isEnabled)
            XCTAssertFalse(panel.providers.isEnabled)
            XCTAssertTrue(panel.heading.isHidden)
            XCTAssertTrue(panel.status.isDescendant(of: panel.welcome))
            XCTAssertNil(chat.unsentQuestion)
            try await captureExploreWindow(
                panel, named: staleDuringGeneration ? "assistant-changed" : "assistant-stale")
            panel.source.selectItem(withTitle: assistantString("Document"))
            try press(panel.source)
            XCTAssertFalse(panel.heading.isHidden)
            XCTAssertFalse(panel.status.isDescendant(of: panel.welcome))
            XCTAssertTrue(panel.question.string.isEmpty)
            XCTAssertFalse(chat.sharedContent.contains("week-end"))
        }
    }

    func testStoppedAndFailedTurnsRestoreOriginalMarkdownAndCursorThroughRetry() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        let panel = chat.panel
        let text = "    - ticket 🎟️\n      - date de retour\n\n"
        let selection = (text as NSString).range(of: "date de retour")
        type(text, in: chat)
        panel.question.setSelectedRange(selection)
        chat.services.localAnswer = { _ in
            try await Task.sleep(for: .seconds(30))
            return "Unexpected completion"
        }
        try press(panel.submit)
        try await wait { panel.question.string.isEmpty }
        panel.question.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertTrue(panel.ready)
        XCTAssertEqual(panel.question.string, text)
        XCTAssertEqual(panel.question.selectedRange(), selection)
        chat.services.localAnswer = { _ in throw AppleAssistant.Failure.busy }
        try press(panel.submit)
        try await wait { panel.ready }
        XCTAssertEqual(panel.question.string, text)
        XCTAssertEqual(panel.question.selectedRange(), selection)
        XCTAssertEqual(panel.recovery.title, pullRequestString("retry"))
        XCTAssertTrue(panel.recovery.isDescendant(of: panel.welcome))
        chat.services.localAnswer = { _ in "Check the ticket." }
        try press(panel.recovery)
        try await wait { panel.ready }
        XCTAssertTrue(panel.question.string.isEmpty)
        XCTAssertTrue(panel.recovery.isHidden)
        XCTAssertFalse(panel.recovery.isDescendant(of: panel.welcome))
        XCTAssertTrue(panel.transcript.textView.string.contains("Check the ticket."))
    }

    func testNewAssistantWaitsForExplicitAnalysisAndKeepsNavigationSeparate() async throws {
        let source = """
            # 運用手順
            ## Déploiement
            Decision: approved
            ¿Cómo empezar?
            Wann starten wir?
            誰が担当しますか？
            المسؤول غير محدد
            """
        let chat = try await localChat(markdown: source)
        defer { chat.close() }
        var count = 0
        chat.services.inference.analysis = { text, _ in
            count += 1
            XCTAssertTrue(text.contains(assistantString("analysis.language")))
            return """
                The owner is missing.
                [question] Who owns this? [[cite:المسؤول غير محدد]]
                [fact] Approved [[cite:Decision: approved]]
                """
        }
        let panel = chat.panel
        panel.source.selectItem(withTitle: assistantString("Document"))
        try press(panel.source)
        XCTAssertFalse(panel.welcome.isHidden)
        XCTAssertTrue(panel.progressLabel.isHidden)
        XCTAssertTrue(panel.transcript.isHidden)
        XCTAssertFalse(chat.analysis.isAnalysis)
        XCTAssertTrue(panel.modes.isHidden)
        XCTAssertEqual(count, 0)
        try press(try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton))
        try await wait { panel.ready }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(chat.analysis.findings.items.map(\.kind), [.question, .fact])
        XCTAssertEqual(chat.analysis.aiTotal, 1)
        XCTAssertEqual(chat.analysis.aiRemaining, 1)
        XCTAssertEqual(chat.analysis.findings.items.first?.evidence.first?.quote, "المسؤول غير محدد")
        chat.analysis.mark(0, .reviewed, revision: chat.analysis.revision)
        XCTAssertEqual(chat.analysis.aiRemaining, 0)
        try press(panel.reset)
        XCTAssertFalse(panel.welcome.isHidden)
        XCTAssertTrue(panel.progressLabel.isHidden)
        XCTAssertEqual(count, 1)
    }

    func testConversationKeepsTheFindingPositionAndUnsentDraftThroughStepping() async throws {
        let chat = try await localChat(markdown: "Atlas\n\nShip Friday.\n\nStop after 30 seconds.")
        defer { chat.close() }
        var requests = 0
        chat.services.inference.analysis = { _, _ in
            requests += 1
            return """
                Check the plan.
                [risk] Check the delay. [[cite:Stop after 30 seconds.]]
                [question] Who owns the release? [[cite:Ship Friday.]]
                """
        }
        let panel = chat.panel
        panel.source.selectItem(withTitle: assistantString("Document"))
        try press(panel.source)
        try press(try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton))
        try await wait { panel.ready && chat.analysis.total == 2 }
        XCTAssertTrue(panel.modes.isHidden)
        XCTAssertFalse(panel.reviewDisclosure.isHidden)
        let progress = panel.progressLabel.stringValue
        try press(panel.reviewDisclosure)
        let transcript = panel.transcript.textView
        XCTAssertFalse(transcript.string.contains("[risk]"))
        XCTAssertFalse(transcript.string.contains("Check the delay."))
        let quote = (transcript.string as NSString).range(of: "Check the plan.")
        XCTAssertNotEqual(quote.location, NSNotFound)
        if quote.location == NSNotFound { return }
        transcript.setSelectedRange(quote)
        type("That is the new limit.", in: chat)
        XCTAssertEqual(panel.progressLabel.stringValue, progress)
        try press(panel.nextFinding)
        XCTAssertEqual(chat.analysis.selection, 1)
        XCTAssertTrue(panel.modes.isHidden)
        XCTAssertFalse(panel.reviewDisclosure.isHidden)
        XCTAssertTrue(panel.transcript.isHidden)
        XCTAssertFalse(panel.nextFinding.isEnabled)
        try press(panel.reviewDisclosure)
        XCTAssertEqual(panel.question.string, "That is the new limit.")
        XCTAssertEqual(transcript.selectedRange(), quote)
        XCTAssertEqual(requests, 1)
    }

    func testProgressStaysVisibleDuringDraftAndPendingFollowUp() async throws {
        let chat = try await localChat(markdown: "Atlas")
        defer { chat.close() }
        chat.services.inference.analysis = { _, _ in
            """
            Atlas
            [question] Who owns it? [[cite:Deploy Friday.]]
            [risk] A weekend deployment. [[cite:Deploy Friday.]]
            """
        }
        let panel = chat.panel
        try press(try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton))
        try await wait { panel.ready && chat.analysis.total > 0 }
        let label = panel.progressLabel.stringValue
        XCTAssertFalse(label.isEmpty)
        type("Which day?", in: chat)
        XCTAssertEqual(panel.progressLabel.stringValue, label)
        XCTAssertFalse(panel.progressLabel.isHidden)
        XCTAssertTrue(panel.nextFinding.isEnabled)
        chat.services.localAnswer = { _ in
            try await Task.sleep(for: .seconds(30))
            return ""
        }
        try press(panel.submit)
        XCTAssertFalse(panel.nextFinding.isEnabled)
        try await wait { panel.submit.title == assistantString("Stop") && panel.question.string.isEmpty }
        XCTAssertFalse(panel.modes.isEnabled)
        XCTAssertFalse(panel.nextFinding.isHidden)
        XCTAssertFalse(panel.progressLabel.isHidden)
        XCTAssertEqual(panel.progressLabel.stringValue, label)
        XCTAssertFalse(panel.nextFinding.isEnabled)
        try press(panel.submit)
        XCTAssertEqual(panel.progressLabel.stringValue, label)
        XCTAssertEqual(panel.question.string, "Which day?")
    }

    func testRepositoryMenuRevalidatesCommandsBeforeDisplayingAndRunning() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        var allowed = true
        var opened = 0
        chat.feedback = .init(title: { "PR Comments…" }, available: { allowed }, perform: { opened += 1 })
        chat.publish = .init(title: { "Review PR Changes…" }, available: { allowed }, perform: { opened += 1 })
        chat.configure(summary: nil, revision: "base", pull: true, writer: false)
        let menu = try XCTUnwrap(chat.panel.scopeMenu.menu)
        let comments = try XCTUnwrap(menu.item(withTag: 6))
        let publish = try XCTUnwrap(menu.item(withTag: 7))
        let check = try XCTUnwrap(menu.item(withTag: 8))
        chat.menuNeedsUpdate(menu)
        XCTAssertFalse(comments.isHidden)
        XCTAssertFalse(publish.isHidden)
        XCTAssertTrue(check.isEnabled)
        try press(comments)
        try press(publish)
        allowed = false
        try press(comments)
        try press(publish)
        XCTAssertEqual(opened, 2)
        type("Keep my question", in: chat)
        chat.menuNeedsUpdate(menu)
        XCTAssertTrue(comments.isHidden)
        XCTAssertTrue(publish.isHidden)
        XCTAssertFalse(check.isEnabled)
    }

    func testLocalAnalysisUsesAnExcerptOnlyAfterTheFullRequestDoesNotFit() async throws {
        let chat = try await localChat(markdown: "Here. " + String(repeating: "abc", count: 3000) + "Outside.")
        defer { chat.close() }
        let panel = chat.panel
        panel.source.selectItem(withTitle: assistantString("Document"))
        try press(panel.source)
        XCTAssertTrue(panel.transcript.textView.string.isEmpty)
        var requests = [String]()
        chat.services.inference.analysis = { text, _ in
            requests.append(text)
            if text.contains("Outside.") { throw AppleAssistant.Failure.context }
            return "[fact] First line [[cite:Here.]]"
        }
        try press(try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton))
        try await wait { panel.ready }
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(try XCTUnwrap(requests.first).contains("Outside."))
        let request = try XCTUnwrap(requests.last)
        XCTAssertTrue(request.contains(AssistantConversation.Scope.excerpt.summaryQuestion))
        XCTAssertFalse(request.contains("Outside."))
        XCTAssertEqual(panel.source.titleOfSelectedItem, assistantString("Document excerpt"))
        XCTAssertTrue(chat.analysis.findings.partial)
        XCTAssertTrue(panel.question.string.isEmpty)
    }

    func testLocalAnalysisKeepsLongDocumentsThatFit() async throws {
        let chat = try await localChat(
            markdown: String(repeating: "Public instruction.\n", count: 500) + "Final point.")
        defer { chat.close() }
        chat.services.inference.analysis = { text, _ in
            XCTAssertTrue(text.contains("Final point."))
            return "[fact] End [[cite:Final point.]]"
        }
        let panel = chat.panel
        panel.source.selectItem(withTitle: assistantString("Document"))
        try press(panel.source)
        try press(try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton))
        try await wait { panel.ready }
        XCTAssertEqual(panel.source.titleOfSelectedItem, assistantString("Document"))
        XCTAssertFalse(chat.analysis.findings.partial)
    }

    func testGroupReviewPreservesUnicodeAndSkipsUnchangedGaps() throws {
        let text = "🍃 Café 30\r\n\r\nSecond line\r\nAnd again 10"
        let batch = UUID()
        func change(_ before: String, _ after: String) -> AssistantFindings.Item {
            let item = AssistantEvidence(
                number: 1, quote: before, sourceRange: (text as NSString).range(of: before),
                markerRange: NSRange(location: 0, length: 0))
            return .init(kind: .fact, text: "Unit", evidence: [item], replacement: after, proposalBatch: batch)
        }
        let one = change("30", "30 s")
        let two = change("10", "10 ms")
        let anchor = try XCTUnwrap(one.evidence.first)
        let edit = try XCTUnwrap(
            AssistantFileEdit(passage: anchor, replacement: "30 s", proposals: [two, one], source: text))
        XCTAssertEqual(edit.replacement, "30 s\r\n\r\nSecond line\r\nAnd again 10 ms")
        let before = "−  " + suggestionString("before")
        let after = "+  " + suggestionString("after")
        XCTAssertEqual(
            ReaderPassageSheet.wording(for: edit).string,
            "\(before)\n30\n\n\(after)\n30 s\n\n\(before)\n10\n\n\(after)\n10 ms")
        for invalid in [[one, one], [one, change("Café 30", "no")], [two]] {
            XCTAssertNil(AssistantFileEdit(passage: anchor, replacement: "30 s", proposals: invalid, source: text))
        }
        XCTAssertNil(AssistantFileEdit(passage: anchor, replacement: "30 s", proposals: [one], source: "!" + text))
    }

    func testCheckpointPreservesWholeUnicodeLinesAndProjectRejectsChangedFiles() throws {
        let before = "Heading\r\n\n- [ ] Café 🟢\r\nTail"
        let after = before.replacingOccurrences(of: "[ ]", with: "[x]")
        let diff = try XCTUnwrap(AssistantCheckpoint.changes(from: before, to: after))
        XCTAssertTrue(diff.contains("- [x] Café 🟢"))
        XCTAssertFalse(diff.contains("Heading"))
        XCTAssertNil(AssistantCheckpoint.changes(from: before, to: before))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Run.md")
        try Data(before.utf8).write(to: url)
        let project = try XCTUnwrap(AssistantProject([url]))
        XCTAssertFalse(project.source.contains(dir.path))
        let found = try XCTUnwrap(AssistantEvidence.parse("[[cite:Café 🟢]]", in: project.source).evidence.first)
        XCTAssertEqual(project.resolve(found)?.1, (before as NSString).range(of: "Café 🟢"))
        try Data(after.utf8).write(to: url)
        XCTAssertFalse(project.current)
        XCTAssertNil(project.resolve(found))
        XCTAssertNil(AssistantProject([url, url]))
        try Data(repeating: 32, count: 512 * 1024 + 1).write(to: url)
        XCTAssertNil(AssistantProject([url]))
    }

    func testReviewMemorySeparatesProvidersAndDoesNotReuseCallbacks() throws {
        let memory = AssistantMemory()
        let key = AssistantMemory.Key(
            document: document, revision: "A", scope: .document, provider: .onDevice,
            digest: SHA256.hash(data: Data("A".utf8)))
        let first = memory.overview(key) { AssistantOverview() }
        first.load(
            source: "# One\n# Two", turn: .init(question: "Review", answer: "[task] One\n[task] Two", evidence: []))
        first.mark(0, .dismissed, revision: first.revision)
        first.go(to: 1)
        first.onAction = { _ in XCTFail("Another tab received the action") }
        let next = memory.overview(key) {
            XCTFail("No restoration")
            return AssistantOverview()
        }
        XCTAssertFalse(first === next)
        XCTAssertEqual(next.selection, 1)
        XCTAssertNil(next.onAction)
        XCTAssertEqual(next.remaining, 1)
        let other = AssistantMemory.Key(
            document: document, revision: "A", scope: .document, provider: .external(.codex), digest: key.digest)
        XCTAssertEqual(memory.overview(other) { AssistantOverview() }.total, 0)
    }

    #if !APP_STORE
        func testNarrowQuestionDoesNotAuthorizeAnalysisAndCancellationAllowsOneClickRetry() async throws {
            let chat = try await makeChat([codex])
            defer { chat.close() }
            var decisions = 0
            var requests = [String]()
            chat.services.confirm = { _, _ in
                decisions += 1
                return decisions == 2 ? .cancel : .alertFirstButtonReturn
            }
            chat.services.answer = { text, _ in
                requests.append(text)
                return "[fact] Selected [[cite:Only this passage]]"
            }
            type("Which passage?", in: chat)
            try press(chat.panel.submit)
            try await wait { chat.panel.ready }
            let primary = try XCTUnwrap(chat.panel.suggestions.arrangedSubviews.first as? NSButton)
            try press(primary)
            try await wait { chat.panel.ready }
            XCTAssertEqual(requests.count, 1)
            XCTAssertTrue(chat.panel.question.string.isEmpty)
            XCTAssertFalse(chat.analysis.isAnalysis)
            try press(primary)
            try await wait { chat.panel.ready }
            XCTAssertEqual(decisions, 3)
            XCTAssertEqual(requests.count, 2)
            let sent = try XCTUnwrap(requests.last)
            XCTAssertTrue(sent.contains(AssistantConversation.Scope.selection.summaryQuestion))
            XCTAssertFalse(sent.contains("New document"))
            XCTAssertTrue(chat.analysis.isAnalysis)
        }

        func testLegacyFilePermissionStillConfirmsNotesAndRechecksRevision() async throws {
            let chat = try await makeChat([codex], selection: nil)
            let permission = AssistantPermission(provider: .codex, defaults: chat.services.defaults)
            permission.mode = .always
            var latest = "Private comment"
            var calls = 0
            var approvals = 0
            chat.currentSource = { scope in scope == .notes ? latest : nil }
            chat.useContext(latest, for: .notes)
            chat.services.confirm = { alert, _ in
                approvals += 1
                let controls = try? XCTUnwrap(alert.accessoryView).subviews.compactMap { $0 as? NSButton }
                XCTAssertFalse(controls?.contains { $0.identifier?.rawValue == "rememberProvider" } ?? true)
                XCTAssertTrue(controls?.contains { $0.title == assistantString("Review Shared Content") } == true)
                XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                if approvals == 2 { latest = "New revision" }
                return .alertFirstButtonReturn
            }
            chat.services.answer = { prompt, _ in
                calls += 1
                XCTAssertTrue(prompt.contains("Private comment"))
                XCTAssertFalse(prompt.contains("New document"))
                return "One response"
            }
            type("Read", in: chat)
            try press(chat.panel.submit)
            try await wait { chat.panel.ready }
            XCTAssertEqual(approvals, 1)
            XCTAssertEqual(calls, 1)
            try press(try XCTUnwrap(chat.panel.suggestions.arrangedSubviews.first as? NSButton))
            try await wait { chat.panel.ready }
            XCTAssertEqual(approvals, 2)
            XCTAssertEqual(calls, 1)
            XCTAssertFalse(chat.analysis.isAnalysis)
            XCTAssertFalse(chat.panel.recovery.isHidden)
            XCTAssertEqual(chat.panel.recovery.title, assistantString("Refresh Context"))
            try press(chat.panel.recovery)
            XCTAssertTrue(chat.sharedContent.hasSuffix("New revision"))
            XCTAssertTrue(chat.panel.recovery.isHidden)
            XCTAssertEqual(calls, 1)
        }
    #endif

    func testSelectingOneCheckpointChangeExcludesUnrelatedChangesFromTheRequest() async throws {
        let before = "First value\nPrivate material\nSecond value"
        let after = "New first\nPrivate material\nNew second"
        let chat = try await localChat(markdown: before)
        defer { chat.close() }
        chat.configure(summary: nil, revision: "", pull: false, writer: false)
        chat.currentSource = { $0 == .document ? after : nil }
        chat.restoreCheckpoint(before)
        let menu = try XCTUnwrap(chat.panel.scopeMenu.menu)
        chat.menuNeedsUpdate(menu)
        try press(XCTUnwrap(menu.item(withTag: 4)))
        let preview = try XCTUnwrap(chat.proposalReview)
        XCTAssertTrue(preview.isCheckpoint)
        XCTAssertEqual(preview.selected.count, 2)
        preview.selected = [1]
        preview.close(.OK)
        try await wait { chat.proposalReview == nil }
        var sent = false
        chat.services.localAnswer = { prompt in
            sent = true
            XCTAssertTrue(prompt.contains("Second value"))
            XCTAssertTrue(prompt.contains("New second"))
            XCTAssertFalse(prompt.contains("First value"))
            XCTAssertFalse(prompt.contains("New first"))
            XCTAssertFalse(prompt.contains("Private material"))
            return "The second value changed."
        }
        try press(XCTUnwrap(chat.panel.suggestions.arrangedSubviews.first as? NSButton))
        try await wait { chat.panel.ready }
        XCTAssertTrue(sent)
    }

    func testRevertedCheckpointDoesNotOfferEmptyRefresh() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        var latest = "After"
        chat.currentSource = { scope in scope == .document ? latest : nil }
        chat.restoreCheckpoint("Before")
        chat.useContext(AssistantCheckpoint.changes(from: "Before", to: latest), for: .checkpoint)
        latest = "Before"
        chat.sourceChanged()
        XCTAssertTrue(chat.panel.recovery.isHidden)
        XCTAssertEqual(chat.panel.status.stringValue, assistantString("No changes or content available."))
        XCTAssertFalse(chat.panel.submit.isEnabled)
    }

    func testBlankContextDoesNotOpen() {
        _ = NSApplication.shared
        XCTAssertNil(ReviewAssistant(document: document, markdown: "  ", diff: "", selection: nil))
    }

    private func localChat(defaults: UserDefaults? = nil, markdown: String = "Private document") async throws
        -> ReviewAssistant
    {
        _ = NSApplication.shared
        let chat = try XCTUnwrap(
            ReviewAssistant(document: document, markdown: markdown, diff: nil, selection: "Deploy Friday."))
        chat.services.defaults = defaults ?? UserDefaults(suiteName: UUID().uuidString)!
        chat.services.availability = { .available }
        chat.services.localAnswer = { _ in
            XCTFail("Unexpected generation")
            return ""
        }
        #if !APP_STORE
            chat.services.discover = { [codex] in [codex] }
            chat.services.confirm = { _, _ in
                XCTFail("Unexpected sharing confirmation")
                return .cancel
            }
            chat.services.answer = { _, _ in
                XCTFail("Unexpected external request")
                return ""
            }
        #endif
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        chat.present(in: host)
        try await wait { chat.panel.ready }
        return chat
    }

    func testUnitQuestionUsesTheSelectedModelAndOnlyTheSelectedPassage() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        let instruction = "Set the request timeout to 30."
        XCTAssertTrue(chat.replaceSelection(instruction))
        chat.preferSelection()
        chat.services.localAnswer = { prompt in
            XCTAssertFalse(prompt.contains("Private document"))
            XCTAssertTrue(prompt.contains(instruction))
            return "The unit is unspecified."
        }
        type("Is the request timeout in seconds or milliseconds?", in: chat)
        try press(chat.panel.submit)
        try await wait { chat.panel.ready }
        let text = chat.panel.transcript.textView.string
        XCTAssertTrue(text.contains("The unit is unspecified."))
        XCTAssertFalse(text.contains("Private document"))
    }

    func testDraftEditingUsesNativeUndoAndDropsUndoHistoryOnNewChat() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        let question = chat.panel.question
        XCTAssertEqual(question.accessibilityPlaceholderValue(), assistantString("Ask a question"))
        XCTAssertEqual(question.enclosingScrollView?.borderType, .noBorder)
        let undo = try XCTUnwrap(question.undoManager)
        question.insertText("Ask 🦊", replacementRange: question.selectedRange())
        question.breakUndoCoalescing()
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertTrue(question.string.isEmpty)
        undo.redo()
        XCTAssertEqual(question.string, "Ask 🦊")
        try press(chat.panel.reset)
        XCTAssertTrue(question.string.isEmpty)
        XCTAssertFalse(undo.canUndo)
        XCTAssertFalse(undo.canRedo)
        question.insertText("New draft", replacementRange: question.selectedRange())
        chat.panel.source.selectItem(at: 1)
        try press(chat.panel.source)
        XCTAssertEqual(question.string, "New draft")
        XCTAssertFalse(undo.canUndo)
    }

    func testLocalWelcomeDistinguishesSiriWithoutPromotingExternalProviders() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        let panel = chat.panel
        let hint = assistantString("local.providerHint")
        XCTAssertTrue(hint.contains("Apple Intelligence"))
        XCTAssertTrue(hint.contains("ChatGPT"))
        XCTAssertEqual(panel.providers.toolTip, hint)
        XCTAssertTrue(panel.detail.stringValue.hasPrefix(hint))
        #if !APP_STORE
            XCTAssertEqual(panel.detail.stringValue, hint)
            XCTAssertFalse(panel.detail.stringValue.contains("Claude"))
            let sharing = AssistantPermission(provider: .codex, defaults: chat.services.defaults)
            sharing.mode = .never
            XCTAssertEqual(panel.detail.stringValue, hint)
            sharing.mode = .ask
            XCTAssertEqual(panel.detail.stringValue, hint)
        #else
            XCTAssertEqual(panel.detail.stringValue, hint)
        #endif
    }

    func testDocumentExcerptUsesSameThresholdOnOpenAndReload() {
        XCTAssertNil(ReviewAssistant.documentExcerpt(String(repeating: "a", count: 8192)))
        XCTAssertEqual(ReviewAssistant.documentExcerpt(String(repeating: "a", count: 8193))?.count, 2048)
        XCTAssertNil(ReviewAssistant.documentExcerpt(String(repeating: "👩‍💻", count: 1500)))
    }

    func testLocalDefaultUsesOnlyTheSelectionAndOpensVerifiedCitationWithoutPermission() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        let panel = chat.panel
        XCTAssertEqual(panel.providers.titleOfSelectedItem, assistantString("On This Mac"))
        XCTAssertTrue(panel.sharing.isHidden)
        XCTAssertTrue(chat.prepareDraft("When?"))
        XCTAssertTrue(panel.transcript.textView.string.isEmpty)
        XCTAssertFalse(chat.sharedContent.contains(AppleAssistant.instructions))
        XCTAssertTrue(chat.sharedContent.hasSuffix("Deploy Friday."))
        XCTAssertFalse(chat.sharedContent.contains("Private document"))
        var cited = false
        chat.onEvidence = { source, items, index, scroll in
            XCTAssertEqual(source, .selection)
            XCTAssertEqual(items[index].quote, "Deploy Friday.")
            cited = scroll
            return true
        }
        chat.services.localAnswer = { text in
            XCTAssertTrue(text.hasSuffix("Deploy Friday."))
            XCTAssertFalse(text.contains("Private document"))
            XCTAssertFalse(text.contains(AppleAssistant.instructions))
            return "Friday [[cite:Deploy Friday.]]"
        }
        try press(panel.submit)
        try await wait { panel.ready }
        XCTAssertTrue(cited)
        XCTAssertTrue(panel.transcript.textView.string.contains("Friday"))
        XCTAssertEqual(chat.services.defaults.string(forKey: "PreferredAssistant"), "onDevice")
        XCTAssertTrue(panel.question.string.isEmpty)
        #if !APP_STORE
            panel.providers.selectItem(withTitle: "Codex")
            try press(panel.providers)
            XCTAssertFalse(panel.sharing.isHidden)
            XCTAssertFalse(chat.sharedContent.contains("When?"))
            XCTAssertFalse(panel.transcript.textView.string.contains("When?"))
            let reopened = try await localChat(defaults: chat.services.defaults)
            defer { reopened.close() }
            XCTAssertEqual(reopened.panel.providers.titleOfSelectedItem, "Codex")
        #endif
    }

    func testLocalErrorAndStopRestoreQuestionAndNeverRetryExternally() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        let panel = chat.panel
        chat.services.localAnswer = { _ in throw AppleAssistant.Failure.context }
        type("Question", in: chat)
        try press(panel.submit)
        try await wait { panel.ready }
        XCTAssertEqual(panel.status.stringValue, AppleAssistant.Failure.context.message)
        XCTAssertEqual(panel.question.string, "Question")
        chat.services.localAnswer = { _ in
            try? await Task.sleep(for: .seconds(5))
            return "Late reply"
        }
        try press(panel.submit)
        try await wait { panel.question.string.isEmpty }
        XCTAssertNil(chat.unsentQuestion)
        XCTAssertFalse(panel.progress.isHidden)
        XCTAssertEqual(panel.progress.accessibilityLabel(), assistantString("Waiting for a reply…"))
        XCTAssertFalse(chat.prepareDraft("Replacement"))
        try press(panel.submit)
        await Task.yield()
        XCTAssertEqual(panel.question.string, "Question")
        XCTAssertEqual(chat.unsentQuestion?.text, "Question")
        XCTAssertTrue(panel.progress.isHidden)
        XCTAssertFalse(panel.transcript.textView.string.contains("Late reply"))
        XCTAssertEqual(panel.providers.titleOfSelectedItem, assistantString("On This Mac"))
    }

    func testReviewRegressionOverflowDoesNotResendIdenticalPrompt() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        let panel = chat.panel
        panel.source.selectItem(withTitle: assistantString("Document"))
        try press(panel.source)
        var prompts = [String]()
        chat.services.localAnswer = { prompt in
            prompts.append(prompt)
            if prompt.contains("Newer question") { throw AppleAssistant.Failure.context }
            return String(repeating: "abc ", count: 4608)
        }
        for question in ["Oldest question", "Middle question"] {
            type(question, in: chat)
            try press(panel.submit)
            try await wait { panel.ready }
        }
        type("Newer question", in: chat)
        try press(panel.submit)
        try await wait { panel.ready }
        XCTAssertEqual(prompts.count, 3, "The latest exchange was the only one already included")
        XCTAssertEqual(panel.status.stringValue, AppleAssistant.Failure.context.message)
        XCTAssertEqual(panel.question.string, "Newer question")
    }

    func testLocalOverflowKeepsTheLatestExchangeInsteadOfBlockingTheChat() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        let panel = chat.panel
        panel.source.selectItem(withTitle: assistantString("Document"))
        try press(panel.source)
        var prompts = [String]()
        chat.services.localAnswer = { prompt in
            prompts.append(prompt)
            if prompt.contains("Oldest question") && prompt.contains("Newer question") {
                throw AppleAssistant.Failure.context
            }
            return "Reply \(prompts.count)."
        }
        for question in ["Oldest question", "Middle question"] {
            type(question, in: chat)
            try press(panel.submit)
            try await wait { panel.ready }
        }
        type("Newer question", in: chat)
        try press(panel.submit)
        try await wait { panel.ready }
        XCTAssertEqual(prompts.count, 4)
        let retry = try XCTUnwrap(prompts.last)
        XCTAssertTrue(retry.contains("Middle question"))
        XCTAssertTrue(retry.contains("Newer question"))
        XCTAssertTrue(retry.contains("Private document"))
        XCTAssertTrue(panel.transcript.textView.string.hasSuffix("Reply 4."))
        XCTAssertTrue(panel.transcript.textView.string.contains("Oldest question"))

        chat.services.localAnswer = { prompt in
            prompts.append(prompt)
            throw AppleAssistant.Failure.context
        }
        type("Too long", in: chat)
        try press(panel.submit)
        try await wait { panel.ready }
        XCTAssertEqual(prompts.count, 6, "Retry once only")
        XCTAssertEqual(panel.status.stringValue, AppleAssistant.Failure.context.message)
        XCTAssertEqual(panel.question.string, "Too long")
        chat.services.localAnswer = { prompt in
            prompts.append(prompt)
            throw AppleAssistant.Failure.busy
        }
        try press(panel.submit)
        try await wait { panel.ready }
        XCTAssertEqual(prompts.count, 7, "Only an exhausted window can drop history")
    }

    func testRejectedLocalEvidenceSaysTheAnswerCouldNotBeVerified() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        let panel = chat.panel
        chat.services.inference.evidence = { _ in
            .init(points: [.init(detail: "Day", sources: [1], answer: "Deploy on day 99.")])
        }
        type("When?", in: chat)
        try press(panel.submit)
        try await wait { panel.ready }
        XCTAssertEqual(panel.status.stringValue, passageString("unverifiedExplanation"))
        XCTAssertFalse(panel.transcript.textView.string.contains("99"))
        XCTAssertEqual(panel.question.string, "When?")
        XCTAssertEqual(panel.recovery.title, pullRequestString("retry"))
    }

    func testRescanNeverMovesALocalDraftToAnExternalProvider() async throws {
        let chat = try await localChat()
        defer { chat.close() }
        let panel = chat.panel
        type("Local question", in: chat)
        chat.services.availability = { .disabled }
        for _ in 0..<2 {
            chat.rescan()
            try await wait { panel.ready }
            XCTAssertEqual(panel.question.string, "Local question")
            #if APP_STORE
                XCTAssertEqual(panel.submit.title, assistantString("Copy Question and Context"))
            #else
                XCTAssertFalse(panel.submit.isEnabled)
                XCTAssertNotEqual(panel.providers.titleOfSelectedItem, "Codex")
                XCTAssertEqual(panel.providers.item(withTitle: assistantString("On This Mac"))?.isEnabled, false)
            #endif
        }
        chat.services.availability = { .available }
        XCTAssertFalse(panel.recovery.isHidden)
        try press(panel.recovery)
        try await wait { panel.ready }
        XCTAssertTrue(panel.recovery.isHidden)
        XCTAssertEqual(panel.providers.titleOfSelectedItem, assistantString("On This Mac"))
        XCTAssertTrue(panel.submit.isEnabled)
        XCTAssertEqual(panel.question.string, "Local question")
    }

    func testRemainingProposalsValidatePrivateCommentsWithoutResendingThem() throws {
        let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".md")
        try Data("Send the confirmation.".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let comment = "Wait for approval."
        let original = try XCTUnwrap(AssistantProject([file], documentComments: comment))
        let resumed = try XCTUnwrap(AssistantProject(resuming: original))
        XCTAssertNotEqual(resumed.revision, original.revision)
        XCTAssertNil(resumed.documentComments)
        XCTAssertFalse(resumed.source.contains(comment))
        XCTAssertTrue(resumed.commentsAreCurrent(comment))
        XCTAssertFalse(resumed.commentsAreCurrent(nil))
        XCTAssertFalse(resumed.commentsAreCurrent("No approval needed."))
        let fresh = try XCTUnwrap(AssistantProject([file]))
        XCTAssertNotEqual(resumed.revision, fresh.revision)
        XCTAssertTrue(fresh.commentsAreCurrent(nil))
    }

    #if !APP_STORE
        private let claude = AssistantInstallation(provider: .claude, executable: URL(fileURLWithPath: "/stub/claude"))
        private let codex = AssistantInstallation(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))

        func testCommentResolvedInAnotherWindowDuringConfirmationIsNeverSent() async throws {
            try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a window session.")
            _ = NSApplication.shared
            let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString + ".md")
            try Data("Send the confirmation.".utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let store = ReviewStore(document: file)
            let note = ReviewNote(anchor: .document, comment: "Wait for approval.", isDocument: true)
            try store.update { $0 = [note] }
            defer { _ = try? store.update { $0.removeAll() } }
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(AssistantModel.external(.codex).preference, forKey: AssistantModel.defaultKey)
            AssistantPermission(provider: .codex, defaults: defaults).mode = .ask
            let owner = try ReaderWindow(url: file)
            defer { owner.close() }
            owner.assistantServices.defaults = defaults
            owner.assistantServices.availability = { .unsupported }
            owner.assistantServices.discover = { [codex] in [codex] }
            let window = try XCTUnwrap(owner.window)
            window.makeKeyAndOrderFront(nil)
            owner.openAssistant(automatic: true)
            let chat = try XCTUnwrap(owner.activeAssistant)
            try await wait { chat.panel.ready }
            var confirmed = false
            chat.services.confirm = { [weak chat] _, _ in
                XCTAssertTrue(chat?.sharedContent.contains(note.comment) == true)
                do {
                    try store.update { $0[0].resolved = true }
                } catch {
                    XCTFail("Could not resolve comment: \(error)")
                    return .cancel
                }
                confirmed = true
                return .alertFirstButtonReturn
            }
            chat.services.answer = { _, _ in
                XCTFail("Resolved comment sent to provider")
                return ""
            }
            let menu = try XCTUnwrap(chat.panel.scopeMenu.menu)
            chat.menuNeedsUpdate(menu)
            let command = try XCTUnwrap(menu.item(withTitle: knowledgeFixString("summarizeComments")))
            XCTAssertFalse(command.isHidden)
            try press(command)
            try await wait { chat.analysis.stale }
            XCTAssertTrue(confirmed)
            XCTAssertNil(chat.currentSource?(.notes))
            XCTAssertFalse(chat.analysis.isAnalysis)
        }

        func testOpenCodeModelSwitchClearsHistoryAndRequiresAnotherApproval() async throws {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let models = AssistantModelOptions.suggestedModels(for: .opencode)
            let first = try XCTUnwrap(models.first)
            let second = try XCTUnwrap(models.first { $0 != first })
            XCTAssertTrue(AssistantModelOptions(model: first).save(for: .opencode, defaults: defaults))
            let chat = try await makeChat(
                [.init(provider: .opencode, executable: nil, sessionID: UUID())],
                defaults: defaults)
            let panel = chat.panel
            let sharing = AssistantPermission(provider: .opencode, defaults: defaults)
            var confirmations = 0
            var destinations = [String]()
            chat.services.confirm = { _, _ in
                confirmations += 1
                return .alertFirstButtonReturn
            }
            chat.services.answer = { prompt, selected in
                destinations.append(try XCTUnwrap(selected.options.model))
                XCTAssertFalse(prompt.contains("Earlier response"))
                return "Earlier response"
            }
            type("Private question", in: chat)
            try press(panel.submit)
            try await wait { panel.ready }
            XCTAssertEqual(confirmations, 1)
            try press(XCTUnwrap(panel.modelPicker.menu?.item(withTitle: second)))
            XCTAssertFalse(panel.transcript.textView.string.contains("Earlier response"))
            type("A different question", in: chat)
            try press(panel.submit)
            try await wait { panel.ready }
            XCTAssertEqual(confirmations, 2)
            sharing.mode = .connected
            let settings = AssistantModelPicker()
            settings.configure(provider: .opencode, defaults: defaults)
            type("Unsent text", in: chat)
            try press(XCTUnwrap(settings.menu?.item(withTitle: first)))
            XCTAssertEqual(sharing.mode, .ask)
            XCTAssertFalse(panel.transcript.textView.string.contains("Earlier response"))
            XCTAssertEqual(panel.question.string, "Unsent text")
            XCTAssertEqual(destinations, [first, second])
            try press(panel.submit)
            try await wait { panel.ready }
            XCTAssertEqual(confirmations, 3)
            XCTAssertEqual(destinations, [first, second, first])
        }

        func testOpenCodeModelSwitchDuringConfirmationCannotSendOldApproval() async throws {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let models = AssistantModelOptions.suggestedModels(for: .opencode)
            let first = try XCTUnwrap(models.first)
            let second = try XCTUnwrap(models.first { $0 != first })
            XCTAssertTrue(AssistantModelOptions(model: first).save(for: .opencode, defaults: defaults))
            let chat = try await makeChat(
                [.init(provider: .opencode, executable: nil, sessionID: UUID())],
                defaults: defaults)
            let settings = AssistantModelPicker()
            settings.configure(provider: .opencode, defaults: defaults)
            let choice = try XCTUnwrap(settings.menu?.item(withTitle: second))
            let change = try XCTUnwrap(choice.action)
            var confirmations = 0
            chat.services.confirm = { _, _ in
                confirmations += 1
                XCTAssertTrue(NSApp.sendAction(change, to: settings, from: choice))
                return .alertFirstButtonReturn
            }
            type("Unsent draft", in: chat)
            try press(chat.panel.submit)
            try await wait { chat.panel.ready }
            XCTAssertEqual(confirmations, 1)
            XCTAssertEqual(chat.panel.question.string, "Unsent draft")
            XCTAssertEqual(chat.panel.modelPicker.options.model, second)
        }

        func testChangingOpenCodeSessionRetiresOldAnswersAndApproval() async throws {
            let chat = try await localChat()
            defer { chat.close() }
            let panel = chat.panel
            let model = try XCTUnwrap(AssistantModelOptions.suggestedModels(for: .opencode).first)
            XCTAssertTrue(AssistantModelOptions(model: model).save(for: .opencode, defaults: chat.services.defaults))
            chat.services.discover = {
                [.init(provider: .opencode, executable: nil, sessionID: UUID())]
            }
            chat.rescan()
            try await wait { panel.ready }
            panel.providers.selectItem(withTitle: AssistantProvider.opencode.title)
            try press(panel.providers)
            var confirmations = 0
            chat.services.confirm = { _, _ in
                confirmations += 1
                return .alertFirstButtonReturn
            }
            var prompts = [String]()
            chat.services.answer = { prompt, selected in
                XCTAssertEqual(selected.provider, .opencode)
                prompts.append(prompt)
                return "Old account answer."
            }
            type("Old account question", in: chat)
            try press(panel.submit)
            try await wait { panel.ready }
            XCTAssertTrue(panel.transcript.textView.string.contains("Old account answer."))
            type("Unsent text", in: chat)
            NotificationCenter.default.post(name: .openCodeSessionChanged, object: nil)
            try await wait { panel.ready }
            XCTAssertEqual(panel.question.string, "Unsent text")
            XCTAssertFalse(panel.transcript.textView.string.contains("Old account answer."))
            XCTAssertEqual(prompts.count, 1)
            try press(panel.submit)
            try await wait { panel.ready }
            XCTAssertEqual(prompts.count, 2)
            XCTAssertEqual(confirmations, 2)
            XCTAssertFalse(try XCTUnwrap(prompts.last).contains("Old account"))
        }

        func testNewConsoleConnectionAppearsAfterAnotherProvidersReplyFinishes() async throws {
            for failure in [nil, AssistantRunner.Failure.usageLimit] {
                let chat = try await makeChat([codex])
                let panel = chat.panel
                var release: CheckedContinuation<Void, Never>?
                chat.services.answer = { _, _ in
                    await withCheckedContinuation { release = $0 }
                    if let failure { throw failure }
                    return "Finished."
                }
                type("Question", in: chat)
                try press(panel.submit)
                try await wait { release != nil }
                chat.services.discover = { [codex] in
                    [codex, .init(provider: .opencode, executable: nil, sessionID: UUID())]
                }
                NotificationCenter.default.post(name: .openCodeSessionChanged, object: nil)
                XCTAssertFalse(panel.providers.itemTitles.contains(AssistantProvider.opencode.title))
                release?.resume()
                try await wait { panel.providers.itemTitles.contains(AssistantProvider.opencode.title) && panel.ready }
                XCTAssertEqual(panel.providers.titleOfSelectedItem, "Codex")
                XCTAssertEqual(panel.transcript.textView.string.contains("Finished."), failure == nil)
                if failure != nil {
                    XCTAssertEqual(panel.question.string, "Question")
                    XCTAssertEqual(
                        panel.status.stringValue,
                        assistantString("Usage limit reached. Try later or choose another assistant."))
                }
            }
        }

        func testConsoleWithoutAModelAsksForAChoiceInsteadOfReportingAFailure() async throws {
            let console = AssistantInstallation(provider: .opencode, executable: nil, sessionID: UUID())
            let chat = try await makeChat([console])
            let panel = chat.panel
            type("Which model?", in: chat)
            XCTAssertEqual(panel.status.stringValue, assistantString("model.invalid"))
            XCTAssertFalse(panel.submit.isEnabled)
            let model = try XCTUnwrap(AssistantModelOptions.suggestedModels(for: .opencode).first)
            try press(XCTUnwrap(panel.modelPicker.menu?.items.first { $0.title == model }))
            XCTAssertTrue(panel.submit.isEnabled)
            XCTAssertTrue(panel.status.isHidden)
        }

        func testReturnDuringDiscoverySendsOnceThroughTheUsualPermission() async throws {
            let chat = try await makeChat([codex, claude])
            let panel = chat.panel
            var confirmations = 0
            var prompts = [String]()
            chat.services.confirm = { _, _ in
                confirmations += 1
                return .alertFirstButtonReturn
            }
            chat.services.answer = { prompt, selected in
                XCTAssertEqual(selected.provider, .codex)
                prompts.append(prompt)
                return "Reply"
            }
            func enter() { panel.question.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
            panel.providers.selectItem(withTitle: "Codex")
            try press(panel.providers)
            type("Ready question", in: chat)
            chat.rescan()
            XCTAssertTrue(panel.submit.isEnabled)
            enter()
            XCTAssertEqual(confirmations, 0)
            XCTAssertEqual(panel.submit.title, assistantString("Stop"))
            enter()
            try await wait { prompts.count == 1 && panel.question.isEditable }
            XCTAssertEqual(confirmations, 1)
            XCTAssertTrue(panel.question.string.isEmpty)

            // Every change of mind leaves an ordinary unsent question.
            for change in ["edit", "stop", "scope", "missing", "blocked"] {
                chat.services.discover = { [codex, claude] in [codex, claude] }
                type("Private question", in: chat)
                if change == "missing" { chat.services.discover = { [claude] in [claude] } }
                chat.rescan()
                enter()
                switch change {
                case "edit": type("Private question, edited", in: chat)
                case "stop": try press(panel.submit)
                case "scope":
                    panel.source.selectItem(withTitle: assistantString("Current"))
                    try press(panel.source)
                case "blocked":
                    AssistantPermission(provider: .codex, defaults: chat.services.defaults).mode = .never
                default: break
                }
                try await wait { panel.ready }
                try await Task.sleep(for: .milliseconds(30))
                XCTAssertEqual(prompts.count, 1, change)
                XCTAssertEqual(confirmations, 1, change)
                XCTAssertTrue(panel.question.string.hasPrefix("Private question"), change)
                if change == "missing" {
                    chat.services.discover = { [codex, claude] in [codex, claude] }
                    chat.rescan()
                    try await wait { panel.ready }
                }
            }
        }

        func testQuestionSentBeforeARecipientIsShownWaitsForSendAgain() async throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set("codex", forKey: AssistantModel.defaultKey)
            AssistantPermission(provider: .codex, defaults: defaults).mode = .connected
            let chat = try XCTUnwrap(
                ReviewAssistant(
                    document: document, markdown: nil, diff: "-old\n+new", selection: "Only this passage",
                    current: "New document", previous: "Old document"))
            chat.services.defaults = defaults
            chat.services.availability = { .unsupported }
            chat.services.discover = { [codex] in [codex] }
            var requests = 0
            chat.services.answer = { _, _ in
                requests += 1
                return "Reply"
            }
            let parent = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                styleMask: [.titled], backing: .buffered, defer: false)
            parent.isReleasedWhenClosed = false
            chat.present(in: parent)
            addTeardownBlock { @MainActor in
                chat.close()
                parent.close()
            }
            // Send does not name Codex yet, so the reader has not chosen it.
            XCTAssertFalse(chat.panel.ready)
            type("Early question", in: chat)
            chat.panel.question.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await wait { chat.panel.ready }
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(chat.panel.providers.titleOfSelectedItem, "Codex")
            XCTAssertEqual(requests, 0)
            XCTAssertEqual(chat.panel.question.string, "Early question")
            try press(chat.panel.submit)
            try await wait { requests == 1 }
        }

        func testWideningAccessKeepsAnAnswerInFlightButNeverAllowStopsIt() async throws {
            for blocked in [false, true] {
                let chat = try await makeChat([codex])
                let panel = chat.panel
                let permission = AssistantPermission(provider: .codex, defaults: chat.services.defaults)
                var release: CheckedContinuation<Void, Never>?
                chat.services.answer = { _, _ in
                    await withCheckedContinuation { release = $0 }
                    return "Finished."
                }
                type("Question", in: chat)
                try press(panel.submit)
                try await wait { release != nil }
                permission.mode = blocked ? .never : .connected
                XCTAssertEqual(panel.question.isEditable, blocked)
                release?.resume()
                try await wait { panel.question.isEditable }
                try await Task.sleep(for: .milliseconds(30))
                XCTAssertEqual(panel.transcript.textView.string.contains("Finished."), !blocked)
                XCTAssertEqual(panel.question.string, blocked ? "Question" : "")
            }
        }

        func testAnyPolicyChangeRetiresAnOpenPermissionSheet() async throws {
            let chat = try await makeChat([codex])
            let panel = chat.panel
            var release: CheckedContinuation<NSApplication.ModalResponse, Never>?
            chat.services.confirm = { _, _ in await withCheckedContinuation { release = $0 } }
            type("Question", in: chat)
            try press(panel.submit)
            try await wait { release != nil }
            AssistantPermission(provider: .codex, defaults: chat.services.defaults).mode = .connected
            XCTAssertTrue(panel.question.isEditable)
            release?.resume(returning: .alertFirstButtonReturn)
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertEqual(panel.question.string, "Question")
        }

        func testLocalRetryPreservesTheQuestionAndLeavesExternalHistoryBehind() async throws {
            let chat = try await localChat()
            defer { chat.close() }
            let panel = chat.panel
            AssistantPermission(provider: .codex, defaults: chat.services.defaults).mode = .connected
            panel.providers.selectItem(withTitle: codex.provider.title)
            try press(panel.providers)
            var requests = 0
            chat.services.answer = { _, _ in
                requests += 1
                if requests == 1 { return "External history." }
                throw AssistantRunner.Failure.usageLimit
            }
            var local = 0
            chat.services.localAnswer = { prompt in
                local += 1
                XCTAssertTrue(prompt.contains("Deploy Friday."))
                XCTAssertTrue(prompt.contains("Which day?"))
                XCTAssertFalse(prompt.contains("Private document"))
                XCTAssertFalse(prompt.contains("External history."))
                XCTAssertFalse(prompt.contains("First question"))
                return "Friday. [[cite:Deploy Friday.]]"
            }
            type("First question", in: chat)
            try press(panel.submit)
            try await wait { panel.ready }
            type("  Which day?  ", in: chat)
            try press(panel.submit)
            try await wait { panel.ready }
            XCTAssertEqual(local, 0)
            XCTAssertFalse(panel.useLocal.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(panel.question.string, "  Which day?  ")
            try press(panel.useLocal)
            try await wait { panel.ready }
            XCTAssertEqual(requests, 2)
            XCTAssertEqual(local, 1)
            XCTAssertEqual(panel.providers.titleOfSelectedItem, AssistantModel.onDevice.title)
            XCTAssertTrue(panel.transcript.textView.string.contains("Friday."))
            XCTAssertFalse(panel.transcript.textView.string.contains("External history."))
        }

        func testExpandingAnExcerptRequiresApprovalUnderLegacyFilePermission() async throws {
            let source = String(repeating: "Public instruction.\n", count: 500) + "Additional details."
            let chat = try await localChat(markdown: source)
            defer { chat.close() }
            let panel = chat.panel
            AssistantPermission(provider: .codex, defaults: chat.services.defaults).mode = .always
            panel.providers.selectItem(withTitle: codex.provider.title)
            try press(panel.providers)
            panel.source.selectItem(withTitle: assistantString("Document excerpt"))
            try press(panel.source)
            type("What should I do?", in: chat)
            XCTAssertFalse(chat.sharedContent.contains("Additional details."))
            panel.source.selectItem(withTitle: assistantString("Document"))
            try press(panel.source)
            XCTAssertEqual(panel.sharing.accessibilityValue() as? String, passageString("askEveryTime"))
            var confirmations = 0
            chat.services.confirm = { alert, _ in
                confirmations += 1
                XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                return .cancel
            }
            try press(panel.submit)
            try await wait { panel.ready }
            XCTAssertEqual(confirmations, 1)
            XCTAssertEqual(panel.question.string, "What should I do?")
            XCTAssertTrue(chat.sharedContent.contains("Additional details."))

            type("", in: chat)
            AssistantPermission(provider: .codex, defaults: chat.services.defaults).mode = .connected
            type("A new question about the whole document", in: chat)
            XCTAssertEqual(panel.sharing.accessibilityValue() as? String, AssistantPermission.Mode.connected.title)
            chat.services.answer = { request, _ in
                XCTAssertTrue(request.contains("Additional details."))
                return "Checked the full text."
            }
            try press(panel.submit)
            try await wait { panel.ready }
            XCTAssertEqual(confirmations, 1)
            XCTAssertTrue(panel.transcript.textView.string.contains("Checked the full text."))
        }

        func testDefaultOnlyAffectsNewChatsAndNeverFallsBackForAnUnavailableAssistant() async throws {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(AssistantModel.onDevice.preference, forKey: AssistantModel.lastUsedKey)
            let original = try await localChat(defaults: defaults)
            defer { original.close() }
            type("Private draft", in: original)
            defaults.set("codex", forKey: AssistantModel.defaultKey)
            original.rescan()
            try await wait { original.panel.ready }
            XCTAssertEqual(original.panel.providers.titleOfSelectedItem, AssistantModel.onDevice.title)
            XCTAssertEqual(original.panel.question.string, "Private draft")
            let next = try await localChat(defaults: defaults)
            defer { next.close() }
            XCTAssertEqual(next.panel.providers.titleOfSelectedItem, "Codex")
            next.panel.providers.selectItem(withTitle: AssistantModel.onDevice.title)
            try press(next.panel.providers)
            XCTAssertEqual(defaults.string(forKey: AssistantModel.defaultKey), "codex")
            let missing = try await makeChat([claude], defaults: defaults)
            type("Choose first", in: missing)
            XCTAssertFalse(missing.panel.submit.isEnabled)
            XCTAssertEqual(missing.panel.providers.titleOfSelectedItem, assistantString("Assistant"))
            defaults.removeObject(forKey: AssistantModel.defaultKey)
            let restored = try await localChat(defaults: defaults)
            defer { restored.close() }
            XCTAssertEqual(restored.panel.providers.titleOfSelectedItem, AssistantModel.onDevice.title)
        }

        private func makeChat(
            _ available: [AssistantInstallation], defaults: UserDefaults? = nil,
            selection: String? = "Only this passage", file: URL? = nil
        ) async throws -> ReviewAssistant {
            _ = NSApplication.shared
            let chat = try XCTUnwrap(
                ReviewAssistant(
                    document: file ?? document, markdown: nil, diff: "-old\n+new", selection: selection,
                    current: "New document", previous: "Old document"))
            chat.services.defaults = defaults ?? UserDefaults(suiteName: UUID().uuidString)!
            chat.services.availability = { .unsupported }
            chat.services.discover = { available }
            chat.services.answer = { _, _ in
                XCTFail("Unexpected request")
                return ""
            }
            chat.services.confirm = { _, _ in .alertFirstButtonReturn }
            let parent = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                styleMask: [.titled], backing: .buffered, defer: false)
            parent.isReleasedWhenClosed = false
            chat.present(in: parent)
            try await wait { chat.panel.ready }
            chat.panel.setContentSize(chat.panel.contentMinSize)
            chat.panel.contentView?.layoutSubtreeIfNeeded()
            addTeardownBlock { @MainActor in
                chat.close()
                parent.close()
            }
            return chat
        }

        func testModelChoicesStayWithTheirProviderAndPreserveDraftAndSharing() async throws {
            let chat = try await makeChat([codex, claude])
            let panel = chat.panel
            let picker = panel.modelPicker
            let defaults = chat.services.defaults
            let sharing = AssistantPermission(provider: .codex, defaults: defaults)
            type("Which section?", in: chat)
            XCTAssertFalse(picker.isHidden)
            XCTAssertEqual(picker.title, assistantString("model.default"))
            let model = try XCTUnwrap(AssistantModelOptions.suggestedModels(for: .codex).first)
            try press(XCTUnwrap(picker.menu?.item(withTitle: model)))
            let reasoning = try XCTUnwrap(picker.menu?.items.compactMap(\.submenu).first)
            try press(XCTUnwrap(reasoning.item(withTitle: assistantString("effort.high"))))
            let chosen = AssistantModelOptions(model: model, effort: "high")
            XCTAssertEqual(picker.options, chosen)
            XCTAssertTrue(picker.title.contains(model))
            XCTAssertTrue(picker.title.contains(assistantString("effort.high")))
            XCTAssertEqual(sharing.mode, .ask)
            XCTAssertEqual(panel.question.string, "Which section?")
            panel.providers.selectItem(withTitle: claude.provider.title)
            try press(panel.providers)
            XCTAssertEqual(picker.options, AssistantModelOptions())
            XCTAssertNil(picker.menu?.item(withTitle: model))
            panel.providers.selectItem(withTitle: codex.provider.title)
            try press(panel.providers)
            XCTAssertEqual(picker.options, chosen)
            XCTAssertEqual(panel.question.string, "Which section?")
            try press(XCTUnwrap(picker.menu?.item(withTitle: assistantString("model.reset"))))
            XCTAssertEqual(AssistantModelOptions.load(for: .codex, defaults: defaults), AssistantModelOptions())
            XCTAssertEqual(sharing.mode, .ask)
        }

        func testInvalidStoredModelRequiresAChoiceBeforeApprovalAndRecoversAcrossPickers() async throws {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(["model": "--invalid"], forKey: "AssistantModelOptions.codex")
            let chat = try await makeChat([codex], defaults: defaults)
            let panel = chat.panel
            chat.services.confirm = { _, _ in
                XCTFail("An unusable destination should never request sharing")
                return .cancel
            }
            type("Which section?", in: chat)
            XCTAssertFalse(panel.submit.isEnabled)
            XCTAssertFalse(panel.modelPicker.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(panel.status.stringValue, assistantString("model.rejected"))
            XCTAssertFalse(panel.status.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(panel.suggestions.isHidden)
            try await captureExploreWindow(panel, named: "assistant-model-choice-required")
            panel.question.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            XCTAssertTrue(panel.ready)
            let other = AssistantModelPicker()
            other.configure(provider: .codex, defaults: defaults)
            try press(XCTUnwrap(other.menu?.item(withTitle: assistantString("model.reset"))))
            XCTAssertTrue(panel.submit.isEnabled)
            XCTAssertTrue(panel.status.isHidden)
            XCTAssertEqual(panel.question.string, "Which section?")
            XCTAssertEqual(panel.question.accessibilityHelp(), assistantString("↩ Send · ⇧↩ New line"))
            XCTAssertEqual(AssistantPermission(provider: .codex, defaults: defaults).mode, .ask)
        }

        func testLongModelIDKeepsItsWholeNameInTheMenuAndAccessibilityValue() async throws {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let name = "gpt-6-extended-document-review-custom-model"
            XCTAssertTrue(AssistantModelOptions(model: name).save(for: .codex, defaults: defaults))
            let chat = try await makeChat([codex], defaults: defaults)
            let panel = chat.panel
            let picker = panel.modelPicker
            XCTAssertLessThan(picker.bounds.width, picker.intrinsicContentSize.width)
            XCTAssertEqual(picker.imagePosition, .imageOnly)
            XCTAssertTrue(try XCTUnwrap(picker.accessibilityValue() as? String).contains(name))
            XCTAssertTrue(try XCTUnwrap(picker.toolTip).contains(name))
            XCTAssertEqual(picker.menu?.items.first { $0.representedObject as? String == name }?.state, .on)
        }

        func testPermissionDisplaysTheRequestedModelAndFreezesItUntilCompletion() async throws {
            let chat = try await makeChat([codex])
            let panel = chat.panel
            let other = AssistantModelPicker()
            other.configure(provider: .codex, defaults: chat.services.defaults)
            let model = try XCTUnwrap(AssistantModelOptions.suggestedModels(for: .codex).first)
            try press(XCTUnwrap(other.menu?.item(withTitle: model)))
            XCTAssertEqual(panel.modelPicker.options.model, model)
            var submitted: [AssistantModelOptions] = []
            chat.services.confirm = { alert, _ in
                XCTAssertTrue(alert.informativeText.contains(model))
                XCTAssertFalse(panel.modelPicker.isEnabled)
                guard let reset = other.menu?.item(withTitle: assistantString("model.reset")),
                    let action = reset.action
                else {
                    XCTFail("Missing reset")
                    return .alertSecondButtonReturn
                }
                XCTAssertTrue(NSApp.sendAction(action, to: reset.target, from: reset))
                XCTAssertNil(other.options.model)
                return .alertFirstButtonReturn
            }
            chat.services.answer = { _, selected in
                submitted.append(selected.options)
                return "Answer"
            }
            type("Why?", in: chat)
            try press(panel.submit)
            try await wait { panel.ready }
            XCTAssertEqual(submitted, [AssistantModelOptions(model: model)])
            XCTAssertEqual(panel.modelPicker.options, AssistantModelOptions())
        }

        func testOnDeviceDoesNotOfferExternalModelOptions() async throws {
            let chat = try await localChat()
            defer { chat.close() }
            XCTAssertTrue(chat.panel.modelPicker.isHidden)
        }

        func testToolbarAndMenuReuseOneWindowUntilNavigation() throws {
            _ = NSApplication.shared
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            let first = root.appendingPathComponent("First.md")
            let second = root.appendingPathComponent("Second.md")
            try "First text".write(to: first, atomically: true, encoding: .utf8)
            try "Second text".write(to: second, atomically: true, encoding: .utf8)
            let reader = try ReaderWindow(root: root, document: first)
            defer { reader.close() }
            let parent = try XCTUnwrap(reader.window)
            parent.setContentSize(NSSize(width: 710, height: 460))
            let item = try assistantCommand(reader)
            XCTAssertTrue(reader.validateMenuItem(item))
            let action = try XCTUnwrap(item.action)
            XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item))
            let panel = try XCTUnwrap(parent.childWindows?.compactMap { $0 as? AssistantPanel }.first)
            XCTAssertNil(parent.attachedSheet)
            let menu = NSMenu()
            reader.populateReviewMenu(menu)
            let ask = try XCTUnwrap(menu.item(withTitle: assistantString("Ask Assistant…")))
            XCTAssertEqual(ask.action, action)
            XCTAssertTrue(NSApp.sendAction(action, to: ask.target, from: ask))
            XCTAssertTrue(parent.childWindows?.first === panel)
            reader.navigate(to: second)
            XCTAssertNil(panel.parent)
            XCTAssertFalse(panel.isVisible)
        }

        private func choose(_ mode: AssistantPermission.Mode, in chat: ReviewAssistant) throws {
            let item = try XCTUnwrap(chat.sharingMenu()?.item(withTitle: mode.title))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            XCTAssertEqual(chat.sharingMenu()?.item(withTitle: mode.title)?.state, .on)
        }

        func testOnlyConnectionPersistsAfterChatApprovalAcrossFilesUntilRevoked() async throws {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let first = try await makeChat([codex], defaults: defaults)
            var consentCount = 0
            first.services.confirm = { alert, _ in
                consentCount += 1
                XCTAssertEqual(alert.buttons.first?.title, assistantString("Send and Allow This Chat"))
                return consentCount == 1 ? .alertSecondButtonReturn : .alertFirstButtonReturn
            }
            first.services.answer = { _, _ in "Answer" }
            type("Should I roll back?", in: first)
            try press(first.panel.submit)
            try await wait { first.panel.question.isEditable }
            XCTAssertEqual(first.sharingMenu()?.item(withTitle: AssistantPermission.Mode.ask.title)?.state, .on)
            try press(first.panel.submit)
            try await wait { first.panel.question.isEditable }
            let permission = AssistantPermission(provider: .codex, defaults: defaults)
            XCTAssertEqual(permission.mode, .ask)
            XCTAssertNil(first.sharingMenu()?.item(withTitle: AssistantPermission.Mode.connected.title))
            permission.mode = .connected
            XCTAssertEqual(first.sharingMenu()?.item(withTitle: permission.mode.title)?.state, .on)
            XCTAssertNil(first.sharingMenu()?.item(withTitle: permission.mode.title)?.action)
            first.close()
            let next = try await makeChat(
                [codex], defaults: defaults, selection: nil,
                file: document.deletingLastPathComponent().appendingPathComponent("Second.md"))
            next.services.confirm = { _, _ in
                consentCount += 1
                return .alertSecondButtonReturn
            }
            next.services.answer = { _, _ in "Permission worked" }
            XCTAssertEqual(next.sharingMenu()?.item(withTitle: AssistantPermission.Mode.connected.title)?.state, .on)
            type("Ask again", in: next)
            try press(next.panel.submit)
            try await wait { next.panel.question.isEditable }
            XCTAssertEqual(consentCount, 2)
            XCTAssertTrue(next.panel.transcript.textView.string.contains("Permission worked"))
            try choose(.ask, in: next)
            type("Keep as draft", in: next)
            try press(next.panel.submit)
            try await wait { next.panel.question.isEditable }
            XCTAssertEqual(consentCount, 3)
            XCTAssertEqual(next.panel.question.string, "Keep as draft")
        }

        func testSharingPolicyUpdatesOpenChatsAndBlocksButtonAndReturn() async throws {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let first = try await makeChat([codex, claude], defaults: defaults)
            let other = try await makeChat(
                [codex, claude], defaults: defaults, file: URL(fileURLWithPath: "/sample/Other.md"))
            var confirmations = 0
            var sends = 0
            other.services.confirm = { _, _ in
                confirmations += 1
                return .alertFirstButtonReturn
            }
            other.services.answer = { _, _ in
                sends += 1
                return "Done"
            }
            type("First", in: other)
            try press(other.panel.submit)
            try await wait { other.panel.question.isEditable }
            type("Unsent draft", in: other)
            try choose(.never, in: first)
            XCTAssertFalse(other.panel.submit.isEnabled)
            XCTAssertTrue(
                other.panel.status.stringValue.contains(
                    assistantString("Sending blocked. Use the lock to change sharing.")))
            let blocked = try await makeChat([codex], defaults: defaults)
            blocked.configure(summary: nil, revision: "blocked", pull: false, writer: false)
            let menu = try XCTUnwrap(blocked.panel.scopeMenu.menu)
            blocked.menuNeedsUpdate(menu)
            XCTAssertFalse(try XCTUnwrap(menu.item(withTag: 8)).isEnabled)
            type("Another draft", in: blocked)
            XCTAssertFalse(blocked.panel.submit.isEnabled)
            XCTAssertTrue(blocked.panel.status.isDescendant(of: blocked.panel.welcome))
            XCTAssertTrue(blocked.panel.heading.isHidden)
            try await captureExploreWindow(blocked.panel, named: "assistant-sharing-blocked")
            XCTAssertTrue(other.sharedContent.contains("Unsent draft"))
            XCTAssertFalse(other.panel.transcript.textView.string.contains("Unsent draft"))
            XCTAssertTrue(other.textView(other.panel.question, doCommandBy: #selector(NSResponder.insertNewline(_:))))
            let send = try XCTUnwrap(other.panel.submit.action)
            _ = NSApp.sendAction(send, to: other.panel.submit.target, from: other.panel.submit)
            XCTAssertTrue(other.panel.question.isEditable)
            XCTAssertEqual(other.panel.question.string, "Unsent draft")
            XCTAssertEqual(sends, 1)
            other.panel.providers.selectItem(withTitle: claude.provider.title)
            try press(other.panel.providers)
            XCTAssertTrue(other.panel.submit.isEnabled)
            XCTAssertEqual(other.sharingMenu()?.item(withTitle: AssistantPermission.Mode.ask.title)?.state, .on)
            other.panel.providers.selectItem(withTitle: codex.provider.title)
            try press(other.panel.providers)
            XCTAssertFalse(other.panel.submit.isEnabled)
            try choose(.ask, in: first)
            XCTAssertFalse(blocked.panel.heading.isHidden)
            XCTAssertTrue(blocked.panel.status.isHidden)
            XCTAssertTrue(other.panel.submit.isEnabled)
            try press(other.panel.submit)
            try await wait { other.panel.question.isEditable }
            XCTAssertEqual(confirmations, 2)
            XCTAssertEqual(sends, 2)
            AssistantPermission(provider: .codex, defaults: defaults).mode = .connected
            try press(other.panel.reset)
            type("Allowed", in: other)
            try press(other.panel.submit)
            try await wait { other.panel.question.isEditable }
            XCTAssertEqual(confirmations, 2)
            XCTAssertEqual(sends, 3)
        }

        func testBlockingSharingCancelsOutstandingRequestsAndRejectsLateReplies() async throws {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let first = try await makeChat([codex], defaults: defaults)
            let other = try await makeChat([codex], defaults: defaults)
            AssistantPermission(provider: .codex, defaults: defaults).mode = .connected
            var started = 0
            var cancelled = 0
            for chat in [first, other] {
                chat.services.answer = { _, _ in
                    started += 1
                    do { try await Task.sleep(for: .seconds(30)) } catch { cancelled += 1 }
                    return "Late answer"
                }
                type("Keep my draft", in: chat)
                try press(chat.panel.submit)
            }
            try await wait { started == 2 }
            XCTAssertTrue(first.panel.sharing.isEnabled)
            try choose(.never, in: first)
            try await wait { cancelled == 2 }
            for chat in [first, other] {
                XCTAssertEqual(chat.panel.question.string, "Keep my draft")
                XCTAssertFalse(chat.panel.submit.isEnabled)
                XCTAssertTrue(chat.panel.transcript.textView.string.isEmpty)
                XCTAssertNotNil(chat.panel.sharing.image)
            }
        }

        func testPolicyChangeInvalidatesPendingSharingSheet() async throws {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let first = try await makeChat([codex], defaults: defaults)
            let second = try await makeChat([codex], defaults: defaults)
            var decisions = 0
            second.services.confirm = { _, _ in
                decisions += 1
                do { try self.choose(.never, in: first) } catch { XCTFail("Could not change sharing") }
                return .alertFirstButtonReturn
            }
            type("Stay here", in: second)
            try press(second.panel.submit)
            try await wait { second.panel.question.isEditable }
            XCTAssertEqual(decisions, 1)
            XCTAssertFalse(second.panel.submit.isEnabled)
            XCTAssertEqual(second.panel.question.string, "Stay here")
            XCTAssertEqual(AssistantPermission(provider: .codex, defaults: defaults).mode, .never)
        }

        func testStoppingBeforePermissionNeverImpliesTheProviderWasContacted() async throws {
            let chat = try await makeChat([codex])
            let panel = chat.panel
            var entered = false
            var completed = false
            chat.services.confirm = { _, _ in
                entered = true
                try? await Task.sleep(for: .seconds(30))
                completed = true
                return .alertFirstButtonReturn
            }
            type("Which desk is open?", in: chat)
            try press(panel.submit)
            try await wait { entered }
            XCTAssertTrue(panel.progress.isHidden)
            XCTAssertEqual(panel.status.stringValue, assistantString("Review Shared Content"))
            try press(panel.submit)
            try await wait { completed }
            XCTAssertEqual(panel.status.stringValue, assistantString("Stopped."))
            XCTAssertEqual(panel.question.string, "Which desk is open?")
            XCTAssertTrue(panel.ready)
            XCTAssertTrue(panel.transcript.textView.string.isEmpty)
        }

        func testDockedChatNavigatesBetweenCitationsWithoutChangingSelection() async throws {
            _ = NSApplication.shared
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
            let text =
                "# Atlas\n\nFirst passage\n\n" + String(repeating: "A paragraph.\n\n", count: 100) + "**Last passage**"
            try text.write(to: file, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: file) }
            let reader = try ReaderWindow(url: file)
            defer { reader.close() }
            let host = try XCTUnwrap(reader.window)
            host.setContentSize(NSSize(width: 1160, height: 700))
            host.contentView?.layoutSubtreeIfNeeded()
            let item = try assistantCommand(reader)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            let chat = try XCTUnwrap(reader.activeAssistant)
            let panel = chat.panel
            XCTAssertTrue(chat.isDocked)
            XCTAssertTrue(panel.question.window === host)
            let split = try XCTUnwrap(host.contentViewController as? NSSplitViewController)
            let inspector = try XCTUnwrap(split.splitViewItems.last?.viewController as? ContentsSidebar)
            XCTAssertTrue(inspector.showsChat)
            let suite = UUID().uuidString
            chat.services.defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { chat.services.defaults.removePersistentDomain(forName: suite) }
            let installed = codex
            chat.services.availability = { .unsupported }
            chat.services.discover = { [installed] in [installed] }
            chat.services.confirm = { _, owner in
                XCTAssertTrue(owner === host)
                return .alertFirstButtonReturn
            }
            chat.services.answer = { _, _ in "End [[cite:Last passage]] and start [[cite:First passage]]." }
            try await wait { panel.ready }
            chat.rescan()
            try await wait { panel.ready }
            panel.providers.selectItem(withTitle: "Codex")
            try press(panel.providers)
            let surface = reader.reader
            let selection = surface.textView.selectedRange()
            type("Compare", in: chat)
            try press(panel.submit)
            try await wait { panel.question.isEditable }
            XCTAssertTrue(panel.transcript.textView.string.contains("[2]"))
            try await wait { surface.contentView.bounds.minY > 50 }
            let end = surface.contentView.bounds.minY
            panel.transcript.onCitation?(0, 2)
            try await wait { surface.contentView.bounds.minY < end }
            XCTAssertEqual(surface.textView.selectedRange(), selection)
            XCTAssertTrue(reader.performShortcut(.outline))
            XCTAssertFalse(inspector.showsChat)
            XCTAssertNil(panel.question.window)
            XCTAssertTrue(reader.activeAssistant === chat)
            inspector.onOpenAssistant?()
            XCTAssertTrue(panel.question.window === host)
            XCTAssertTrue(panel.transcript.textView.string.contains("[2]"))
            chat.close()
            XCTAssertNil(reader.activeAssistant)
            XCTAssertNil(panel.question.window)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
        }

        func testSelectionRefreshAndDraftTransferRequirePermission() async throws {
            let chat = try await makeChat([claude, codex])
            let panel = chat.panel
            var count = 0
            chat.services.confirm = { _, _ in
                count += 1
                return .alertFirstButtonReturn
            }
            chat.services.answer = { _, _ in "Answer" }
            for title in ["Claude Code", "Codex", "Claude Code"] {
                type("Draft", in: chat)
                panel.providers.selectItem(withTitle: title)
                try press(panel.providers)
                try press(panel.submit)
                XCTAssertFalse(chat.replaceSelection("Changed while sending"))
                try await wait { panel.question.isEditable }
            }
            XCTAssertEqual(count, 3)
            XCTAssertTrue(chat.replaceSelection("Updated passage"))
            XCTAssertTrue(panel.transcript.textView.string.isEmpty)
            type("Explain", in: chat)
            XCTAssertTrue(chat.sharedContent.hasSuffix("Updated passage"))
            XCTAssertFalse(chat.sharedContent.contains("Only this passage"))
            try press(panel.submit)
            try await wait { panel.question.isEditable }
            XCTAssertEqual(count, 4)
            XCTAssertTrue(chat.replaceSelection(nil))
            XCTAssertEqual(panel.source.titleOfSelectedItem, assistantString("Git diff"))
        }

        func testCompactInspectorKeepsTheWholeHeaderAccessibleWithLongDiffContexts() async throws {
            _ = NSApplication.shared
            let patch = String(repeating: "\n@@ -1 +1 @@\n-Before\n+After", count: 400)
            let chat = try XCTUnwrap(ReviewAssistant(document: document, markdown: nil, diff: patch, selection: nil))
            chat.services.defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
            chat.services.availability = { .available }
            chat.services.discover = { [claude] in [claude] }
            let sidebar = ContentsSidebar()
            let host = NSWindow(contentViewController: sidebar)
            host.setContentSize(NSSize(width: 400, height: 480))
            defer {
                chat.close()
                host.close()
            }
            chat.dock(in: sidebar)
            let panel = chat.panel
            try await wait { panel.ready }
            panel.providers.selectItem(withTitle: claude.provider.title)
            try press(panel.providers)
            panel.source.selectItem(withTitle: assistantString("Diff excerpts"))
            try press(panel.source)
            sidebar.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(sidebar.view.frame.width, 400, accuracy: 1)
            XCTAssertEqual(panel.source.toolTip, assistantString("Diff excerpts"))
            XCTAssertEqual(panel.providers.titleOfSelectedItem, claude.provider.title)
            XCTAssertTrue(panel.more.isHidden)
            XCTAssertTrue(chat.prepareDraft("What changed?"))
            sidebar.view.layoutSubtreeIfNeeded()
            try await captureExploreWindow(host, named: "assistant-context-compact")
            for button in [panel.providers, panel.modelPicker, panel.sharing, panel.source, panel.more] {
                XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
                XCTAssertFalse(button.visibleRect.isEmpty)
                XCTAssertTrue(sidebar.view.bounds.contains(button.convert(button.bounds, to: sidebar.view)))
                XCTAssertFalse(try XCTUnwrap(button.accessibilityLabel()).isEmpty)
            }
            let picker = panel.modelPicker
            if picker.bounds.width < picker.intrinsicContentSize.width {
                XCTAssertEqual(picker.imagePosition, .imageOnly)
                XCTAssertNotNil(picker.item(at: 0)?.image)
            } else {
                XCTAssertEqual(picker.imagePosition, .noImage)
            }
            XCTAssertGreaterThanOrEqual(panel.source.bounds.width, panel.source.intrinsicContentSize.width)
            XCTAssertGreaterThanOrEqual(panel.providers.bounds.width, panel.providers.intrinsicContentSize.width)
            host.setContentSize(NSSize(width: 600, height: 480))
            sidebar.view.layoutSubtreeIfNeeded()
            let wideProvider = panel.providers.convert(panel.providers.bounds, to: sidebar.view)
            let wideScope = panel.source.convert(panel.source.bounds, to: sidebar.view)
            XCTAssertTrue(wideProvider.minY...wideProvider.maxY ~= wideScope.midY)
            XCTAssertEqual(panel.modelPicker.title, assistantString("model.default"))
            XCTAssertEqual(panel.question.string, "What changed?")
            let tabs = try XCTUnwrap(sidebar.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
            let selected = tabs.selectedSegment
            XCTAssertEqual(selected, tabs.segmentCount - 1)
            guard selected >= 0 else { return XCTFail("Assistant lost focus while resizing") }
            XCTAssertEqual(tabs.label(forSegment: selected), assistantString("Assistant"))
            let segments = try XCTUnwrap(tabs.cell?.accessibilityChildren() as? [NSAccessibilityProtocol])
            XCTAssertEqual(segments.last?.accessibilityLabel(), assistantString("Assistant"))
            try await captureExploreWindow(host, named: "assistant-context-wide")
            // A long translation (e.g. French) can still exceed the room left
            // for the model. Widen by the exact shortfall, then require text.
            let missing = picker.intrinsicContentSize.width - picker.bounds.width
            if missing > 0 {
                XCTAssertEqual(picker.imagePosition, .imageOnly)
                host.setContentSize(NSSize(width: sidebar.view.bounds.width + ceil(missing), height: 480))
                sidebar.view.layoutSubtreeIfNeeded()
                try await captureExploreWindow(host, named: "assistant-context-expanded")
            }
            XCTAssertGreaterThanOrEqual(picker.bounds.width, picker.intrinsicContentSize.width)
            XCTAssertEqual(picker.imagePosition, .noImage)
        }

        func testStarterQuestionsSelectionContentAndExplicitComparisonSides() async throws {
            let chat = try await makeChat([claude, codex])
            let panel = chat.panel
            XCTAssertFalse(panel.submit.isEnabled)
            XCTAssertTrue(panel.styleMask.contains(.resizable))
            XCTAssertEqual(panel.providers.titleOfSelectedItem, claude.provider.title)
            XCTAssertEqual(panel.source.titleOfSelectedItem, assistantString("Selection"))
            let starters = panel.suggestions.arrangedSubviews.compactMap { $0 as? NSButton }
            XCTAssertEqual(starters.count, 1)
            XCTAssertEqual(starters[0].title, assistantString("Explain Selection"))
            let starter = "Please explain this."
            type(starter, in: chat)
            XCTAssertTrue(panel.suggestions.isHidden)
            XCTAssertTrue(panel.transcript.textView.string.isEmpty)
            panel.contentView?.layoutSubtreeIfNeeded()
            let editor = try XCTUnwrap(panel.question.enclosingScrollView)
            XCTAssertFalse(panel.transcript.safeAreaRect.isEmpty)
            XCTAssertFalse(editor.documentVisibleRect.isEmpty)
            let send = panel.submit.convert(panel.submit.alignmentRect(forFrame: panel.submit.bounds), to: nil)
            let field = editor.convert(editor.bounds, to: nil)
            XCTAssertFalse(field.intersects(send), "\(field) vs \(send)")
            XCTAssertGreaterThanOrEqual(panel.submit.frame.width, try XCTUnwrap(panel.submit.image).size.width)
            for (index, value) in ["Only this passage", "-old\n+new", "New document", "Old document"].enumerated() {
                panel.source.selectItem(at: index)
                try press(panel.source)
                let preview = chat.sharedContent
                XCTAssertTrue(preview.contains(starter))
                XCTAssertTrue(preview.hasSuffix(value))
                XCTAssertFalse(preview.contains(document.path))
                if index != 2 { XCTAssertFalse(preview.contains("New document")) }
                if index != 3 { XCTAssertFalse(preview.contains("Old document")) }
            }
        }

        func testMountedPermissionSheetEscapesCancelsAndRetriesWithoutConnecting() async throws {
            try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires an AppKit desktop.")
            let chat = try await makeChat([codex])
            let panel = chat.panel
            let permission = AssistantPermission(provider: .codex, defaults: chat.services.defaults)
            let present = ReviewAssistant.Services().confirm
            var sends = 0
            chat.services.answer = { _, _ in
                sends += 1
                return "The second wording."
            }
            var sheet: NSAlert?
            chat.services.confirm = { alert, window in
                sheet = alert
                return await present(alert, window)
            }
            panel.orderFront(nil)
            let question = "Which wording is clearer?"
            type(question, in: chat)
            for attempt in 0...2 {
                sheet = nil
                try press(panel.submit)
                try await wait { sheet?.window.sheetParent != nil }
                let alert = try XCTUnwrap(sheet)
                XCTAssertNil(alert.window.defaultButtonCell)
                XCTAssertEqual(alert.buttons.first?.keyEquivalent, "")
                if attempt == 0 {
                    try await captureExploreWindow(alert.window, named: "assistant-permission")
                    let escape = try XCTUnwrap(
                        NSEvent.keyEvent(
                            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                            windowNumber: alert.window.windowNumber, context: nil, characters: "\u{1b}",
                            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
                    XCTAssertTrue(alert.window.performKeyEquivalent(with: escape))
                } else if attempt == 1 {
                    try XCTUnwrap(alert.buttons.last).performClick(nil)
                } else {
                    try XCTUnwrap(alert.buttons.first).performClick(nil)
                }
                try await wait { panel.ready && alert.window.sheetParent == nil }
                XCTAssertEqual(permission.mode, .ask)
                XCTAssertEqual(panel.question.string, attempt < 2 ? question : "")
                XCTAssertEqual(sends, attempt < 2 ? 0 : 1)
            }
        }

        func testEscapeAndDismissalCannotAuthorizeSharing() async throws {
            let chat = try await makeChat([codex])
            let panel = chat.panel
            type("Do not send", in: chat)
            var decisions = 0
            let cancellations: [NSApplication.ModalResponse] = [.alertSecondButtonReturn, .cancel, .abort, .stop]
            chat.services.confirm = { alert, _ in
                guard let escape = alert.buttons.firstIndex(where: { $0.keyEquivalent == "\u{1b}" }) else {
                    XCTFail("Missing Escape binding")
                    return .cancel
                }
                XCTAssertEqual(escape, 1)
                XCTAssertEqual(alert.buttons[escape].title, assistantString("Cancel"))
                defer { decisions += 1 }
                return cancellations[decisions]
            }
            for _ in cancellations {
                try press(panel.submit)
                try await wait { panel.question.isEditable }
                XCTAssertEqual(panel.question.string, "Do not send")
                XCTAssertTrue(panel.transcript.textView.string.isEmpty)
            }
            XCTAssertEqual(decisions, cancellations.count)
        }

        func testSharingPreviewCannotSurviveEditsOrFollowARecipientSwitch() async throws {
            let chat = try await makeChat([claude, codex], selection: nil)
            defer { chat.close() }
            type("Check this date.", in: chat)
            let menu = try XCTUnwrap(chat.sharingMenu())
            let item = try XCTUnwrap(menu.item(withTitle: assistantString("Review Shared Content")))
            try press(item)
            let preview = try XCTUnwrap(chat.sharingPreview)
            XCTAssertEqual(preview.animates, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            type("Check this number.", in: chat)
            XCTAssertNil(chat.sharingPreview)
            try press(item)
            XCTAssertNotNil(chat.sharingPreview)
            chat.panel.providers.selectItem(withTitle: "Codex")
            try press(chat.panel.providers)
            XCTAssertNil(chat.sharingPreview)
            try press(item)
            XCTAssertNil(chat.sharingPreview)
            XCTAssertEqual(chat.panel.question.string, "Check this number.")
        }

        func testSharedContentFollowupsSwitchAndReset() async throws {
            let chat = try await makeChat([claude, codex], selection: nil)
            let panel = chat.panel
            var sent: [String] = []
            var approvals = 0
            chat.services.confirm = { alert, _ in
                approvals += 1
                XCTAssertTrue(alert.messageText.contains(approvals == 3 ? "OpenAI" : "Anthropic"))
                XCTAssertEqual(alert.buttons.first?.keyEquivalent, "")
                XCTAssertEqual(alert.buttons.last?.title, assistantString("Cancel"))
                XCTAssertEqual(alert.buttons.last?.keyEquivalent, "\u{1b}")
                XCTAssertFalse(alert.informativeText.contains("-old"))
                return approvals == 1 ? .alertSecondButtonReturn : .alertFirstButtonReturn
            }
            chat.services.answer = { text, installation in
                sent.append(text)
                return "Reply from " + installation.provider.title
            }
            XCTAssertEqual(panel.source.titleOfSelectedItem, assistantString("Git diff"))
            XCTAssertTrue(panel.reset.isHidden)
            XCTAssertTrue(panel.recovery.isHidden)
            type("What changed?", in: chat)
            XCTAssertFalse(panel.reset.isHidden)
            let content = chat.sharedContent
            XCTAssertTrue(content.hasSuffix("-old\n+new"))
            XCTAssertFalse(content.contains("[[cite:"))
            XCTAssertNotNil(chat.sharingMenu()?.item(withTitle: assistantString("Review Shared Content")))
            try press(panel.submit)
            try await wait { panel.question.isEditable }
            XCTAssertTrue(sent.isEmpty)
            XCTAssertEqual(panel.question.string, "What changed?")
            XCTAssertTrue(chat.textView(panel.question, doCommandBy: #selector(NSResponder.insertNewline(_:))))
            try await wait { panel.question.isEditable }
            XCTAssertEqual(sent.count, 1)
            XCTAssertTrue(sent.first?.contains("[[cite:") == true)
            XCTAssertTrue(sent.first?.hasSuffix("-old\n+new") == true)
            XCTAssertTrue(panel.question.string.isEmpty)
            XCTAssertTrue(panel.transcript.textView.string.contains("Reply from Claude Code"))
            type("Why?", in: chat)
            XCTAssertTrue(chat.sharedContent.contains("What changed?"))
            XCTAssertTrue(chat.sharedContent.contains("Reply from Claude Code"))
            try press(panel.submit)
            try await wait { panel.question.isEditable }
            XCTAssertEqual(approvals, 2)
            XCTAssertTrue(sent.last?.contains("What changed?") == true)
            XCTAssertTrue(sent.last?.contains("Reply from Claude Code") == true)
            panel.providers.selectItem(withTitle: "Codex")
            try press(panel.providers)
            XCTAssertTrue(panel.transcript.textView.string.isEmpty)
            type("Second opinion?", in: chat)
            try press(panel.submit)
            try await wait { panel.question.isEditable }
            XCTAssertEqual(approvals, 3)
            XCTAssertFalse(try XCTUnwrap(sent.last).contains("Claude"))
            panel.providers.selectItem(withTitle: "Claude Code")
            try press(panel.providers)
            XCTAssertTrue(panel.transcript.textView.string.contains("Why?"))
            chat.rescan()
            XCTAssertFalse(panel.submit.isEnabled)
            try await wait { panel.ready }
            try press(panel.reset)
            XCTAssertTrue(panel.transcript.textView.string.isEmpty)
            type("Start again", in: chat)
            try press(panel.submit)
            try await wait { panel.question.isEditable }
            XCTAssertEqual(approvals, 4)
            XCTAssertFalse(try XCTUnwrap(sent.last).contains("Why?"))
        }

        func testRemembersChoiceWithoutAutomaticFallbackOrSending() async throws {
            let name = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let first = try await makeChat([claude, codex], defaults: defaults)
            first.panel.providers.selectItem(withTitle: "Codex")
            try press(first.panel.providers)
            let second = try await makeChat([claude, codex], defaults: defaults)
            XCTAssertEqual(second.panel.providers.titleOfSelectedItem, "Codex")
            let third = try await makeChat([claude], defaults: defaults)
            type("What changed?", in: third)
            XCTAssertFalse(third.panel.submit.isEnabled)
            third.panel.providers.selectItem(withTitle: "Claude Code")
            try press(third.panel.providers)
            XCTAssertTrue(third.panel.submit.isEnabled)
            let empty = try await makeChat([], defaults: defaults)
            type("Ready", in: empty)
            XCTAssertFalse(empty.panel.submit.isEnabled)
            XCTAssertFalse(empty.panel.providers.isEnabled)
            empty.services.discover = { [claude] in [claude] }
            XCTAssertFalse(empty.panel.recovery.isHidden)
            try press(empty.panel.recovery)
            try await wait { empty.panel.ready }
            XCTAssertEqual(empty.panel.question.string, "Ready")
            XCTAssertTrue(empty.panel.submit.isEnabled)
        }

        func testStopFailureAndClosePreserveDraftAndRejectLateReplies() async throws {
            let chat = try await makeChat([codex])
            let panel = chat.panel
            var attempts = 0
            chat.services.answer = { _, _ in
                attempts += 1
                switch attempts {
                case 1:
                    try? await Task.sleep(for: .seconds(30))
                    return "Late"
                case 2: throw AssistantRunner.Failure.timeout
                case 3: throw AssistantRunner.Failure.installation
                default: throw AssistantRunner.Failure.process
                }
            }
            type("Question", in: chat)
            try press(panel.submit)
            try await wait { attempts == 1 }
            XCTAssertFalse(panel.providers.isEnabled)
            XCTAssertFalse(panel.source.isEnabled)
            let host = try XCTUnwrap(panel.submit.window)
            let root = try XCTUnwrap(host.contentView)
            root.layoutSubtreeIfNeeded()
            XCTAssertTrue(panel.question.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(panel.providers.isHiddenOrHasHiddenAncestor)
            XCTAssertFalse(panel.progress.isHiddenOrHasHiddenAncestor)
            XCTAssertFalse(panel.status.isHiddenOrHasHiddenAncestor)
            XCTAssertFalse(panel.submit.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(panel.submit.accessibilityLabel(), assistantString("Stop"))
            XCTAssertEqual(panel.submit.keyEquivalent, "\u{1B}")
            let stop = panel.submit.convert(panel.submit.bounds, to: root)
            let message = panel.status.convert(panel.status.bounds, to: root)
            XCTAssertTrue(stop.minY...stop.maxY ~= message.midY)
            XCTAssertFalse(stop.intersects(message))
            try await captureExploreWindow(panel, named: "assistant-waiting")
            try press(panel.submit)
            root.layoutSubtreeIfNeeded()
            XCTAssertFalse(panel.question.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(panel.question.isEditable)
            XCTAssertEqual(panel.question.string, "Question")
            XCTAssertTrue(panel.progress.isHidden)
            XCTAssertTrue(panel.submit.keyEquivalent.isEmpty)
            let send = panel.submit.convert(panel.submit.bounds, to: root)
            XCTAssertTrue(send.contains(NSPoint(x: stop.midX, y: stop.midY)))
            try await captureExploreWindow(panel, named: "assistant-stopped")
            for _ in 0..<3 {
                try press(panel.submit)
                try await wait { panel.question.isEditable }
                XCTAssertEqual(panel.question.string, "Question")
                XCTAssertFalse(panel.transcript.textView.string.contains("Late"))
                if attempts == 2 { try await captureExploreWindow(panel, named: "assistant-timeout") }
                if attempts == 3 { try await captureExploreWindow(panel, named: "assistant-rescan") }
            }
            XCTAssertEqual(attempts, 4)
            try press(panel.reset)
            type("One more", in: chat)
            try press(panel.submit)
            chat.close()
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(attempts, 4)
        }

        func testSetupAndSignInHelpKeepDraftPrivateAndNeverRetryAutomatically() async throws {
            let chat = try await makeChat([])
            let panel = chat.panel
            type("Private draft", in: chat)
            XCTAssertFalse(panel.setup.isHiddenOrHasHiddenAncestor)
            try await captureExploreWindow(panel, named: "assistant-setup-required")
            let setup = expectation(forNotification: .readerShowToolSetup, object: chat) {
                $0.userInfo == nil
            }
            try press(panel.setup)
            await fulfillment(of: [setup], timeout: 1)
            XCTAssertFalse(panel.submit.isEnabled)
            XCTAssertEqual(panel.question.string, "Private draft")

            chat.services.discover = { [codex] in [codex] }
            try press(panel.recovery)
            try await wait { panel.ready }
            XCTAssertTrue(panel.setup.isHidden)
            var requests = 0
            chat.services.answer = { _, _ in
                requests += 1
                throw AssistantRunner.Failure.signIn
            }
            try press(panel.submit)
            try await wait { panel.ready }
            XCTAssertEqual(panel.recovery.title, assistantString("setup.open"))
            try await captureExploreWindow(panel, named: "assistant-auth-required")
            let signIn = expectation(forNotification: .readerShowToolSetup, object: nil)
            try press(panel.recovery)
            await fulfillment(of: [signIn], timeout: 1)
            XCTAssertEqual(requests, 1)
            XCTAssertEqual(panel.question.string, "Private draft")
            XCTAssertEqual(AssistantPermission(provider: .codex, defaults: chat.services.defaults).mode, .ask)
        }

        func testFailuresKeepTheQuestionAndOfferSpecificRecovery() async throws {
            let chat = try await makeChat([codex])
            let panel = chat.panel
            type("What triggers a rollback?", in: chat)
            let cases: [(AssistantRunner.Failure, String)] = [
                (.permissionDenied, "setup.denied"),
                (.signIn, "setup.signIn"),
                (.network, "Check your connection, then try again."),
                (.usageLimit, "Usage limit reached. Try later or choose another assistant."),
                (.installation, "setup.changed"),
                (.unsupportedCLI, "setup.update"),
                (.unsupportedModel, "model.rejected"),
                (.context, "response.context"),
                (.responseTooLarge, "response.tooLarge"),
                (.process, "No answer received. Try again or choose another assistant."),
            ]
            for (failure, message) in cases {
                chat.services.answer = { _, _ in throw failure }
                try press(panel.submit)
                try await wait { panel.question.isEditable }
                XCTAssertEqual(panel.status.stringValue, assistantString(message))
                switch failure {
                case .signIn, .permissionDenied, .unsupportedCLI:
                    XCTAssertFalse(panel.recovery.isHidden)
                    XCTAssertEqual(panel.recovery.title, assistantString("setup.open"))
                case .installation:
                    XCTAssertFalse(panel.recovery.isHidden)
                    XCTAssertEqual(panel.recovery.title, assistantString("Rescan"))
                case .network, .process:
                    XCTAssertFalse(panel.recovery.isHidden)
                    XCTAssertEqual(panel.recovery.title, pullRequestString("retry"))
                default:
                    XCTAssertTrue(panel.recovery.isHidden)
                }
                XCTAssertEqual(panel.question.string, "What triggers a rollback?")
                XCTAssertTrue(panel.submit.isEnabled)
                XCTAssertEqual(panel.providers.titleOfSelectedItem, "Codex")
            }
        }

        func testClaudeConfigurationAndResponseValidation() throws {
            let options = ReviewAssistantClaude.arguments
            for flag in ["--safe-mode", "--no-session-persistence", "--strict-mcp-config", "--disable-slash-commands"] {
                XCTAssertTrue(options.contains(flag))
            }
            XCTAssertEqual(options[try XCTUnwrap(options.firstIndex(of: "--tools")) + 1], "")
            XCTAssertEqual(options[try XCTUnwrap(options.firstIndex(of: "--disallowedTools")) + 1], "*")
            XCTAssertTrue(options.contains("mcp__*"))
            let response = Data(#"{"is_error":false,"result":"A short answer."}"#.utf8)
            XCTAssertEqual(try ReviewAssistantClaude.decode(response), "A short answer.")
            for invalid in [
                #"{"is_error":true,"result":"Account details"}"#, "wrong", #"{"is_error":false,"result":" "}"#,
            ] {
                XCTAssertThrowsError(try ReviewAssistantClaude.decode(Data(invalid.utf8)))
            }
        }

        func testSubprocessUsesLiteralStdinAndHandlesFailureAndTimeout() async throws {
            let input = "Sample $(echo abc)\n'💬'\n" + String(repeating: "a", count: 100_000)
            let output = try await AssistantRunner.execute(
                URL(fileURLWithPath: "/bin/cat"), arguments: [], input: input)
            XCTAssertEqual(output, Data(input.utf8))
            let path = try await AssistantRunner.execute(
                URL(fileURLWithPath: "/bin/pwd"), arguments: [], input: "")
            let temporary = String(decoding: path, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            XCTAssertFalse(FileManager.default.fileExists(atPath: temporary))
            do {
                _ = try await AssistantRunner.execute(
                    URL(fileURLWithPath: "/usr/bin/false"), arguments: [], input: "")
                XCTFail("Expected failure")
            } catch AssistantRunner.Failure.process {}
            do {
                _ = try await AssistantRunner.execute(
                    URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"],
                    input: "", timeout: .milliseconds(10))
                XCTFail("Expected timeout")
            } catch AssistantRunner.Failure.timeout {}
        }

        func testCancellationAndApplicationTerminationStopTheChildProcess() async throws {
            for quit in [false, true] {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/sleep")
                process.arguments = ["15"]
                let pipe = Pipe()
                process.standardOutput = pipe
                let center = NotificationCenter()
                let request = Task {
                    try await AssistantRunner.run(
                        process, output: pipe.fileHandleForReading,
                        timeout: .seconds(3), center: center)
                }
                for _ in 0..<50 where !process.isRunning {
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertTrue(process.isRunning)
                if quit {
                    center.post(name: NSApplication.willTerminateNotification, object: nil)
                } else {
                    request.cancel()
                }
                do {
                    try await request.value
                    XCTFail("Unexpected success")
                } catch is CancellationError {
                    XCTAssertFalse(quit)
                } catch AssistantRunner.Failure.process {
                    XCTAssertTrue(quit)
                }
                XCTAssertFalse(process.isRunning)
            }
        }

        func testRejectsOversizeOutput() async throws {
            do {
                _ = try await AssistantRunner.execute(
                    URL(fileURLWithPath: "/bin/cat"), arguments: [],
                    input: String(repeating: "a", count: AssistantRunner.transportLimit + 1))
                XCTFail("Expected failure")
            } catch AssistantRunner.Failure.responseTooLarge {}
        }

    #else
        func testAppStoreBuildOffersCopyWhenAppleIntelligenceUnavailable() async throws {
            _ = NSApplication.shared
            let chat = try XCTUnwrap(ReviewAssistant(document: document, markdown: "Guide", diff: nil, selection: nil))
            chat.services.availability = { .disabled }
            chat.dock(in: ContentsSidebar())
            try await wait { chat.panel.ready }
            XCTAssertEqual(chat.panel.submit.title, assistantString("Copy Question and Context"))
            var copied: String?
            chat.writeClipboard = {
                copied = $0
                return true
            }
            type("Question", in: chat)
            chat.panel.modes.selectItem(at: 0)
            try press(chat.panel.modes)
            chat.panel.modes.selectItem(at: 1)
            try press(chat.panel.modes)
            try press(chat.panel.submit)
            XCTAssertEqual(copied, chat.sharedContent)
            XCTAssertTrue(try XCTUnwrap(copied).hasSuffix("Guide"))
            XCTAssertEqual(chat.panel.transcript.textView.string, copied)
            XCTAssertFalse(try XCTUnwrap(copied).contains("[[cite:"))
            XCTAssertTrue(chat.panel.sharing.isHidden)
        }
    #endif
}
