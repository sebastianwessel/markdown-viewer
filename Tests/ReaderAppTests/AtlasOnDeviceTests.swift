#if !APP_STORE
    import AppKit
    import XCTest
    @testable import ReaderApp

    @MainActor
    final class AtlasOnDeviceTests: XCTestCase {
        func untilReady(_ done: @escaping @MainActor () -> Bool) async throws {
            for _ in 0..<2400 {
                if done() { return }
                try await Task.sleep(for: .milliseconds(75))
            }
            throw CocoaError(.userCancelled)
        }
        func send(_ sender: NSControl) throws {
            XCTAssertTrue(sender.isEnabled)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(sender.action), to: sender.target, from: sender))
        }
        func testRealExplicitDocumentSummary() async throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["MD_VIEWER_TEST_APPLE_MODEL"] == "1",
                "Opt in to the on-device model for a saved Atlas document.")
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(AssistantModel.onDevice.preference, forKey: AssistantModel.defaultKey)
            let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas/product/clarity.md")
            let reader = try ReaderWindow(url: file)
            defer { reader.close() }
            let window = try XCTUnwrap(reader.window)
            window.setFrameAutosaveName("")
            window.setContentSize(NSSize(width: 1260, height: 760))
            reader.assistantServices.defaults = defaults
            reader.assistantServices.discover = { [] }
            window.makeKeyAndOrderFront(nil)
            XCTAssertNil(reader.activeAssistant)
            XCTAssertTrue(reader.fileBar.showsSummary)
            try await captureExploreWindow(window, named: "atlas-ready")
            let begin = ContinuousClock.now
            try send(reader.fileBar.summary)
            try await untilReady { reader.reviewContent != nil && reader.activeAssistant?.analysis.loading == false }
            print("Explicit summary ready after", begin.duration(to: .now))
            let chat = try XCTUnwrap(reader.activeAssistant)
            XCTAssertTrue(chat.analysis.isAnalysis)
            XCTAssertFalse(chat.panel.transcript.textView.string.isEmpty)
            XCTAssertEqual(chat.panel.providers.titleOfSelectedItem, AssistantModel.onDevice.title)
            XCTAssertTrue(chat.analysis.requestedReviewActions)
            try await captureExploreWindow(window, named: "atlas-summary")
        }

        func testRealAtlasReview() async throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["MD_VIEWER_TEST_APPLE_MODEL"] == "1",
                "Opt in on a Mac with Apple Intelligence to evaluate the local model on Atlas.")
            _ = NSApplication.shared
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString, isDirectory: true)
            let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas/product")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            let product = root.appendingPathComponent("product")
            try FileManager.default.createDirectory(at: product, withIntermediateDirectories: false)
            for file in ["clarity.md", "settings.md"] {
                let from = example.appendingPathComponent(file)
                guard try from.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                    try from.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
                else { throw CocoaError(.fileReadNoPermission) }
                try Data(contentsOf: from).write(to: product.appendingPathComponent(file))
            }
            let first = root.appendingPathComponent("product/clarity.md")
            let other = root.appendingPathComponent("product/settings.md")
            let originals = try [first, other].map { try String(contentsOf: $0, encoding: .utf8) }
            let instruction = "Set the request timeout to 30."
            let definition = "The request timeout is measured in seconds."
            let correct = "Set the request timeout to 30 seconds."
            let correctedDefinition = "The request timeout is 30 seconds."
            XCTAssertTrue(originals[0].contains(instruction))
            let sessions = WritingSessions()
            func mounted(_ url: URL) throws -> ReaderWindow {
                let controller = try ReaderWindow(root: root, document: url)
                controller.writingSessions = sessions
                controller.onEditMarkdown = { _, _, _ in }
                let window = try XCTUnwrap(controller.window)
                window.setContentSize(NSSize(width: 1170, height: 740))
                window.makeKeyAndOrderFront(nil)
                return controller
            }
            let owner = try mounted(first)
            var siblings = [ReaderWindow]()
            defer {
                owner.onOpenSourceTab = nil
                for sibling in siblings { sibling.close() }
                owner.close()
            }
            sessions.onSave = { [weak owner] url in owner?.markdownSaved(at: url) }
            owner.onOpenSourceTab = { url in
                guard [first, other].contains(url), let target = try? mounted(url) else { return nil }
                siblings.append(target)
                return target
            }
            XCTAssertTrue(owner.performShortcut(.ask("")))
            let chat = try XCTUnwrap(owner.activeAssistant)
            let panel = chat.panel
            try await untilReady { panel.ready }
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            chat.services.defaults = defaults
            defaults.set(AssistantModel.onDevice.preference, forKey: AssistantModel.defaultKey)
            chat.services.discover = { [] }
            chat.services.confirm = { _, _ in
                XCTFail("No external requests")
                return .cancel
            }
            chat.services.answer = { _, _ in throw CocoaError(.fileReadNoPermission) }
            chat.rescan()
            try await untilReady { panel.ready }
            guard AppleAssistant.availability() == .available,
                panel.providers.itemTitles.contains(AssistantModel.onDevice.title)
            else { return XCTFail("On-device unavailable") }
            panel.providers.selectItem(withTitle: AssistantModel.onDevice.title)
            try send(panel.providers)
            try await untilReady { panel.ready }
            var turn = 0
            var responses = [String]()
            func collect(_ text: String, _ completion: (String) async throws -> String) async throws -> String {
                turn += 1
                guard !text.contains("/Users/"), !text.contains("/private/"), text.contains("East Quay") else {
                    throw CocoaError(.fileReadNoPermission)
                }
                let start = ContinuousClock.now
                let response = try await completion(text)
                print("Atlas on-device request", turn, start.duration(to: .now), response)
                responses.append(response)
                return response
            }
            chat.services.localAnswer = { try await collect($0, AppleAssistant.answer) }
            chat.services.inference.analysis = { prompt, evidence in
                try await collect(prompt) { try await AppleAssistant.analyze($0, evidence: evidence) }
            }
            chat.services.localProposal = { try await collect($0, AppleAssistant.propose) }
            let started = ContinuousClock.now
            try send(try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton))
            try await untilReady { panel.ready }
            let analyzed = ContinuousClock.now
            print("Atlas review ready", started.duration(to: analyzed))
            let review = chat.analysis
            let question = try XCTUnwrap(
                review.findings.items.firstIndex { item in
                    review.canReply(to: item) && item.kind == .question
                        && item.evidence.contains { $0.quote == instruction }
                })
            review.perform(.reply, at: question, revision: review.revision)
            XCTAssertFalse(panel.replyBanner.isHidden)
            panel.question.string =
                "The East Quay request timeout is 30 seconds. Update both files to make it explicit. In clarity.md use ‘Set the request timeout to 30 seconds.’ In settings.md replace the unit definition with ‘The request timeout is 30 seconds.’ Only change those two sentences. Leave all other settings and export timeouts unchanged."
            chat.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
            chat.includeFilesInReply([other])
            let project = try XCTUnwrap(chat.project)
            XCTAssertEqual(project.files.map(\.url), [first, other])
            let instructed = ContinuousClock.now
            try send(panel.submit)
            try await untilReady { panel.ready }
            let generated = ContinuousClock.now
            print("Atlas send to suggestions", instructed.duration(to: generated))
            let index = try XCTUnwrap(chat.analysis.findings.items.firstIndex { $0.isProposal })
            chat.reviewProposals(at: index)
            let preview = try XCTUnwrap(chat.proposalReview)
            var selected = Set<Int>()
            for file in preview.files {
                let expected = file.id == first ? (instruction, correct) : (definition, correctedDefinition)
                if let hunk = file.hunks.first(where: { $0.before == expected.0 && $0.after == expected.1 }) {
                    selected.insert(hunk.id)
                }
            }
            guard selected.count == 2, Set(preview.files.map(\.id)) == [first, other] else {
                preview.close()
                return XCTFail("Unexpected proposal")
            }
            let totalSuggestions = preview.files.flatMap(\.hunks).count
            preview.selected = selected
            let reviewed = ContinuousClock.now
            preview.close(.OK)
            try await untilReady { siblings.count == 2 && siblings.allSatisfy { $0.writer?.hasChanges == true } }
            let applied = ContinuousClock.now
            print("Atlas native review", generated.duration(to: reviewed), "apply", reviewed.duration(to: applied))
            let expected = [
                originals[0].replacingOccurrences(of: instruction, with: correct),
                originals[1].replacingOccurrences(of: definition, with: correctedDefinition),
            ]
            for (i, url) in [first, other].enumerated() {
                let writer = try XCTUnwrap(siblings.first { $0.documentURL == url }?.writer)
                guard writer.editor.string == expected[i] else { return XCTFail("Bad draft") }
                XCTAssertEqual(try Data(contentsOf: url), Data(originals[i].utf8))
                let undo = try XCTUnwrap(writer.editor.undoManager)
                undo.undo()
                XCTAssertEqual(writer.editor.string, originals[i])
                undo.redo()
                XCTAssertEqual(writer.editor.string, expected[i])
                var saved: Bool?
                writer.save(asCopy: false) { saved = $0 }
                try await untilReady { saved != nil }
                XCTAssertEqual(saved, true)
                XCTAssertEqual(try Data(contentsOf: url), Data(expected[i].utf8))
            }
            let saved = ContinuousClock.now
            print("Atlas verify drafts, undo, redo and save both", applied.duration(to: saved))
            try send(panel.recovery)
            let updated = try XCTUnwrap(chat.project)
            guard updated.current, updated.source.contains(correct), updated.source.contains(correctedDefinition) else {
                return XCTFail("No refresh")
            }
            panel.question.string =
                "Did I fix the missing request timeout unit in both files? Quote the two updated instructions, citing their exact text. Do the separate export timeouts still differ? Answer briefly."
            chat.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
            try send(panel.submit)
            try await untilReady { panel.ready }
            print("Atlas reload and recheck", saved.duration(to: .now), "total", started.duration(to: .now))
            XCTAssertEqual(turn, 3)
            let answer = try XCTUnwrap(responses.last)
            for sentence in [
                correct, correctedDefinition, "Set the export timeout to 10 seconds.",
                "Set the export timeout to 20 seconds.",
            ] {
                XCTAssertTrue(answer.contains("[[cite:" + sentence + "]]"), "Missing source for " + sentence)
            }
            XCTAssertTrue(panel.transcript.textView.string.contains("[4]"))
            XCTAssertEqual(totalSuggestions, 2, "Unexpected extra suggestions")
        }
    }
#endif
