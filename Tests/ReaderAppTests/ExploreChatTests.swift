import AppKit
import NaturalLanguage
import XCTest

@testable import ReaderApp

@MainActor
final class ExploreChatTests: XCTestCase {
    private let chosen = "La serre Borée ferme à 17 h 20."
    private let adjacent = "La dernière entrée a lieu à 17 h 05."
    private let translation = "El invernadero Boreal cierra a las 18:40."

    private func fixtures() throws -> (URL, URL, URL) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("Horaires.md")
        let second = root.appendingPathComponent("Acceso.md")
        try Data("# 🌿\n\n\(chosen)\n\nPrivate detail\n\n\(adjacent)".utf8).write(to: first)
        try Data("# Visitas\n\n\(translation)\n\nUnrelated paragraph".utf8).write(to: second)
        return (root, first, second)
    }

    private func excerpt(_ url: URL, _ text: String) throws -> RelatedPassage {
        let bytes = try Data(contentsOf: url)
        let range = (String(decoding: bytes, as: UTF8.self) as NSString).range(of: text)
        return .init(
            url: url, bytes: bytes, range: range, quote: text, heading: nil, metadata: "",
            reason: .possible, score: 1)
    }

    func testHistoricalEvidenceIsQualifiedBeforeTheAnswerAndRetainedInFollowUps() throws {
        let (_, first, second) = try fixtures()
        let question = "Which entrance is in use today?"
        let fact = "Visitors use the west entrance."
        try Data(question.utf8).write(to: first)
        try Data("---\nstatus: archived\n---\n\n\(fact)".utf8).write(to: second)
        let parts = try [excerpt(first, question), excerpt(second, fact)].map(AssistantPassage.init)
        let project = try XCTUnwrap(AssistantProject(passages: parts, includeSourceStatus: true))
        var conversation = AssistantConversation(markdown: nil, diff: nil, selection: nil)
        conversation.setContext(project.source, for: .project)
        let request = AssistantTurn(
            question: question, provider: .onDevice, scope: .project, project: project, replying: nil,
            analyzing: false, focused: nil, exploring: true, requireCheckedEvidence: false)
        let context = try XCTUnwrap(AssistantEvidenceContext(turn: request, conversation: conversation))
        let response = try context.render(
            .init(points: [
                .init(detail: "Entrance", sources: [1], answer: "Use the west entrance.")
            ]))
        let turn = try XCTUnwrap(
            conversation.append(
                question: question, answer: response.text, scope: .project, provider: .onDevice,
                project: project, exploring: true, coverage: response.coverage))
        let view = AssistantTranscript(frame: NSRect(x: 0, y: 0, width: 380, height: 260))
        view.show([turn], provider: "Test", pending: nil, project: project)
        let notice = passageString("historicalOnly")
        let rendered = view.textView.string as NSString
        XCTAssertLessThan(rendered.range(of: notice).location, rendered.range(of: "Use the west").location)
        XCTAssertFalse(turn.answer.contains(notice))
        XCTAssertEqual(turn.evidence.map(\.quote), [fact])
        let history = AssistantConversation.localHistory([turn]).recent(1)
        XCTAssertTrue(history.contains("(historical source)"))
        XCTAssertFalse(history.contains(notice))
    }

    #if !APP_STORE
        func testArchivedCitationNumbersFollowTheAnswerOrderAndExcludeUncitedArchives() throws {
            let (_, first, second) = try fixtures()
            try Data("---\nstatus: retired\n---\n\n\(translation)".utf8).write(to: second)
            let parts = try [excerpt(second, translation), excerpt(first, chosen)].map(AssistantPassage.init)
            let project = try XCTUnwrap(AssistantProject(passages: parts, includeSourceStatus: true))
            var conversation = AssistantConversation(markdown: nil, diff: nil, selection: nil)
            conversation.setContext(project.source, for: .project)
            let view = AssistantTranscript(frame: NSRect(x: 0, y: 0, width: 380, height: 260))
            for mixed in [true, false] {
                let turn = try XCTUnwrap(
                    conversation.append(
                        question: "When does it close?",
                        answer: "It closes in the evening. [[cite:@2]]"
                            + (mixed ? "\nThis was also true before. [[cite:@1]]" : ""),
                        scope: .project, provider: .external(.codex), project: project, exploring: true))
                view.show([turn], provider: "Test", pending: nil, project: project)
                let warning = String(format: passageString("historicalCitations"), " [2]")
                XCTAssertEqual(view.textView.string.contains(warning), mixed)
                XCTAssertFalse(view.textView.string.contains(passageString("historicalOnly")))
            }
        }

        func testCoverageCountsDistinctPassagesAndDoesNotCiteTheQuestion() throws {
            let (_, first, second) = try fixtures()
            let parts = try [excerpt(first, adjacent), excerpt(second, translation), excerpt(first, chosen)]
                .map(AssistantPassage.init)
            let project = try XCTUnwrap(AssistantProject(passages: parts))
            var conversation = AssistantConversation(markdown: nil, diff: nil, selection: nil)
            conversation.setContext(project.source, for: .project)
            let partial = try XCTUnwrap(
                conversation.append(
                    question: adjacent,
                    answer: "The greenhouse closes. [[cite:@2]]\nIt closes in the evening. [[cite:@2]]",
                    scope: .project, provider: .external(.codex), project: project, exploring: true))
            XCTAssertEqual(partial.passageCoverage, .init(cited: 1, available: 2))
            let view = AssistantTranscript(frame: NSRect(x: 0, y: 0, width: 380, height: 260))
            view.show([partial], provider: "Test", pending: nil, project: project)
            let label = String.localizedStringWithFormat(passageString("citationCoverage"), 1, 2)
            XCTAssertTrue(view.textView.string.contains(label))
            XCTAssertFalse(partial.answer.contains(label))
            let full = try XCTUnwrap(
                conversation.append(
                    question: adjacent, answer: "The closing times differ. [[cite:@2]] [[cite:@3]]",
                    scope: .project, provider: .external(.codex), project: project, exploring: true))
            XCTAssertNil(full.passageCoverage)
        }

    #endif
    func testCheckedExcerptsMapBackToOneEditPerFileWithoutSendingTheGap() throws {
        let (_, first, second) = try fixtures()
        let parts = try [excerpt(first, adjacent), excerpt(second, translation), excerpt(first, chosen)]
            .map { AssistantPassage(url: $0.url, bytes: $0.bytes, range: $0.range) }
        let project = try XCTUnwrap(AssistantProject(passages: parts))
        XCTAssertFalse(project.source.contains("Private detail"))
        XCTAssertFalse(project.source.contains("Unrelated paragraph"))
        XCTAssertNil(AssistantProject(passages: parts + [parts[0]]))
        let reply = try XCTUnwrap(AssistantReply(question: "Quelle heure ?", anchor: adjacent, canEdit: true))
        let output = """
            {"summary":"Heures","changes":[
              {"file":1,"before":"17 h 05","after":"17 h 45","reason":"Dernière entrée"},
              {"file":2,"before":"18:40","after":"18:00","reason":"Cierre"},
              {"file":3,"before":"17 h 20","after":"18 h 00","reason":"Fermeture"}]}
            """
        let answer = try reply.review(output, answer: "18:00", source: project.source, project: project)
        let model = AssistantOverview()
        model.canEdit = true
        model.reviewProposals(answer.turn, source: project.source, project: project, partial: answer.partial)
        let evidence = try XCTUnwrap(answer.turn.evidence.first)
        let group = model.proposals(for: evidence)
        XCTAssertEqual(group.count, 2)
        let edit = try XCTUnwrap(
            AssistantFileEdit(
                passage: evidence, replacement: "17 h 45", proposals: group,
                source: project.source, project: project))
        XCTAssertEqual(edit.replacement, "18 h 00.\n\nPrivate detail\n\nLa dernière entrée a lieu à 17 h 45")
        XCTAssertFalse(ReaderPassageSheet.wording(for: edit).string.contains("Private detail"))
        XCTAssertNil(
            AssistantFileEdit(
                passage: evidence, replacement: "17 h 45", proposals: model.findings.items,
                source: project.source, project: project))
        let old = try XCTUnwrap(AssistantProject(passages: Array(parts.prefix(2)), pinnedRevision: "Previous"))
        XCTAssertFalse(old.editable)
        XCTAssertNil(
            AssistantFileEdit(
                passage: evidence, replacement: "17 h 45", proposals: group,
                source: old.source, project: old))
        try Data("Changed".utf8).write(to: first)
        XCTAssertNil(project.resolve(evidence))
        XCTAssertFalse(project.current)
    }

    #if !APP_STORE
        private func session() throws -> (ReaderWindow, ExploreChat, RelatedPassage) {
            try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires an AppKit desktop.")
            _ = NSApplication.shared
            let (root, first, second) = try fixtures()
            let owner = try ReaderWindow(root: root, document: first)
            owner.showWindow(nil)
            let content = try XCTUnwrap(owner.window?.contentView)
            content.layoutSubtreeIfNeeded()
            let reader = owner.reader.textView
            reader.setSelectedRange((reader.string as NSString).range(of: chosen))
            let anchor = try XCTUnwrap(owner.captureExploreAnchor())
            let passage = try excerpt(second, translation)
            var services = ReviewAssistant.Services()
            let suite = UUID().uuidString
            services.defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
            services.discover = { [.init(provider: .codex, executable: URL(fileURLWithPath: "/stub/codex"))] }
            services.defaults.set(AssistantModel.external(.codex).preference, forKey: AssistantModel.defaultKey)
            services.confirm = { _, _ in .alertFirstButtonReturn }
            services.answer = { _, _ in
                XCTFail("Unexpected request")
                return ""
            }
            let chat = try XCTUnwrap(ExploreChat(owner: owner, anchor: anchor, passages: [passage], services: services))
            content.addSubview(chat.view)
            chat.view.frame = NSRect(x: 0, y: 0, width: 340, height: 540)
            chat.focus()
            return (owner, chat, passage)
        }

        private func send(_ question: String, to assistant: ReviewAssistant) async throws {
            let panel = assistant.panel
            for _ in 0..<300 where !panel.ready { try await Task.sleep(for: .milliseconds(10)) }
            panel.question.string = question
            assistant.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
            XCTAssertTrue(panel.submit.isEnabled)
            XCTAssertTrue(
                NSApp.sendAction(try XCTUnwrap(panel.submit.action), to: panel.submit.target, from: panel.submit))
            for _ in 0..<1200 where !panel.ready { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertTrue(panel.ready)
        }

        func testReparentingAndCitationsKeepConversationButNeverExpandScope() async throws {
            let (owner, chat, passage) = try session()
            defer {
                chat.close()
                owner.close()
            }
            var prompts = [String]()
            let answer = "Revoir les horaires. [[cite:\(translation)]]"
            chat.assistant.services.answer = { prompt, _ in
                prompts.append(prompt)
                return answer
            }
            XCTAssertFalse(chat.hasConversation)
            try await send("Comparer les horaires", to: chat.assistant)
            XCTAssertTrue(chat.hasConversation)
            let prompt = try XCTUnwrap(prompts.first)
            XCTAssertTrue(prompt.contains(chosen))
            XCTAssertTrue(prompt.contains(translation))
            XCTAssertFalse(prompt.contains(adjacent))
            XCTAssertFalse(prompt.contains("Unrelated paragraph"))
            var inspected: NSRange?
            chat.onSource = { url, range in
                XCTAssertEqual(url, passage.url)
                inspected = range
            }
            let panel = chat.assistant.panel
            panel.transcript.onCitation?(0, 1)
            XCTAssertEqual(inspected, passage.range)
            panel.question.string = "Et ensuite ?"
            chat.pause()
            chat.view.removeFromSuperview()
            owner.window?.contentView?.addSubview(chat.view)
            chat.resume()
            XCTAssertTrue(chat.update(passages: [passage]))
            XCTAssertFalse(chat.update(passages: []))
            XCTAssertEqual(panel.question.string, "Et ensuite ?")
            try await send(panel.question.string, to: chat.assistant)
            XCTAssertEqual(prompts.count, 2)
            XCTAssertTrue(prompts.last?.contains("Revoir les horaires") == true)
            XCTAssertTrue(chat.update(passages: []))
            XCTAssertFalse(chat.hasConversation)
            XCTAssertFalse(chat.assistant.sharedContent.contains(translation))
            XCTAssertFalse(chat.assistant.sharedContent.contains("Et ensuite ?"))
            XCTAssertTrue(chat.update(passages: [], question: "What is the closing time?"))
            XCTAssertEqual(panel.replyTitle.stringValue, "What is the closing time?")
            XCTAssertFalse(panel.replyBanner.isHidden)
            XCTAssertNil(owner.activeAssistant)
        }

    #endif
    func testProposalReviewFlagsChangesInNumberSeparatorsWithoutInferringUnits() {
        func changesSeparator(_ before: String, _ after: String) -> Bool {
            AssistantProposalReview.Hunk(id: 1, heading: "", reason: "", before: before, after: after)
                .changesSeparator
        }
        XCTAssertTrue(changesSeparator("Train à 8 h 05", "Train à 13:15"))
        XCTAssertTrue(changesSeparator("Plafond 4,25 €", "Plafond 5.25 €"))
        XCTAssertTrue(changesSeparator("١٢٫٥", "١٢.٦"))
        XCTAssertFalse(changesSeparator("12:45", "8:05"))
        XCTAssertFalse(changesSeparator("40", "40 ms"))
        XCTAssertFalse(changesSeparator("Between 1 and 2", "Between 3 and 4"))
        XCTAssertFalse(changesSeparator("40\n10", "41:11"))
        XCTAssertFalse(changesSeparator("11", "11/12"))
    }

    #if !APP_STORE
        func testAnswerReviewApplyUndoAndInvalidateSavedSources() async throws {
            let (owner, chat, passage) = try session()
            let first = try XCTUnwrap(owner.documentURL)
            let originals = try Dictionary(
                uniqueKeysWithValues: [first, passage.url].map {
                    ($0, try String(contentsOf: $0, encoding: .utf8))
                })
            let revised = originals.mapValues {
                $0.replacingOccurrences(of: "17 h 20", with: "19 h 00").replacingOccurrences(of: "18:40", with: "19:00")
            }
            let sessions = WritingSessions()
            var tabs = [ReaderWindow]()
            defer {
                chat.close()
                owner.onOpenSourceTab = nil
                for tab in tabs { tab.close() }
                owner.close()
            }
            owner.onOpenSourceTab = { url in
                guard let tab = try? ReaderWindow(url: url), let window = tab.window else { return nil }
                tab.writingSessions = sessions
                tab.onEditMarkdown = { _, _, _ in }
                window.setContentSize(NSSize(width: 1160, height: 700))
                window.makeKeyAndOrderFront(nil)
                window.contentView?.layoutSubtreeIfNeeded()
                tabs.append(tab)
                return tab
            }
            let assistant = chat.assistant
            for _ in 0..<300 where !assistant.panel.ready { try await Task.sleep(for: .milliseconds(10)) }
            let question = replyString("changeQuestion")
            let button = assistant.panel.suggestEdits
            func propose(_ decision: String) async throws -> AssistantProposalReview {
                XCTAssertFalse(button.isHidden)
                assistant.panel.question.string = decision
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(button.action), to: button.target, from: button))
                XCTAssertEqual(assistant.panel.question.string, decision)
                XCTAssertEqual(assistant.panel.replyTitle.stringValue, question)
                XCTAssertTrue(button.isHidden)
                assistant.services.answer = { prompt, _ in
                    XCTAssertTrue(prompt.contains(question))
                    XCTAssertTrue(prompt.contains(decision))
                    XCTAssertFalse(prompt.contains("Unrelated paragraph"))
                    XCTAssertFalse(prompt.contains("Private detail"))
                    XCTAssertFalse(prompt.contains(self.adjacent))
                    return """
                        {"summary":"Closing times","changes":[
                          {"file":1,"before":"17 h 20","after":"19 h 00","reason":"Fermeture"},
                          {"file":2,"before":"18:40","after":"19:00","reason":"Cierre"}]}
                        """
                }
                try await send(decision, to: assistant)
                XCTAssertEqual(assistant.analysis.findings.items.count, 2, assistant.panel.transcript.textView.string)
                assistant.reviewProposals(at: 0)
                let review = try XCTUnwrap(assistant.proposalReview)
                XCTAssertEqual(Set(review.files.map(\.id)), Set(originals.keys))
                XCTAssertEqual(review.selected.count, 2)
                XCTAssertTrue(tabs.isEmpty)
                return review
            }
            let review = try await propose("Use 19:00")
            for file in review.files {
                let text = try XCTUnwrap(originals[file.id])
                XCTAssertEqual(try Data(contentsOf: file.id), Data(text.utf8))
                let hunk = try XCTUnwrap(file.hunks.first)
                let proposed = text.replacingOccurrences(of: hunk.before, with: hunk.after)
                XCTAssertFalse(hunk.changesSeparator)
                guard proposed == revised[file.id] else {
                    review.close()
                    return XCTFail("Rejected incorrect edit in \(file.title): \(hunk.before) → \(hunk.after)")
                }
            }
            review.close(.OK)
            for _ in 0..<400 where tabs.count != 2 || tabs.contains(where: { $0.writer?.hasChanges != true }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(Set(tabs.compactMap(\.documentURL)), Set(originals.keys))
            var stale = false
            chat.onApplied = { stale = true }
            sessions.onSave = { [weak chat] url in chat?.savedProjectFile(url) }
            for tab in tabs {
                let writer = try XCTUnwrap(tab.writer)
                let url = try XCTUnwrap(tab.documentURL)
                XCTAssertEqual(writer.editor.string, revised[url])
                XCTAssertEqual(try Data(contentsOf: url), Data(try XCTUnwrap(originals[url]).utf8))
                let undo = try XCTUnwrap(writer.editor.undoManager)
                undo.undo()
                XCTAssertFalse(writer.hasChanges)
                XCTAssertEqual(writer.editor.string, originals[url])
                undo.redo()
                XCTAssertTrue(writer.hasChanges)
                XCTAssertEqual(writer.editor.string, revised[url])
            }
            XCTAssertTrue(assistant.explorationIsCurrent)
            for tab in tabs {
                let writer = try XCTUnwrap(tab.writer)
                var saved: Bool?
                writer.save(asCopy: false) { saved = $0 }
                for _ in 0..<200 where saved == nil { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertEqual(saved, true)
            }
            XCTAssertTrue(stale)
            XCTAssertTrue(assistant.analysis.stale)
            XCTAssertFalse(assistant.explorationIsCurrent)
            XCTAssertFalse(chat.update(passages: [passage]))
            for (url, expected) in revised {
                XCTAssertEqual(try Data(contentsOf: url), Data(expected.utf8))
            }
            chat.pause()
            chat.view.removeFromSuperview()
            owner.refreshIfChanged()
            let text = owner.reader.textView
            let newSelection = chosen.replacingOccurrences(of: "17 h 20", with: "19 h 00")
            let updated = translation.replacingOccurrences(of: "18:40", with: "19:00")
            let range = (text.string as NSString).range(of: newSelection)
            guard range.location != NSNotFound else { return XCTFail("Reopen did not load new selection") }
            text.setSelectedRange(range)
            let anchor = try XCTUnwrap(owner.captureExploreAnchor())
            let fresh = try XCTUnwrap(
                ExploreChat(
                    owner: owner, anchor: anchor,
                    passages: [try excerpt(passage.url, updated)], services: assistant.services))
            defer { fresh.close() }
            owner.window?.contentView?.addSubview(fresh.view)
            fresh.view.frame = NSRect(x: 0, y: 0, width: 400, height: 600)
            fresh.focus()
            fresh.assistant.services.answer = { prompt, _ in
                XCTAssertTrue(prompt.contains(newSelection))
                XCTAssertTrue(prompt.contains(updated))
                return "19 h 00 [[cite:\(newSelection)]] and 19:00 [[cite:\(updated)]]"
            }
            try await send("What closing time does each notice now give? Cite both lines.", to: fresh.assistant)
            let panel = fresh.assistant.panel
            let output = panel.transcript.textView.string
            XCTAssertTrue(output.contains("19:00") || output.contains("19 h 00"))
            XCTAssertFalse(output.contains("17 h 20") || output.contains("18:40"))
            var sources = Set<URL>()
            fresh.onSource = { url, _ in sources.insert(url) }
            for number in 1...6 { panel.transcript.onCitation?(0, number) }
            XCTAssertEqual(sources, Set(originals.keys))
        }

    #endif
    func testPriorCitationNumbersDoNotMasqueradeAsNewEvidence() {
        let reply = AppleAssistant.Parts(parts: [
            .init(quotes: [translation], text: "Véase [Acceso](Acceso.md). [2]"),
            .init(quotes: [], text: "Valores = [20]"),
        ])
        XCTAssertEqual(reply.markdown, "Véase [Acceso](Acceso.md). [[cite:\(translation)]]\n\nValores = [20]")
    }

}
