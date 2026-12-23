#if !APP_STORE
    import AppKit
    import CryptoKit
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

    /// Optional, paid integration check. Only two audited public examples can be
    /// sent. A proposal must reproduce the operator's two edits before any write.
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

            init(_ conversation: AssistantConversation, scope: AssistantConversation.Scope, question: String? = nil) {
                let model = AssistantModel.external(.codex)
                func request(_ contentOnly: Bool) -> String {
                    conversation.prompt(
                        question ?? scope.summaryQuestion, scope: scope, provider: model,
                        instructions: question == nil ? AssistantConversation.analysisInstructions(for: model) : nil,
                        contentOnly: contentOnly)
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
            _ = NSApplication.shared
            let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let (files, originals) = try AtlasPilot.copy(to: folder)
            let before = ["Set the request timeout to 30.", "The request timeout is measured in seconds."]
            let after = ["Set the request timeout to 30 seconds.", "The request timeout is 30 seconds."]
            let revised = originals.indices.map { originals[$0].replacingOccurrences(of: before[$0], with: after[$0]) }
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            guard LiveCodex.options.save(for: .codex, defaults: defaults) else { throw CocoaError(.userCancelled) }
            defaults.set(AssistantModel.external(.codex).preference, forKey: AssistantModel.defaultKey)
            defaults.set(false, forKey: LocalDocumentReview.key)
            let sessions = WritingSessions()
            func mount(_ url: URL) throws -> ReaderWindow {
                guard files.contains(url) else { throw CocoaError(.fileReadNoPermission) }
                // Exercise explicit sharing from a loose file. The separate Explore
                // journey uses a folder grant and automatic local resolution.
                let reader = try ReaderWindow(url: url)
                reader.localReview.cancel()
                reader.localReview.ready = { false }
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
            let run = chat.services.answer
            chat.services.confirm = { [weak chat] alert, _ in
                guard let chat, approvals == calls, calls < 3, alert.messageText.contains("OpenAI"),
                    alert.informativeText.contains(LiveCodex.model),
                    chat.sharedContent.utf8.elementsEqual(expected.preview.utf8),
                    !chat.sharedContent.contains(folder.path),
                    calls == 0 ? chat.project == nil : chat.project?.files.map(\.url) == files
                else {
                    XCTFail("Unexpected scope or provider")
                    return .cancel
                }
                approvals += 1
                return .alertFirstButtonReturn
            }
            chat.services.answer = { prompt, installation in
                guard LiveCodex.permits(installation), calls < 3, approvals == calls + 1,
                    prompt.utf8.elementsEqual(expected.prompt.utf8), !prompt.contains(folder.path)
                else { throw CocoaError(.fileReadNoPermission) }
                calls += 1
                let start = ContinuousClock.now
                defer { print("Atlas Terra request", calls, start.duration(to: .now)) }
                return try await run(prompt, installation)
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
            let sheet = try XCTUnwrap(chat.proposalReview)
            guard Set(sheet.files.map(\.id)) == Set(files), sheet.files.count == files.count else {
                return XCTFail("Expected one proposal in each file")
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
            try await captureExploreWindow(try XCTUnwrap(owner.window?.attachedSheet), named: "atlas-proposals")
            sheet.close(.OK)
            try await wait { siblings.filter { $0.writer?.hasChanges == true }.count == 2 }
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
                var saved: Bool?
                writer.save(asCopy: false) { saved = $0 }
                try await wait { saved != nil }
                XCTAssertEqual(saved, true)
            }
            guard try files.map({ try String(contentsOf: $0, encoding: .utf8) }) == revised else {
                return XCTFail("Unexpected content on disk")
            }
            XCTAssertTrue(chat.analysis.stale)
            try press(panel.recovery)
            let updated = try XCTUnwrap(chat.project)
            let source = try approvedProject(files, contents: revised)
            XCTAssertEqual(updated.source, source)
            let question = "Did I fix the request timeout in both files? Cite each complete gateway sentence."
            var recheck = AssistantConversation(markdown: nil, diff: nil, selection: nil)
            recheck.setContext(source, for: .project)
            expected = ApprovedRequest(recheck, scope: .project, question: question)
            XCTAssertTrue(chat.prepareDraft(question))
            try press(panel.submit)
            try await wait { panel.ready }
            XCTAssertEqual(calls, 3)
            let transcript = panel.transcript.textView.attributedString()
            var sources = Set<String>()
            transcript.enumerateAttribute(.toolTip, in: NSRange(location: 0, length: transcript.length)) {
                value, _, _ in
                if let text = value as? String { sources.formUnion(after.filter { text.contains($0) }) }
            }
            XCTAssertEqual(sources, Set(after))
            print("Atlas recheck", sources.count, "verified sentences", transcript.string.suffix(450))
        }
    }
#endif
