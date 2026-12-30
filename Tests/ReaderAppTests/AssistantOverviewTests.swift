import AppKit
import SwiftUI
import XCTest

@testable import ReaderApp

final class AssistantOverviewTests: XCTestCase {
    private func answer(_ text: String, in source: String) -> AssistantConversation.Turn {
        let reply = AssistantEvidence.parse(text, in: source)
        return AssistantConversation.Turn(question: "Review", answer: reply.answer, evidence: reply.evidence)
    }

    @MainActor
    func testRealTaskRequiresUniqueEvidenceBeforeOfferingAnEdit() throws {
        let task = "- [ ] Review *these words* 🔎"
        let source = "# Release 🟢\r\n" + task + "\r\n" + task
        let model = AssistantOverview()
        let text = "[task] Review [[cite:\(task)]] => - [x] Review *these words* 🔎"
        model.load(source: source, turn: answer(text, in: source))
        XCTAssertNil(model.findings.items.first?.replacement)
        let unique = "# Release 🟢\r\n" + task
        model.load(source: unique, turn: answer(text, in: unique))
        let passage = try XCTUnwrap(model.findings.items.first?.evidence.first)
        XCTAssertEqual(passage.sourceRange.upperBound, unique.utf16.count)
        XCTAssertEqual((unique as NSString).substring(with: passage.sourceRange), task)
        var actions: [AssistantOverview.Action] = []
        model.onAction = { actions.append($0) }
        model.perform(.propose, at: 0, revision: model.revision)
        XCTAssertTrue(actions.isEmpty)
        model.canEdit = true
        model.perform(.propose, at: 0, revision: model.revision)
        XCTAssertEqual(actions, [.replace(passage, "- [x] Review *these words* 🔎")])
        actions.removeAll()
        model.mark(0, .reviewed, revision: model.revision)
        model.perform(.propose, at: 0, revision: model.revision)
        XCTAssertTrue(actions.isEmpty, "A reviewed suggestion cannot still apply a Markdown task")
        model.perform(.show, at: 0, revision: model.revision)
        XCTAssertEqual(actions, [.show(passage)], "Source inspection remains available")
    }

    @MainActor
    func testGuidedReviewAndDismissalAreReversibleAndCopiedWithoutCallbacksOrPermission() {
        let model = AssistantOverview()
        let source = (1...30).map { "- [ ] Step \($0)" }.joined(separator: "\n")
        let tasks = (1...30).map { "[task] Step \($0)" }.joined(separator: "\n")
        model.load(source: source, turn: answer(tasks, in: source))
        XCTAssertEqual(model.visible, 0..<30)
        for index in 0..<30 {
            model.go(to: index)
            XCTAssertTrue(model.visible.contains(index))
            XCTAssertEqual(model.selection, index)
        }
        let revision = model.revision
        model.mark(3, .reviewed, revision: revision)
        model.mark(5, .dismissed, revision: revision)
        XCTAssertEqual(model.remaining, 28)
        model.canEdit = true
        model.canComment = true
        model.onAction = { _ in XCTFail("Callback from a different tab") }
        let copy = model.copyForTab()
        XCTAssertEqual(copy.visible.count, 30)
        XCTAssertEqual(copy.selection, 6)
        XCTAssertEqual(copy.remaining, 28)
        XCTAssertFalse(copy.canEdit)
        XCTAssertFalse(copy.canComment)
        XCTAssertNil(copy.onAction)
        copy.mark(5, nil, revision: copy.revision)
        XCTAssertEqual(copy.remaining, 29)
        XCTAssertEqual(model.remaining, 28)
        model.stale = true
        model.mark(5, nil, revision: revision)
        model.perform(.show, at: 0, revision: revision)
        XCTAssertEqual(model.remaining, 28)
        model.load(source: "Next", turn: answer("[task] Next", in: "Next"))
        model.mark(0, .dismissed, revision: revision)
        model.perform(.show, at: 0, revision: revision)
        XCTAssertEqual(model.remaining, 1)
    }

