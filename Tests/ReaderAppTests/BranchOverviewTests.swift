import AppKit
import SwiftUI
import XCTest

@testable import ReaderApp

@MainActor
final class BranchOverviewTests: XCTestCase {
    private func fixture(count: Int = 6, addition: String = "") throws -> BranchOverview {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let git = GitInspection()
        _ = try git.run(["init", "-q", "-b", "main"], in: root)
        let changes = (1...count).map { GitChange(root: root, path: "plan-\($0).md", oldPath: nil, status: .modified) }
        func commit(_ subject: String, extra: String = "") throws -> String {
            for change in changes {
                let text = "# \(change.path)\n\n\(subject)" + (change.path == changes.last?.path ? extra : "")
                try Data(text.utf8).write(to: change.url)
            }
            _ = try git.run(["add", "."], in: root)
            _ = try git.run(
                ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", subject], in: root)
            return String(decoding: try git.run(["rev-parse", "HEAD"], in: root), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let base = try commit("Before")
        let head = try commit("After", extra: addition)
        let snapshot = GitSnapshot(
            change: changes[0], changes: changes, baseCommit: base, currentCommit: head,
            old: nil, new: nil, diff: "", targetCommit: base)
        let overview = BranchOverview()
        overview.update(snapshot)
        return overview
    }

    private func waitForBatch(_ overview: BranchOverview) async throws {
        for _ in 0..<400 where overview.running { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(overview.running)
    }

    func testEveryFileIsReachableAndSummariesRetainLateExceptions() async throws {
        let addition = String(repeating: "\n見積もりは担当者が確認します。", count: 160) + "\n祝日を除く。"
        let overview = try fixture(count: 101, addition: addition)
        let last = try XCTUnwrap(overview.files.last?.path)
        let summary = String(repeating: "Each estimate needs approval. ", count: 24) + "Except on holidays."
        while overview.nextCount > 0 {
            let previous = overview.answers.count
            overview.prepare()
            try await waitForBatch(overview)
            let selected = overview.selected
            guard !selected.isEmpty else { return XCTFail("No files left to review") }
            overview.start { prompt in
                if prompt.contains(last) {
                    XCTAssertTrue(prompt.contains("祝日を除く。"))
                    return summary
                }
                return "Checked"
            }
            try await waitForBatch(overview)
            guard overview.answers.count == previous + selected.count else { return XCTFail("Batch incomplete") }
        }
        XCTAssertEqual(overview.summarizedCount, overview.files.count)
        XCTAssertEqual(overview.answers[last]?.text, summary)
    }

    func testOnlyCheckedFilesRunAndFailureRetainsJustTheOutstandingSelection() async throws {
        let overview = try fixture()
        overview.prepare()
        try await waitForBatch(overview)
        XCTAssertTrue(overview.answers.isEmpty)
        XCTAssertEqual(overview.selected.count, 5)
        for file in overview.preview { overview.setIncluded(false, path: file.path) }
        overview.setIncluded(true, path: "plan-6.md")
        overview.start { _ in
            XCTFail("No files selected")
            return ""
        }
        XCTAssertFalse(overview.running)
        overview.setIncluded(true, path: "plan-2.md")
        overview.setIncluded(true, path: "plan-4.md")
        let preview = Set(overview.preview.compactMap(\.prompt))
        overview.start { prompt in
            XCTAssertTrue(preview.contains(prompt))
            XCTAssertTrue(prompt.contains(AssistantLanguage.instruction))
            if prompt.contains("plan-2.md") { return "2" }
            XCTAssertTrue(prompt.contains("plan-4.md"))
            throw AppleAssistant.Failure.busy
        }
        try await waitForBatch(overview)
        XCTAssertEqual(overview.failure, AppleAssistant.Failure.busy.message)
        XCTAssertEqual(overview.selected, ["plan-4.md"])
        XCTAssertEqual(overview.answers["plan-2.md"]?.text, "2")
        overview.start { prompt in
            XCTAssertTrue(prompt.contains("plan-4.md"))
            return "4"
        }
        try await waitForBatch(overview)
        XCTAssertNil(overview.failure)
        XCTAssertNil(overview.currentFile)
        XCTAssertEqual(Set(overview.answers.keys), ["plan-2.md", "plan-4.md"])
        overview.prepare()
        try await waitForBatch(overview)
        XCTAssertEqual(overview.preview.map(\.path), ["plan-1.md", "plan-3.md", "plan-5.md", "plan-6.md"])
        XCTAssertEqual(overview.selected, ["plan-6.md"])
        overview.stop()
        XCTAssertTrue(overview.selected.isEmpty)
        XCTAssertEqual(overview.answers.count, 2)
    }

    func testBrowseAnotherBatchWithoutSummarizingOrRecheckingExcludedFiles() async throws {
        let overview = try fixture()
        overview.prepare()
        try await waitForBatch(overview)
        overview.setIncluded(false, path: "plan-2.md")
        overview.prepare(next: true)
        try await waitForBatch(overview)
        XCTAssertEqual(overview.selected, ["plan-6.md"])
        overview.prepare(next: true)
        try await waitForBatch(overview)
        XCTAssertEqual(overview.selected.count, 4)
        XCTAssertFalse(overview.selected.contains("plan-2.md"))
        XCTAssertTrue(overview.answers.isEmpty)
    }

    func testSkipNeverGeneratesOrCountsFallbackTextAsAModelSummary() async throws {
        let overview = try fixture()
        overview.prepare()
        try await waitForBatch(overview)
        for file in overview.preview { overview.setIncluded(false, path: file.path) }
        overview.skip()
        try await waitForBatch(overview)
        XCTAssertEqual(overview.selected, ["plan-6.md"])
        XCTAssertTrue(overview.answers.isEmpty)
        XCTAssertEqual(overview.summarizedCount, 0)
        overview.start { _ in "   " }
        try await waitForBatch(overview)
        XCTAssertEqual(overview.answers["plan-6.md"]?.generated, false)
        XCTAssertEqual(overview.summarizedCount, 0)
        overview.prepare()
        try await waitForBatch(overview)
        XCTAssertEqual(overview.preview.count, 5)
        XCTAssertTrue(overview.selected.isEmpty)
        overview.skip()
        XCTAssertTrue(overview.preview.isEmpty)
        XCTAssertEqual(overview.nextCount, 5)
        XCTAssertFalse(overview.running)
    }

    func testOpeningThePaneOnlyPreparesThePinnedSelection() async throws {
        _ = NSApplication.shared
        let overview = try fixture()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 350, height: 410),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(
            rootView: BranchOverviewPane(overview: overview) { _ in
                XCTFail("No file was opened")
            })
        host.sizingOptions = []
        window.contentView = host
        window.orderFront(nil)
        for _ in 0..<400 where overview.preview.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(overview.preview.count, 5)
        XCTAssertEqual(overview.selected.count, 5)
        XCTAssertTrue(overview.answers.isEmpty)
        XCTAssertNil(overview.failure)
        XCTAssertNil(overview.currentFile)
        XCTAssertFalse(overview.running)
    }
    func testInterruptedFileCanBeRetriedWithoutLosingCompletedAnswers() async throws {
        let overview = try fixture()
        overview.prepare()
        try await waitForBatch(overview)
        let paths = overview.preview.compactMap { $0.prompt == nil ? nil : $0.path }
        let first = try XCTUnwrap(paths.first)
        let failed = try XCTUnwrap(paths.last)
        for file in paths { overview.setIncluded(file == first || file == failed, path: file) }
        overview.start { prompt in
            if prompt.contains(first) { return "Checked" }
            throw CocoaError(.fileReadUnknown)
        }
        try await waitForBatch(overview)
        XCTAssertNotNil(overview.failure)
        XCTAssertEqual(overview.selected, [failed])
        XCTAssertNil(overview.answers[failed])
        overview.start { prompt in
            XCTAssertTrue(prompt.contains(failed))
            return "Recovered"
        }
        try await waitForBatch(overview)
        XCTAssertNil(overview.failure)
        XCTAssertEqual(overview.answers[first]?.text, "Checked")
        XCTAssertEqual(overview.answers[failed]?.text, "Recovered")
    }
}
