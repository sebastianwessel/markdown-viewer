import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantBriefTests: XCTestCase {
    private func turn(_ answer: String, source: String) -> AssistantConversation.Turn {
        let reply = AssistantEvidence.parse(answer, in: source, analysis: true)
        return .init(question: "Review", answer: reply.answer, evidence: reply.evidence)
    }

    func testGroupsKeepRealCitationAndProgressWhenPresentationOrderChanges() throws {
        let source = "North.\nSouth.\nFriday."
        let result = turn(
            """
            One decision remains.
            [risk] A weekend delay [[cite:Friday.]]
            [conflict] Which direction? [[cite:North.]] [[cite:South.]]
            [question] Who owns the change? [[cite:North.]]
            [fact] Direction [[cite:South.]]
            [decision] Ship day [[cite:Friday.]]
            [task] Correct the casing [[cite:North.]] => NORTH.
            """, source: source)
        let model = AssistantOverview()
        model.grouped = true
        model.load(source: source, turn: result)
        let groups = model.brief
        XCTAssertEqual(groups.sections.map(\.id), [.proposals, .conflicts, .questions, .actions, .decisions, .facts])
        XCTAssertEqual(groups.order.sorted(), Array(model.visible))
        let proposal = try XCTUnwrap(groups.order.first)
        XCTAssertEqual(model.selection, proposal)
        XCTAssertEqual(model.findings.items[proposal].replacement, "NORTH.")
        let conflict = try XCTUnwrap(groups.sections.first(where: { $0.id == .conflicts })?.indices.first)
        let revision = model.revision
        var sent = [AssistantOverview.Action]()
        model.onAction = { sent.append($0) }
        model.perform(.compare, at: conflict, revision: revision)
        guard case .compare(let passages) = sent.first else { return XCTFail("No comparison") }
        XCTAssertEqual(passages.map(\.quote), ["North.", "South."])
        model.mark(conflict, .reviewed, revision: revision)
        XCTAssertEqual(model.selection, conflict)
        XCTAssertNil(model.status[proposal])
        model.load(source: "New text", turn: turn("[question] A new question?", source: "New text"))
        XCTAssertEqual(model.brief.sections.map(\.id), [.questions])
        model.perform(.compare, at: conflict, revision: revision)
        XCTAssertEqual(sent.count, 1)
    }

    func testConflictCanvasUsesOnlyApprovedWholeFilesAndOriginalOffsets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let passages = try ["Enter via South Pier.", "Enter via North Pier."].enumerated().map { index, text in
            let url = root.appendingPathComponent("route-\(index).md")
            let full = "🧭\n\n" + text + "\n\nInternal details."
            let bytes = Data(full.utf8)
            try bytes.write(to: url)
            return AssistantPassage(url: url, bytes: bytes, range: (full as NSString).range(of: text))
        }
        let project = try XCTUnwrap(AssistantProject(passages.map(\.url)))
        let answer = "[conflict] Which entrance? [[cite:Enter via South Pier.]] [[cite:Enter via North Pier.]]"
        func conflict(_ source: AssistantProject) throws -> AssistantFindings.Item {
            let findings = AssistantFindings.analysis(
                turn(answer, source: source.source), source: source.source, project: source)
            return try XCTUnwrap(findings.items.first)
        }
        let item = try conflict(project)
        let pages = try XCTUnwrap(AssistantBrief.conflictPages(item, in: project))
        XCTAssertEqual(pages.map(\.url), passages.map(\.url))
        XCTAssertEqual(pages.map(\.range), passages.map(\.range))
        let limited = try XCTUnwrap(AssistantProject(passages: passages))
        XCTAssertNil(AssistantBrief.conflictPages(try conflict(limited), in: limited))
        let reversed = try XCTUnwrap(AssistantProject(Array(passages.map(\.url).reversed())))
        XCTAssertNil(AssistantBrief.conflictPages(item, in: reversed))
        try Data("Use the station entrance.".utf8).write(to: passages[0].url)
        XCTAssertNil(project.resolve(item.evidence[0]))
    }

    func testDraftApprovalRejectsChangedPreviewDismissalAndOldRevision() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
        let fix = try XCTUnwrap(KnowledgeIndex.scan(root: root).fixes.first)
        let model = AssistantOverview()
        let answer = turn("[question] Which unit? [[cite:\(fix.source.quote)]]", source: fix.source.quote)
        model.load(source: fix.source.quote, turn: answer)
        model.attachKnowledgeFixes([0: fix])
        let token = model.revision
        var approvals = 0
        model.onOpenReviewedDraft = { _ in approvals += 1 }
        model.approveCanvasDraft(fix, at: 0, revision: token)
        XCTAssertEqual(approvals, 1)
        let changed = KnowledgeFix(source: fix.source, evidence: fix.evidence, replacement: "Other")
        model.approveCanvasDraft(changed, at: 0, revision: token)
        model.mark(0, .dismissed, revision: token)
        model.approveCanvasDraft(fix, at: 0, revision: token)
        model.mark(0, nil, revision: token)
        model.load(source: fix.source.quote, turn: answer)
        XCTAssertNil(model.onOpenReviewedDraft)
        model.attachKnowledgeFixes([0: fix])
        model.onOpenReviewedDraft = { _ in approvals += 1 }
        model.approveCanvasDraft(fix, at: 0, revision: token)
        XCTAssertEqual(approvals, 1)
    }

    func testPinnedPullIsLabelledPerFileAndPreparedAnalysisDoesNotTakeOver() throws {
        _ = NSApplication.shared
        let file = URL(fileURLWithPath: "/sample/notice.md")
        let panel = AssistantPanel(document: file)
        let navigation = AssistantReviewNavigation(panel: panel, document: file)
        var mounted: NSView?
        var filesRequested = false
        panel.onPresentBrief = { view, _ in mounted = view }
        panel.onDismissBrief = { view in if mounted === view { mounted = nil } }
        panel.onReviewPull = { filesRequested = true }
        navigation.configure(summary: nil, revision: "base/head", pull: true)
        navigation.activate(scope: .diff, provider: .onDevice, project: nil, source: "+North.", isCurrent: true) { _ in
        }
        let model = navigation.analysis
        model.load(source: "+North.", turn: turn("[fact] North [[cite:+North.]]", source: "+North."))
        navigation.showAnalysis(prepared: true)
        navigation.render(busy: false, pending: false)
        XCTAssertNil(mounted)
        XCTAssertFalse(panel.reviewDisclosure.isHidden)
        navigation.showAnalysis()
        navigation.render(busy: false, pending: false)
        let view = try XCTUnwrap(mounted as? InspectorHost<AssistantOverviewPane>)
        let context = try XCTUnwrap(view.rootView.briefContext)
        XCTAssertEqual(context.scope, briefString("pull") + " · notice.md")
        context.showFiles?()
        XCTAssertTrue(filesRequested)
        let restore = try XCTUnwrap(navigation.leaveBrief())
        XCTAssertNil(mounted)
        navigation.activate(scope: .document, provider: .onDevice, project: nil, source: "North.", isCurrent: true) {
            _ in
        }
        restore()
        navigation.render(busy: false, pending: false)
        XCTAssertNil(mounted)
        XCTAssertFalse(navigation.showingAnalysis)
        navigation.close()
        panel.close()
    }

    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<250 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(done())
    }

    func testAnalyzeOpensInReaderWithChatAndBackRestoresTheSameFinding() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a window session.")
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("dispatch.md")
        let source = "# Dispatch\n\nDeliver on Friday.\n\nRoute north.\n\nRoute south.\n\nPack in pairs."
        try Data(source.utf8).write(to: url)
        let reader = try ReaderWindow(url: url)
        defer { reader.close() }
        reader.localReview.cancel()
        reader.localReview.ready = { false }
        let window = try XCTUnwrap(reader.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1150, height: 780))
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(reader.performShortcut(.ask("")))
        let chat = try XCTUnwrap(reader.activeAssistant)
        let panel = chat.panel
        try await wait { panel.ready }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        chat.services.defaults = defaults
        chat.services.availability = { .available }
        #if !APP_STORE
            chat.services.discover = { [] }
        #endif
        var calls = 0
        chat.services.localAnalysis = { _ in
            calls += 1
            return """
                Two routes are listed for the same delivery.
                [conflict] Confirm which route to use on Friday. [[cite:Route north.]] [[cite:Route south.]]
                [question] Who will meet the driver? [[cite:Deliver on Friday.]]
                [decision] Pack items in pairs. [[cite:Pack in pairs.]]
                [fact] Delivery is due on Friday. [[cite:Deliver on Friday.]]
                """
        }
        chat.rescan()
        try await wait { panel.ready }
        panel.providers.selectItem(withTitle: AssistantModel.onDevice.title)
        XCTAssertTrue(
            NSApp.sendAction(try XCTUnwrap(panel.providers.action), to: panel.providers.target, from: panel.providers))
        let start = try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(start.action), to: start.target, from: start))
        try await wait { panel.ready && reader.reviewContent != nil }
        let mounted = try XCTUnwrap(reader.reviewContent)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(mounted.window === window)
        XCTAssertFalse(mounted.isDescendant(of: panel.body))
        XCTAssertFalse(panel.transcript.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(panel.question.isHiddenOrHasHiddenAncestor)
        let model = chat.analysis
        let index = try XCTUnwrap(model.findings.items.firstIndex { $0.kind == .question })
        model.perform(.reply, at: index, revision: model.revision)
        XCTAssertFalse(panel.replyBanner.isHidden)
        panel.question.string = "The duty lead will meet the driver."
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.question))
        try await captureExploreWindow(window, named: "brief")
        model.perform(.show, at: index, revision: model.revision)
        XCTAssertNil(reader.reviewContent)
        reader.goBack(nil)
        try await wait { reader.reviewContent === mounted }
        XCTAssertTrue(chat.analysis === model)
        XCTAssertEqual(model.selection, index)
        XCTAssertEqual(panel.question.string, "The duty lead will meet the driver.")
        panel.reviewDisclosure.performClick(nil)
        XCTAssertNil(reader.reviewContent)
        panel.reviewDisclosure.performClick(nil)
        XCTAssertTrue(reader.reviewContent === mounted)
        XCTAssertEqual(try Data(contentsOf: url), Data(source.utf8))
        XCTAssertEqual(calls, 1)
    }
}
