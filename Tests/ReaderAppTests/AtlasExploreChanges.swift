#if !APP_STORE
    import AppKit
    import XCTest

    @testable import ReaderApp

    /// Continue the live Explore conversation on the same disposable checkout.
    /// The editable scope and the post-save scope are two sentences each.
    extension ExploreProviderEvaluationTests {
        func reviewBothPassages(in owner: ReaderWindow, sessions: WritingSessions, files: [URL], originals: [Data])
            async throws
        {
            let host = try XCTUnwrap(owner.window)
            let root = try XCTUnwrap(owner.knowledgeRoot)
            let controller = owner.relatedPassages
            let list = try XCTUnwrap(controller.list)
            let chat = try XCTUnwrap(controller.chat?.assistant)
            let before = ["Set the request timeout to 30.", "The request timeout is measured in seconds."]
            let after = ["Set the request timeout to 30 seconds.", "The request timeout is 30 seconds."]
            let revised = originals.indices.map { index in
                Data(
                    String(decoding: originals[index], as: UTF8.self)
                        .replacingOccurrences(of: before[index], with: after[index]).utf8)
            }
            var tabs = [ReaderWindow]()
            defer {
                sessions.onSave = nil
                owner.onOpenSourceTab = nil
                for tab in tabs { tab.close() }
            }
            sessions.onSave = { [weak owner] in owner?.markdownSaved(at: $0) }
            owner.onOpenSourceTab = { [weak owner] url in
                guard files.contains(url), let owner, let target = try? ReaderWindow(root: root, document: url),
                    let window = target.window
                else { return nil }
                target.inheritProjectAccess(from: owner)
                guard target.projectAccessCurrent else { return nil }
                target.localReview.cancel()
                target.localReview.ready = { false }
                target.relatedPassages.chatServices = owner.relatedPassages.chatServices
                target.writingSessions = sessions
                target.onEditMarkdown = { _, _, _ in }
                window.setFrameAutosaveName("")
                host.addTabbedWindow(window, ordered: .above)
                target.showWindow(nil)
                tabs.append(target)
                return target
            }

            let model = AssistantModel.external(.codex)
            let first = try XCTUnwrap(chat.lastExplorationTurn)
            let excerpts = try XCTUnwrap(chat.project)
            guard Set(first.evidence.compactMap({ excerpts.resolve($0)?.0 })) == Set(files),
                excerpts.highlight == "timeout to 30", excerpts.files.map(\.bytes) == originals
            else { return XCTFail("Both cited originals are required before proposing a change.") }
            var conversation = AssistantConversation(markdown: nil, diff: nil, selection: nil)
            conversation.setContext(excerpts.source, for: .project)
            conversation.append(first, scope: .project, provider: model)
            let decision = """
                I confirm the gateway request timeout is 30 seconds. State the value and the unit in both places.
                Keep the wording. Add only the unit after the number in the instruction.
                In the definition, replace “measured in seconds” with the duration. Change nothing else.
                """
            let request = try XCTUnwrap(
                AssistantReply(
                    question: replyString("changeQuestion"), anchor: "timeout to 30", canEdit: true,
                    history: conversation.recentHistory(scope: .project, provider: model)))
            let panel = chat.panel
            XCTAssertTrue(chat.prepareDraft(decision))
            try press(panel.suggestEdits)
            guard panel.question.string == decision, !panel.replyBanner.isHidden else {
                return XCTFail("The decision must remain editable until Send.")
            }
            try await send(
                chat, preview: request.prompt(answer: decision, source: excerpts.source, contentOnly: true),
                prompt: request.prompt(answer: decision, source: excerpts.source), step: "Edit")
            let review = try XCTUnwrap(chat.proposalReview, "The proposed changes must be available to review.")
            defer { if chat.proposalReview === review { review.close() } }
            guard review.canConfirm, review.files.count == files.count, Set(review.files.map(\.id)) == Set(files),
                review.selected.count == files.count, review.unmatchedNotice == nil
            else {
                return XCTFail("Only the complete pair of edits can be accepted in this exercise.")
            }
            try await captureExploreWindow(try XCTUnwrap(host.attachedSheet), named: "atlas-pair")
            for file in review.files {
                let i = try XCTUnwrap(files.firstIndex(of: file.id))
                guard file.hunks.count == 1, let change = file.hunks.first, review.selected.contains(change.id),
                    before[i].contains(change.before),
                    before[i].replacingOccurrences(of: change.before, with: change.after) == after[i]
                else { return XCTFail("Unexpected proposal for \(file.title). No changes approved.") }
                print("Verified", file.id.lastPathComponent, before[i], "→", after[i])
            }
            review.close(.OK)
            try await waitFor { tabs.count == files.count && tabs.allSatisfy { $0.writer?.hasChanges == true } }
            let writers = try files.map { url in try XCTUnwrap(tabs.first { $0.documentURL == url }?.writer) }
            let group = try XCTUnwrap(writers.first?.guidance?.group)
            for (index, writer) in writers.enumerated() {
                let undo = try XCTUnwrap(writer.editor.undoManager)
                guard writer.guidance?.group === group, Data(writer.editor.string.utf8) == revised[index] else {
                    return XCTFail("Unreviewed change in draft.")
                }
                undo.undo()
                XCTAssertEqual(Data(writer.editor.string.utf8), originals[index])
                undo.redo()
                XCTAssertEqual(Data(writer.editor.string.utf8), revised[index])
            }
            guard try files.map({ try Data(contentsOf: $0) }) == originals, Set(group.pending) == Set(files),
                let active = writers.first(where: { $0.host?.isKeyWindow == true }) ?? writers.last,
                let window = active.host
            else { return XCTFail("Drafts must remain unsaved until approval.") }
            let save = try XCTUnwrap(
                window.titlebarAccessoryViewControllers.flatMap { descendants($0.view) }
                    .first { $0.identifier?.rawValue == "DraftGuidanceAction" } as? NSButton)
            XCTAssertEqual(save.title, assistantDecisionString("save", files.count))
            try await captureExploreWindow(window, named: "atlas-both-drafts")
            try press(save)
            try await waitFor { !group.busy }
            guard group.checked == Set(files), group.conflicts.isEmpty, group.skipped.isEmpty,
                try files.map({ try Data(contentsOf: $0) }) == revised, !chat.explorationIsCurrent
            else { return XCTFail("Both approved sentences must be saved and the old evidence out of date.") }
            print("Both drafts passed undo, redo, grouped save and byte verification.")
            host.makeKeyAndOrderFront(nil)
            try await waitFor { host.tabGroup?.selectedWindow === host }
            try await captureExploreWindow(host, named: "atlas-updated")
            XCTAssertTrue(controller.list === list && list.view.window === host)
            XCTAssertTrue(list.needsRecheck)
            XCTAssertNil(list.currentFix)
            let refresh = try XCTUnwrap(
                descendants(list.view).compactMap { $0 as? NSButton }.first { $0.toolTip == passageString("refresh") })
            try press(refresh)
            try await waitFor {
                tabs.count > files.count && tabs.last?.relatedPassages.chat?.assistant.panel.ready == true
            }
            let tab = try XCTUnwrap(tabs.last)
            XCTAssertEqual(tab.documentURL, files[0])
            let text = tab.reader.textView
            XCTAssertEqual((text.string as NSString).substring(with: text.selectedRange()), after[0])
            let next = try XCTUnwrap(tab.relatedPassages.chat?.assistant)
            let current = try XCTUnwrap(next.project)
            let expected = "\n\n## 1 · clarity.md\n\n\(after[0])\n\n## 2 · settings.md\n\n\(after[1])"
            guard next !== chat, next.lastExplorationTurn == nil, current.current, current.excerptsOnly,
                current.files.map(\.url) == files, current.files.map(\.bytes) == revised,
                current.source.utf8.elementsEqual(expected.utf8),
                current.highlight == nil
            else { return XCTFail("Recheck must start with only the two new passages and no previous messages.") }
            let question = "Do the saved request timeouts now agree? Cite each complete instruction and definition."
            var fresh = AssistantConversation(markdown: nil, diff: nil, selection: nil)
            fresh.setContext(expected, for: .project)
            func message(_ preview: Bool) -> String {
                fresh.prompt(
                    question, scope: .project, provider: model,
                    state: current.highlight.map { assistantString("Selection") + "\n" + $0 },
                    contentOnly: preview, exploring: true)
            }
            XCTAssertTrue(next.prepareDraft(question))
            try await send(next, preview: message(true), prompt: message(false), step: "Recheck")
            let response = try XCTUnwrap(next.lastExplorationTurn)
            print("Verified saved result", response.answer)
            for (index, url) in files.enumerated() {
                let citation = try XCTUnwrap(response.evidence.first { current.resolve($0)?.0 == url })
                let range = try XCTUnwrap(current.resolve(citation)?.1)
                let saved = try String(contentsOf: url, encoding: .utf8)
                XCTAssertEqual((saved as NSString).substring(with: range), after[index])
            }
            try await captureExploreWindow(try XCTUnwrap(tab.window), named: "atlas-rechecked")
        }

        private func press(_ button: NSButton) throws {
            guard button.isEnabled, !button.isHiddenOrHasHiddenAncestor,
                NSApp.sendAction(try XCTUnwrap(button.action), to: button.target, from: button)
            else { throw CocoaError(.userCancelled) }
        }

        /// One explicit action, one checked request. Do not send a changed preview,
        /// new files, the previous transcript or an account's default model.
        private func send(_ assistant: ReviewAssistant, preview: String, prompt: String, step: String) async throws {
            var approved = false
            var called = false
            assistant.services.confirm = { [weak assistant] alert, _ in
                guard !approved, !called, alert.messageText.contains("OpenAI"),
                    alert.informativeText.contains(LiveCodex.model),
                    assistant?.sharedContent.utf8.elementsEqual(preview.utf8) == true
                else {
                    XCTFail("Unexpected sharing preview for \(step)")
                    return .cancel
                }
                approved = true
                return .alertFirstButtonReturn
            }
            assistant.services.answer = { text, installation in
                guard approved, !called, LiveCodex.permits(installation), text.utf8.elementsEqual(prompt.utf8)
                else { throw CocoaError(.fileReadNoPermission) }
                called = true
                let start = ContinuousClock.now
                defer { print(step, LiveCodex.model, start.duration(to: .now)) }
                return try await AssistantRunner.answer(text, using: installation)
            }
            try press(assistant.panel.submit)
            try await waitFor(seconds: 140) { assistant.panel.ready && !assistant.analysis.loading }
            XCTAssertTrue(approved && called)
        }
    }
#endif
