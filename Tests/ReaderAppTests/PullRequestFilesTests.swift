import Foundation
import XCTest
@testable import ReaderApp

final class PullRequestFilesTests: XCTestCase {
    private let inspection = GitInspection()
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    @discardableResult
    private func git(_ arguments: String...) throws -> String {
        let identity = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"]
        let result = try inspection.run(identity + arguments, in: root)
        return String(decoding: result, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    private func write(_ name: String) throws {
        try Data(name.utf8).write(to: root.appendingPathComponent(name))
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try git("init", "-q", "-b", "main")
        try write("Old.md")
        try git("add", ".")
        try git("commit", "-qm", "Common ancestor")
        try git("branch", "topic")
        try write("Target only.md")
        try git("add", ".")
        try git("commit", "-qm", "Target moved")
        try git("checkout", "-q", "topic")
        try git("rm", "-q", "Old.md")
        try write("Plan.md")
        try write("Other.txt")
        try git("add", ".")
        try git("commit", "-qm", "PR")
        try git("checkout", "-qb", "unrelated", "main")
        try write("Local.md")
        try git("add", ".")
    }

    func testFolderUsesOnlyCommittedMarkdownSinceBranchPoint() async throws {
        let base = try git("rev-parse", "main")
        let head = try git("rev-parse", "topic")
        let files = try await inspection.pullRequestFiles(in: root, base: base, head: head)
        XCTAssertEqual(files.map(\.path), ["Old.md", "Plan.md"])
        XCTAssertEqual(files.map(\.status), [.deleted, .added])
        let empty = try await inspection.pullRequestFiles(in: root, base: head, head: head)
        XCTAssertTrue(empty.isEmpty)

        for invalid in ["main", "--all", String(base.prefix(12)), String(repeating: "g", count: 40)] {
            do {
                _ = try await inspection.pullRequestFiles(in: root, base: invalid, head: head)
                XCTFail("Accepted invalid target \(invalid)")
            } catch GitInspectionError.unsupported {}
        }
        try git("commit", "-qm", "Moved checkout")
        let after = try await inspection.pullRequestFiles(in: root, base: base, head: head)
        XCTAssertEqual(after, files)
    }

    func testExplicitPairReadsRemoteSourceAndLocalTargetWithoutSwitchingCheckout() async throws {
        let file = root.appendingPathComponent("Plan.md")
        try git("update-ref", "refs/remotes/origin/topic", "topic")
        let source = GitComparisonBranch(ref: "refs/remotes/origin/topic", name: "origin/topic", isRemote: true)
        let target = GitComparisonBranch(ref: "refs/heads/main", name: "main", isRemote: false)
        let context = try await inspection.comparisonOptions(for: file)
        let index = root.appendingPathComponent(".git/index")
        let before = try Data(contentsOf: index)
        let snapshot = try await inspection.snapshot(
            for: file, baseline: .pair(source: source, target: target), context: context)
        XCTAssertEqual(snapshot.baseCommit, try git("rev-parse", "topic~1"))
        XCTAssertEqual(snapshot.currentCommit, try git("rev-parse", "topic"))
        XCTAssertEqual(snapshot.targetCommit, try git("rev-parse", "main"))
        XCTAssertEqual(snapshot.new, Data("Plan.md".utf8))
        XCTAssertNil(snapshot.old)
        XCTAssertEqual(snapshot.changes.map(\.path), ["Old.md", "Plan.md"])
        XCTAssertEqual(try git("symbolic-ref", "HEAD"), "refs/heads/unrelated")
        XCTAssertEqual(try Data(contentsOf: index), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

        try git("update-ref", source.ref, "main")
        let refreshed = try await inspection.snapshot(for: file, baseline: .pair(source: source, target: target))
        XCTAssertEqual(refreshed.currentCommit, snapshot.targetCommit)
        XCTAssertTrue(refreshed.changes.isEmpty)
    }

    func testPinnedPairSurvivesMissingOrMovedRefsAndRejectsFallbacks() async throws {
        let file = root.appendingPathComponent("Plan.md")
        let head = try git("rev-parse", "topic")
        let base = try git("rev-parse", "main")
        let source = GitComparisonBranch(ref: "refs/pull/42/head", name: "PR #42", isRemote: true, pinnedCommit: head)
        let target = GitComparisonBranch(ref: "HEAD", name: "Detached", isRemote: false, pinnedCommit: base)
        try git("branch", "-f", "topic", "main")
        try git("commit", "-qm", "Moved checkout")
        let pair = GitComparisonBaseline.pair(source: source, target: target)
        let snapshot = try await inspection.snapshot(for: file, baseline: pair)
        XCTAssertEqual(snapshot.currentCommit, head)
        XCTAssertEqual(snapshot.targetCommit, base)
        XCTAssertEqual(snapshot.new, Data("Plan.md".utf8))

        for ref in ["HEAD", "refs/pull/42/head", "refs/heads/main~1", "refs/heads/main\0bad"] {
            let invalid = GitComparisonBranch(ref: ref, name: "Invalid", isRemote: false)
            do {
                _ = try await inspection.snapshot(for: file, baseline: .pair(source: invalid, target: target))
                XCTFail("Accepted invalid ref \(ref)")
            } catch GitInspectionError.branchUnavailable {}
        }
        var invalid = source
        invalid.pinnedCommit = try git("rev-parse", "main^{tree}")
        do {
            _ = try await inspection.snapshot(for: file, baseline: .pair(source: invalid, target: target))
            XCTFail("A tree object is not a commit")
        } catch GitInspectionError.branchUnavailable {}
    }
}
