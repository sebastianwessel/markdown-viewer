#if !APP_STORE
    import AppKit
    import CryptoKit
    import ReaderRendering
    import XCTest

    @testable import ReaderApp

    enum AtlasPilot {
        static func copy(to folder: URL) throws -> (files: [URL], originals: [String]) {
            let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas/product")
            let files = ["clarity.md", "settings.md"].map { folder.appendingPathComponent($0) }
            let digests = [
                "6e7245d97890c40cd6b64cf7b9943a597473950feb99f4355067849dd5ae5dd0",
                "a0216f13e39dfa2148e08b6db0db8541e2ef4e7a427247245c7e9a6d7956d892",
            ]
            let originals = try files.enumerated().map { index, url -> String in
                let bytes = try Data(contentsOf: examples.appendingPathComponent(url.lastPathComponent))
                guard SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digests[index] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try bytes.write(to: url, options: .withoutOverwriting)
                return String(decoding: bytes, as: UTF8.self)
            }
            return (files, originals)
        }
    }

    /// Optional, paid integration check. Only the pinned Atlas pages or the
    /// two fictional notices below can be sent. A proposal must reproduce the operator's two edits before any write.
    @MainActor
    final class AtlasCodexTests: XCTestCase {
        private func wait(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(90))
            while !condition() {
                guard ContinuousClock.now < deadline else { throw CocoaError(.userCancelled) }
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        private func press(_ control: NSControl) throws {
            guard control.isEnabled,
                NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control)
            else { throw CocoaError(.userCancelled) }
        }

        private struct ApprovedRequest {
            let preview: String
            let prompt: String

            init(
                _ conversation: AssistantConversation, scope: AssistantConversation.Scope, question: String? = nil,
                savedEdits: [String] = []
            ) {
                let model = AssistantModel.external(.codex)
                func request(_ contentOnly: Bool) -> String {
                    conversation.prompt(
                        question ?? scope.summaryQuestion, scope: scope, provider: model,
                        instructions: question == nil ? AssistantConversation.analysisInstructions(for: model) : nil,
                        contentOnly: contentOnly, savedEdits: savedEdits)
                }
                preview = request(true)
                prompt = request(false)
            }

            init(review source: String, document: String, comments: String) {
                let model = AssistantModel.external(.codex)
                var conversation = AssistantConversation(markdown: nil, diff: nil, selection: nil)
                conversation.setContext(source, for: .project)
                let state = knowledgeFixString("summarizeComments") + " · " + document + "\n" + comments
                func request(_ contentOnly: Bool) -> String {
                    conversation.prompt(
                        AssistantConversation.Scope.project.summaryQuestion, scope: .project, provider: model,
                        instructions: AssistantConversation.analysisInstructions(
                            for: model, project: true, includesComments: true),
                        state: state, contentOnly: contentOnly)
                }
                preview = request(true)
                prompt = request(false)
            }

            init(reply: AssistantReply, answer: String, source: String) {
                preview = reply.prompt(answer: answer, source: source, contentOnly: true)
                prompt = reply.prompt(answer: answer, source: source)
            }
        }

        private func approvedProject(_ files: [URL], contents: [String]) throws -> String {
            let project = try XCTUnwrap(AssistantProject(files))
            guard project.files.map(\.url) == files, project.files.map(\.bytes) == contents.map({ Data($0.utf8) })
            else { throw CocoaError(.fileReadNoPermission) }
            return project.source
        }

        func testPilotClarificationThroughSavedRecheck() async throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["MD_ATLAS_CODEX"] == "1"
                    && CGSessionCopyCurrentDictionary() != nil)
            try await exercisePilot(.document)
        }

        func testSelectedCommentsThroughSavedRecheck() async throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["MD_ATLAS_COMMENTS_CODEX"] == "1"
                    && CGSessionCopyCurrentDictionary() != nil)
            try await exercisePilot(.comments)
        }

        func testNewBilingualNoticesThroughGroupedSave() async throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["MD_NOTICES_CODEX"] == "1"
                    && CGSessionCopyCurrentDictionary() != nil)
            try await exercisePilot(.notices)
        }

        func testDocumentReviewWithOpenCommentsThroughSavedRecheck() async throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["MD_ATLAS_REVIEW_CODEX"] == "1"
                    && CGSessionCopyCurrentDictionary() != nil)
            try await exercisePilot(.reviewWithComments)
        }

        private enum Journey { case document, comments, reviewWithComments, notices }

        private func reviewWithOpenComments(_ owner: ReaderWindow, files: [URL], comments: String) async throws {
            let chat = try XCTUnwrap(owner.activeAssistant)
            let panel = chat.panel
            try await wait { panel.related.options.contains(files[1]) }
            let include = try XCTUnwrap(panel.related.arrangedSubviews.first as? NSButton)
            XCTAssertTrue(include.title.contains(files[1].lastPathComponent))
            try press(include)
            try await wait { chat.project?.files.map(\.url) == files }
            XCTAssertNil(chat.project?.documentComments)
            guard chat.currentSource?(.notes) == comments else { throw CocoaError(.fileReadNoPermission) }
            let menu = try XCTUnwrap(panel.scopeMenu.menu)
            chat.menuNeedsUpdate(menu)
            let command = try XCTUnwrap(menu.item(withTitle: knowledgeFixString("summarizeComments")))
            guard !command.isHidden, command.isEnabled,
                NSApp.sendAction(try XCTUnwrap(command.action), to: command.target, from: command)
            else { throw CocoaError(.userCancelled) }
            try await wait { panel.ready && !chat.analysis.loading }
            let project = try XCTUnwrap(chat.project)
            XCTAssertEqual(project.documentComments, comments)
            XCTAssertFalse(project.source.contains(comments))
            XCTAssertTrue(chat.analysis.isAnalysis)
            let findings = chat.analysis.findings.items
            let sources = Set(findings.flatMap(\.evidence).compactMap { project.sourceFile(for: $0)?.url })
            XCTAssertEqual(sources, Set(files), "The review should cite both approved files")
            let window = try XCTUnwrap(owner.window)
            try await captureExploreWindow(window, named: "atlas-comment-review")
            // Return from the review before choosing the relevant discussion across both files.
            if owner.reviewContent != nil { try press(panel.reviewDisclosure) }
            XCTAssertNil(owner.reviewContent)
        }

        private func exercisePilot(_ journey: Journey) async throws {
            let notices = journey == .notices
            let fromComments = journey != .document
            _ = NSApplication.shared
            let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let files: [URL]
            let originals: [String]
            let topic: String
            let before: [String]
            let after: [String]
            if notices {
                // Both languages have a deliberately similar exception that must be left alone.
                topic = "Evening shuttle departure"
                before = ["The evening shuttle leaves at 18:15.", "La navette du soir part à 18 h 15."]
                after = ["The evening shuttle leaves at 18:45.", "La navette du soir part à 18 h 45."]
                originals = [
                    "# Visitor services\n\n## Weekdays\n\n\(before[0])\n\nOn Sundays the shuttle still leaves at 18:15.\n",
                    "# Accueil du musée\n\n## En semaine\n\n\(before[1])\n\nLe dimanche, le départ reste à 18 h 15.\n",
                ]
                files = ["counter.md", "visites.md"].map { folder.appendingPathComponent($0) }
                for (file, text) in zip(files, originals) {
                    try Data(text.utf8).write(to: file, options: .withoutOverwriting)
                }
            } else {
                (files, originals) = try AtlasPilot.copy(to: folder)
                topic = "Gateway timing discussion"
                before = ["Set the request timeout to 30.", "The request timeout is measured in seconds."]
                after = ["Set the request timeout to 30 seconds.", "The request timeout is 30 seconds."]
            }
            let revised = originals.indices.map { originals[$0].replacingOccurrences(of: before[$0], with: after[$0]) }
            let selected: [CommentItem]
            if fromComments {
                let messages =
                    notices
                    ? [
                        "Transport confirmed the weekday evening shuttle now leaves at 18:45. Update only its time. Keep Sunday as it is.",
                        "Le départ du soir en semaine passe à 18 h 45. Modifier uniquement cette heure. Le dimanche reste inchangé.",
                    ]
                    : [
                        "The gateway instruction needs the approved unit after 30. Can we spell it out?",
                        "The approved request timeout is 30 seconds. Can we state that value in the gateway definition?",
                    ]
                selected = try files.enumerated().map { index, file in
                    let source = ReviewSource(digest: PassageAnchor.fingerprint(originals[index]), range: nil)
                    var note = ReviewNote(anchor: .document, comment: messages[index], source: source, isDocument: true)
                    note.author = .local
                    note.topic = topic
                    let store = ReviewStore(document: file)
                    let other = ReviewNote(
                        anchor: .document, comment: "Unselected",
                        resolved: journey == .reviewWithComments && index == 0,
                        source: source, isDocument: true)
                    try store.update { $0 = [note, other] }
                    addTeardownBlock { _ = try? store.update { $0.removeAll() } }
                    return CommentItem(url: file, note: note, path: file.lastPathComponent)
                }
            } else {
                selected = []
            }
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            guard LiveCodex.options.save(for: .codex, defaults: defaults) else { throw CocoaError(.userCancelled) }
            defaults.set(AssistantModel.external(.codex).preference, forKey: AssistantModel.defaultKey)
            let sessions = WritingSessions()
            func mount(_ url: URL) throws -> ReaderWindow {
                guard files.contains(url) else { throw CocoaError(.fileReadNoPermission) }
                // Exercise explicit sharing from a loose file. The separate Explore
                // journey uses a folder grant and automatic local resolution.
                let reader = try ReaderWindow(url: url)
                reader.writingSessions = sessions
                reader.onEditMarkdown = { _, _, _ in }
                let window = try XCTUnwrap(reader.window)
                window.setFrameAutosaveName("")
                window.setContentSize(NSSize(width: 1200, height: 740))
                window.makeKeyAndOrderFront(nil)
                return reader
            }
            let owner = try mount(files[0])
            var siblings = [ReaderWindow]()
            defer {
                owner.onOpenSourceTab = nil
                for reader in siblings { reader.close() }
                owner.close()
            }
            sessions.onSave = { [weak owner] in owner?.markdownSaved(at: $0) }
            owner.onOpenSourceTab = { url in
                guard let target = try? mount(url) else { return nil }
                siblings.append(target)
                return target
            }
            XCTAssertTrue(owner.performShortcut(.ask("")))
            let chat = try XCTUnwrap(owner.activeAssistant)
            let panel = chat.panel
            try await wait { panel.ready }
            chat.services.defaults = defaults
            chat.services.availability = { .unsupported }
            chat.services.discover = { AssistantInstallation.discover().filter { $0.provider == .codex } }
            var expected = ApprovedRequest(
                AssistantConversation(markdown: originals[0], diff: nil, selection: nil), scope: .document)
            var approvals = 0
            var calls = 0
            var requestCount = journey == .reviewWithComments || !fromComments ? 3 : 2
            let run = chat.services.answer
            chat.services.confirm = { [weak chat] alert, _ in
                guard let chat, approvals == calls, calls < requestCount, alert.messageText.contains("OpenAI"),
                    alert.informativeText.contains(LiveCodex.model),
                    chat.sharedContent.utf8.elementsEqual(expected.preview.utf8),
                    !chat.sharedContent.contains(folder.path),
                    calls == 0 && !fromComments ? chat.project == nil : chat.project?.files.map(\.url) == files
                else {
                    XCTFail("Unexpected scope or provider")
                    return .cancel
                }
                approvals += 1
                return .alertFirstButtonReturn
            }
            chat.services.answer = { prompt, installation in
                guard LiveCodex.permits(installation), calls < requestCount, approvals == calls + 1,
                    prompt.utf8.elementsEqual(expected.prompt.utf8), !prompt.contains(folder.path)
                else { throw CocoaError(.fileReadNoPermission) }
                calls += 1
                let start = ContinuousClock.now
                defer { print(topic, LiveCodex.model, calls, start.duration(to: .now)) }
                let answer = try await run(prompt, installation)
                if journey == .reviewWithComments && calls == 1 {
                    print("Atlas consistency review with open comments", answer)
                } else if fromComments && calls < requestCount {
                    print("Proposed changes for", topic, answer)
                }
                return answer
            }
            chat.rescan()
            try await wait { panel.ready }
            if panel.providers.titleOfSelectedItem != AssistantProvider.codex.title,
                panel.providers.item(withTitle: AssistantProvider.codex.title) != nil
            {
                panel.providers.selectItem(withTitle: AssistantProvider.codex.title)
                try press(panel.providers)
            }
            guard panel.providers.titleOfSelectedItem == AssistantProvider.codex.title else {
                return XCTFail("Verified Codex unavailable")
            }
            if fromComments {
                owner.openedProjectRoot = folder
                if journey == .reviewWithComments {
                    let source = try approvedProject(files, contents: originals)
                    let note = selected[0].note
                    let comments = note.anchor.quote + "\n" + note.comment
                    expected = ApprovedRequest(review: source, document: files[0].lastPathComponent, comments: comments)
                    try await reviewWithOpenComments(owner, files: files, comments: comments)
                    XCTAssertEqual(calls, 1)
                }
                let batch = try XCTUnwrap(CommentReviewBatch(items: selected))
                expected = ApprovedRequest(
                    reply: AssistantReply(comments: batch, editable: true), answer: workspaceAction("propose"),
                    source: try approvedProject(files, contents: originals))
                owner.showWorkspace(.comments)
                let collection = owner.commentsWorkspace
                try await wait { collection.items.count == 4 }
                let chosen = collection.items.filter { selected.contains($0) }
                guard chosen == selected else { throw CocoaError(.fileReadNoPermission) }
                try XCTUnwrap(collection.onAssistant)(chosen)
                try await wait { panel.ready && !chat.analysis.loading }
                XCTAssertEqual(owner.workspaceDestination, .work)
                if chat.proposalReview == nil {
                    XCTAssertFalse(panel.replyBanner.isHidden)
                    let question = panel.replyTitle.stringValue
                    guard !question.isEmpty, panel.transcript.textView.string.contains(question) else {
                        return XCTFail("No clarification to answer")
                    }
                    let confirmation =
                        notices
                        ? "Yes. Weekday evenings only. Change the departure in both notices to 18:45. Leave Sunday unchanged."
                        : "Yes. I confirm the gateway request timeout is 30 seconds. State that value and unit in both the pilot instruction and the console definition."
                    let followUp = AssistantReply(comments: batch, editable: true).asking(
                        question, after: workspaceAction("propose"))
                    expected = ApprovedRequest(
                        reply: followUp, answer: confirmation, source: try approvedProject(files, contents: originals))
                    requestCount += 1
                    panel.question.string = confirmation
                    chat.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
                    try press(panel.submit)
                    try await wait { panel.ready && !chat.analysis.loading }
                }
            } else {
                try press(try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton))
                try await wait { panel.ready && !chat.analysis.loading }
                try await captureExploreWindow(try XCTUnwrap(owner.window), named: "atlas-findings")
                let findings = chat.analysis.findings.items
                let index = try XCTUnwrap(
                    findings.firstIndex { item in
                        item.acceptsReply && item.evidence.contains { before[0].contains($0.quote) }
                    }, "No grounded timeout question in the analysis")
                print("Atlas findings", findings.count, "timeout", findings[index].text)
                chat.analysis.perform(.reply, at: index, revision: chat.analysis.revision)
                XCTAssertFalse(panel.replyBanner.isHidden)
                panel.question.string = """
                    The request timeout is 30 seconds. Update the gateway instruction in clarity.md to read
                    “Set the request timeout to 30 seconds.” and the definition in settings.md to read
                    “The request timeout is 30 seconds.” Change just those two sentences.
                    """
                chat.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
                chat.includeFilesInReply([files[1]])
                expected = ApprovedRequest(
                    reply: try XCTUnwrap(AssistantReply(findings[index], source: originals[0], canEdit: true)),
                    answer: panel.question.string, source: try approvedProject(files, contents: originals))
                try press(panel.submit)
                try await wait { panel.ready && !chat.analysis.loading }
                let first = try XCTUnwrap(chat.analysis.findings.items.firstIndex(where: \.isProposal))
                chat.reviewProposals(at: first)
            }
            let sheet = try XCTUnwrap(
                chat.proposalReview,
                "Calls: \(calls), approvals: \(approvals), proposals: \(chat.analysis.findings.items.filter(\.isProposal).count), sheet: \(owner.window?.attachedSheet != nil)"
            )
            if fromComments {
                XCTAssertEqual(sheet.commentTopic, topic)
            }
            guard Set(sheet.files.map(\.id)) == Set(files), sheet.files.count == files.count else {
                sheet.close()
                return XCTFail(
                    "Expected both files. Proposed: \(sheet.files.map { $0.id.lastPathComponent }). Omitted: \(sheet.noEdits). \(sheet.unmatchedNotice ?? sheet.summary)"
                )
            }
            for file in sheet.files {
                let i = try XCTUnwrap(files.firstIndex(of: file.id))
                guard file.hunks.count == 1, let change = file.hunks.first,
                    before[i].contains(change.before),
                    before[i].replacingOccurrences(of: change.before, with: change.after) == after[i]
                else {
                    sheet.close()
                    return XCTFail("Unexpected proposal — nothing applied")
                }
            }
            sheet.selected = Set(sheet.files.flatMap { $0.hunks.map(\.id) })
            try await captureExploreWindow(
                try XCTUnwrap(owner.window?.attachedSheet), named: notices ? "new-notices" : "atlas-proposals")
            sheet.close(.OK)
            try await wait { siblings.filter { $0.writer?.hasChanges == true }.count == 2 }
            let groupedSave = notices || journey == .reviewWithComments
            for reader in siblings {
                let writer = try XCTUnwrap(reader.writer)
                let i = try XCTUnwrap(files.firstIndex(of: try XCTUnwrap(writer.draft.fileURL)))
                guard writer.editor.string == revised[i],
                    try String(contentsOf: files[i], encoding: .utf8) == originals[i]
                else { return XCTFail("Unexpected changes before Save") }
                let undo = try XCTUnwrap(writer.editor.undoManager)
                undo.undo()
                XCTAssertEqual(writer.editor.string, originals[i])
                undo.redo()
                guard writer.editor.string == revised[i] else { return XCTFail("Redo lost the approved edit") }
                if groupedSave { continue }
                var saved: Bool?
                writer.save(asCopy: false) { saved = $0 }
                try await wait { saved != nil }
                XCTAssertEqual(saved, true)
            }
            if groupedSave {
                let first = try XCTUnwrap(siblings.first?.writer)
                let group = try XCTUnwrap(first.guidance?.group)
                XCTAssertEqual(group.pending.count, 2)
                group.advance(from: first, review: false)
                try await wait { !group.busy }
                XCTAssertEqual(group.checked, Set(files))
            }
            guard try files.map({ try String(contentsOf: $0, encoding: .utf8) }) == revised else {
                return XCTFail("Unexpected content on disk")
            }
            if fromComments {
                for file in files {
                    let notes = try ReviewStore(document: file).load()
                    XCTAssertEqual(notes.count, 2)
                    XCTAssertEqual(notes.first?.acceptedEdits.count, 1)
                    XCTAssertNil(notes.last?.acceptedSuggestion)
                    XCTAssertEqual(notes.first?.topic, topic)
                }
            }
            XCTAssertTrue(chat.analysis.stale)
            try press(panel.recovery)
            let updated = try XCTUnwrap(chat.project)
            let source = try approvedProject(files, contents: revised)
            XCTAssertEqual(updated.source, source)
            var recheck = AssistantConversation(markdown: nil, diff: nil, selection: nil)
            recheck.setContext(source, for: .project)
            if journey == .reviewWithComments {
                let action = try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton)
                XCTAssertEqual(action.title, assistantDecisionString("recheck"))
                expected = ApprovedRequest(
                    recheck, scope: .project, question: assistantDecisionString("recheckQuestion"), savedEdits: after)
                try press(action)
            } else {
                let question =
                    notices
                    ? "When does the weekday evening shuttle leave now? Cite each complete weekday sentence in its original language."
                    : "Did I fix the request timeout in both files? Cite each complete gateway sentence."
                expected = ApprovedRequest(recheck, scope: .project, question: question)
                XCTAssertTrue(chat.prepareDraft(question))
                try press(panel.submit)
            }
            try await wait { panel.ready }
            XCTAssertEqual(calls, requestCount)
            let transcript = panel.transcript.textView.attributedString()
            var sources = Set<String>()
            transcript.enumerateAttribute(.toolTip, in: NSRange(location: 0, length: transcript.length)) {
                value, _, _ in
                if let text = value as? String { sources.formUnion(after.filter { text.contains($0) }) }
            }
            XCTAssertEqual(sources, Set(after))
            if journey == .reviewWithComments {
                try await captureExploreWindow(try XCTUnwrap(owner.window), named: "atlas-comment-recheck")
            }
            print(topic, "recheck", sources.count, "verified sentences", transcript.string)
        }
    }
#endif
