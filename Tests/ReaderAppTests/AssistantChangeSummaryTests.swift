import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantChangeSummaryTests: XCTestCase {
    private let patch = "--- a/Deploy.md\n+++ b/Deploy.md\n@@ -1,2 +1,2 @@\n ## Deploy\n-Timeout 30 s\n+Timeout 60 s\n"

    func testFreshSummaryUsesOnlyThisFileAndIncludesBothSides() {
        var chat = AssistantConversation(
            markdown: "Private document", diff: patch, selection: "Private selection",
            current: "Private working copy", previous: "Private base")
        let scope = AssistantConversation.Scope.diff
        chat.append(question: "Unrelated discussion", answer: "Stale decision.", scope: scope, provider: .onDevice)
        let prompt = chat.prompt(scope.summaryQuestion, scope: scope, provider: .onDevice)
        XCTAssertTrue(prompt.contains(assistantString("change.summary.format")))
        XCTAssertTrue(prompt.contains("[[cite:"))
        XCTAssertTrue(prompt.hasSuffix(patch))
        XCTAssertFalse(prompt.contains("Private"))
        XCTAssertFalse(prompt.contains("Stale decision"))
        XCTAssertTrue(chat.prompt("Why?", scope: scope, provider: .onDevice).contains("Stale decision"))
        XCTAssertFalse(chat.scopes.contains(.diffExcerpts))
    }

    func testOnlyCompleteHunksEnterExcerptsAndOnlyShownEvidenceCanLink() throws {
        let large = "@@ -10 +10 @@\n-Excluded limit\n+" + String(repeating: "🏔️", count: 3000) + "\n"
        let last = "@@ -20 +20 @@\n-Skip check\r\n+First verify backups\r\n"
        let full = patch + large + last
        var chat = AssistantConversation(markdown: nil, diff: full, selection: nil)
        let scope = AssistantConversation.Scope.diffExcerpts
        XCTAssertTrue(chat.scopes.contains(scope))
        let prompt = chat.prompt(scope.summaryQuestion, scope: scope, provider: .onDevice)
        XCTAssertTrue(prompt.contains("+Timeout 60 s"))
        XCTAssertTrue(prompt.hasSuffix(last))
        XCTAssertFalse(prompt.contains("Excluded limit"))
        XCTAssertTrue(prompt.contains(assistantString("change.summary.partial")))
        XCTAssertTrue(chat.prompt("More?", scope: .diff, provider: .onDevice).hasSuffix(full))
        chat.append(
            question: scope.summaryQuestion, answer: "Roll back [[cite:Excluded limit]] [[cite:+First verify backups]]",
            scope: scope, provider: .onDevice)
        let turn = try XCTUnwrap(chat.turns(scope: scope, provider: .onDevice).first)
        XCTAssertEqual(turn.evidence.count, 1)
        XCTAssertEqual(turn.evidence.first?.sourceRange, (full as NSString).range(of: "+First verify backups"))
        XCTAssertTrue(chat.turns(scope: .diff, provider: .onDevice).isEmpty)
        let huge = AssistantConversation(markdown: nil, diff: "--- a/x\n+++ b/x\n" + large, selection: nil)
        XCTAssertEqual(huge.scopes, [.diff])
    }

    private func showChat(diff: String? = nil, lastUsed: AssistantModel? = nil) throws -> ReviewAssistant {
        _ = NSApplication.shared
        let chat = try XCTUnwrap(
            ReviewAssistant(
                document: URL(fileURLWithPath: "/sample/Deploy.md"), markdown: nil, diff: diff ?? patch,
                selection: "The unrelated North Hall key is missing."))
        chat.services.defaults = UserDefaults(suiteName: UUID().uuidString)!
        chat.services.defaults.set(lastUsed?.preference, forKey: AssistantModel.lastUsedKey)
        chat.services.availability = { .available }
        #if !APP_STORE
            chat.services.discover = { [.init(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))] }
            chat.services.answer = { _, _ in
                XCTFail("An external provider must never receive the summary automatically")
                return ""
            }
        #endif
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        chat.present(in: host)
        return chat
    }

    private func settle(_ chat: ReviewAssistant) async throws {
        for _ in 0..<200 {
            // A large diff can still be matching citations after the composer becomes ready.
            if chat.panel.ready && !chat.analysis.loading { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Summary did not settle (ready: \(chat.panel.ready), loading: \(chat.analysis.loading))")
    }

    func testExplicitReviewActionSelectsDiffAndRunsLocallyAfterDiscovery() async throws {
        let chat = try showChat()
        defer { chat.close() }
        var prompts = [String]()
        chat.services.localAnswer = { text in
            prompts.append(text)
            return "- **Timeout**\n  - 30 s → 60 s [[cite:+Timeout 60 s]]"
        }
        XCTAssertTrue(chat.prepareChangeSummary())
        // The Stop button must not turn a repeated Return into a cancellation.
        chat.panel.question.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(chat.panel.submit.title, assistantString("Stop"))
        try await settle(chat)
        XCTAssertEqual(chat.panel.source.titleOfSelectedItem, assistantString("Git diff"))
        XCTAssertEqual(prompts.count, 1)
        XCTAssertTrue(prompts.first?.hasSuffix(patch) == true)
        XCTAssertTrue(chat.analysis.findings.items.contains { $0.text.contains("60 s") })
        XCTAssertTrue(chat.prepareDraft("Keep my unsent question"))
        XCTAssertFalse(chat.prepareChangeSummary())
        XCTAssertEqual(chat.panel.question.string, "Keep my unsent question")
    }

    func testExplicitDiscussionRunsOnceAfterDiscoveryWithOnlyTheChosenQuote() async throws {
        let chat = try showChat()
        defer { chat.close() }
        var prompts = [String]()
        chat.services.localAnswer = { text in
            prompts.append(text)
            return "Check which team checks the gate."
        }
        chat.discussFeedback("Who checks the gate?", scope: .notes) { true }
        try await settle(chat)
        let prompt = try XCTUnwrap(prompts.first)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertTrue(prompt.contains("Who checks the gate?"))
        XCTAssertFalse(prompt.contains("North Hall"))
        XCTAssertFalse(prompt.contains("Timeout"))
    }

    func testLeavingDiscussionDuringDiscoveryKeepsFeedbackUnsent() async throws {
        let chat = try showChat()
        defer { chat.close() }
        chat.services.localAnswer = { _ in
            XCTFail("The user left the discussion")
            return ""
        }
        chat.discussFeedback("Who checks the gate?") { true }
        chat.setChatVisible(false)
        try await settle(chat)
        XCTAssertEqual(chat.panel.question.string, workspaceAction("discuss"))
    }

    func testEditedDraftDuringDiscoveryCancelsLocalGeneration() async throws {
        let chat = try showChat()
        defer { chat.close() }
        chat.services.localAnswer = { _ in
            XCTFail("The user changed the prepared question")
            return ""
        }
        XCTAssertTrue(chat.prepareChangeSummary())
        chat.panel.question.string = "New question"
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: chat.panel.question))
        try await settle(chat)
        XCTAssertEqual(chat.panel.question.string, "New question")
    }

    func testLargeLocalReviewIsVisiblyPartialAndPermissionScopeStaysPartial() async throws {
        let large = "@@ -10 +10 @@\n-Excluded limit\n+" + String(repeating: "🏔️", count: 3000) + "\n"
        let chat = try showChat(diff: patch + large)
        defer { chat.close() }
        try await settle(chat)
        var prompts = [String]()
        chat.services.localAnswer = { text in
            if text.contains("Excluded limit") { throw AppleAssistant.Failure.context }
            prompts.append(text)
            return "30 s → 60 s [[cite:+Timeout 60 s]]"
        }
        XCTAssertTrue(chat.prepareChangeSummary())
        try await settle(chat)
        XCTAssertEqual(chat.panel.source.titleOfSelectedItem, assistantString("Diff excerpts"))
        XCTAssertTrue(chat.analysis.findings.partial)
        XCTAssertTrue(chat.analysis.progress.contains(overviewString("partial")))
        XCTAssertEqual(
            chat.analysis.findings.items.first?.evidence.first?.sourceRange,
            (patch as NSString).range(of: "+Timeout 60 s"))
        XCTAssertFalse(try XCTUnwrap(prompts.first).contains("Excluded limit"))
        XCTAssertTrue(chat.prepareDraft("Why?"))
        let button = chat.panel.submit
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(button.action), to: button.target, from: button))
        try await settle(chat)
        XCTAssertEqual(prompts.count, 2)
        XCTAssertFalse(try XCTUnwrap(prompts.last).contains("Excluded limit"))
    }

    func testHidingChatDuringDiscoveryLeavesTheQuestionUnsent() async throws {
        let chat = try showChat()
        defer { chat.close() }
        chat.services.localAnswer = { _ in
            XCTFail("Hidden chats must not start reviews")
            return ""
        }
        XCTAssertTrue(chat.prepareChangeSummary())
        chat.setChatVisible(false)
        try await settle(chat)
        chat.setChatVisible(true)
        XCTAssertEqual(chat.panel.question.string, AssistantConversation.Scope.diff.summaryQuestion)
    }

    func testLeavingTabCancelsQueuedReviewWithoutDiscardingTheQuestion() async throws {
        let chat = try showChat()
        defer { chat.close() }
        var sent = 0
        chat.services.localAnswer = { _ in
            sent += 1
            return "Reviewed."
        }
        XCTAssertTrue(chat.prepareChangeSummary())
        chat.cancelDeferredCommand()
        try await settle(chat)
        XCTAssertEqual(sent, 0)
        XCTAssertEqual(chat.panel.question.string, AssistantConversation.Scope.diff.summaryQuestion)
        let button = chat.panel.submit
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(button.action), to: button.target, from: button))
        try await settle(chat)
        XCTAssertEqual(sent, 1)
        XCTAssertTrue(chat.analysis.isAnalysis)
    }

    func testStopBeforeDiscoveryAndRetryOnlyTheRequestedReview() async throws {
        let chat = try showChat()
        defer { chat.close() }
        let panel = chat.panel
        var sent = [String]()
        chat.services.localAnswer = { text in
            sent.append(text)
            if sent.count == 1 { throw AppleAssistant.Failure.busy }
            return "Reviewed [[cite:+Timeout 60 s]]"
        }
        XCTAssertTrue(chat.prepareChangeSummary())
        XCTAssertTrue(panel.submit.isEnabled)
        XCTAssertEqual(panel.submit.title, assistantString("Stop"))
        XCTAssertEqual(panel.status.stringValue, assistantString("Looking for assistants…"))
        panel.submit.performClick(nil)
        try await settle(chat)
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(panel.question.string, AssistantConversation.Scope.diff.summaryQuestion)
        panel.submit.performClick(nil)
        try await settle(chat)
        XCTAssertEqual(sent.count, 1)
        XCTAssertFalse(panel.recovery.isHidden)
        XCTAssertEqual(panel.recovery.title, pullRequestString("retry"))
        panel.recovery.performClick(nil)
        try await settle(chat)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.first, sent.last)
        XCTAssertFalse(try XCTUnwrap(sent.last).contains("North Hall"))
        XCTAssertTrue(chat.analysis.isAnalysis)
        XCTAssertTrue(panel.recovery.isHidden)
    }

    func testEscapeDuringDiscoveryStopsTheQueuedReviewWithoutEditorFocus() async throws {
        let chat = try showChat()
        defer { chat.close() }
        let panel = chat.panel
        chat.services.localAnswer = { _ in
            XCTFail("Escape cancelled the prepared review")
            return ""
        }
        XCTAssertTrue(chat.prepareChangeSummary())
        XCTAssertEqual(panel.submit.accessibilityHelp(), assistantString("Looking for assistants…"))
        XCTAssertTrue(panel.makeFirstResponder(nil))
        let escape = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        XCTAssertTrue(panel.performKeyEquivalent(with: escape))
        try await settle(chat)
        XCTAssertEqual(panel.status.stringValue, assistantString("Stopped."))
        XCTAssertEqual(panel.question.string, AssistantConversation.Scope.diff.summaryQuestion)
        XCTAssertTrue(panel.submit.keyEquivalent.isEmpty)
        XCTAssertTrue(panel.submit.isEnabled)
    }

    #if !APP_STORE
        func testSharingChangeDuringDiscoveryRequiresANewSend() async throws {
            let chat = try showChat(lastUsed: .external(.codex))
            defer { chat.close() }
            var requests = 0
            chat.services.answer = { _, _ in
                requests += 1
                return "Reviewed."
            }
            chat.services.confirm = { _, _ in
                XCTFail("No pending approval may survive a change of policy.")
                return .cancel
            }
            XCTAssertTrue(chat.prepareChangeSummary())
            AssistantPermission(provider: .codex, defaults: chat.services.defaults).mode = .connected
            try await settle(chat)
            XCTAssertEqual(requests, 0)
            XCTAssertEqual(chat.panel.question.string, AssistantConversation.Scope.diff.summaryQuestion)
            let button = chat.panel.submit
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(button.action), to: button.target, from: button))
            try await settle(chat)
            XCTAssertEqual(requests, 1)
        }

        func testExplicitChangeSummaryHonorsApprovedProviderWithoutASecondSend() async throws {
            let chat = try showChat(lastUsed: .external(.codex))
            defer { chat.close() }
            var sent = [String]()
            chat.services.answer = { text, _ in
                sent.append(text)
                return "Reviewed."
            }
            // A Settings change during discovery must leave this chat on the original destination.
            chat.services.defaults.set(AssistantModel.onDevice.preference, forKey: AssistantModel.defaultKey)
            AssistantPermission(provider: .codex, defaults: chat.services.defaults).mode = .always
            chat.services.localAnswer = { _ in
                XCTFail("Never replace an explicit provider choice")
                return ""
            }
            XCTAssertTrue(chat.prepareChangeSummary())
            try await settle(chat)
            XCTAssertEqual(chat.panel.providers.titleOfSelectedItem, "Codex")
            XCTAssertTrue(chat.panel.question.string.isEmpty)
            XCTAssertEqual(sent.count, 1)
            XCTAssertTrue(sent.first?.hasSuffix(patch) == true)
            XCTAssertTrue(chat.analysis.isAnalysis)
        }
    #endif
}