    @MainActor
    func testActivatingAnOpenFindingShowsOnlyOneVerifiedLocalPassage() throws {
        let model = AssistantOverview()
        let source = "Timeout 15\nTimeout 30\nRepeat\nRepeat"
        let turn = answer(
            """
            [conflict] Which value? [[cite:Timeout 15]] [[cite:Timeout 30]]
            [risk] Check the value [[cite:Timeout 30]] => Timeout 15
            [question] Where? [[cite:Repeat]]
            """, in: source)
        model.load(source: source, turn: turn)
        let revision = model.revision
        let passage = try XCTUnwrap(model.findings.items.dropFirst().first?.evidence.first)
        var actions = [AssistantOverview.Action]()
        model.onAction = { actions.append($0) }
        model.canEdit = true
        model.activate(1, revision: revision)
        XCTAssertEqual(model.selection, 1)
        model.revealsSourceOnActivation = true
        for index in [0, 2] {
            model.activate(index, revision: revision)
            XCTAssertEqual(model.selection, index)
        }
        XCTAssertTrue(actions.isEmpty)
        model.activate(1, revision: revision)
        XCTAssertEqual(model.selection, 1)
        XCTAssertEqual(actions, [.show(passage)])
        XCTAssertTrue(model.status.isEmpty)
        for marker in [AssistantOverview.Status.reviewed, .dismissed] {
            model.mark(1, marker, revision: revision)
            model.go(to: 0)
            model.activate(1, revision: revision)
            XCTAssertEqual(model.selection, 1)
        }
        model.mark(1, nil, revision: revision)
        model.load(source: source, turn: turn)
        model.activate(1, revision: revision)
        model.stale = true
        model.activate(1, revision: model.revision)
        XCTAssertEqual(model.selection, 0)
        XCTAssertEqual(actions, [.show(passage)])

        let edit = answer("Replace timeout [[cite:Timeout 30]]", in: source)
        model.load(
            source: source,
            turn: .init(
                question: edit.question, answer: edit.answer, evidence: edit.evidence, proposals: [1: "Timeout 15"]))
        XCTAssertTrue(try XCTUnwrap(model.findings.items.first).isProposal)
        model.activate(0, revision: model.revision)
        XCTAssertEqual(actions, [.show(passage)])
    }

    @MainActor
    func testStructuredAnalysisRequiresVerifiedCitationsForChangesAndComments() throws {
        let source = "🕐\nTimeout 15\nTimeout 30\nRepeat\nRepeat"
        let turn = answer(
            """
            The deadlines disagree.
            - [conflict] Two values [[cite:Timeout 15]] [[cite:Timeout 30]]
            [risk] Align both [[cite:Timeout 15]] => Timeout 30
            [question] Unclear [1] [[cite:Repeat]] => Write anyway
            [decision] Invented [[cite:Missing]]
            """, in: source)
        let model = AssistantOverview()
        model.load(source: source, turn: turn, partial: true)
        XCTAssertEqual(model.findings.summary, "The deadlines disagree.")
        XCTAssertTrue(model.findings.partial)
        XCTAssertEqual(model.findings.items.map(\.kind), [.conflict, .risk, .question, .decision])
        XCTAssertEqual(model.findings.items.map { $0.evidence.count }, [2, 1, 0, 0])
        let first = try XCTUnwrap(model.findings.items.first)
        XCTAssertNil(first.replacement)
        var actions = [AssistantOverview.Action]()
        model.onAction = { actions.append($0) }
        model.canEdit = true
        model.canComment = true
        for index in [0, 2, 3] { model.perform(.propose, at: index, revision: model.revision) }
        model.perform(.comment, at: 2, revision: model.revision)
        XCTAssertTrue(actions.isEmpty)
        model.perform(.show, at: 0, citation: 1, revision: model.revision)
        model.perform(.comment, at: 0, revision: model.revision)
        model.perform(.propose, at: 1, revision: model.revision)
        XCTAssertEqual(
            actions,
            [
                .show(first.evidence[1]), .comment(first.evidence[0], "Two values"),
                .replace(turn.evidence[2], "Timeout 30"),
            ])
        model.load(source: "A different document", turn: turn)
        XCTAssertTrue(model.findings.items.allSatisfy { $0.evidence.isEmpty && $0.replacement == nil })
    }

