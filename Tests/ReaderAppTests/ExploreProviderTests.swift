#if !APP_STORE
    import AppKit
    import ReaderRendering
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class ExploreProviderTests: XCTestCase {
        private let pin = "Our delivery arrives on Sunday."
        private let reference = "Use the side entrance for Sunday deliveries."
        private let codexOptions = AssistantModelOptions(model: "codex-test", effort: "medium")
        private let claudeOptions = AssistantModelOptions(model: "sonnet", effort: "high")

        private func wait(until done: () -> Bool) async throws {
            for _ in 0..<300 {
                if done() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("Explore did not reach the expected state")
        }

        private func press(_ control: NSControl) throws {
            XCTAssertTrue(control.isEnabled)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
        }

        private func mount(
            checked: Bool = true, preferred: AssistantModel = .external(.codex),
            installed: [AssistantProvider] = [.codex, .claude], local: AppleAssistant.Availability = .available
        ) async throws -> (ExploreChat, RelatedPassage) {
            try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires an AppKit desktop.")
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(suite, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            addTeardownBlock {
                UserDefaults.standard.removePersistentDomain(forName: suite)
                try FileManager.default.removeItem(at: root)
            }
            let first = root.appendingPathComponent("Schedule.md")
            let second = root.appendingPathComponent("Entrances.md")
            try Data("# Dispatch\n\n\(pin)\n\nPrivate itinerary".utf8).write(to: first)
            let notes = "# Access\n\nUnchecked notes\n\n\(reference)\n\nPrivate extension"
            let bytes = Data(notes.utf8)
            try bytes.write(to: second)
            let passage = RelatedPassage(
                url: second, bytes: bytes, range: (notes as NSString).range(of: reference),
                quote: reference, heading: "Access", metadata: "", reason: .possible, score: 1)
            let owner = try ReaderWindow(root: root, document: first)
            addTeardownBlock { @MainActor in owner.close() }
            owner.showWindow(nil)
            let host = try XCTUnwrap(owner.window?.contentView)
            host.layoutSubtreeIfNeeded()
            let reader = owner.reader.textView
            reader.setSelectedRange((reader.string as NSString).range(of: pin))
            let anchor = try XCTUnwrap(owner.captureExploreAnchor())
            defaults.set(preferred.preference, forKey: AssistantModel.defaultKey)
            XCTAssertTrue(codexOptions.save(for: .codex, defaults: defaults))
            XCTAssertTrue(claudeOptions.save(for: .claude, defaults: defaults))
            // An older saved-document permission cannot waive an excerpt approval.
            AssistantPermission(provider: .codex, defaults: defaults).mode = .always
            var services = ReviewAssistant.Services()
            services.defaults = defaults
            services.availability = { local }
            services.discover = {
                installed.map { .init(provider: $0, executable: URL(fileURLWithPath: "/stub/" + $0.rawValue)) }
            }
            services.localAnswer = { _ in
                XCTFail("Unexpected on-device fallback")
                return ""
            }
            services.confirm = { _, _ in
                XCTFail("Unexpected approval")
                return .cancel
            }
            services.answer = { _, _ in
                XCTFail("Unexpected provider call")
                return ""
            }
            let chat = try XCTUnwrap(
                ExploreChat(
                    owner: owner, anchor: anchor, passages: checked ? [passage] : [], services: services))
            addTeardownBlock { @MainActor in chat.close() }
            host.addSubview(chat.view)
            chat.view.frame = NSRect(x: 0, y: 0, width: 360, height: 560)
            chat.focus()
            try await wait { chat.assistant.panel.ready }
            XCTAssertFalse(chat.hasConversation)
            return (chat, passage)
        }

        private func explain(_ chat: ExploreChat, checked: Bool = true) throws {
            let panel = chat.assistant.panel
            let button = try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton)
            XCTAssertEqual(button.title, passageString(checked ? "explainPassages" : "explainPin"))
            XCTAssertFalse(panel.suggestions.isHidden)
            XCTAssertNotNil(button.window)
            try press(button)
        }

        func testNarrowChatKeepsProviderAndExplanationAccessible() async throws {
            let (chat, _) = try await mount()
            let panel = chat.assistant.panel
            let primary = try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton)
            let view = chat.view
            view.layoutSubtreeIfNeeded()
            XCTAssertTrue(panel.source.isHidden, "Explore already has a Sources disclosure")
            let controls =
                [
                    primary, panel.providers, panel.modelPicker, panel.sharing, panel.suggestEdits, panel.submit,
                ] as [NSView]
            var frames = [NSRect]()
            for control in controls {
                let frame = view.convert(control.alignmentRect(forFrame: control.bounds), from: control)
                XCTAssertFalse(control.isHiddenOrHasHiddenAncestor)
                XCTAssertTrue(view.bounds.contains(frame), "\(frame) outside \(view.bounds)")
                XCTAssertFalse(frame.isEmpty)
                XCTAssertFalse(frames.contains(where: { $0.intersects(frame) }), "\(frame) overlaps \(frames)")
                frames.append(frame)
            }
            XCTAssertGreaterThanOrEqual(panel.suggestEdits.bounds.width, ReaderChrome.actionSize)
            XCTAssertGreaterThanOrEqual(panel.suggestEdits.bounds.height, ReaderChrome.actionSize)
            let pencil = view.convert(panel.suggestEdits.bounds, from: panel.suggestEdits)
            let send = view.convert(panel.submit.bounds, from: panel.submit)
            XCTAssertFalse(pencil.intersects(send), "Propose and Send must have separate pointer targets")
            if let directory = ProcessInfo.processInfo.environment["MD_EXPLORE_CAPTURE"] {
                view.displayIfNeeded()
                let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: image)
                let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("explore-provider.png"))
            }
        }

        func testExplainApprovesOnlyCheckedPassagesAndKeepsProviderThreadsSeparate() async throws {
            let (chat, passage) = try await mount()
            let assistant = chat.assistant
            let panel = assistant.panel
            var approvals = 0
            var prompts = [String]()
            var calls = [AssistantInstallation]()
            let quote = reference
            assistant.services.confirm = { [weak assistant] alert, _ in
                approvals += 1
                XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                XCTAssertTrue(alert.messageText.contains(approvals == 3 ? "Anthropic" : "OpenAI"))
                XCTAssertTrue(alert.informativeText.contains(approvals == 3 ? "sonnet" : "codex-test"))
                XCTAssertFalse(panel.modelPicker.isEnabled)
                let content = assistant?.sharedContent ?? ""
                XCTAssertTrue(content.contains(quote))
                XCTAssertFalse(content.contains("Private"))
                return .alertFirstButtonReturn
            }
            assistant.services.answer = { prompt, installation in
                XCTAssertEqual(approvals, calls.count + 1)
                calls.append(installation)
                prompts.append(prompt)
                let reply = installation.provider == .codex ? "Codex answer" : "Claude answer"
                return "\(reply) uses the side entrance. [[cite:@2]]"
            }
            XCTAssertFalse(panel.modelPicker.isHidden)
            XCTAssertFalse(panel.sharing.isHidden)
            XCTAssertTrue(panel.sharing.toolTip?.contains(passageString("askEveryTime")) == true)
            XCTAssertEqual(assistant.sharingMenu()?.items.first?.title, passageString("askEveryTime"))
            try explain(chat)
            try await wait { panel.ready }
            XCTAssertFalse(assistant.analysis.isAnalysis)
            let transcript = panel.transcript.textView
            XCTAssertTrue(transcript.string.contains(passageString("explainPassages")))
            XCTAssertTrue(transcript.string.contains("Codex answer"))
            var targets = [NSRange]()
            chat.onSource = { url, range in
                XCTAssertEqual(url, passage.url)
                targets.append(range)
            }
            panel.transcript.onCitation?(0, 1)
            XCTAssertEqual(targets.last, passage.range)

            panel.question.string = "Which entrance did you mean?"
            assistant.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
            try press(panel.submit)
            try await wait { panel.ready }
            XCTAssertTrue(prompts.last?.contains("Codex answer") == true)
            panel.providers.selectItem(withTitle: AssistantProvider.claude.title)
            try press(panel.providers)
            XCTAssertFalse(transcript.string.contains("Codex answer"))
            try explain(chat)
            try await wait { panel.ready }
            XCTAssertTrue(transcript.string.contains("Claude answer"))
            XCTAssertFalse(try XCTUnwrap(prompts.last).contains("Codex answer"))
            XCTAssertFalse(try XCTUnwrap(prompts.last).contains("Which entrance did you mean?"))
            XCTAssertEqual(calls.map(\.provider), [.codex, .codex, .claude])
            XCTAssertEqual(calls.map(\.options), [codexOptions, codexOptions, claudeOptions])
            XCTAssertEqual(approvals, 3)
            for prompt in prompts {
                XCTAssertTrue(prompt.contains(pin))
                XCTAssertTrue(prompt.contains(reference))
                for excluded in ["Private itinerary", "Unchecked notes", "Private extension", passage.url.path] {
                    XCTAssertFalse(prompt.contains(excluded))
                }
            }
            panel.providers.selectItem(withTitle: AssistantProvider.codex.title)
            try press(panel.providers)
            XCTAssertTrue(transcript.string.contains("Codex answer"))
            XCTAssertFalse(transcript.string.contains("Claude answer"))
        }

        func testLocalOnlyExploreUsesCheckedPassagesAndNoSharing() async throws {
            let (chat, passage) = try await mount(preferred: .onDevice, installed: [])
            let assistant = chat.assistant
            let panel = assistant.panel
            XCTAssertTrue(assistant.explorationAvailable)
            XCTAssertEqual(assistant.explorationProvider, .onDevice)
            XCTAssertEqual(panel.providers.itemTitles, [AssistantModel.onDevice.title])
            XCTAssertTrue(panel.sharing.isHidden)
            XCTAssertTrue(panel.modelPicker.isHidden)
            var requests = 0
            assistant.services.localAnswer = { [pin, reference] prompt in
                requests += 1
                XCTAssertTrue(prompt.contains(pin))
                XCTAssertTrue(prompt.contains(reference))
                XCTAssertFalse(prompt.contains("Private itinerary"))
                XCTAssertFalse(prompt.contains("Unchecked notes"))
                XCTAssertFalse(prompt.contains("Private extension"))
                return "Use the side entrance. [[cite:@2|\(reference)]]"
            }
            try explain(chat)
            try await wait { panel.ready }
            XCTAssertEqual(requests, 1)
            let turn = try XCTUnwrap(assistant.lastExplorationTurn)
            let resolved = try XCTUnwrap(assistant.project?.resolve(try XCTUnwrap(turn.evidence.first)))
            XCTAssertEqual(resolved.0, passage.url)
            XCTAssertEqual(resolved.1, passage.range)
        }

        func testFailedExternalExplainCanBeRetriedLocallyOnlyAfterExplicitClick() async throws {
            let (chat, _) = try await mount()
            let assistant = chat.assistant
            let panel = assistant.panel
            var external = 0
            var local = 0
            assistant.services.confirm = { _, _ in .alertFirstButtonReturn }
            assistant.services.answer = { _, _ in
                external += 1
                throw AssistantRunner.Failure.network
            }
            assistant.services.localAnswer = { [reference] prompt in
                local += 1
                XCTAssertTrue(prompt.contains(reference))
                return "Use the side entrance. [[cite:@2|\(reference)]]"
            }
            try explain(chat)
            try await wait { panel.ready }
            XCTAssertEqual(external, 1)
            XCTAssertEqual(local, 0)
            XCTAssertFalse(panel.useLocal.isHidden)
            XCTAssertEqual(panel.useLocal.title, assistantString("local.retry"))
            XCTAssertFalse(panel.recovery.isHidden)
            try press(panel.useLocal)
            try await wait { panel.ready }
            XCTAssertEqual(external, 1)
            XCTAssertEqual(local, 1)
            XCTAssertEqual(assistant.explorationProvider, .onDevice)
            XCTAssertEqual(assistant.lastExplorationTurn?.evidence.first?.quote, reference)
            XCTAssertTrue(panel.useLocal.isHidden)
        }

        func testNoAvailableModelKeepsExplorePrivateAndUnsent() async throws {
            let (chat, _) = try await mount(preferred: .onDevice, installed: [], local: .disabled)
            let assistant = chat.assistant
            let panel = assistant.panel
            XCTAssertFalse(assistant.explorationAvailable)
            XCTAssertNil(assistant.explorationProvider)
            XCTAssertFalse(panel.providers.itemTitles.contains(AssistantModel.onDevice.title))
            XCTAssertTrue(panel.suggestEdits.isHidden)
            XCTAssertTrue(panel.suggestions.isHidden)
            assistant.explainExploration()
            XCTAssertFalse(chat.hasConversation)
            panel.question.string = "Keep this private."
            assistant.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
            XCTAssertFalse(panel.submit.isEnabled)
            XCTAssertNotEqual(panel.submit.title, assistantString("Copy Question and Context"))
            XCTAssertEqual(panel.question.string, "Keep this private.")
        }

        func testConnectionCoversOnlyRequestedCheckedExcerptsAndOnlyForItsProvider() async throws {
            for provider in AssistantProvider.commandLine {
                let (chat, passage) = try await mount(preferred: .external(provider))
                let assistant = chat.assistant
                let panel = assistant.panel
                let permission = AssistantPermission(provider: provider, defaults: assistant.services.defaults)
                permission.mode = .connected
                XCTAssertFalse(chat.hasConversation)
                XCTAssertEqual(panel.sharing.accessibilityValue() as? String, permission.mode.title)
                var prompts = [String]()
                let quote = reference
                assistant.services.answer = { prompt, selected in
                    XCTAssertEqual(selected.provider, provider)
                    prompts.append(prompt)
                    return "Use the side entrance. [[cite:\(quote)]]"
                }
                try explain(chat)
                try await wait { panel.ready }
                XCTAssertEqual(prompts.count, 1)
                panel.question.string = "Which entrance did you mean?"
                assistant.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
                XCTAssertNotNil(assistant.sharingMenu()?.item(withTitle: assistantString("Review Shared Content")))
                try press(panel.submit)
                try await wait { panel.ready }
                XCTAssertEqual(prompts.count, 2)
                XCTAssertTrue(prompts.last?.contains("Use the side entrance.") == true)
                for prompt in prompts {
                    XCTAssertTrue(prompt.contains(pin))
                    XCTAssertTrue(prompt.contains(quote))
                    for excluded in ["Private itinerary", "Unchecked notes", "Private extension", passage.url.path] {
                        XCTAssertFalse(prompt.contains(excluded))
                    }
                }
                var confirmations = 0
                assistant.services.confirm = { alert, _ in
                    confirmations += 1
                    XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                    return .cancel
                }
                let other: AssistantProvider = provider == .codex ? .claude : .codex
                panel.providers.selectItem(withTitle: other.title)
                try press(panel.providers)
                XCTAssertEqual(confirmations, 0)
                try explain(chat)
                try await wait { panel.ready }
                XCTAssertEqual(confirmations, 1)
                panel.providers.selectItem(withTitle: provider.title)
                try press(panel.providers)
                permission.mode = .ask
                panel.question.string = "After disconnect"
                assistant.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
                try press(panel.submit)
                try await wait { panel.ready }
                XCTAssertEqual(confirmations, 2)
                XCTAssertEqual(panel.question.string, "After disconnect")
                XCTAssertEqual(prompts.count, 2)
            }
        }

        func testConnectedExploreRevalidatesSourceAndPermissionBeforeSending() async throws {
            for revoked in [true, false] {
                let (chat, passage) = try await mount()
                let assistant = chat.assistant
                let permission = AssistantPermission(provider: .codex, defaults: assistant.services.defaults)
                permission.mode = .connected
                let check = try XCTUnwrap(assistant.validateExploreFiles)
                var checked = false
                assistant.validateExploreFiles = { project in
                    guard await check(project) else { return false }
                    checked = true
                    if revoked {
                        permission.mode = .ask
                        permission.mode = .connected
                    } else {
                        do { try Data("Changed on disk".utf8).write(to: passage.url) } catch {
                            XCTFail("Could not change fixture")
                        }
                    }
                    return true
                }
                try explain(chat)
                try await wait { assistant.panel.ready }
                XCTAssertTrue(checked)
                XCTAssertNil(assistant.lastExplorationTurn)
                XCTAssertEqual(assistant.explorationIsCurrent, revoked)
            }
        }

        func testLegacyFileGrantDoesNotCoverExploreDraftPin() async throws {
            let (chat, _) = try await mount(checked: false)
            let assistant = chat.assistant
            let first = try XCTUnwrap(assistant.project?.files.first)
            let draft = "Unsaved draft"
            let selection = AssistantPassage(
                url: first.url, bytes: Data(draft.utf8), range: NSRange(location: 0, length: draft.utf16.count))
            let project = try XCTUnwrap(
                AssistantProject(passages: [selection], pinnedRevision: assistantString("Draft")))
            XCTAssertTrue(assistant.updateExploration(project, question: nil))
            AssistantPermission(provider: .codex, defaults: assistant.services.defaults).mode = .always
            var approvals = 0
            assistant.services.confirm = { alert, _ in
                approvals += 1
                XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                return .cancel
            }
            for _ in 1...2 {
                try explain(chat, checked: false)
                try await wait { assistant.panel.ready }
            }
            XCTAssertEqual(approvals, 2)
        }

        func testExploreAvailabilityChangesWithoutSendingOrAdoptingAnotherProvider() async throws {
            let (chat, _) = try await mount(preferred: .external(.claude), installed: [.claude])
            let assistant = chat.assistant
            let panel = assistant.panel
            XCTAssertEqual(assistant.explorationProvider, .external(.claude))
            XCTAssertEqual(panel.providers.itemTitles, [AssistantModel.onDevice.title, AssistantProvider.claude.title])
            var changes = [AssistantModel?]()
            assistant.explorationReadinessChanged = { [weak assistant] in
                changes.append(assistant?.explorationProvider)
            }
            let permission = AssistantPermission(provider: .claude, defaults: assistant.services.defaults)
            permission.mode = .never
            XCTAssertTrue(assistant.explorationAvailable)
            XCTAssertNil(assistant.explorationProvider)
            XCTAssertTrue(panel.suggestEdits.isHidden)
            assistant.explainExploration()
            permission.mode = .ask
            XCTAssertEqual(changes, [nil, .external(.claude)])
            chat.pause()
            assistant.services.discover = {
                [.init(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))]
            }
            assistant.rescan()
            try await wait { panel.ready }
            XCTAssertNil(assistant.explorationProvider)
            XCTAssertTrue(assistant.explorationAvailable)
            XCTAssertEqual(changes.suffix(1), [nil])
            panel.providers.selectItem(withTitle: AssistantProvider.codex.title)
            try press(panel.providers)
            XCTAssertEqual(assistant.explorationProvider, .external(.codex))
            XCTAssertEqual(changes.compactMap { $0 }.last, .external(.codex))
            assistant.explainExploration()
            XCTAssertFalse(chat.hasConversation)
            chat.focus()
            let quote = reference
            assistant.services.confirm = { _, _ in .alertFirstButtonReturn }
            assistant.services.answer = { _, installation in
                XCTAssertEqual(installation.provider, .codex)
                return "Now visible. [[cite:\(quote)]]"
            }
            assistant.explainExploration()
            try await wait { panel.ready }
            XCTAssertTrue(panel.transcript.textView.string.contains("Now visible."))
        }

        func testExploreDoesNotReplaceAnUnsentQuestion() async throws {
            let (chat, _) = try await mount(preferred: .external(.claude), installed: [.codex])
            let assistant = chat.assistant
            let panel = assistant.panel
            XCTAssertNil(assistant.explorationProvider)
            XCTAssertFalse(panel.useLocal.isHidden)
            XCTAssertEqual(panel.useLocal.title, assistantString("local.switch"))
            try press(panel.useLocal)
            XCTAssertEqual(assistant.explorationProvider, .onDevice)
            XCTAssertFalse(chat.hasConversation)
            panel.question.string = "My draft."
            assistant.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
            assistant.explainExploration()
            XCTAssertTrue(panel.ready)
            XCTAssertEqual(panel.question.string, "My draft.")
            XCTAssertNil(assistant.lastExplorationTurn)
        }

        func testDerivedNumberNeedsIndependentSupportEvenWithRealQuotations() {
            let quotes = ["The display needs 45 watts.", "The port delivers 30 watts."]
            let result = AppleAssistant.$projectSource.withValue(quotes.joined(separator: "\n")) {
                AppleAssistant.Parts(parts: [.init(quotes: quotes, text: "The shortfall is 15 watts.")]).markdown
            }
            XCTAssertEqual(result, assistantString("No answer could be verified. Try asking about a specific passage."))
        }

        func testPinOnlyExplainUsesOnlyThePinnedRange() async throws {
            let (chat, _) = try await mount(checked: false)
            let panel = chat.assistant.panel
            let selected = pin
            let unchecked = reference
            chat.assistant.services.confirm = { _, _ in .alertFirstButtonReturn }
            chat.assistant.services.answer = { prompt, _ in
                XCTAssertTrue(prompt.contains(selected))
                XCTAssertFalse(prompt.contains(unchecked))
                XCTAssertFalse(prompt.contains("Private itinerary"))
                return "The delivery is scheduled for Sunday. [[cite:\(selected)]]"
            }
            try explain(chat, checked: false)
            try await wait { panel.ready }
            XCTAssertTrue(panel.transcript.textView.string.contains("scheduled for Sunday"))
            var inspected: NSRange?
            chat.onSource = { _, range in inspected = range }
            panel.transcript.onCitation?(0, 1)
            XCTAssertEqual(inspected, chat.assistant.project?.files.first?.excerpt)
        }

        func testEchoWithoutAnotherSourceKeepsDraftAndSkipsExternalApprovalAndSend() async throws {
            let (chat, _) = try await mount(checked: false)
            let assistant = chat.assistant
            let panel = assistant.panel
            panel.question.string = pin
            assistant.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
            try press(panel.submit)
            XCTAssertTrue(panel.ready)
            XCTAssertEqual(panel.status.stringValue, assistantString("evidence.unknown"))
            XCTAssertEqual(panel.question.string, pin)
            XCTAssertNil(assistant.lastExplorationTurn)
        }

        func testFollowupWithholdsUnsupportedProseAndKeepsTheQuestionForRetry() async throws {
            let (chat, passage) = try await mount()
            let assistant = chat.assistant
            let panel = assistant.panel
            assistant.services.confirm = { _, _ in .alertFirstButtonReturn }
            let quote = reference
            assistant.services.answer = { _, _ in "Use the side entrance. [[cite:\(quote)]]" }
            try explain(chat)
            try await wait { panel.ready }
            let original = try XCTUnwrap(assistant.lastExplorationTurn)
            let question = "Which entrance should I use?"
            panel.question.string = question
            assistant.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
            for invalid in [
                "Use the roof.",
                "Use the roof. [[cite:## 2 · Entrances.md]] [[cite:\(quote)]]",
                "Use the roof. [[cite:Unchecked notes]] [[cite:\(quote)]]",
                "Use the roof.\nSide gate. [[cite:\(quote)]]",
                "Use the roof at 09:00. [[cite:\(quote)]]",
            ] {
                assistant.services.answer = { prompt, _ in
                    XCTAssertNil(AssistantStream.onPartial)
                    XCTAssertFalse(prompt.contains("Use the roof"))
                    XCTAssertTrue(prompt.contains("latest question"))
                    return invalid
                }
                try press(panel.submit)
                try await wait { panel.ready }
                XCTAssertEqual(assistant.lastExplorationTurn, original)
                XCTAssertEqual(panel.question.string, question)
                XCTAssertFalse(panel.transcript.textView.string.contains("Use the roof"))
            }
            assistant.services.answer = { _, _ in "Use the side entrance on Sunday. [[cite:\(quote)]]" }
            try press(panel.submit)
            try await wait { panel.ready }
            let turn = try XCTUnwrap(assistant.lastExplorationTurn)
            XCTAssertEqual(turn.question, question)
            let resolved = try XCTUnwrap(assistant.project?.resolve(try XCTUnwrap(turn.evidence.first)))
            XCTAssertEqual(resolved.0, passage.url)
            XCTAssertEqual(resolved.1, passage.range)
        }

        func testProposedEditDraftStaysWithProviderEvenAfterCancellingReply() async throws {
            let (chat, _) = try await mount()
            let assistant = chat.assistant
            let panel = assistant.panel
            try press(panel.suggestEdits)
            XCTAssertFalse(panel.replyBanner.isHidden)
            let draft = "Please update the delivery instructions privately."
            panel.question.string = draft
            assistant.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
            for cancel in [false, true] {
                if cancel { try press(panel.replyCancel) }
                XCTAssertEqual(panel.replyBanner.isHidden, cancel)
                XCTAssertFalse(panel.providers.isEnabled)
                // A stale menu action must not bypass the disabled picker.
                panel.providers.selectItem(withTitle: AssistantProvider.claude.title)
                let action = try XCTUnwrap(panel.providers.action)
                _ = NSApp.sendAction(action, to: panel.providers.target, from: panel.providers)
                XCTAssertEqual(panel.providers.titleOfSelectedItem, AssistantProvider.codex.title)
                XCTAssertEqual(assistant.explorationProvider, .external(.codex))
                XCTAssertEqual(panel.question.string, draft)
                XCTAssertTrue(assistant.sharedContent.contains(draft))
            }
            panel.question.string = ""
            assistant.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
            panel.providers.selectItem(withTitle: AssistantProvider.claude.title)
            try press(panel.providers)
            XCTAssertEqual(assistant.explorationProvider, .external(.claude))
            XCTAssertFalse(assistant.sharedContent.contains(draft))
            XCTAssertTrue(panel.question.string.isEmpty)
            XCTAssertFalse(panel.question.undoManager?.canUndo == true)
        }

        func testCheckedExplainRejectsUncitedAndPinOnlyAnswers() async throws {
            let (chat, _) = try await mount()
            let panel = chat.assistant.panel
            chat.assistant.services.confirm = { _, _ in .alertFirstButtonReturn }
            let citations = ["", " [[cite:\(pin)]]", " [[cite:Unchecked notes]]"]
            var requests = 0
            for (index, citation) in citations.enumerated() {
                chat.assistant.services.answer = { _, _ in
                    requests += 1
                    return "Unsupported conclusion.\(citation)"
                }
                if index == 0 { try explain(chat) } else { try press(panel.recovery) }
                try await wait { panel.ready }
                XCTAssertEqual(requests, index + 1)
                XCTAssertTrue(panel.suggestions.isHidden, "A failed explanation offers one retry action")
                XCTAssertFalse(panel.recovery.isHiddenOrHasHiddenAncestor)
                XCTAssertEqual(panel.recovery.title, pullRequestString("retry"))
                XCTAssertEqual(panel.status.stringValue, passageString("unverifiedExplanation"))
                XCTAssertFalse(panel.transcript.textView.string.contains("Unsupported conclusion"))
                XCTAssertFalse(chat.hasConversation)
            }
        }

        func testRetryAfterTimeoutRechecksApprovalAndKeepsTheCheckedScope() async throws {
            let (chat, _) = try await mount()
            let panel = chat.assistant.panel
            var prompts = [String]()
            var approvals = 0
            chat.assistant.services.confirm = { _, _ in
                approvals += 1
                return .alertFirstButtonReturn
            }
            chat.assistant.services.answer = { [reference] prompt, installation in
                prompts.append(prompt)
                XCTAssertEqual(panel.status.stringValue, relatedString("checking", installation.provider.title))
                XCTAssertFalse(panel.progress.isHidden)
                XCTAssertEqual(panel.submit.title, assistantString("Stop"))
                if prompts.count == 1 { throw AssistantRunner.Failure.timeout }
                return "Follow the instructions. [[cite:\(reference)]]"
            }
            try explain(chat)
            try await wait { panel.ready }
            XCTAssertEqual(prompts.count, 1)
            XCTAssertFalse(panel.recovery.isHidden)
            XCTAssertEqual(panel.status.stringValue, assistantString("response.timeout"))
            try press(panel.recovery)
            try await wait { panel.ready }
            XCTAssertEqual(approvals, 2)
            XCTAssertEqual(prompts.count, 2)
            XCTAssertEqual(prompts.first, prompts.last)
            XCTAssertTrue(panel.progress.isHidden)
            XCTAssertTrue(panel.recovery.isHidden)
            XCTAssertTrue(chat.hasConversation)
        }

        func testCancellationAndStaleApprovalNeverReachTheProvider() async throws {
            let (chat, passage) = try await mount()
            let panel = chat.assistant.panel
            var approvals = 0
            chat.assistant.services.confirm = { _, _ in
                approvals += 1
                if approvals == 1 { return .cancel }
                do {
                    try Data("Replacement".utf8).write(to: passage.url)
                } catch { XCTFail(error.localizedDescription) }
                return .alertFirstButtonReturn
            }
            try explain(chat)
            try await wait { panel.ready }
            XCTAssertFalse(chat.hasConversation)
            try explain(chat)
            try await wait { panel.ready }
            XCTAssertEqual(approvals, 2)
            XCTAssertFalse(chat.assistant.explorationIsCurrent)
            XCTAssertTrue(chat.assistant.analysis.stale)
        }

        func testStopAndRevocationIgnoreLateAnswers() async throws {
            let (chat, _) = try await mount()
            let panel = chat.assistant.panel
            let permission = AssistantPermission(provider: .codex, defaults: chat.assistant.services.defaults)
            let quote = reference
            var started = 0
            var cancelled = 0
            chat.assistant.services.confirm = { _, _ in .alertFirstButtonReturn }
            chat.assistant.services.answer = { _, _ in
                started += 1
                do { try await Task.sleep(for: .seconds(15)) } catch { cancelled += 1 }
                return "Delayed explanation. [[cite:\(quote)]]"
            }
            for index in 1...2 {
                try explain(chat)
                try await wait { started == index }
                if index == 1 {
                    try press(panel.submit)
                } else {
                    permission.mode = .never
                }
                try await wait { panel.ready && cancelled == index }
                XCTAssertFalse(panel.transcript.textView.string.contains("Delayed explanation"))
                XCTAssertFalse(chat.hasConversation)
            }
            XCTAssertTrue(panel.suggestions.isHidden)
            XCTAssertFalse(panel.submit.isEnabled)
        }
    }
#endif
