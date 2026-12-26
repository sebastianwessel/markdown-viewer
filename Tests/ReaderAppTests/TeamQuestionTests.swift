import AppKit
import XCTest

@testable import ReaderApp

final class TeamQuestionTests: XCTestCase {
    private func folder(atlas: Bool = false) throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        if atlas {
            let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas", isDirectory: true)
            try FileManager.default.copyItem(at: source, to: root)
        } else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try Data("# Tours\n\nAllow visitors to enter the north gallery after 10 minutes.".utf8)
                .write(to: root.appendingPathComponent("Hôtel [A].md"))
            try Data("# Tours\n\nAllow visitors to enter the north gallery after 20 minutes.".utf8)
                .write(to: root.appendingPathComponent("Sign.md"))
        }
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func ask(_ root: URL) throws -> TeamQuestion {
        let scan = try KnowledgeIndex.scan(root: root)
        let issue = try XCTUnwrap(
            scan.issues.first {
                $0.kind == .changedCopy
                    && ($0.source.quote.contains("export timeout") || $0.source.quote.contains("gallery"))
            })
        var draft = try XCTUnwrap(TeamQuestion(issue: issue, root: root))
        XCTAssertNil(draft.proposal(author: "Em", text: "Which?", action: .reply, checked: false))
        draft.owner = "Duty lead"
        return try XCTUnwrap(draft.proposal(author: "Em", text: "Which delay applies?", action: .reply, checked: false))
    }

    func testPastedTableRowsSaveWithTheSameWordingPrivatelyAndInTheFolder() throws {
        let root = try folder()
        let draft = try ask(root)
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        let question = TeamQuestion.inputLine("Délai\t10 minutes\r\n\t日曜日\t20 minutes?")
        XCTAssertEqual(question, "Délai 10 minutes 日曜日 20 minutes?")
        XCTAssertTrue(TeamQuestion.validText(question))
        XCTAssertFalse(TeamQuestion.validText(TeamQuestion.inputLine("\t\r\n")))
        XCTAssertFalse(TeamQuestion.validName("Team · Lead"))
        let invalid = "Check\u{0}again"
        XCTAssertFalse(TeamQuestion.validText(invalid))
        XCTAssertNil(draft.proposal(author: "Em", text: invalid, action: .reply, checked: false))
        XCTAssertThrowsError(try draft.savePrivate(invalid, grant: grant, checkout: nil))
        try draft.savePrivate(question, grant: grant, checkout: nil)
        XCTAssertEqual(try CommentCollection.load(root: root, document: nil).first?.note.comment, question)
        let shared = try XCTUnwrap(draft.proposal(author: "Em", text: question, action: .reply, checked: false))
        try shared.save(grant: grant, checkout: nil)
        XCTAssertEqual(try KnowledgeIndex.scan(root: root).team.records.first?.question, question)
    }

    func testPortableQuestionReopensWhenEvidenceChangesAndKeepsTheHumanDecision() throws {
        let root = try folder()
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        let new = try ask(root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.file.path))
        XCTAssertTrue(
            new.markdown.contains("H%C3%B4tel%20%5BA%5D.md") || new.markdown.contains("Ho%CC%82tel%20%5BA%5D.md"))
        XCTAssertFalse(new.markdown.contains("north gallery"))
        XCTAssertFalse(new.markdown.contains(root.path))
        try new.save(grant: grant, checkout: nil)
        XCTAssertThrowsError(try new.save(grant: grant, checkout: nil))
        let scan = try KnowledgeIndex.scan(root: root)
        let existing = try XCTUnwrap(scan.team.records.first)
        XCTAssertEqual(scan.team.count, 1)
        XCTAssertFalse(scan.issues.contains { $0.source.url == new.file })
        XCTAssertNotNil(scan.team.status(for: try XCTUnwrap(scan.issues.first { $0.kind == .changedCopy })))
        XCTAssertNil(existing.proposal(author: "Léo", text: "OK", action: .resolve, checked: false))
        let resolved = try XCTUnwrap(
            existing.proposal(author: "Léo", text: "Use 20 minutes.", action: .resolve, checked: true))
        try resolved.save(grant: grant, checkout: nil)
        XCTAssertTrue(try XCTUnwrap(KnowledgeIndex.scan(root: root).team.records.first).resolved)
        let sign = root.appendingPathComponent("Sign.md")
        try Data("# Tours\n\nAllow visitors to enter the north gallery after 30 minutes.".utf8).write(to: sign)
        let reviewed = try XCTUnwrap(KnowledgeIndex.scan(root: root).team.records.first)
        XCTAssertTrue(reviewed.needsCheck)
        XCTAssertTrue(reviewed.status.contains(teamString("recheck")))
        XCTAssertTrue(reviewed.sources.contains { $0.passage?.quote.contains("30 minutes") == true })
        let reopen = try XCTUnwrap(
            reviewed.proposal(author: "Ana", text: "Please confirm.", action: .reopen, checked: false))
        try reopen.save(grant: grant, checkout: nil)
        let reopened = try XCTUnwrap(KnowledgeIndex.scan(root: root).team.records.first)
        XCTAssertFalse(reopened.resolved)
        XCTAssertEqual(reopened.messages.map(\.author), ["Léo", "Ana"])
        XCTAssertTrue(reopened.needsCheck)
        try FileManager.default.removeItem(at: sign)
        let missing = try XCTUnwrap(KnowledgeIndex.scan(root: root).team.records.first)
        XCTAssertFalse(missing.available)
        XCTAssertNil(missing.proposal(author: "Ana", text: "Approved", action: .resolve, checked: true))
        try missing.verify(grant: grant, checkout: nil, recordOnly: true)
    }

    func testReloadKeepsConcurrentRepliesAndRequiresANewDecision() throws {
        let root = try folder()
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        let new = try ask(root)
        try new.save(grant: grant, checkout: nil)
        let original = try XCTUnwrap(KnowledgeIndex.scan(root: root).team.records.first)
        let decision = try XCTUnwrap(
            original.proposal(author: "Em", text: "Use 20 minutes.", action: .resolve, checked: true))
        let reply = try XCTUnwrap(
            original.proposal(author: "Frida", text: "Check with reception.", action: .reply, checked: false))
        try reply.save(grant: grant, checkout: nil)
        XCTAssertThrowsError(try decision.save(grant: grant, checkout: nil))
        let scan = try KnowledgeIndex.scan(root: root)
        let team = scan.team
        for term in [" delay applies ", "duty lead", "Em", "frida", "reception", "Sign.md"] {
            XCTAssertEqual(team.matching(term).map(\.id), [original.id], term)
        }
        XCTAssertTrue(team.matching("north gallery").isEmpty)
        guard case .conflict = scan.teamUpdate(for: new, action: .reply),
            case .reload(let current) = scan.teamUpdate(for: original, action: .resolve)
        else { return XCTFail("Only a reply to the existing thread can be carried forward.") }
        XCTAssertTrue(scan.teamUpdate(for: current, action: .resolve).isCurrent)
        XCTAssertEqual(current.messages.map(\.author), ["Frida"])
        XCTAssertNil(current.proposal(author: "Em", text: "Use 20 minutes.", action: .resolve, checked: false))
        let updated = try XCTUnwrap(
            current.proposal(author: "Em", text: "Use 20 minutes.", action: .resolve, checked: true))
        try updated.save(grant: grant, checkout: nil)
        let resolved = try KnowledgeIndex.scan(root: root)
        guard case .conflict = resolved.teamUpdate(for: current, action: .reply) else {
            return XCTFail("A reply cannot implicitly reopen a resolved discussion.")
        }
        XCTAssertEqual(resolved.team.records.first?.messages.map(\.author), ["Frida", "Em"])
        let prior = try XCTUnwrap(resolved.team.records.first)
        let sign = root.appendingPathComponent("Sign.md")
        try Data("# Tours\n\nAllow visitors to enter the north gallery after 30 minutes.".utf8).write(to: sign)
        let changed = try KnowledgeIndex.scan(root: root)
        guard case .reload(let recheck) = changed.teamUpdate(for: prior, action: .reopen) else {
            return XCTFail("The source changed in place.")
        }
        XCTAssertTrue(recheck.needsCheck)
        let reopened = try XCTUnwrap(
            recheck.proposal(author: "Frida", text: "Confirm the new delay.", action: .reopen, checked: false))
        try reopened.save(grant: grant, checkout: nil)
        let reopenedTeam = try KnowledgeIndex.scan(root: root)
        guard case .conflict = reopenedTeam.teamUpdate(for: current, action: .reply) else {
            return XCTFail("The thread closed and reopened while drafting.")
        }
        let last = try XCTUnwrap(reopenedTeam.team.records.first)
        try FileManager.default.removeItem(at: sign)
        let missing = try KnowledgeIndex.scan(root: root)
        guard case .conflict = missing.teamUpdate(for: last, action: .reply) else {
            return XCTFail("An unavailable source must block Save.")
        }
    }

    func testRevertedSourceNeverConvertsAResolutionIntoAReopening() throws {
        let root = try folder()
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        let new = try ask(root)
        XCTAssertTrue(try KnowledgeIndex.scan(root: root).teamUpdate(for: new, action: .reply).isCurrent)
        try new.save(grant: grant, checkout: nil)
        let original = try XCTUnwrap(KnowledgeIndex.scan(root: root).team.records.first)
        let resolved = try XCTUnwrap(
            original.proposal(author: "Em", text: "Use 20 minutes.", action: .resolve, checked: true))
        try resolved.save(grant: grant, checkout: nil)
        let sign = root.appendingPathComponent("Sign.md")
        let bytes = try Data(contentsOf: sign)
        try Data("# Tours\n\nAllow visitors to enter the north gallery after 30 minutes.".utf8).write(to: sign)
        let pending = try XCTUnwrap(KnowledgeIndex.scan(root: root).team.records.first)
        XCTAssertEqual(pending.actions, [.reopen, .resolve])
        try bytes.write(to: sign)
        let restored = try KnowledgeIndex.scan(root: root)
        guard case .conflict = restored.teamUpdate(for: pending, action: .resolve),
            case .reload(let latest) = restored.teamUpdate(for: pending, action: .reopen)
        else { return XCTFail("Reload must preserve the intended action.") }
        XCTAssertEqual(latest.actions, [.reopen])
        XCTAssertNil(latest.proposal(author: "Em", text: "Confirmed.", action: .resolve, checked: true))
        var transfer = latest
        transfer.owner = "Reception"
        try Data(transfer.markdown.utf8).write(to: latest.file)
        guard case .conflict = try KnowledgeIndex.scan(root: root).teamUpdate(for: latest, action: .reopen) else {
            return XCTFail("A change of owner requires a fresh review.")
        }
    }

    func testResolvedPairNeverCoversANewThirdInstruction() throws {
        let root = try folder()
        let new = try ask(root)
        XCTAssertEqual(try ask(folder()).id, new.id)
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        try new.save(grant: grant, checkout: nil)
        let first = try KnowledgeIndex.scan(root: root)
        let issue = try XCTUnwrap(first.issues.first { $0.kind == .changedCopy })
        let question = try XCTUnwrap(first.team.existing(for: issue))
        let resolved = try XCTUnwrap(
            question.proposal(author: "Em", text: "Use 20 minutes.", action: .resolve, checked: true))
        try resolved.save(grant: grant, checkout: nil)
        try Data("# Tours\n\nAllow visitors to enter the north gallery after 30 minutes.".utf8)
            .write(to: root.appendingPathComponent("Zulu.md"))
        let next = try KnowledgeIndex.scan(root: root, previous: first)
        let expanded = try XCTUnwrap(next.issues.first { $0.id == issue.id })
        XCTAssertEqual(expanded.related.count, 2)
        XCTAssertNil(next.team.status(for: expanded))
        XCTAssertNotEqual(try XCTUnwrap(TeamQuestion(issue: expanded, root: root)).id, new.id)
        XCTAssertTrue(try XCTUnwrap(next.team.records.first).resolved)
    }

    func testStaleSourcesExternalRepliesAndLinkedDestinationsNeverGetOverwritten() throws {
        let root = try folder()
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        let new = try ask(root)
        let sign = root.appendingPathComponent("Sign.md")
        let bytes = try Data(contentsOf: sign)
        try FileManager.default.createSymbolicLink(at: new.file, withDestinationURL: sign)
        XCTAssertThrowsError(try new.save(grant: grant, checkout: nil))
        XCTAssertEqual(try Data(contentsOf: sign), bytes)
        try FileManager.default.removeItem(at: new.file)
        try Data("Different".utf8).write(to: sign)
        XCTAssertThrowsError(try new.save(grant: grant, checkout: nil))
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.file.path))
        try bytes.write(to: sign)
        let other = try folder()
        XCTAssertThrowsError(try new.save(grant: XCTUnwrap(ProjectFolderIdentity(other)), checkout: nil))
        try new.save(grant: grant, checkout: nil)
        let record = try XCTUnwrap(KnowledgeIndex.scan(root: root).team.records.first)
        let moved = "# Tours\n\nDo not enter.\n" + String(decoding: bytes, as: UTF8.self)
        try Data(moved.utf8).write(to: sign)
        let changed = try XCTUnwrap(KnowledgeIndex.scan(root: root).team.records.first)
        XCTAssertTrue(changed.needsCheck)
        XCTAssertFalse(changed.available)
        XCTAssertNil(changed.proposal(author: "Pat", text: "OK.", action: .resolve, checked: true))
        try bytes.write(to: sign)
        let draft = try XCTUnwrap(record.proposal(author: "Pat", text: "Yes.", action: .reply, checked: false))
        let external = Data((record.markdown + "An external edit\n").utf8)
        try external.write(to: new.file)
        XCTAssertThrowsError(try draft.save(grant: grant, checkout: nil))
        XCTAssertTrue(try KnowledgeIndex.scan(root: root).team.isEmpty)
        XCTAssertEqual(try Data(contentsOf: new.file), external)
        let malformed = record.markdown.replacingOccurrences(of: "(Sign.md)", with: "(../Sign.md)")
        try Data(malformed.utf8).write(to: new.file)
        XCTAssertTrue(try KnowledgeIndex.scan(root: root).team.isEmpty)
    }

    #if !APP_STORE
        func testAtlasTwoIndependentGitCopiesExchangeAQuestionReplyAndRecheckedResolution() throws {
            let first = try folder(atlas: true)
            let second = try folder(atlas: true)
            @discardableResult
            func git(_ root: URL, _ args: String..., input: Data? = nil) throws -> Data {
                try GitInspection().run(
                    ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid"] + args,
                    in: root, input: input)
            }
            for root in [first, second] {
                try git(root, "init", "-q", "-b", "main")
                try git(root, "add", ".")
                try git(root, "commit", "-qm", "Atlas")
            }
            // Transfer only locally staged patches. No remotes, credentials or network.
            func transfer(_ from: URL, _ to: URL) throws {
                try git(from, "add", ".")
                let patch = try git(from, "diff", "--cached", "--binary")
                try git(to, "apply", "--index", "-", input: patch)
                for root in [from, to] { try git(root, "commit", "-qm", "Review") }
            }
            let reviewer = try XCTUnwrap(ProjectFolderIdentity(first))
            let lead = try XCTUnwrap(ProjectFolderIdentity(second))
            let new = try ask(first)
            XCTAssertTrue(new.markdown.contains("product/clarity.md · L30"))
            XCTAssertTrue(new.markdown.contains("product/settings.md · L42"))
            XCTAssertTrue(new.sources.contains { $0.passage?.quote.contains("10 seconds") == true })
            XCTAssertTrue(new.sources.contains { $0.passage?.quote.contains("20 seconds") == true })
            let ignores = first.appendingPathComponent(".git/info/exclude")
            let previous = try? Data(contentsOf: ignores)
            try Data("Review-*.md\n".utf8).write(to: ignores)
            XCTAssertThrowsError(try new.save(grant: reviewer, checkout: first))
            XCTAssertFalse(FileManager.default.fileExists(atPath: new.file.path))
            try (previous ?? Data()).write(to: ignores)
            try new.save(grant: reviewer, checkout: first)
            XCTAssertTrue(try KnowledgeIndex.scan(root: second).team.isEmpty)
            XCTAssertTrue(try git(first, "diff", "--cached").isEmpty)
            try transfer(first, second)
            let received = try XCTUnwrap(KnowledgeIndex.scan(root: second).team.records.first)
            XCTAssertFalse(received.needsCheck)
            XCTAssertEqual(received.owner, "Duty lead")
            let reply = try XCTUnwrap(
                received.proposal(author: "Rae", text: "Use **20** seconds.", action: .reply, checked: false))
            try reply.save(grant: lead, checkout: second)
            try transfer(second, first)
            let current = try XCTUnwrap(KnowledgeIndex.scan(root: first).team.records.first)
            XCTAssertEqual(current.messages.first?.text, "Use **20** seconds.")
            XCTAssertFalse(current.resolved)
            let clarity = first.appendingPathComponent("product/clarity.md")
            let before = try String(contentsOf: clarity, encoding: .utf8)
            try Data(before.replacingOccurrences(of: "export timeout to 10", with: "export timeout to 20").utf8).write(
                to: clarity)
            let corrected = try XCTUnwrap(KnowledgeIndex.scan(root: first).team.records.first)
            XCTAssertTrue(corrected.needsCheck)
            let decision = try XCTUnwrap(
                corrected.proposal(
                    author: "Em", text: "Both now say 20 seconds.",
                    action: .resolve, checked: true))
            try decision.save(grant: reviewer, checkout: first)
            try transfer(first, second)
            let verified = try XCTUnwrap(KnowledgeIndex.scan(root: second).team.records.first)
            XCTAssertTrue(verified.resolved)
            XCTAssertFalse(verified.needsCheck)
            XCTAssertEqual(verified.messages.map(\.author), ["Rae", "Em"])
        }
    #endif

    func testDiscussionsStayOutOfAutomaticEvidenceAndRenameDraftsButRemainReadable() async throws {
        let root = try folder()
        let record = try ask(root)
        try record.save(grant: XCTUnwrap(ProjectFolderIdentity(root)), checkout: nil)
        let guide = root.appendingPathComponent("guide.md")
        let body = "[Question](\(record.id)) [Sign](Sign.md)\n\nWhich delay applies?"
        try Data(body.utf8).write(to: guide)
        let context = AssistantRelatedContext(document: guide, source: body, root: root, included: [guide])
        let links = await context.suggestions()
        XCTAssertEqual(links.map(\.lastPathComponent), ["Sign.md"])
        XCTAssertTrue(context.accepts([record.file]))
        let search = try AssistantProjectSearch.scan(context, focus: "Which delay applies?")
        XCTAssertFalse(search.matches.contains { $0.id == record.file })
        let sign = root.appendingPathComponent("Sign.md")
        let explore = try RelatedPassageIndex.scan(
            root: root, document: sign,
            source: String(contentsOf: sign, encoding: .utf8), focus: "Which delay applies?")
        XCTAssertFalse(explore.matches.contains { $0.url == record.file })
        let explicit = try RelatedPassageIndex.scan(
            root: root, document: record.file,
            source: record.markdown, focus: "Sign")
        XCTAssertTrue(explicit.matches.contains { $0.url == sign })
        let original = try WorkspaceFile(sign, in: root)
        let renamed = try XCTUnwrap(original.perform(renameTo: "New sign"))
        let repairs = try XCTUnwrap(LinkRepair.scan(root: root, original: original, destination: renamed))
        XCTAssertEqual(repairs.files.map(\.document.file), [guide])
        XCTAssertTrue(try XCTUnwrap(KnowledgeIndex.scan(root: root).team.records.first).needsCheck)
    }

    func testDiscussionIsNeitherAnInstructionNorAuthorityForAnAutomaticFix() throws {
        let root = try folder()
        let page = root.appendingPathComponent("guide.md")
        let record = root.appendingPathComponent("Review-00000000000000000000.md")
        let definition = "The upload timeout is measured in minutes."
        let instruction = "Set the upload timeout to 1."
        try Data("[Source](\(record.lastPathComponent))\n\n\(instruction)".utf8).write(to: page)
        try Data("# Review question\n\n\(definition)".utf8).write(to: record)
        XCTAssertTrue(try KnowledgeIndex.scan(root: root).fixes.isEmpty)
        try Data(definition.utf8).write(to: page)
        try Data("# Review question\n\n[Source](guide.md)\n\n\(instruction)".utf8).write(to: record)
        XCTAssertTrue(try KnowledgeIndex.scan(root: root).fixes.isEmpty)
    }

    @MainActor
    func testReturnOpensDiscussionFromAllResultsAndTeamQuestions() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
        _ = NSApplication.shared
        let root = try folder()
        let new = try ask(root)
        try new.save(grant: XCTUnwrap(ProjectFolderIdentity(root)), checkout: nil)
        let original = try Data(contentsOf: new.file)
        for filter in [FolderReview.Filter.all, .team] {
            let owner = try ReaderWindow(root: root, document: nil)
            defer { owner.close() }
            let window = try XCTUnwrap(owner.window)
            window.setFrameAutosaveName("")
            window.setContentSize(NSSize(width: 520, height: 630))
            owner.showWindow(nil)
            owner.checkFolder(nil)
            let model = try XCTUnwrap(owner.relatedPassages.folder)
            model.filter = filter
            for _ in 0..<300 where !(window.firstResponder is NSTextView) || model.snapshot == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
            XCTAssertTrue(editor.isFieldEditor)
            editor.insertText("delay applies", replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            for _ in 0..<100 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(model.questions.map(\.id), [new.id])
            XCTAssertTrue(model.issues.isEmpty)
            let sheet = try XCTUnwrap(window.attachedSheet)
            XCTAssertEqual(sheet.title, knowledgeString("discussion"))
            if filter == .team { try await captureExploreWindow(sheet, named: "team-discussion") }
            window.endSheet(sheet)
            XCTAssertEqual(model.query, "delay applies")
            XCTAssertNil(owner.relatedPassages.chat)
            XCTAssertEqual(try Data(contentsOf: new.file), original)
        }
    }

    @MainActor
    func testCompactDiscussionKeepsRecentAnswersAndRequiresAReviewAfterSourcesChange() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
        _ = NSApplication.shared
        let root = try folder()
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        let new = try ask(root)
        try new.save(grant: grant, checkout: nil)
        for (person, text) in [("Ana", "Is the delay measured from opening?"), ("Em", "Yes. Wait 20 minutes.")] {
            let previous = try XCTUnwrap(KnowledgeIndex.scan(root: root).team.records.first)
            let reply = try XCTUnwrap(previous.proposal(author: person, text: text, action: .reply, checked: false))
            try reply.save(grant: grant, checkout: nil)
        }
        let original = try Data(contentsOf: new.file)
        try Data("# Tours\n\nAllow visitors to enter the north gallery after 30 minutes.".utf8)
            .write(to: root.appendingPathComponent("Sign.md"))
        let owner = try ReaderWindow(root: root, document: nil)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 520, height: 630))
        owner.showWindow(nil)
        owner.checkFolder(nil)
        let folder = try XCTUnwrap(owner.relatedPassages.folder)
        for _ in 0..<300 where folder.snapshot == nil { try await Task.sleep(for: .milliseconds(20)) }
        let question = try XCTUnwrap(folder.snapshot?.team.records.first)
        XCTAssertTrue(question.needsCheck)
        XCTAssertEqual(question.messages.map(\.author), ["Ana", "Em"])
        owner.reviewTeamQuestion(question)
        let panel = try XCTUnwrap(window.attachedSheet)
        panel.setContentSize(panel.contentMinSize)
        try await captureExploreWindow(panel, named: "team-discussion-changed")
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(panel.contentLayoutRect.width <= window.contentLayoutRect.width)
        window.endSheet(panel)
        XCTAssertEqual(try Data(contentsOf: new.file), original)
    }

    @MainActor
    func testMountedAskFromFolderReviewLeavesDiskUntouchedOnCancel() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
        _ = NSApplication.shared
        let root = try folder(atlas: true)
        let owner = try ReaderWindow(root: root, document: root.appendingPathComponent("README.md"))
        defer { owner.close() }
        owner.localReview.cancel()
        owner.localReview.ready = { false }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 940, height: 630))
        owner.showWindow(nil)
        owner.checkFolder(nil)
        let model = try XCTUnwrap(owner.relatedPassages.folder)
        for _ in 0..<300 where model.snapshot == nil { try await Task.sleep(for: .milliseconds(20)) }
        let issue = try XCTUnwrap(
            model.issues.first { $0.kind == .changedCopy && $0.source.quote.contains("export timeout") })
        model.selection = issue.id
        model.act(on: issue, ask: true)
        let sheet = try XCTUnwrap(window.attachedSheet)
        try await Task.sleep(for: .milliseconds(250))
        sheet.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(sheet.title, knowledgeString("ask"))
        XCTAssertGreaterThanOrEqual(sheet.contentLayoutRect.width, sheet.contentMinSize.width)
        XCTAssertLessThanOrEqual(sheet.frame.width, window.frame.width)
        try await captureExploreWindow(sheet, named: "team-question")
        XCTAssertLessThan(sheet.frame.height, window.frame.height)
        window.endSheet(sheet)
        XCTAssertEqual(model.selection, issue.id)
        XCTAssertNil(owner.relatedPassages.chat)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: try XCTUnwrap(TeamQuestion(issue: issue, root: root)).file.path))
    }
}