    func testOnlyIdenticalCitedFindingsCollapse() {
        let source = "First permit expires tomorrow.\nSecond permit expires tomorrow."
        let response = """
            [decision] Renew it. [[cite:First permit expires tomorrow.]]
            [decision] Renew it. [[cite:Second permit expires tomorrow.]]
            [decision] Renew it. [[cite:First permit expires tomorrow.]]
            [question] Who signs? [[cite:First permit expires tomorrow.]]
            """
        let findings = AssistantFindings.analysis(answer(response, in: source), source: source)
        XCTAssertEqual(findings.items.map(\.text), ["Renew it.", "Renew it.", "Who signs?"])
        XCTAssertNotEqual(findings.items[0].evidence.first?.sourceRange, findings.items[1].evidence.first?.sourceRange)
    }

    func testEveryFindingRemainsReachableInALargeReview() {
        let huge = String(repeating: "- [ ] Input\n", count: 100_000)
        let turn = answer(String(repeating: "[task] Check\n", count: 1000), in: huge)
        let analysis = AssistantFindings.analysis(turn, source: huge)
        XCTAssertFalse(analysis.partial)
        XCTAssertEqual(analysis.items.count, 1000)
    }

    func testFeedbackWithMixedNewlinesKeepsOffsetsAndInertLinks() throws {
        let source = "Readme.md · 2\r\n- [ ] Retry 🦊\r\n\r\nDocs.md · 3\nWhy now?"
        let turn = answer("[task] Verify [link](https://example.com) [[cite:Why now?]]", in: source)
        let findings = AssistantFindings.analysis(turn, source: source)
        let last = try XCTUnwrap(findings.items.last?.evidence.first)
        XCTAssertEqual((source as NSString).substring(with: last.sourceRange), "Why now?")
        let task = try XCTUnwrap(findings.items.last?.displayText)
        XCTAssertEqual(String(task.characters), "Verify link")
        XCTAssertTrue(task.runs.allSatisfy { $0.link == nil && $0.imageURL == nil })
    }

