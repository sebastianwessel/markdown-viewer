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
    func testRealTasksIncludingRepeatedLinesUseTheExactUTF16OffsetsAndPreserveFormatting() throws {
        let lines = [
            "\u{feff}---", "- [ ] Metadata", "---", "# Release 🟢", "    - [ ] Code", "",
            "~~~mermaid", "A --> B", "- [ ] Sample", "~~~", "", "1. [X] Open the guide",
            "    - [ ] Review *these words* 🔎  ", "    - [ ] Review *these words* 🔎  ",
        ]
        let source = lines.joined(separator: "\r\n")
        let model = AssistantOverview()
        model.load(source: source)
        let items = model.findings.items
        XCTAssertEqual(items.map(\.kind), [.task, .task, .diagram, .section, .completed])
        XCTAssertEqual(items.first?.text, "Review *these words* 🔎  ")
        XCTAssertEqual(items.last?.replacement, "1. [ ] Open the guide")
        let passage = try XCTUnwrap(items[1].evidence.first)
        XCTAssertEqual(passage.sourceRange.upperBound, source.utf16.count)
        XCTAssertEqual((source as NSString).substring(with: passage.sourceRange), lines.last)
        var actions: [AssistantOverview.Action] = []
        model.onAction = { actions.append($0) }
        model.perform(.propose, at: 1, revision: model.revision)
        XCTAssertTrue(actions.isEmpty)
        model.canEdit = true
        model.perform(.propose, at: 1, revision: model.revision)
        XCTAssertEqual(actions, [.replace(passage, "    - [x] Review *these words* 🔎  ")])
        XCTAssertEqual(model.remaining, model.total)
    }

    @MainActor
    func testGuidedReviewAndDismissalAreReversibleAndCopiedWithoutCallbacksOrPermission() {
        let model = AssistantOverview()
        model.load(source: (1...30).map { "- [ ] Step \($0)" }.joined(separator: "\n"))
        XCTAssertEqual(model.visible, 0..<3)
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
        XCTAssertTrue(copy.expanded)
        XCTAssertEqual(copy.selection, 5)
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
        model.load(source: "- [ ] Next revision")
        model.mark(0, .dismissed, revision: revision)
        model.perform(.show, at: 0, revision: revision)
        XCTAssertEqual(model.remaining, 1)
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

    func testSelectedFilesKeepIndependentMarkdownStateAndVerifyBothSources() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appendingPathComponent("V1.md")
        let new = root.appendingPathComponent("V2.md")
        try Data("15 seconds 🔔\n```".utf8).write(to: old)
        try Data("- [ ] Check 30 seconds\n".utf8).write(to: new)
        let project = try XCTUnwrap(AssistantProject([old, new]))
        let result = AssistantFindings.local(project.source, project: project)
        XCTAssertEqual(result.items.map(\.kind), [.task])
        let reference = try XCTUnwrap(result.items.first?.evidence.first)
        XCTAssertEqual(project.resolve(reference)?.1.location, 0)
        let turn = answer(
            """
            [conflict] Mismatch [[cite:15 seconds]] [[cite:30 seconds]]
            [fact] Synthetic [[cite:## 1 · V1.md]]
            """, in: project.source)
        let analysis = AssistantFindings.analysis(turn, source: project.source, project: project)
        XCTAssertEqual(analysis.items.first?.evidence.compactMap(analysis.fileLabel), ["1 · V1.md", "2 · V2.md"])
        XCTAssertTrue(analysis.items.last?.evidence.isEmpty == true)
        try Data("Changed".utf8).write(to: new)
        XCTAssertNil(project.resolve(reference))
    }

    func testLargeContentAndAnswersAreBoundedAndDiscloseSkippedContent() {
        let huge = String(repeating: "- [ ] Input\n", count: 100_000)
        let local = AssistantFindings.local(huge)
        XCTAssertTrue(local.partial)
        XCTAssertEqual(local.items.count, 512)
        let turn = answer(String(repeating: "[task] Check\n", count: 1000), in: huge)
        let analysis = AssistantFindings.analysis(turn, source: huge)
        XCTAssertTrue(analysis.partial)
        XCTAssertEqual(analysis.items.count, 256)
        XCTAssertTrue(AssistantFindings.local(String(repeating: "a", count: 3000)).partial)
    }

    func testFeedbackAndSelectionStayPlainAndPreservePassageOffsets() throws {
        let source = "Readme.md · 2\r\n- [ ] Retry 🦊\r\n\r\nDocs.md · 3\nWhy now?"
        let feedback = AssistantFindings.passages(source)
        XCTAssertEqual(feedback.items.map(\.kind), [.passage, .passage])
        XCTAssertTrue(feedback.items.allSatisfy { $0.replacement == nil })
        let last = try XCTUnwrap(feedback.items.last?.evidence.first)
        XCTAssertEqual((source as NSString).substring(with: last.sourceRange), "Docs.md · 3\nWhy now?")
        let local = AssistantFindings.local(
            "> [!WARNING]\n> Keep the old route.\n- [ ] Verify [link](https://example.com)")
        XCTAssertEqual(local.items.first?.text, "Keep the old route.")
        let task = try XCTUnwrap(local.items.last?.displayText)
        XCTAssertEqual(String(task.characters), "Verify link")
        XCTAssertTrue(task.runs.allSatisfy { $0.link == nil && $0.imageURL == nil })
    }

    @MainActor
    func testHostedPaneHandlesNarrowDarkAndLightViews() {
        _ = NSApplication.shared
        let model = AssistantOverview()
        model.canEdit = true
        model.canComment = true
        model.load(source: "# Review\nSet the request timeout to 30.\n- [ ] Inspect\n- [x] Check\n- [ ] Retry")
        XCTAssertTrue(model.hasChecks)
        let host = InspectorHost(rootView: AssistantOverviewPane(model: model))
        for mode in [NSAppearance.Name.darkAqua, .aqua] {
            host.appearance = NSAppearance(named: mode)
            XCTAssertEqual(model.dark, mode == .darkAqua)
            host.frame = NSRect(x: 0, y: 0, width: 290, height: 420)
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(host.fittingSize.width, 290)
        }
    }

    @MainActor
    func testMissingUnitShowsBeforeTasksAndOffersAnAnchoredQuestionWithoutGuessing() throws {
        let instruction = "Set the request timeout to 30."
        let source = "# Imports 🔁\r\n- [ ] Ship\r\n\r\n" + instruction
        let model = AssistantOverview()
        model.load(source: source)
        let issue = try XCTUnwrap(model.findings.items.first)
        let check = try XCTUnwrap(issue.check)
        let passage = try XCTUnwrap(issue.evidence.first)
        XCTAssertEqual(passage.quote, instruction)
        XCTAssertEqual((source as NSString).substring(with: passage.sourceRange), instruction)
        XCTAssertTrue(check.question.hasSuffix("?"))
        XCTAssertFalse(check.explanation.isEmpty)
        XCTAssertNil(issue.replacement)
        var requests: [AssistantOverview.Action] = []
        model.onAction = { requests.append($0) }
        model.canEdit = true
        model.canComment = true
        model.perform(.show, at: 0, revision: model.revision)
        model.perform(.comment, at: 0, revision: model.revision)
        model.perform(.propose, at: 0, revision: model.revision)
        model.perform(.compare, at: 0, revision: model.revision)
        XCTAssertEqual(requests, [.show(passage), .comment(passage, check.question)])
        XCTAssertEqual(model.aiTotal, 0)
        XCTAssertTrue(model.openInterpretations.isEmpty)
        let old = model.revision
        model.load(source: source, markdown: false)
        XCTAssertFalse(model.hasChecks, "Plain selections do not imply document scope")
        model.perform(.comment, at: 0, revision: old)
        XCTAssertEqual(requests.count, 2)
    }

    @MainActor
    func testDefinedUnitReplacementTargetsInstructionOnlyAndKeepsSupportingEvidence() throws {
        let instruction = "Set the request timeout to 30."
        let definition = "The request timeout is measured in seconds."
        let model = AssistantOverview()
        model.load(source: definition + "\n" + instruction)
        let issue = try XCTUnwrap(model.findings.items.first)
        let target = try XCTUnwrap(issue.evidence.first)
        let support = try XCTUnwrap(issue.evidence.last)
        XCTAssertEqual(target.quote, instruction)
        XCTAssertEqual(support.quote, definition)
        let edit = try XCTUnwrap(issue.replacement)
        XCTAssertTrue(edit.contains("30 seconds"))
        model.canEdit = true
        model.canComment = true
        var requests: [AssistantOverview.Action] = []
        model.onAction = { requests.append($0) }
        model.perform(.show, at: 0, citation: 1, revision: model.revision)
        model.perform(.propose, at: 0, citation: 1, revision: model.revision)
        model.perform(.comment, at: 0, citation: 1, revision: model.revision)
        model.perform(.propose, at: 0, revision: model.revision)
        model.stale = true
        model.perform(.propose, at: 0, revision: model.revision)
        XCTAssertEqual(requests, [.show(support), .replace(target, edit)])
    }

    @MainActor
    func testAnalysisKeepsOfflineChecksSeparateAndVetoesGuessedUnit() throws {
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
        XCTAssertNil(first.check)
        XCTAssertNil(first.replacement)
        model.mark(0, .dismissed, revision: model.revision)
        XCTAssertEqual(model.aiRemaining, 0)
        model.load(source: source, turn: answer("No further concerns.", in: source))
        XCTAssertEqual(model.total, 0)
        XCTAssertFalse(model.hasChecks)
    }

    @MainActor
    func testDiffChecksTargetTheCurrentRevisionAndKeepPatchOffsetsSeparate() throws {
        let current = "Request timeout: 15 seconds.\nRequest timeout: 30 seconds."
        let patch = "@@ -1 +1 @@\n-Install Thursday.\n+Install Friday."
        let turn = answer("[task] Delivery [[cite:+Install Friday.]]", in: patch)
        let model = AssistantOverview()
        model.load(source: patch, turn: turn, markdown: false, qualitySource: current)
        XCTAssertEqual(model.openInterpretations, ["Delivery"])
        XCTAssertFalse(model.usesCurrent)
        XCTAssertFalse(model.hasChecks)
        model.load(source: "", markdown: false, qualitySource: current)
        let issue = try XCTUnwrap(model.findings.items.first)
        XCTAssertTrue(issue.canCompare)
        XCTAssertEqual(issue.evidence.count, 2)
        XCTAssertTrue(model.usesCurrent)
        model.canComment = true
        var requests: [AssistantOverview.Action] = []
        model.onAction = { requests.append($0) }
        model.perform(.compare, at: 0, revision: model.revision)
        XCTAssertEqual(requests, [.compare(issue.evidence)])
        model.load(source: "", markdown: false, qualitySource: current, useCurrent: false)
        XCTAssertFalse(model.usesCurrent)
        XCTAssertEqual(model.aiTotal, 0)
        model.stale = true
        model.perform(.compare, at: 0, revision: model.revision)
        XCTAssertEqual(requests.count, 1)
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
        model.load(source: project.source, project: project)
        let issue = try XCTUnwrap(model.findings.items.first)
        XCTAssertTrue(issue.canCompare)
        XCTAssertEqual(Set(issue.evidence.compactMap(model.findings.fileLabel)), ["1 · Delivery.md", "2 · Spec.md"])
        XCTAssertTrue(issue.evidence.allSatisfy { project.resolve($0)?.1.location == 0 })
        XCTAssertNil(issue.replacement)
        let check = try XCTUnwrap(issue.check)
        var requests: [AssistantOverview.Action] = []
        model.onAction = { requests.append($0) }
        model.canComment = true
        model.perform(.comment, at: 0, revision: model.revision)
        XCTAssertEqual(requests, [.comment(try XCTUnwrap(issue.evidence.first), check.question)])
        model.load(source: project.source + "!", project: project)
        XCTAssertTrue(model.findings.partial)
        XCTAssertEqual(model.total, 0)
    }

    @MainActor
    func testBackgroundChecksCanBeReplacedWithoutLosingASecondTabsProgress() async throws {
        let model = AssistantOverview()
        let long = String(repeating: "Source material. ", count: 1100) + "\nSet the request timeout to 30."
        model.load(source: "", markdown: false, qualitySource: long, background: true)
        XCTAssertTrue(model.loading)
        XCTAssertEqual(model.progress, overviewString("loading"))
        let second = model.copyForTab()
        XCTAssertTrue(second.loading)
        model.load(source: "# Replacement", background: true)
        XCTAssertFalse(model.loading)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while second.loading && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(second.loading)
        XCTAssertTrue(second.usesCurrent)
        XCTAssertEqual(second.total, 1)
        XCTAssertEqual(model.findings.items.map(\.text), ["Replacement"])
        XCTAssertFalse(model.usesCurrent)
    }

    @MainActor
    func testProjectDefinitionSupportsEditingOnlyTheInstructionInTheRightFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let spec = root.appendingPathComponent("API.md")
        let runbook = root.appendingPathComponent("Runbook.md")
        let instruction = "Set the request timeout to 30."
        let prefix = "# Start 🌐\r\n\r\n"
        try Data("The request timeout is measured in seconds.\n".utf8).write(to: spec)
        try Data((prefix + instruction).utf8).write(to: runbook)
        let project = try XCTUnwrap(AssistantProject([spec, runbook]))
        let model = AssistantOverview()
        model.load(source: project.source, project: project)
        let item = try XCTUnwrap(model.findings.items.first)
        let target = try XCTUnwrap(item.evidence.first)
        let definition = try XCTUnwrap(item.evidence.last)
        XCTAssertEqual(project.resolve(target)?.0, runbook)
        XCTAssertEqual(
            project.resolve(target)?.1, NSRange(location: prefix.utf16.count, length: instruction.utf16.count))
        XCTAssertEqual(project.resolve(definition)?.0, spec)
        var requests: [AssistantOverview.Action] = []
        model.onAction = { requests.append($0) }
        model.canEdit = true
        model.perform(.propose, at: 0, citation: 1, revision: model.revision)
        model.perform(.propose, at: 0, revision: model.revision)
        XCTAssertEqual(requests, [.replace(target, "Set the request timeout to 30 seconds.")])
        try Data("The request timeout is measured in milliseconds.\n".utf8).write(to: spec)
        XCTAssertFalse(project.current)
        XCTAssertNil(project.resolve(definition))
    }
}
