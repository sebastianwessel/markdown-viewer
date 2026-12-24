#if !APP_STORE
    import AppKit
    import XCTest

    @testable import ReaderApp
    @testable import ReaderRendering

    @MainActor
    final class ExploreSelectionActionTests: XCTestCase {
        private let pin = "Set the request timeout to 30."
        private let definition = "The request timeout is measured in seconds."

        private func reader(_ mode: AssistantPermission.Mode, standalone: Bool = false) throws -> ReaderWindow {
            try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a macOS desktop")
            _ = NSApplication.shared
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
            let owner = try ReaderWindow(
                root: standalone ? nil : root, document: root.appendingPathComponent("product/clarity.md"))
            addTeardownBlock { @MainActor in owner.close() }
            owner.localReview.cancel()
            owner.localReview.ready = { false }
            try prepareExploreProvider(owner)
            AssistantPermission(provider: .codex, defaults: owner.relatedPassages.chatServices.defaults).mode = mode
            let window = try XCTUnwrap(owner.window)
            window.setFrameAutosaveName("")
            window.setContentSize(NSSize(width: 1306, height: 880))
            owner.showWindow(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            let text = owner.reader.textView
            let range = NSRange(try XCTUnwrap(text.string.range(of: "timeout to 30")), in: text.string)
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
            owner.localReview.cancel()
            owner.localReview.ready = { false }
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
            owner.showWindow(nil)
            owner.window?.contentView?.layoutSubtreeIfNeeded()
            let text = owner.reader.textView
            let visible = try XCTUnwrap(text.string.range(of: "Read the procedure first."))
            text.setSelectedRange(NSRange(visible, in: text.string))
            XCTAssertTrue(owner.window?.makeFirstResponder(text) == true)
            XCTAssertTrue(try XCTUnwrap(owner.captureExploreAnchor()).requiresSourcePreview)
            try XCTUnwrap(controller.selectionAction()).perform()
            try await waitFor { approvals == 1 && controller.chat?.assistant.panel.ready == true }
            XCTAssertFalse(try XCTUnwrap(controller.chat).hasConversation)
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
            XCTAssertEqual(chat.assistant.explorationProvider, .codex)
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
            XCTAssertEqual(chat.assistant.explorationProvider, .claude)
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
                XCTAssertEqual(chat.assistant.explorationProvider, .codex)
                XCTAssertFalse(chat.hasConversation)
            }
        }
    }
#endif
