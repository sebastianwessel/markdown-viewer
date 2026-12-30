#if !APP_STORE
    import AppKit
    import XCTest

    @testable import ReaderApp
    @testable import ReaderRendering

    @MainActor
    final class ExploreSelectionActionTests: XCTestCase {
        private let pin = "Set the request timeout to 30."
        private let definition = "The request timeout is measured in seconds."

        private func reader(
            _ mode: AssistantPermission.Mode, standalone: Bool = false, selection: String = "timeout to 30"
        ) throws -> ReaderWindow {
            try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a macOS desktop")
            _ = NSApplication.shared
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
            let owner = try ReaderWindow(
                root: standalone ? nil : root, document: root.appendingPathComponent("product/clarity.md"))
            addTeardownBlock { @MainActor in owner.close() }
            try prepareExploreProvider(owner)
            AssistantPermission(provider: .codex, defaults: owner.relatedPassages.chatServices.defaults).mode = mode
            let window = try XCTUnwrap(owner.window)
            window.setFrameAutosaveName("")
            window.setContentSize(NSSize(width: 1306, height: 880))
            owner.showWindow(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            let text = owner.reader.textView
            let range = NSRange(try XCTUnwrap(text.string.range(of: selection)), in: text.string)
            text.setSelectedRange(range)
            owner.reader.revealRange(range)
            XCTAssertTrue(window.makeFirstResponder(text))
            return owner
        }

        private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
            for _ in 0..<600 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(condition(), file: file, line: line)
        }

        private func delayDiscovery(_ controller: RelatedPassageController) -> DispatchSemaphore {
            let installed = controller.chatServices.discover
            let release = DispatchSemaphore(value: 0)
            controller.chatServices.discover = {
                release.wait()
                return installed()
            }
            return release
        }

        func testLiveLocalExplanationFromSelectedText() async throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["MD_VIEWER_TEST_APPLE_MODEL"] == "1",
                "Opt in to the local model on a Mac with Apple Intelligence.")
            let owner = try reader(.ask)
            let controller = owner.relatedPassages
            controller.chatServices.defaults.removeObject(forKey: AssistantModel.defaultKey)
            controller.chatServices.availability = { AppleAssistant.availability() }
            controller.chatServices.discover = { [] }
            let run = try XCTUnwrap(AssistantInference().evidence)
            let finished = expectation(description: "Local model completed")
            controller.chatServices.inference.evidence = { input in
                defer { finished.fulfill() }
                print("Local evidence", input)
                let response = try await run(input)
                print("Local response", response)
                return response
            }
            try XCTUnwrap(controller.selectionAction()).perform()
            await fulfillment(of: [finished], timeout: 180)
            try await waitFor { controller.chat?.assistant.lastExplorationTurn != nil }
            let assistant = try XCTUnwrap(controller.chat?.assistant)
            XCTAssertEqual(assistant.explorationProvider, .onDevice)
            let turn = try XCTUnwrap(assistant.lastExplorationTurn)
            print("Local result", turn.answer, turn.evidence.map(\.quote))
            XCTAssertTrue(turn.evidence.contains { $0.quote.contains(self.definition) })
        }

        func testFirstSelectionPrefersAvailableLocalModelEvenWithConnectedExternal() async throws {
            let owner = try reader(.connected, standalone: true)
            let controller = owner.relatedPassages
            controller.chatServices.defaults.removeObject(forKey: AssistantModel.defaultKey)
            var calls = 0
            controller.chatServices.localAnswer = { [pin, definition] prompt in
                calls += 1
                XCTAssertTrue(prompt.contains("timeout to 30"))
                XCTAssertFalse(prompt.contains(pin))
                XCTAssertFalse(prompt.contains(definition))
                return "The unit is unclear. [[cite:timeout to 30]]"
            }
            try XCTUnwrap(controller.selectionAction()).perform()
            try await waitFor { controller.chat?.assistant.lastExplorationTurn != nil }
            let assistant = try XCTUnwrap(controller.chat?.assistant)
            XCTAssertEqual(assistant.explorationProvider, .onDevice)
            XCTAssertEqual(assistant.lastExplorationTurn?.evidence.first?.quote, "timeout to 30")
            XCTAssertEqual(calls, 1)
            XCTAssertNil(owner.openedProjectRoot)
        }

        func testStandaloneExploreExplainsOnlyTheMarkedWordsWithoutFolderAccess() async throws {
            let owner = try reader(.ask, standalone: true)
            let controller = owner.relatedPassages
            XCTAssertNil(owner.exploreRoot)
            XCTAssertNil(controller.headingAction(id: "clarity"))
            let menu = NSMenu()
            owner.populateReviewMenu(menu)
            XCTAssertNotNil(menu.item(withTitle: passageString("exploreSelection")))
            var requests = 0
            var approvals = 0
            controller.chatServices.confirm = { [weak controller] alert, _ in
                XCTAssertEqual(requests, 0)
                XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                XCTAssertEqual(controller?.chat?.assistant.project?.firstPassage, "timeout to 30")
                approvals += 1
                return .alertFirstButtonReturn
            }
            controller.chatServices.answer = { [pin, definition] prompt, installation in
                requests += 1
                XCTAssertEqual(approvals, 1)
                XCTAssertEqual(installation.provider, .codex)
                XCTAssertTrue(prompt.contains("timeout to 30"))
                XCTAssertFalse(prompt.contains(pin))
                XCTAssertFalse(prompt.contains(definition))
                XCTAssertFalse(prompt.contains("Start the pilot"))
                return "The unit is unclear. [[cite:timeout to 30]]"
            }
            owner.reader.finishSelection()
            let buttons = try XCTUnwrap(owner.reader.selectionToolbar?.buttons)
            XCTAssertTrue(buttons.contains { $0.title == assistantString("Ask Assistant") })
            let action = try XCTUnwrap(buttons.first)
            XCTAssertEqual(action.title, passageString("related"))
            XCTAssertEqual(action.imagePosition, .imageLeading)
            XCTAssertEqual(action.toolTip, passageString("selectionOnlyHelp"))
            XCTAssertEqual(action.accessibilityHelp(), action.toolTip)
            action.performClick(nil)
            try await waitFor { controller.chat?.assistant.lastExplorationTurn != nil }
            let turn = try XCTUnwrap(controller.chat?.assistant.lastExplorationTurn)
            XCTAssertEqual(turn.question, passageString("explainPin"))
            XCTAssertEqual(turn.evidence.first?.quote, "timeout to 30")
            XCTAssertEqual(controller.list?.rows.map(\.quote), ["timeout to 30"])
            XCTAssertEqual(controller.chat?.assistant.project?.files.count, 1)
            XCTAssertNil(owner.openedProjectRoot)
            XCTAssertNil(owner.exploreRoot)
            XCTAssertEqual(requests, 1)
            let anchor = try XCTUnwrap(owner.captureExploreAnchor())
            let other = RelatedPassage(
                url: anchor.document, bytes: Data(anchor.source.utf8), range: NSRange(location: 0, length: 1),
                quote: "#", heading: nil, metadata: "", reason: .possible, score: 1)
            XCTAssertNil(ExploreChat.collection(anchor, [other]))
            owner.openedProjectRoot = anchor.document.deletingLastPathComponent()
            XCTAssertFalse(controller.hasWorkspace)
            XCTAssertFalse(owner.exploreAnchorIsCurrent(anchor))
        }

        func testIncludingFolderExplainsOriginalPinWithDefinitionInSeparateChat() async throws {
            try await includeFolder(changingProvider: false)
        }

        func testIncludingFolderNeverSendsToADifferentDefaultProvider() async throws {
            try await includeFolder(changingProvider: true)
        }

        private func includeFolder(changingProvider: Bool) async throws {
            let owner = try reader(.connected, standalone: true)
            let anchor = try XCTUnwrap(owner.captureExploreAnchor())
            let folder = anchor.document.deletingLastPathComponent()
            let controller = owner.relatedPassages
            let target = try ReaderWindow(root: folder, document: anchor.document)
            defer { target.close() }
            try prepareExploreProvider(target)
            let expanded = target.relatedPassages
            let provider: AssistantProvider = changingProvider ? .claude : .codex
            let defaults = expanded.chatServices.defaults
            defaults.set(AssistantModel.external(provider).preference, forKey: AssistantModel.defaultKey)
            expanded.chatServices.discover = {
                [.init(provider: provider, executable: URL(fileURLWithPath: "/stub/" + provider.rawValue))]
            }
            AssistantPermission(provider: provider, defaults: defaults).mode = changingProvider ? .connected : .ask
            var approvals = 0
            expanded.chatServices.confirm = { _, _ in
                approvals += 1
                return .alertFirstButtonReturn
            }
            expanded.chatServices.answer = { [pin, definition] prompt, _ in
                XCTAssertFalse(changingProvider)
                XCTAssertEqual(approvals, 1)
                XCTAssertTrue(prompt.contains(pin))
                XCTAssertTrue(prompt.contains(definition))
                return "Use seconds. [[cite:\(definition)]]"
            }
            controller.chatServices.answer = { [pin, definition] prompt, _ in
                XCTAssertFalse(prompt.contains(pin))
                XCTAssertFalse(prompt.contains(definition))
                return "The unit is unclear. [[cite:timeout to 30]]"
            }
            controller.openInSelectedFolder = { document, chosen in
                XCTAssertEqual(document, anchor.document)
                XCTAssertEqual(chosen, folder)
                target.showWindow(nil)
                target.window?.contentView?.layoutSubtreeIfNeeded()
                return target
            }
            try XCTUnwrap(controller.selectionAction()).perform()
            try await waitFor { controller.chat?.assistant.lastExplorationTurn != nil }
            let original = try XCTUnwrap(controller.chat)
            let view = try XCTUnwrap(controller.list?.view)
            view.layoutSubtreeIfNeeded()
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            for id in ["ExploreSources", "ExploreIncludeFolder"] {
                let button = try XCTUnwrap(descendants(view).first { $0.identifier?.rawValue == id } as? NSButton)
                XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
                XCTAssertGreaterThanOrEqual(button.bounds.width, button.intrinsicContentSize.width, id)
            }
            let unrelated = folder.deletingLastPathComponent().appendingPathComponent("operations")
            controller.includeFolder(unrelated)
            XCTAssertFalse(expanded.hasWorkspace)
            controller.includeFolder(folder)
            if changingProvider {
                try await waitFor { expanded.chat?.assistant.panel.ready == true }
                XCTAssertEqual(expanded.chat?.assistant.explorationProvider, .external(.claude))
                XCTAssertNil(expanded.chat?.assistant.lastExplorationTurn)
                XCTAssertEqual(approvals, 0)
            } else {
                try await waitFor { expanded.chat?.assistant.lastExplorationTurn != nil }
                XCTAssertEqual(expanded.chat?.assistant.lastExplorationTurn?.evidence.first?.quote, definition)
                XCTAssertEqual(approvals, 1)
            }
            XCTAssertEqual(expanded.chat?.assistant.project?.highlight, "timeout to 30")
            XCTAssertNil(owner.openedProjectRoot)
            XCTAssertTrue(controller.chat === original)
            XCTAssertEqual(original.assistant.project?.firstPassage, "timeout to 30")
        }

        func testSingleNumberInGrantedFolderUsesItsSentenceForRetrieval() async throws {
            let owner = try reader(.connected, selection: "30")
            let controller = owner.relatedPassages
            controller.chatServices.answer = { [pin, definition] prompt, _ in
                XCTAssertTrue(prompt.contains(pin))
                XCTAssertTrue(prompt.contains(definition))
                return "Use seconds. [[cite:\(definition)]]"
            }
            try XCTUnwrap(controller.selectionAction()).perform()
            try await waitFor { controller.chat?.assistant.lastExplorationTurn != nil }
            XCTAssertEqual(controller.chat?.assistant.project?.highlight, "30")
        }

        func testRenderedSelectionSpanningALinkRequiresPreviewEvenWhenConnected() async throws {
            try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a macOS desktop")
            _ = NSApplication.shared
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString).appendingPathExtension("md")
            let source = "Read [the procedure](private-target.md) first."
            try Data(source.utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let owner = try ReaderWindow(url: file)
            defer { owner.close() }
            try prepareExploreProvider(owner)
            let controller = owner.relatedPassages
            AssistantPermission(provider: .codex, defaults: controller.chatServices.defaults).mode = .connected
            var approvals = 0
            controller.chatServices.confirm = { [weak controller] alert, _ in
                XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                XCTAssertEqual(controller?.chat?.assistant.project?.firstPassage, source)
                approvals += 1
                return .cancel
            }
            var requests = 0
            controller.chatServices.answer = { prompt, _ in
                XCTAssertTrue(prompt.contains(source))
                requests += 1
                return "Follow the procedure. [[cite:Read [the procedure](private-target.md) first.]]"
            }
            owner.showWindow(nil)
            owner.window?.contentView?.layoutSubtreeIfNeeded()
            let text = owner.reader.textView
            let visible = try XCTUnwrap(text.string.range(of: "Read the procedure first."))
            text.setSelectedRange(NSRange(visible, in: text.string))
            XCTAssertTrue(owner.window?.makeFirstResponder(text) == true)
            XCTAssertTrue(try XCTUnwrap(owner.captureExploreAnchor()).requiresSourcePreview)
            try XCTUnwrap(controller.selectionAction()).perform()
            try await waitFor { controller.list?.explainTitle != nil && controller.chat?.assistant.panel.ready == true }
            XCTAssertEqual(approvals, 0)
            XCTAssertEqual(controller.chat?.assistant.project?.firstPassage, source)
            XCTAssertFalse(try XCTUnwrap(controller.chat).hasConversation)
            XCTAssertEqual(requests, 0)
            func showsSource(_ view: NSView) -> Bool {
                if let text = view as? NSTextView, !text.isHiddenOrHasHiddenAncestor, text.string == source {
                    return true
                }
                return view.subviews.contains(where: showsSource)
            }
            XCTAssertTrue(showsSource(try XCTUnwrap(controller.list).view))
            try XCTUnwrap(controller.list?.onExplain)()
            try await waitFor { requests == 1 && controller.chat?.assistant.panel.ready == true }
            XCTAssertEqual(approvals, 0)
        }

        func testExplicitSelectionExplainsAnEmptyCompassPinAndDoesNotRepeatAnAnswer() async throws {
            let owner = try reader(.connected)
            let controller = owner.relatedPassages
            var requests = 0
            controller.chatServices.answer = { [definition] _, _ in
                requests += 1
                return "Use seconds for the request timeout. [[cite:\(definition)]]"
            }
            try toggleExplore(owner)
            try await waitFor { controller.list?.explainTitle != nil }
            let chat = try XCTUnwrap(controller.chat)
            XCTAssertEqual(requests, 0)
            let menu = NSMenu()
            owner.populateReviewMenu(menu)
            let action = try XCTUnwrap(menu.item(withTitle: passageString("exploreSelection")))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(action.action), to: action.target, from: action))
            try await waitFor { chat.assistant.lastExplorationTurn != nil }
            try XCTUnwrap(controller.selectionAction()).perform()
            XCTAssertTrue(controller.chat === chat)
            XCTAssertEqual(requests, 1)
        }

        func testSelectionExplainsCheckedPassagesOnceAfterDiscoveryAndResumesWithoutResending() async throws {
            let owner = try reader(.connected)
            let controller = owner.relatedPassages
            let release = delayDiscovery(controller)
            defer { release.signal() }
            var requests = 0
            controller.chatServices.answer = { [pin, definition] prompt, installation in
                requests += 1
                XCTAssertEqual(installation.provider, .codex)
                XCTAssertTrue(prompt.contains(pin))
                XCTAssertTrue(prompt.contains(definition))
                XCTAssertFalse(prompt.contains("Start the pilot at 09:00"))
                XCTAssertFalse(prompt.contains("The search timeout is measured in milliseconds."))
                return "Use seconds for the request timeout. [[cite:\(definition)]]"
            }
            owner.reader.finishSelection()
            let action = try XCTUnwrap(
                owner.reader.selectionToolbar?.buttons.first { $0.title == passageString("related") })
            XCTAssertTrue(owner.reader.selectionToolbar?.buttons.first === action)
            XCTAssertEqual(action.imagePosition, .imageLeading)
            XCTAssertEqual(action.toolTip, passageString("selectionHelp"))
            XCTAssertEqual(action.accessibilityHelp(), action.toolTip)
            action.performClick(nil)
            try await waitFor { controller.chat != nil }
            let chat = try XCTUnwrap(controller.chat)
            XCTAssertFalse(chat.assistant.panel.ready)
            XCTAssertEqual(requests, 0)
            release.signal()
            try await waitFor { chat.assistant.lastExplorationTurn != nil }
            let turn = try XCTUnwrap(chat.assistant.lastExplorationTurn)
            XCTAssertEqual(turn.question, passageString("explainPassages"))
            XCTAssertEqual(turn.evidence.first?.quote, definition)
            XCTAssertEqual(chat.assistant.project?.highlight, "timeout to 30")
            XCTAssertEqual(requests, 1)

            try toggleExplore(owner)
            XCTAssertFalse(owner.exploreActive)
            try toggleExplore(owner)
            try await waitFor { controller.list?.sourcesReady == true && chat.view.window === owner.window }
            XCTAssertTrue(controller.chat === chat)
            XCTAssertEqual(chat.assistant.lastExplorationTurn, turn)
            XCTAssertTrue(chat.assistant.panel.ready)
            XCTAssertEqual(requests, 1)
        }

        func testCaptureSuggestionDecision() async throws {
            let environment = ProcessInfo.processInfo.environment
            try XCTSkipUnless(
                environment["MD_EXPLORE_CONTENT_ONLY"] == "1" && environment["MD_EXPLORE_CAPTURE"]?.isEmpty == false,
                "Set MD_EXPLORE_CAPTURE and MD_EXPLORE_CONTENT_ONLY for the in-process Atlas capture.")
            let owner = try reader(.connected)
            let sessions = WritingSessions()
            owner.writingSessions = sessions
            owner.onOpenSourceTab = { _ in
                XCTFail("No edit requested")
                return nil
            }
            let window = try XCTUnwrap(owner.window)
            let controller = owner.relatedPassages
            let language = appStringsBundle.preferredLocalizations.first ?? "en"
            let explanation =
                language == "de"
                ? "Die Anleitung nennt nur die Zahl 30. Laut den Konsoleneinstellungen gilt die Zeit in Sekunden."
                : "The instruction gives only the number 30. The console settings define the unit as seconds."
            var requests = 0
            controller.chatServices.answer = { [pin, definition] _, _ in
                requests += 1
                return explanation + " [[cite:\(pin)]] [[cite:\(definition)]]"
            }
            try XCTUnwrap(controller.selectionAction()).perform()
            try await waitFor {
                controller.chat?.assistant.lastExplorationTurn != nil && controller.list?.fixAction?.decision != nil
            }
            let transcript = try XCTUnwrap(controller.chat?.assistant.panel.transcript)
            let decision = try XCTUnwrap(controller.list?.fixAction?.decision)
            let text = transcript.textView
            try await waitFor { text.string.contains(decision.fix.replacement) }
            let name = "decision-" + language
            for dark in [false, true] {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.setContentSize(NSSize(width: dark ? 996 : 1306, height: dark ? 728 : 880))
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(260))
                text.scrollToEndOfDocument(nil)
                try await captureExploreWindow(window, named: name + (dark ? "-compact" : "-wide"))
                let card = try XCTUnwrap(text.subviews.first { $0.identifier?.rawValue == "ExploreEvidenceWidget" })
                XCTAssertFalse(card.isHiddenOrHasHiddenAncestor)
                XCTAssertTrue(card.visibleRect.contains(card.bounds))
                XCTAssertLessThanOrEqual(
                    card.frame.maxY, transcript.documentVisibleRect.maxY - transcript.contentInsets.bottom,
                    "\(card.frame), \(transcript.documentVisibleRect), \(transcript.contentInsets), \(text.bounds)")
            }
            for later in [false, true] {
                decision.customize(later: later)
                let sheet = try XCTUnwrap(window.attachedSheet)
                try await captureExploreWindow(sheet, named: name + (later ? "-later" : "-adjust"))
                let editor = try XCTUnwrap(sheet.firstResponder as? NSTextView)
                XCTAssertEqual(editor.string, later ? decision.topic : decision.fix.replacement)
                window.endSheet(sheet, returnCode: .cancel)
                try await waitFor { window.attachedSheet == nil }
            }
            decision.toggleDeclined()
            text.scrollToEndOfDocument(nil)
            try await captureExploreWindow(window, named: name + "-declined")
            XCTAssertFalse(text.string.contains(decision.fix.replacement))
            decision.toggleDeclined()
            XCTAssertTrue(text.string.contains(decision.fix.replacement))
            window.contentView?.layoutSubtreeIfNeeded()
            text.scrollToEndOfDocument(nil)
            let card = try XCTUnwrap(text.subviews.first { $0.identifier?.rawValue == "ExploreEvidenceWidget" })
            try await waitFor { !card.isHiddenOrHasHiddenAncestor && card.visibleRect.contains(card.bounds) }
            text.scrollToEndOfDocument(nil)
            let point = card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.maxY - 22), to: nil)
            let hit = try XCTUnwrap(window.contentView?.hitTest(point))
            XCTAssertTrue(hit === card || hit.isDescendant(of: card), "\(point) hit \(hit), card \(card.frame)")
            try sendEvidenceClick(at: point, in: window)
            try await waitFor { owner.reviewContent?.identifier?.rawValue == "ExplorePaperCanvas" }
            owner.closeReviewBrief()
            XCTAssertNil(owner.writer)
            XCTAssertEqual(requests, 1)
        }

        func testInlineComparisonOpensFromAtlasWithoutSharingAgain() async throws {
            let owner = try reader(.connected)
            owner.window?.appearance = NSAppearance(named: .aqua)
            let controller = owner.relatedPassages
            var requests = 0
            controller.chatServices.answer = { [definition] _, _ in
                requests += 1
                return "Use seconds for the request timeout. [[cite:\(definition)]]"
            }
            try XCTUnwrap(controller.selectionAction()).perform()
            try await waitFor { controller.chat?.assistant.lastExplorationTurn != nil }
            let window = try XCTUnwrap(owner.window)
            let list = try XCTUnwrap(controller.list)
            let checked = list.selected
            let transcript = try XCTUnwrap(controller.chat?.assistant.panel.transcript)
            func cards(in view: NSView) -> [NSView] {
                if view.identifier?.rawValue == "ExploreEvidenceWidget" { return [view] }
                return view.subviews.flatMap(cards)
            }
            try await waitFor {
                window.contentView?.layoutSubtreeIfNeeded()
                guard let card = cards(in: list.view).first else { return false }
                return !card.isHiddenOrHasHiddenAncestor && !card.visibleRect.isEmpty
            }
            let card = try XCTUnwrap(cards(in: list.view).first)
            XCTAssertTrue(card.isDescendant(of: transcript.textView))
            XCTAssertEqual(cards(in: list.view).count, 1)
            try await captureExploreWindow(window, named: "atlas-inline-comparison")
            try sendEvidenceClick(
                at: card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil), in: window)
            try await waitFor { owner.reviewContent?.identifier?.rawValue == "ExplorePaperCanvas" }
            XCTAssertEqual(list.selected, checked)
            XCTAssertEqual(requests, 1)
            XCTAssertNil(window.attachedSheet)
            owner.closeReviewBrief()
            let message = passageString("changed")
            list.notice(message)
            func showsNotice(_ view: NSView) -> Bool {
                guard !view.isHiddenOrHasHiddenAncestor else { return false }
                if let label = view as? NSTextField, label.stringValue == message { return true }
                return view.subviews.contains(where: showsNotice)
            }
            XCTAssertTrue(showsNotice(list.view))
        }

        func testSelectionAsksBeforeSendingAndCancelLeavesAnExplicitRetry() async throws {
            let owner = try reader(.ask)
            let controller = owner.relatedPassages
            var approvals = 0
            var requests = 0
            controller.chatServices.confirm = { [weak controller, pin, definition] alert, _ in
                approvals += 1
                XCTAssertEqual(requests, 0)
                XCTAssertTrue(alert.messageText.contains("OpenAI"))
                XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                let preview = controller?.chat?.assistant.sharedContent ?? ""
                XCTAssertTrue(preview.contains(pin))
                XCTAssertTrue(preview.contains(definition))
                XCTAssertFalse(preview.contains("Start the pilot at 09:00"))
                return approvals == 1 ? .cancel : .alertFirstButtonReturn
            }
            controller.chatServices.answer = { [definition] _, _ in
                requests += 1
                XCTAssertEqual(approvals, 2)
                return "Use seconds for the request timeout. [[cite:\(definition)]]"
            }
            try XCTUnwrap(controller.selectionAction()).perform()
            try await waitFor { approvals == 1 && controller.chat?.assistant.panel.ready == true }
            let chat = try XCTUnwrap(controller.chat)
            XCTAssertFalse(chat.hasConversation)
            XCTAssertEqual(requests, 0)
            try XCTUnwrap(controller.list?.onExplain)()
            try await waitFor { chat.assistant.lastExplorationTurn != nil }
            XCTAssertEqual(approvals, 2)
            XCTAssertEqual(requests, 1)
        }

        func testCompassWithAnExistingTextSelectionOnlyOpensTheInvestigation() async throws {
            let owner = try reader(.connected)
            let controller = owner.relatedPassages
            try toggleExplore(owner)
            try await waitFor { controller.list?.explainTitle != nil }
            XCTAssertEqual(controller.chat?.assistant.project?.highlight, "timeout to 30")
            XCTAssertFalse(try XCTUnwrap(controller.chat).hasConversation)
        }

        func testCompassCanShowLocalSourcesWhileProviderDiscoveryIsPending() async throws {
            let owner = try reader(.connected)
            let controller = owner.relatedPassages
            let release = delayDiscovery(controller)
            defer { release.signal() }
            controller.chatServices.answer = { _, _ in
                XCTFail("Opening local sources must not send a question")
                return ""
            }
            try toggleExplore(owner)
            try await waitFor { controller.chat != nil && controller.list?.sourcesReady == true }
            let list = try XCTUnwrap(controller.list)
            XCTAssertTrue(list.isChecking)
            let chosen = list.selected
            let window = try XCTUnwrap(owner.window)
            try await captureExploreWindow(window, named: "explore-availability")
            list.cancelOperation(nil)
            XCTAssertFalse(list.preparingChat)
            XCTAssertFalse(list.isChecking)
            XCTAssertTrue(list.sourcesReady)
            func visibleSources(_ view: NSView) -> Bool {
                !view.isHidden && (view is NSTableView || view.subviews.contains(where: visibleSources))
            }
            XCTAssertTrue(visibleSources(list.view))
            try await captureExploreWindow(window, named: "explore-local")
            release.signal()
            try await waitFor { controller.chat?.assistant.panel.ready == true }
            XCTAssertEqual(list.selected, chosen)
            XCTAssertTrue(visibleSources(list.view))
            XCTAssertFalse(try XCTUnwrap(controller.chat).hasConversation)
        }

        func testStoppingDiscoveryKeepsTheSelectionAndNeverSendsThePendingQuestion() async throws {
            let owner = try reader(.connected)
            let controller = owner.relatedPassages
            let release = delayDiscovery(controller)
            defer { release.signal() }
            controller.chatServices.answer = { _, _ in
                XCTFail("Stopping an explanation must discard its pending send")
                return ""
            }
            try XCTUnwrap(controller.selectionAction()).perform()
            try await waitFor { controller.chat != nil && controller.list?.isChecking == true }
            let list = try XCTUnwrap(controller.list)
            let sources = list.rows.map(\.quote)
            let selection = list.selected
            let window = try XCTUnwrap(owner.window)
            try await captureExploreWindow(window, named: "explore-discovery")
            list.cancelOperation(nil)
            XCTAssertFalse(list.isChecking)
            XCTAssertTrue(list.sourcesReady)
            release.signal()
            try await waitFor { controller.chat?.assistant.panel.ready == true }
            XCTAssertTrue(controller.list === list)
            XCTAssertFalse(try XCTUnwrap(controller.chat).hasConversation)
            XCTAssertEqual(list.rows.map(\.quote), sources)
            XCTAssertEqual(list.selected, selection)
            try await captureExploreWindow(window, named: "explore-stopped")
        }

        func testHidingBeforeDiscoveryCancelsTheRequestEvenAfterResume() async throws {
            let owner = try reader(.connected)
            let controller = owner.relatedPassages
            let release = delayDiscovery(controller)
            defer { release.signal() }
            try XCTUnwrap(controller.selectionAction()).perform()
            try await waitFor { controller.chat != nil }
            let chat = try XCTUnwrap(controller.chat)
            XCTAssertFalse(chat.assistant.panel.ready)
            try toggleExplore(owner)
            release.signal()
            try await waitFor { chat.assistant.panel.ready }
            XCTAssertNil(controller.list)
            try toggleExplore(owner)
            try await waitFor { controller.list?.explainTitle != nil }
            XCTAssertTrue(controller.chat === chat)
            XCTAssertFalse(chat.hasConversation)
        }

        func testConnectingDuringDiscoveryDoesNotAuthorizeAnEarlierClick() async throws {
            let owner = try reader(.never)
            let controller = owner.relatedPassages
            let release = delayDiscovery(controller)
            defer { release.signal() }
            try XCTUnwrap(controller.selectionAction()).perform()
            try await waitFor { controller.chat != nil }
            AssistantPermission(provider: .codex, defaults: controller.chatServices.defaults).mode = .connected
            release.signal()
            try await waitFor { controller.chat?.assistant.panel.ready == true }
            let chat = try XCTUnwrap(controller.chat)
            XCTAssertEqual(chat.assistant.explorationProvider, .external(.codex))
            XCTAssertFalse(chat.hasConversation)
        }

        func testNoAutomaticFallbackToAnotherConnectedProvider() async throws {
            let owner = try reader(.connected)
            let controller = owner.relatedPassages
            AssistantPermission(provider: .claude, defaults: controller.chatServices.defaults).mode = .connected
            controller.chatServices.discover = {
                [.init(provider: .claude, executable: URL(fileURLWithPath: "/stub/claude"))]
            }
            try XCTUnwrap(controller.selectionAction()).perform()
            try await waitFor { controller.chat?.assistant.panel.ready == true }
            let chat = try XCTUnwrap(controller.chat)
            XCTAssertNil(chat.assistant.explorationProvider)
            XCTAssertFalse(chat.assistant.panel.useLocal.isHidden)
            XCTAssertFalse(chat.hasConversation)
        }

        func testLeavingAssistantDuringDiscoveryCancelsEvenAfterReturning() async throws {
            let owner = try reader(.connected)
            let controller = owner.relatedPassages
            let split = try XCTUnwrap(owner.window?.contentViewController as? NSSplitViewController)
            let sidebar = try XCTUnwrap(split.splitViewItems.last?.viewController as? ContentsSidebar)
            let release = delayDiscovery(controller)
            defer { release.signal() }
            try XCTUnwrap(controller.selectionAction()).perform()
            try await waitFor { controller.chat != nil }
            sidebar.showOutline()
            sidebar.revealDiscovery()
            release.signal()
            try await waitFor { controller.chat?.assistant.panel.ready == true }
            XCTAssertTrue(sidebar.discoveryVisible)
            XCTAssertFalse(try XCTUnwrap(controller.chat).hasConversation)
        }

        func testMissingOrBlockedProviderKeepsLocalResultsWithoutDeferringASend() async throws {
            for blocked in [false, true] {
                let owner = try reader(blocked ? .never : .connected)
                let controller = owner.relatedPassages
                let installed = controller.chatServices.discover
                if !blocked { controller.chatServices.discover = { [] } }
                try XCTUnwrap(controller.selectionAction()).perform()
                try await waitFor { controller.chat?.assistant.panel.ready == true }
                let chat = try XCTUnwrap(controller.chat)
                let list = try XCTUnwrap(controller.list)
                XCTAssertTrue(list.sourcesReady)
                XCTAssertTrue(list.rows.contains { $0.quote == definition })
                XCTAssertNil(chat.assistant.explorationProvider)
                XCTAssertFalse(chat.hasConversation)

                // Changing permissions or refreshing installations is not another selection action.
                if blocked {
                    AssistantPermission(provider: .codex, defaults: controller.chatServices.defaults).mode = .connected
                } else {
                    chat.assistant.services.discover = installed
                    list.reload?()
                }
                try await waitFor { list.explainTitle != nil }
                XCTAssertEqual(chat.assistant.explorationProvider, .external(.codex))
                XCTAssertFalse(chat.hasConversation)
            }
        }
    }
#endif
