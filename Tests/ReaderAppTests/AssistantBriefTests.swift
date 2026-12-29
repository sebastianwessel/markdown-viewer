import AppKit
import SwiftUI
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantBriefTests: XCTestCase {
    private func turn(_ answer: String, source: String) -> AssistantConversation.Turn {
        let reply = AssistantEvidence.parse(answer, in: source)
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
            [task] Confirm the schedule [[cite:Friday.]]
            [task] Correct the casing [[cite:North.]] => NORTH.
            """, source: source)
        let model = AssistantOverview()
        model.grouped = true
        model.load(source: source, turn: result)
        let groups = model.brief
        XCTAssertEqual(
            groups.sections.map(\.id), [.conflicts, .risks, .questions, .proposals, .tasks, .decisions, .facts])
        XCTAssertEqual(groups.order.sorted(), Array(model.visible))
        let proposal = try XCTUnwrap(groups.sections.first(where: { $0.id == .proposals })?.indices.first)
        XCTAssertEqual(model.findings.items[proposal].replacement, "NORTH.")
        let conflict = try XCTUnwrap(groups.sections.first(where: { $0.id == .conflicts })?.indices.first)
        XCTAssertEqual(model.selection, conflict)
        XCTAssertEqual(model.openInterpretations.first, "Which direction?")
        let revision = model.revision
        var sent = [AssistantOverview.Action]()
        model.onAction = { sent.append($0) }
        model.perform(.compare, at: conflict, revision: revision)
        guard case .compare(let passages) = sent.first else { return XCTFail("No comparison") }
        XCTAssertEqual(passages.map(\.quote), ["North.", "South."])
        model.mark(conflict, .reviewed, revision: revision)
        XCTAssertEqual(model.openInterpretations.first, "A weekend delay")
        XCTAssertEqual(model.findings.items[model.selection].text, "A weekend delay")
        XCTAssertNil(model.status[proposal])
        let edit = turn("Suggested route [[cite:South.]]", source: source)
        model.reviewProposals(
            .init(question: "Change it", answer: edit.answer, evidence: edit.evidence, proposals: [1: "East."]),
            source: source, project: nil, partial: false)
        XCTAssertEqual(model.brief.sections.first?.id, .proposals)
        XCTAssertTrue(model.findings.items[model.selection].isProposal)
        let former = try XCTUnwrap(model.brief.sections.first(where: { $0.id == .conflicts })?.indices.first)
        XCTAssertEqual(model.status[former], .reviewed)
        model.load(source: "New text", turn: turn("[question] A new question?", source: "New text"))
        XCTAssertEqual(model.brief.sections.map(\.id), [.questions])
        model.perform(.compare, at: conflict, revision: revision)
        XCTAssertEqual(sent.count, 1)
    }

    func testOnlyCitedChangedGitLinesBecomeUpdatesAndDoNotCountAsWork() throws {
        let patch = "--- a/guide.md\n+++ b/guide.md\n@@ -1,2 +1,2 @@\n ## Dispatch\n-North.\r\n+South.\r\n"
        let result = turn(
            """
            The destination changed.
            [fact] Current route [[cite:South.]]
            [fact] Unchanged heading [[cite:Dispatch]]
            [fact] Old route [[cite:-North.]]
            [fact] Header [[cite:+++ b/guide.md]]
            [decision] Agreed direction [[cite:South.]]
            [question] Who owns it? [[cite:South.]]
            [fact] Unverified change [[cite:+West.]]
            """, source: patch)
        let model = AssistantOverview()
        model.grouped = true
        model.isDiff = true
        model.load(source: patch, turn: result)
        XCTAssertEqual(model.brief.sections.map(\.id), [.questions, .decisions, .updates, .facts])
        XCTAssertEqual(model.aiRemaining, 1)
        let updates = try XCTUnwrap(model.brief.sections.first(where: { $0.id == .updates }))
        XCTAssertEqual(updates.indices.map { model.findings.items[$0].text }, ["Current route", "Old route"])
        XCTAssertEqual(model.findings.items[model.selection].kind, .question)
        model.isDiff = false
        model.load(source: patch, turn: result)
        XCTAssertEqual(model.brief.sections.map(\.id), [.questions, .decisions, .facts])
    }

    func testProgressWrapsInDisplayOrderWithoutOpeningSourcesAndRechecksOnlyChangedEvidence() throws {
        let model = AssistantOverview()
        model.grouped = true
        model.revealsSourceOnActivation = true
        model.onAction = { _ in XCTFail("Checking a finding cannot start a second action") }
        let source = "# Delivery\nNorth.\n\n# Team\nAnna.\n\n# Schedule\nFriday."
        let answer = """
            [question] Who owns this? [[cite:Anna.]]
            [task] Confirm the route [[cite:North.]]
            [risk] Holiday [[cite:Friday.]]
            [fact] Delivery [[cite:North.]]
            """
        model.load(source: source, turn: turn(answer, source: source), partial: true)
        let order = model.brief.order
        XCTAssertEqual(order.count, 4)
        let token = model.revision
        model.go(to: order[2])
        model.mark(order[2], .reviewed, revision: token)
        XCTAssertEqual(model.selection, order[0], "Wrap past background facts")
        model.mark(order[0], .dismissed, revision: token)
        XCTAssertEqual(model.selection, order[1])
        model.go(to: order[2])
        XCTAssertEqual(model.nextOpen, order[1])
        model.mark(order[1], .reviewed, revision: token)
        XCTAssertEqual(model.aiRemaining, 0)
        XCTAssertNil(model.nextOpen)
        XCTAssertTrue(model.progress.contains(overviewString("partial")))
        XCTAssertNil(model.status[order[3]])
        model.mark(order[0], nil, revision: token)
        XCTAssertEqual(model.selection, order[0])
        XCTAssertEqual(model.aiRemaining, 1)
        model.briefBusy = true
        model.mark(order[0], .reviewed, revision: token)
        XCTAssertEqual(model.aiRemaining, 1)
        model.briefBusy = false
        model.mark(order[0], .reviewed, revision: token)
        let next = source.replacing("Anna.", with: "Mia.")
        model.load(source: next, turn: turn(answer.replacing("Anna.", with: "Mia."), source: next))
        XCTAssertEqual(model.openInterpretations, ["Who owns this?"])
        XCTAssertEqual(model.selection, order[1])
        XCTAssertEqual(model.status[order[2]], .reviewed)
        model.mark(order[1], .reviewed, revision: token)
        XCTAssertEqual(model.aiRemaining, 1, "The old card cannot check off a new question")
    }

    func testSourceCanvasUsesOnlyApprovedWholeFilesAndOriginalOffsets() throws {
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
        let pages = try XCTUnwrap(AssistantBrief.sourcePages(item, in: project))
        XCTAssertEqual(pages.map(\.url), passages.map(\.url))
        XCTAssertEqual(pages.map(\.range), passages.map(\.range))
        let single = AssistantFindings.Item(kind: .fact, text: "Direction", evidence: [item.evidence[1]])
        let context = try XCTUnwrap(AssistantBrief.sourcePages(single, in: project))
        XCTAssertEqual(context.map(\.range), [passages[1].range])
        XCTAssertEqual(context.map(\.url), [passages[1].url])
        var proposed = single
        proposed.replacement = "Other"
        XCTAssertNil(AssistantBrief.sourcePages(proposed, in: project))
        XCTAssertNil(AssistantBrief.sourcePages(.init(kind: .fact, text: "Missing", evidence: []), in: project))
        let limited = try XCTUnwrap(AssistantProject(passages: passages))
        XCTAssertNil(AssistantBrief.sourcePages(try conflict(limited), in: limited))
        let reversed = try XCTUnwrap(AssistantProject(Array(passages.map(\.url).reversed())))
        XCTAssertNil(AssistantBrief.sourcePages(item, in: reversed))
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

    func testLongPullScopeAndNavigationStackWhenTheOverviewNarrows() {
        _ = NSApplication.shared
        let context = AssistantBriefContext(
            scope: briefString("pull") + " · " + String(repeating: "file", count: 40) + ".md",
            showFiles: {}, close: {})
        let model = AssistantOverview()
        model.grouped = true
        let tasks = (1...256).map { "[task] Inspect item \($0)" }.joined(separator: "\n")
        model.load(source: "Report", turn: turn(tasks, source: "Report"))
        let header = AssistantBriefHeader(context: context, model: model)
        let narrow = NSHostingView(rootView: header.frame(width: 290)).fittingSize
        let wide = NSHostingView(rootView: header.frame(width: 620)).fittingSize
        XCTAssertGreaterThan(narrow.height, wide.height)
        XCTAssertEqual(narrow.width, 290, accuracy: 1)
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
        let view = try XCTUnwrap(mounted as? NSHostingView<AssistantOverviewPane>)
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
        chat.services.inference.analysis = { _, _ in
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
        let files = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(files.splitViewItems.first?.viewController as? ReviewSidebar)
        let inspector = try XCTUnwrap(files.splitViewItems.last?.viewController as? ContentsSidebar)
        let route = root.resolvingSymlinksInPath().appendingPathComponent("route.md")
        try Data("# Route\n\nUse the depot entrance.".utf8).write(to: route)
        var tabs = [ReaderWindow]()
        defer {
            reader.onOpenSourceTab = nil
            for tab in tabs { tab.close() }
        }
        reader.onOpenSourceTab = { destination in
            guard let tab = try? ReaderWindow(url: destination), let host = tab.window else { return nil }
            host.setFrameAutosaveName("")
            window.addTabbedWindow(host, ordered: .above)
            tab.showWindow(nil)
            tabs.append(tab)
            return tab
        }
        let group = try XCTUnwrap(window.tabGroup)
        XCTAssertTrue(group.isTabBarVisible)
        XCTAssertTrue(window.tab.attributedTitle?.string.contains(assistantString("Findings")) == true)
        XCTAssertTrue(window.tab.attributedTitle?.string.contains("dispatch.md") == true)
        inspector.showOutline()
        XCTAssertFalse(inspector.showsChat)
        XCTAssertTrue(reader.reviewContent === mounted)
        inspector.showNotes()
        XCTAssertTrue(inspector.showsNotes)
        XCTAssertTrue(reader.reviewContent === mounted)
        sidebar.onOpenFile?(route)
        let visit = try XCTUnwrap(tabs.first)
        try await wait { group.selectedWindow === visit.window }
        XCTAssertNil(visit.activeAssistant)
        XCTAssertTrue(reader.reviewContent === mounted)
        XCTAssertEqual(reader.documentURL, url.resolvingSymlinksInPath())
        try await captureExploreWindow(try XCTUnwrap(visit.window), named: "brief-source-tabs")
        visit.goBack(nil)
        try await wait { group.selectedWindow === window }
        reader.reader.onOpenDocument?(route, nil)
        try await wait { group.selectedWindow === visit.window }
        XCTAssertEqual(tabs.count, 1)
        visit.goBack(nil)
        try await wait { group.selectedWindow === window }
        model.perform(.show, at: index, revision: model.revision)
        let citation = try XCTUnwrap(tabs.last)
        try await wait { group.selectedWindow === citation.window }
        XCTAssertEqual(citation.documentURL, reader.documentURL)
        XCTAssertTrue(inspector.showsChat)
        XCTAssertTrue(reader.reviewContent === mounted)
        XCTAssertTrue(reader.activeAssistant === chat)
        XCTAssertEqual(panel.question.string, "The duty lead will meet the driver.")
        XCTAssertEqual(model.selection, index)
        let back = NSMenuItem(title: "", action: #selector(ReaderWindow.goBack(_:)), keyEquivalent: "[")
        XCTAssertTrue(citation.validateMenuItem(back))
        group.selectedWindow = window
        panel.reviewDisclosure.performClick(nil)
        XCTAssertNil(reader.reviewContent)
        XCTAssertNil(window.tab.attributedTitle)
        XCTAssertFalse(citation.validateMenuItem(back))
        panel.reviewDisclosure.performClick(nil)
        XCTAssertTrue(reader.reviewContent === mounted)
        XCTAssertFalse(citation.validateMenuItem(back), "Reopening an overview cannot restore a retired Back action")
        XCTAssertEqual(try Data(contentsOf: url), Data(source.utf8))
        XCTAssertEqual(calls, 1)

        var started = false
        let answer = panel.question.string
        chat.services.localAnswer = { _ in
            started = true
            try await Task.sleep(for: .seconds(15))
            return "A response after Stop must not replace the overview."
        }
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(panel.submit.action), to: panel.submit.target, from: panel.submit))
        try await wait { started }
        XCTAssertNil(model.briefStatus)
        inspector.showOutline()
        try await wait { model.briefStatus != nil }
        let status = try XCTUnwrap(model.briefStatus)
        guard case .working(let message, _) = status else { return XCTFail("Missing progress in the overview") }
        XCTAssertEqual(message, panel.status.stringValue)
        try await captureExploreWindow(window, named: "brief-waiting")
        model.onBriefStatus?(status)
        try await wait { panel.ready }
        XCTAssertEqual(model.briefStatus, .notice(assistantString("Stopped.")))
        model.onBriefStatus?(status)
        XCTAssertFalse(inspector.showsChat)
        model.onBriefStatus?(.notice(assistantString("Stopped.")))
        XCTAssertTrue(inspector.showsChat)
        XCTAssertNil(model.briefStatus)
        XCTAssertEqual(panel.question.string, answer)
        XCTAssertTrue(reader.reviewContent === mounted)

        started = false
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(panel.submit.action), to: panel.submit.target, from: panel.submit))
        try await wait { started }
        inspector.showOutline()
        try await wait { model.briefStatus != nil }
        let retry = try XCTUnwrap(model.briefStatus)
        XCTAssertEqual(panel.status.stringValue, message)
        XCTAssertNotEqual(retry, status)
        model.onBriefStatus?(status)
        XCTAssertEqual(model.briefStatus, retry, "An old Stop action must not cancel an identical retry.")
        model.onBriefStatus?(retry)
        try await wait { panel.ready }
        XCTAssertEqual(panel.question.string, answer)
    }
}
