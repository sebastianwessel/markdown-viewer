import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class KnowledgeFixTests: XCTestCase {
    private let instruction = "Set the upload timeout to 1."
    private let definition = "The upload timeout is measured in minutes."
    private let link = "[Limits](limits.md)"

    private func folder(_ text: String? = nil, evidence: String? = nil) throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        try Data((text ?? link + "\n\n" + instruction).utf8).write(to: root.appendingPathComponent("pilot.md"))
        try Data((evidence ?? definition).utf8).write(to: root.appendingPathComponent("limits.md"))
        return root
    }

    func testAnEmptySuccessorKeepsTheRuleActiveAndComplexScopeRequiresReview() throws {
        for marker in ["", "null", "\"\""] {
            let folder = try folder(evidence: "---\nsuperseded_by: \(marker)\n---\n" + definition)
            XCTAssertEqual(try KnowledgeIndex.scan(root: folder).fixes.count, 1)
        }
        for metadata in ["region: [north, south]", "superseded_by: next.md", "region: north\nRegion: east"] {
            let header = "---\n\(metadata)\n---\n"
            let root = try folder(header + link + "\n\n" + instruction, evidence: header + definition)
            XCTAssertTrue(try KnowledgeIndex.scan(root: root).fixes.isEmpty, metadata)
        }
    }

    func testAnAmbiguousSecondDefinitionPreventsChoosingAUnit() throws {
        let header = "---\nregion: north\n---\n"
        let root = try folder(
            header + link + " [Other](other.md)\n\n" + instruction,
            evidence: header + definition)
        let other = root.appendingPathComponent("other.md")
        let conflicting = "\n---\nThe upload timeout is measured in seconds."
        try Data(("---\nregion: [north, south]" + conflicting).utf8).write(to: other)
        XCTAssertTrue(try KnowledgeIndex.scan(root: root).fixes.isEmpty)
        try Data(("---\nregion: south" + conflicting).utf8).write(to: other)
        XCTAssertEqual(try KnowledgeIndex.scan(root: root).fixes.count, 1)
    }

    func testOnlyMatchingPolicyScopesCanSupplyAMissingUnit() throws {
        for key in ["region", "period", "jurisdiction"] {
            let rule = "---\n\(key): A\n---\n" + link + "\n\n" + instruction
            let root = try folder(rule, evidence: "---\n\(key): B\n---\n" + definition)
            let result = try KnowledgeIndex.scan(root: root)
            XCTAssertTrue(result.fixes.isEmpty)
            XCTAssertTrue(result.issues.contains { $0.source.quote == instruction })
            let same = "---\n\(key.uppercased()): a\n---\n" + definition
            try Data(same.utf8).write(to: root.appendingPathComponent("limits.md"))
            let refreshed = try KnowledgeIndex.scan(root: root, previous: result)
            XCTAssertEqual(refreshed.fixes.map(\.evidence.quote), [definition])
        }
    }

    func testAtlasUsesTheLinkedDefinitionAndOnlyThatInstruction() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
        let fixes = try KnowledgeIndex.scan(root: root).fixes.filter { $0.source.url.lastPathComponent == "clarity.md" }
        XCTAssertEqual(fixes.count, 1)
        let fix = try XCTUnwrap(fixes.first)
        XCTAssertEqual(fix.source.quote, "Set the request timeout to 30.")
        XCTAssertEqual(fix.replacement, "Set the request timeout to 30 seconds.")
        XCTAssertEqual(fix.evidence.url.lastPathComponent, "settings.md")
        XCTAssertEqual(fix.evidence.quote, "The request timeout is measured in seconds.")
        for passage in [fix.source, fix.evidence] {
            let text = try String(contentsOf: passage.url, encoding: .utf8)
            XCTAssertEqual((text as NSString).substring(with: passage.range), passage.quote)
        }
    }

    func testSeparateScopeAndAmbiguousOrConflictingEvidenceCannotAuthorizeAnEdit() throws {
        for context in [
            "The download timeout is measured in minutes.", "## Previous\n" + definition,
            "## Staging\n" + definition, "## Version 5\n" + definition, "## Guests\n" + definition,
            "---\naudience: tutors\n---\n" + definition, "---\nstatus: draft\n---\n" + definition,
            definition + "\n" + definition, definition + "\nThe upload timeout is measured in seconds.",
            definition + "\nThe upload timeout is 10 seconds.", "The upload timeout is measured in seconds or minutes.",
            "The upload timeout is measured in minutes for production.",
            "The upload timeout is not measured in minutes.",
            "## Example\n" + definition, "```text\n" + definition + "\n```", "    " + definition,
        ] {
            let root = try folder(evidence: context)
            XCTAssertTrue(try KnowledgeIndex.scan(root: root).fixes.isEmpty, context)
        }
        for source in [
            instruction, link + "\n" + instruction + "\n" + instruction, link + "\n```\n" + instruction + "\n```",
            link + "\nThe upload timeout is measured in minutes.\n" + instruction,
            "[Limits](limits.md#wrong)\n\n" + instruction,
            link + "\r\n\n" + instruction, link + "\nDo not set the upload timeout to 1.",
            link + "\nSet the upload timeout to 1–3.",
        ] {
            XCTAssertTrue(try KnowledgeIndex.scan(root: folder(source)).fixes.isEmpty, source)
        }
        let root = try folder(link + "\n[Contract](contract.md)\n\n" + instruction)
        try Data("The upload timeout is measured in hours.".utf8).write(to: root.appendingPathComponent("contract.md"))
        XCTAssertTrue(try KnowledgeIndex.scan(root: root).fixes.isEmpty)
    }

    func testGermanInstructionUsesMatchingAnchorAndPreservesSourceLanguage() throws {
        let root = try folder(
            "[Werte](limits.md#versand)\n\nSetze das Timeout auf 30.",
            evidence: "## Versand\n\nDas Timeout ist in Sekunden angegeben.")
        let fix = try XCTUnwrap(KnowledgeIndex.scan(root: root).fixes.first)
        XCTAssertEqual(fix.replacement, "Setze das Timeout auf 30 Sekunden.")
        XCTAssertEqual(fix.evidence.quote, "Das Timeout ist in Sekunden angegeben.")
    }

    func testMatchesOnlyVerifiedCurrentCitationAndKeepsEvidenceOutOfTheModel() throws {
        let root = try folder()
        let fix = try XCTUnwrap(KnowledgeIndex.scan(root: root).fixes.first)
        let change = GitChange(root: root, path: "pilot.md", oldPath: nil, status: .modified)
        let diff = "@@ -3 +3 @@\n-" + instruction + "\n+" + instruction
        let patch = GitSnapshot(
            change: change, changes: [change], baseCommit: "old", currentCommit: nil,
            old: fix.source.bytes, new: fix.source.bytes, diff: diff)
        func question(_ quote: String, _ body: String = "Welche Einheit gilt hier?") throws -> AssistantFindings.Item {
            let parsed = AssistantEvidence.parse(
                "[question] " + body + " [[cite:" + quote + "]]", in: diff)
            let turn = AssistantConversation.Turn(question: "Review", answer: parsed.answer, evidence: parsed.evidence)
            return try XCTUnwrap(AssistantFindings.analysis(turn, source: diff).items.first)
        }
        let current = try question("+" + instruction)
        XCTAssertTrue(fix.answers(current, patch: patch))
        XCTAssertFalse(fix.answers(try question("-" + instruction), patch: patch))
        XCTAssertFalse(fix.answers(try question("+" + instruction, "Why was this changed?"), patch: patch))
        XCTAssertNil(current.replacement)
        XCTAssertFalse(current.text.contains(definition))
    }

    func testMountedSheetApprovalProducesOneUndoableDraftAndRecheckResolvesIt() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
        _ = NSApplication.shared
        let previous = "📌 " + link + "\r\n\r\nCheck the account. " + instruction + " Apply the changes.\r\n"
        let revised = previous.replacingOccurrences(of: instruction, with: "Set the upload timeout to 1 minute.")
        let root = try folder(previous)
        let fix = try XCTUnwrap(KnowledgeIndex.scan(root: root).fixes.first)
        let writing = WritingSessions()
        let reader = try ReaderWindow(root: root, document: fix.source.url)
        reader.writingSessions = writing
        var opened: ReaderWindow?
        defer {
            reader.onOpenSourceTab = nil
            opened?.close()
            reader.close()
        }
        reader.showWindow(nil)
        reader.onOpenSourceTab = { url in
            guard let tab = try? ReaderWindow(root: root, document: url) else { return nil }
            tab.writingSessions = writing
            tab.onEditMarkdown = { _, _, _ in }
            tab.showWindow(nil)
            opened = tab
            return tab
        }
        let host = try XCTUnwrap(reader.window)
        var approvals = 0
        for response in [NSApplication.ModalResponse.cancel, .OK] {
            reader.inspectKnowledgeFix(fix, passage: nil, onDraftOpened: { approvals += 1 }, stillActive: { true })
            for _ in 0..<250 where host.attachedSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
            let sheet = try XCTUnwrap(host.attachedSheet)
            XCTAssertEqual(sheet.title, proposalReviewString("title"))
            host.endSheet(sheet, returnCode: response)
            for _ in 0..<100 where host.attachedSheet != nil { try await Task.sleep(for: .milliseconds(10)) }
            if response == .cancel {
                XCTAssertNil(opened)
                XCTAssertEqual(approvals, 0)
            }
        }
        for _ in 0..<250 where opened?.writer == nil { try await Task.sleep(for: .milliseconds(10)) }
        let writer = try XCTUnwrap(opened?.writer)
        XCTAssertEqual(approvals, 1)
        let notes = try ReviewStore(document: fix.source.url).load()
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes.first?.acceptedSuggestion, fix.change.acceptance(fix.replacement))
        XCTAssertEqual(notes.first?.topic, fix.change.suggestedTopic)
        XCTAssertFalse(fix.available(in: writing))
        XCTAssertEqual(writer.guidance?.status, .unsaved)
        let draftWindow = try XCTUnwrap(writer.host)
        try await captureExploreWindow(draftWindow, named: "accepted-edit")
        let accessory = try XCTUnwrap(draftWindow.titlebarAccessoryViewControllers.last)
        let tab = try XCTUnwrap(opened)
        tab.showWorkspace(.comments)
        XCTAssertFalse(draftWindow.titlebarAccessoryViewControllers.contains(accessory))
        XCTAssertFalse(writer.canRevertToSaved)
        tab.showWorkspace(.work)
        XCTAssertTrue(draftWindow.titlebarAccessoryViewControllers.contains(accessory))
        XCTAssertTrue(writer.canRevertToSaved)
        XCTAssertEqual(
            (writer.editor.string as NSString).substring(with: writer.editor.selectedRange()), fix.replacement)
        XCTAssertEqual(writer.editor.string, MarkdownDraft.normalized(revised))
        XCTAssertEqual(try Data(contentsOf: fix.source.url), Data(previous.utf8))
        let undo = try XCTUnwrap(writer.editor.undoManager)
        undo.undo()
        XCTAssertFalse(writer.hasChanges)
        XCTAssertEqual(writer.editor.string, MarkdownDraft.normalized(previous))
        XCTAssertEqual(writer.guidance?.status, .reverted)
        undo.redo()
        XCTAssertEqual(writer.guidance?.status, .unsaved)
        var saved: Bool?
        writer.save(asCopy: false) { saved = $0 }
        for _ in 0..<200 where saved == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(saved, true)
        for _ in 0..<200 where writer.guidance?.status != .verified { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(writer.guidance?.status, .verified)
        XCTAssertEqual(try Data(contentsOf: fix.source.url), Data(revised.utf8))
        XCTAssertEqual(try Data(contentsOf: fix.evidence.url), Data(definition.utf8))
        XCTAssertTrue(try KnowledgeIndex.scan(root: root).fixes.isEmpty)
        try Data("The upload timeout is measured in hours.".utf8).write(to: fix.evidence.url)
        writer.guidance?.revalidateSavedFiles()
        XCTAssertEqual(writer.guidance?.status, .recheck)
    }

    func testDeclineRestoreCancelAndAdjustReuseThePrivateCommentWithoutSavingMarkdown() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
        _ = NSApplication.shared
        let original = "# East Quay pilot\n\n📌 " + link + "\n\n" + instruction
        let root = try folder(original)
        let fix = try XCTUnwrap(KnowledgeIndex.scan(root: root).fixes.first)
        let store = ReviewStore(document: fix.source.url)
        let reader = try ReaderWindow(root: root, document: fix.source.url)
        let sessions = WritingSessions()
        reader.writingSessions = sessions
        var target: ReaderWindow?
        defer {
            reader.onOpenSourceTab = nil
            target?.close()
            reader.close()
        }
        reader.showWindow(nil)
        let host = try XCTUnwrap(reader.window)
        reader.onOpenSourceTab = { url in
            guard let tab = try? ReaderWindow(root: root, document: url) else { return nil }
            tab.writingSessions = sessions
            tab.onEditMarkdown = { _, _, _ in }
            tab.showWindow(nil)
            target = tab
            return tab
        }
        let decision = SuggestionDecision(fix, destination: .local, owner: reader, current: { true })
        let action = decision.bind(current: { true })
        XCTAssertEqual(action.title, suggestionString("accept"))
        let review = SuggestionDecision(fix, destination: .reviewer, owner: reader, current: { true })
        XCTAssertEqual(review.bind(current: { true }).title, knowledgeFixString("comment"))
        XCTAssertEqual(decision.topic, "East Quay pilot")
        decision.toggleDeclined()
        action.perform()
        decision.customize(later: false)
        XCTAssertTrue(decision.declined)
        XCTAssertNil(host.attachedSheet)
        decision.toggleDeclined()
        decision.customize(later: false)
        let adjust = try XCTUnwrap(host.attachedSheet)
        XCTAssertEqual(adjust.title, suggestionString("adjust"))
        host.endSheet(adjust, returnCode: .cancel)
        for _ in 0..<150 where host.attachedSheet != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(target)
        XCTAssertTrue(try store.load().isEmpty)

        var saved: CommentItem?
        let topic = "Upload time limit"
        reader.inspectChange(fix.change, topic: topic, saveForLater: { saved = $0 }, stillActive: { true })
        for _ in 0..<250 where saved == nil { try await Task.sleep(for: .milliseconds(10)) }
        let deferred = try XCTUnwrap(saved)
        XCTAssertNil(deferred.note.acceptedSuggestion)
        XCTAssertEqual(deferred.topic, topic)
        XCTAssertNil(target)
        let wording = "Use a one-minute upload timeout."
        reader.inspectChange(fix.change, topic: topic, wording: wording, stillActive: { true })
        for _ in 0..<250 where target?.writer == nil { try await Task.sleep(for: .milliseconds(10)) }
        let writer = try XCTUnwrap(target?.writer)
        let notes = try store.load()
        XCTAssertEqual(notes.count, 1)
        let note = try XCTUnwrap(notes.first)
        XCTAssertEqual(note.id, deferred.note.id)
        XCTAssertEqual(note.comment, fix.replacement)
        let accepted = try XCTUnwrap(note.acceptedSuggestion)
        XCTAssertTrue(accepted.adjusted)
        XCTAssertEqual(accepted.before, instruction)
        XCTAssertEqual(accepted.after, wording)
        XCTAssertEqual(accepted.range, (original as NSString).range(of: instruction))
        XCTAssertEqual(accepted.digest, PassageAnchor.fingerprint(original))
        XCTAssertEqual(writer.guidance?.recordedTopic, topic)
        XCTAssertEqual(writer.editor.string, original.replacingOccurrences(of: instruction, with: wording))
        XCTAssertEqual(try Data(contentsOf: fix.source.url), Data(original.utf8))
        writer.editor.undoManager?.undo()
        XCTAssertEqual(writer.editor.string, original)
    }

    func testAdjustmentRejectsInvalidOrUnchangedTextAndKeepsTheVerifiedVersionDistinct() throws {
        let change = try XCTUnwrap(KnowledgeIndex.scan(root: folder()).fixes.first?.change)
        for invalid in [instruction, "", "  ", "\n", "A\0B", "A\r\nB"] {
            XCTAssertNil(change.acceptance(invalid))
        }
        XCTAssertEqual(change.acceptance(change.replacement)?.adjusted, false)
        XCTAssertEqual(change.acceptance("Use a one-minute upload timeout.")?.adjusted, true)
    }

    #if !APP_STORE
        func testAnalyzeChangesOffersOneLocalReviewWithoutSharingTheDefinition() async throws {
            try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
            _ = NSApplication.shared
            let root = try folder(link + "\n\n" + instruction + "\n\nCheck the queue.\n")
            _ = try GitInspection().run(["init", "--quiet", "--template="], in: root)
            let file = root.appendingPathComponent("pilot.md")
            let owner = try ReaderWindow(root: root, document: file)
            defer { owner.close() }
            let writing = WritingSessions()
            owner.writingSessions = writing
            let host = try XCTUnwrap(owner.window)
            host.setFrameAutosaveName("")
            owner.showWindow(nil)
            owner.toggleChanges(nil)
            for _ in 0..<500 where !owner.comparison.isReady { try await Task.sleep(for: .milliseconds(10)) }
            let snapshot = try XCTUnwrap(owner.comparison.summaryInput?.snapshot)
            let chat = try XCTUnwrap(
                ReviewAssistant(
                    document: file, markdown: nil, diff: snapshot.diff, selection: nil,
                    current: try String(contentsOf: file, encoding: .utf8)))
            defer { chat.close() }
            owner.onOpenSourceTab = { _ in
                XCTFail("No edit was requested")
                return nil
            }
            chat.knowledgeOwner = owner
            chat.services.defaults = UserDefaults(suiteName: UUID().uuidString)!
            chat.services.availability = { .available }
            chat.services.discover = { [] }
            var prompts = [String]()
            let cite = "[[cite:+" + instruction + "]]"
            chat.services.localAnswer = { text in
                prompts.append(text)
                return
                    "Review\n[risk] Timeout unit missing \(cite)\n[question] Which unit applies? \(cite)\n[fact] Clarify the destination [[cite:+Check the queue.]] => Check the delivery queue."
            }
            chat.present(in: host)
            XCTAssertTrue(chat.prepareChangeSummary())
            for _ in 0..<400 where chat.analysis.knowledgeFixes.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(prompts.count, 1)
            XCTAssertFalse(try XCTUnwrap(prompts.first).contains(definition))
            let original = chat.analysis
            let picker = chat.panel.source
            func choose(_ scope: AssistantConversation.Scope) throws {
                picker.selectItem(withTitle: assistantString(scope.rawValue))
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
            }
            try choose(.current)
            XCTAssertTrue(original.knowledgeFixes.isEmpty)
            XCTAssertTrue(original.comparisonActions.isEmpty)
            XCTAssertFalse(chat.analysis.isAnalysis)
            try choose(.diff)
            let model = chat.analysis
            XCTAssertFalse(model === original)
            await model.knowledgeTask?.value
            XCTAssertEqual(model.total, 2)
            XCTAssertEqual(model.comparisonActions[1]?.title, proposalReviewString("draft"))
            XCTAssertNil(model.comparisonActions[0])
            let fix = try XCTUnwrap(model.knowledgeFixes[0])
            XCTAssertEqual(fix.evidence.quote, definition)
            XCTAssertTrue(model.copyForTab().knowledgeFixes.isEmpty)
            model.perform(.reply, at: 0, revision: model.revision)
            XCTAssertTrue(chat.panel.replyBanner.isHidden)
            model.inspectKnowledgeFix(at: 0, revision: model.revision)
            for _ in 0..<250 where host.attachedSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
            let sheet = try XCTUnwrap(host.attachedSheet)
            XCTAssertEqual(sheet.title, proposalReviewString("title"))
            try Data("The upload timeout is measured in hours.".utf8).write(to: fix.evidence.url)
            owner.onOpenSourceTab = { _ in
                XCTFail("Opened an editor after the linked definition changed")
                return nil
            }
            host.endSheet(sheet, returnCode: .OK)
            for _ in 0..<250 where host.attachedSheet == nil || host.attachedSheet === sheet {
                try await Task.sleep(for: .milliseconds(10))
            }
            let stale = try XCTUnwrap(host.attachedSheet)
            XCTAssertFalse(stale === sheet)
            host.endSheet(stale)
            XCTAssertNil(writing.existing(for: file))
            XCTAssertEqual(try Data(contentsOf: file), fix.source.bytes)
            XCTAssertEqual(prompts.count, 1)
            XCTAssertTrue(model.status.isEmpty, "A rejected stale draft cannot settle a finding")
            for _ in 0..<250 where host.attachedSheet != nil { try await Task.sleep(for: .milliseconds(10)) }
            var target: ReaderWindow?
            defer {
                owner.onOpenSourceTab = nil
                target?.close()
            }
            owner.onOpenSourceTab = { url in
                guard let tab = try? ReaderWindow(root: root, document: url) else { return nil }
                tab.writingSessions = writing
                tab.onEditMarkdown = { _, _, _ in }
                tab.showWindow(nil)
                target = tab
                return tab
            }
            model.go(to: 1)
            try XCTUnwrap(model.comparisonActions[1]).perform()
            for _ in 0..<250 where target?.writer == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(try XCTUnwrap(target?.writer).editor.string.contains("Check the delivery queue."))
            XCTAssertEqual(model.status, [1: .draftOpened])
            XCTAssertEqual(
                model.selection, 0, "Continue with the remaining issue instead of leaving the draft selected")
            XCTAssertEqual(try Data(contentsOf: file), fix.source.bytes)
        }
    #endif
}
