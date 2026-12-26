import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantLocalReviewTests: XCTestCase {
    private let source = "# Gateway\nSet the request timeout to 30."
    private let answer = "A gateway configuration.\n[question] Which unit? [[cite:Set the request timeout to 30.]]"

    private func fixture() throws -> (URL, LocalDocumentReview) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite + ".md")
        try Data(source.utf8).write(to: file)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: file)
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let review = LocalDocumentReview()
        review.defaults = defaults
        review.ready = { true }
        review.generate = { _ in
            XCTFail("Unexpected generation")
            return ""
        }
        review.delay = .milliseconds(5)
        return (file, review)
    }

    private func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<300 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("No update")
    }

    func testPreparationDefaultsOnAndHonorsAnExplicitOptOut() throws {
        let (_, review) = try fixture()
        XCTAssertTrue(review.enabled)
        XCTAssertNil(review.defaults.object(forKey: LocalDocumentReview.key))
        review.defaults.set(false, forKey: LocalDocumentReview.key)
        let reopened = LocalDocumentReview()
        reopened.defaults = review.defaults
        XCTAssertFalse(reopened.enabled)
        XCTAssertFalse(reopened.ready(), "Ordinary integration tests must never run the system model implicitly")
        review.defaults.set(true, forKey: LocalDocumentReview.key)
        XCTAssertTrue(reopened.enabled)
    }

    func testOptOutAndIneligibleDocumentsNeverPrepareAReview() async throws {
        let (file, review) = try fixture()
        func schedule(_ text: String) {
            review.schedule(url: file, source: text, current: { true }, completed: { XCTFail("Unexpected result") })
        }
        review.defaults.set(false, forKey: LocalDocumentReview.key)
        schedule(source)
        try await Task.sleep(for: .milliseconds(30))
        review.defaults.removeObject(forKey: LocalDocumentReview.key)
        #if !APP_STORE
            review.defaults.set("codex", forKey: AssistantModel.defaultKey)
            XCTAssertFalse(review.enabled)
            schedule(source)
            review.defaults.removeObject(forKey: AssistantModel.defaultKey)
            review.defaults.set("claude", forKey: AssistantModel.lastUsedKey)
            XCTAssertFalse(review.enabled)
            schedule(source)
            review.defaults.set(AssistantModel.onDevice.preference, forKey: AssistantModel.defaultKey)
        #endif
        XCTAssertTrue(review.enabled)
        schedule(String(repeating: "x", count: 8193))
        review.ready = { false }
        schedule(source)
        try await Task.sleep(for: .milliseconds(25))
        review.ready = { true }
        schedule(source)
        review.cancel()
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertNil(review.take(url: file, source: source))
    }

    func testSourceReplacementDuringGenerationDiscardsResponse() async throws {
        let (file, review) = try fixture()
        var ran = false
        review.generate = { [source, answer] _ in
            try Data(source.replacingOccurrences(of: "30", with: "40").utf8).write(to: file)
            ran = true
            return answer
        }
        review.schedule(url: file, source: source, current: { true }, completed: { XCTFail("Stale delivery") })
        try await wait { ran }
        try Data(source.utf8).write(to: file)
        XCTAssertNil(review.take(url: file, source: source))
    }

    func testMountedAssistantAdoptsPreparedFindingsOnlyOnce() async throws {
        _ = NSApplication.shared
        let (file, review) = try fixture()
        var ready = false
        review.generate = { [answer, source] prompt in
            XCTAssertTrue(prompt.hasSuffix(source))
            XCTAssertTrue(prompt.contains(assistantString("local.analysis")))
            return answer
        }
        review.schedule(url: file, source: source, current: { true }, completed: { ready = true })
        try await wait { ready }
        XCTAssertNil(review.take(url: file, source: "Different"))
        let chat = try XCTUnwrap(ReviewAssistant(document: file, markdown: source, diff: nil, selection: nil))
        chat.services.defaults = review.defaults
        chat.services.availability = { .available }
        chat.services.localAnswer = { _ in
            XCTFail("Must reuse the prepared turn")
            return ""
        }
        #if !APP_STORE
            chat.services.discover = { [] }
        #endif
        chat.preparedReview = review
        let host = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        defer {
            chat.close()
            host.close()
        }
        chat.present(in: host)
        try await wait { chat.panel.ready && chat.analysis.isAnalysis }
        XCTAssertEqual(chat.analysis.findings.items.first?.evidence.first?.quote, "Set the request timeout to 30.")
        XCTAssertNil(review.take(url: file, source: source))
        XCTAssertTrue(chat.panel.question.string.isEmpty)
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
                chat.services.confirm = { [weak chat] alert, _ in
                    confirmed += 1
                    XCTAssertTrue(chat?.sharedContent.contains("## Restore service") == true)
                    XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                    return .cancel
                }
                panel.submit.performClick(nil)
                try await wait { confirmed == 5 && panel.ready }
                XCTAssertEqual(sent, 2)
                XCTAssertEqual(panel.question.string, "Tell me more.")
            }
        }
    #endif
    func testBackgroundPreparationYieldsWhenAnExplicitCheckAlreadyOwnsProgress() async throws {
        let (file, review) = try fixture()
        var checked = false
        review.onPreparing = {
            checked = true
            return nil
        }
        review.generate = { _ in
            XCTFail("An active user request must keep its place")
            throw CancellationError()
        }
        review.schedule(url: file, source: source, current: { true }, completed: { XCTFail("No answer") })
        try await wait { checked }
        XCTAssertNil(review.take(url: file, source: source))
        var prepared = false
        review.onPreparing = nil
        let text = answer
        review.generate = { _ in text }
        review.schedule(url: file, source: source, current: { true }, completed: { prepared = true })
        try await wait { prepared }
        XCTAssertNotNil(review.take(url: file, source: source))
    }

    func testPreparationIndicatesOnlyActiveInferenceAndStopsOnFailure() async throws {
        let (file, review) = try fixture()
        var events = [String]()
        review.onPreparing = {
            events.append("started")
            return { events.append("stopped") }
        }
        review.generate = { _ in
            XCTAssertEqual(events, ["started"])
            throw AppleAssistant.Failure.busy
        }
        review.schedule(url: file, source: source, current: { true }, completed: { XCTFail("No answer") })
        XCTAssertTrue(events.isEmpty)
        try await wait { events.last == "stopped" }
        review.cancel()
        XCTAssertEqual(events, ["started", "stopped"])
        XCTAssertNil(review.take(url: file, source: source))
    }
}