    @MainActor
    func testHostedPaneHandlesNarrowDarkAndLightViews() async throws {
        _ = NSApplication.shared
        let model = AssistantOverview()
        model.canEdit = true
        model.canComment = true
        let source = "Set the request timeout to 30.\n- [ ] Inspect"
        model.load(
            source: source,
            turn: answer("[question] Which unit? [[cite:Set the request timeout to 30.]]\n[task] Inspect", in: source))
        let host = NSHostingView(rootView: AssistantOverviewPane(model: model))
        for mode in [NSAppearance.Name.darkAqua, .aqua] {
            host.appearance = NSAppearance(named: mode)
            XCTAssertEqual(host.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), mode)
            host.frame = NSRect(x: 0, y: 0, width: 290, height: 420)
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(host.fittingSize.width, 290)
            model.mark(0, .reviewed, revision: model.revision)
            model.mark(1, .dismissed, revision: model.revision)
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(host.fittingSize.width, 290)
            model.mark(1, nil, revision: model.revision)
            model.mark(0, nil, revision: model.revision)
        }
        if ProcessInfo.processInfo.environment["MD_EXPLORE_CAPTURE"] != nil {
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            host.appearance = nil
            window.contentView = host
            for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                window.appearance = NSAppearance(named: appearance)
                try await captureExploreWindow(window, named: "narrow-finding-" + name)
                XCTAssertEqual(host.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), appearance)
            }
        }
    }

    @MainActor
    func testOnlyModelFindingsAppearAndGuessedUnitCannotBeApplied() throws {
        let source = "Set the request timeout to 30.\n\nDeploy Friday."
        let turn = answer(
            """
            Deployment settings.
            [risk] Clarify [[cite:Set the request timeout to 30.]] => Set the request timeout to thirty seconds.
            [fact] Release day [[cite:Deploy Friday.]]
            """, in: source)
        let model = AssistantOverview()
        model.load(source: source, turn: turn)
        XCTAssertEqual(model.findings.summary, "Deployment settings.")
        XCTAssertEqual(model.total, 2)
        XCTAssertEqual(model.aiTotal, 1)
        XCTAssertEqual(model.openInterpretations, ["Clarify"])
        XCTAssertEqual(model.progress, String(format: overviewString("progress"), 1, 2, 1))
        model.go(to: 1)
        XCTAssertEqual(model.progress, String(format: overviewString("progress"), 2, 2, 1))
        let first = try XCTUnwrap(model.findings.items.first)
        XCTAssertNil(first.replacement)
        model.mark(0, .dismissed, revision: model.revision)
        XCTAssertEqual(model.aiRemaining, 0)
        model.load(source: source, turn: answer("No further concerns.", in: source))
        XCTAssertEqual(model.total, 0)
    }

    @MainActor
    func testDiffChecksTargetTheCurrentRevisionAndKeepPatchOffsetsSeparate() throws {
        let patch = "@@ -1 +1 @@\n-Install Thursday.\n+Install Friday."
        let turn = answer("[task] Delivery [[cite:+Install Friday.]]", in: patch)
        let model = AssistantOverview()
        model.load(source: patch, turn: turn)
        XCTAssertEqual(model.openInterpretations, ["Delivery"])
        XCTAssertEqual(
            model.findings.items.first?.evidence.first?.sourceRange, (patch as NSString).range(of: "+Install Friday."))
    }

    @MainActor
    func testProjectConflictOffersBothVerifiedFilesAndNeverTreatsHeadersAsEvidence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("Delivery.md")
        let second = root.appendingPathComponent("Spec.md")
        try Data("Request timeout: 15 seconds.\n".utf8).write(to: first)
        try Data("Request timeout: 30 seconds.\n".utf8).write(to: second)
        let project = try XCTUnwrap(AssistantProject([first, second]))
        let model = AssistantOverview()
        let turn = answer(
            "[conflict] Which timeout applies? [[cite:Request timeout: 15 seconds.]] [[cite:Request timeout: 30 seconds.]]",
            in: project.source)
        model.load(source: project.source, turn: turn, project: project)
        let issue = try XCTUnwrap(model.findings.items.first)
        XCTAssertTrue(issue.canCompare)
        XCTAssertEqual(Set(issue.evidence.compactMap(model.findings.fileLabel)), ["1 · Delivery.md", "2 · Spec.md"])
        XCTAssertTrue(issue.evidence.allSatisfy { project.resolve($0)?.1.location == 0 })
        XCTAssertNil(issue.replacement)
        var requests: [AssistantOverview.Action] = []
        model.onAction = { requests.append($0) }
        model.canComment = true
        model.perform(.comment, at: 0, revision: model.revision)
        XCTAssertEqual(requests, [.comment(try XCTUnwrap(issue.evidence.first), issue.text)])
        let single = answer("[risk] Check spec [[cite:Request timeout: 30 seconds.]]", in: project.source)
        model.load(source: project.source, turn: single, project: project)
        XCTAssertEqual(model.findings.items.first?.evidence.count, 1)
        model.revealsSourceOnActivation = true
        model.activate(0, revision: model.revision)
        XCTAssertEqual(requests.count, 1)
        model.load(source: project.source + "!", turn: turn, project: project)
        XCTAssertTrue(model.findings.partial)
        XCTAssertEqual(model.total, 0)
    }

    @MainActor
    func testBackgroundChecksCanBeReplacedWithoutLosingASecondTabsProgress() async throws {
        let model = AssistantOverview()
        let long = String(repeating: "Source material. ", count: 1100) + "\nSet the request timeout to 30."
        let turn = answer("[question] Which unit? [[cite:Set the request timeout to 30.]]", in: long)
        model.load(source: long, turn: turn, background: true)
        XCTAssertTrue(model.loading)
        XCTAssertEqual(model.progress, overviewString("loading"))
        let second = model.copyForTab()
        XCTAssertTrue(second.loading)
        model.load(source: "New", turn: answer("[fact] Replacement", in: "New"), background: true)
        XCTAssertFalse(model.loading)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while second.loading && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(second.loading)
        XCTAssertEqual(second.total, 1)
        XCTAssertEqual(second.findings.items.first?.text, "Which unit?")
        XCTAssertEqual(model.findings.items.map(\.text), ["Replacement"])
    }
}
