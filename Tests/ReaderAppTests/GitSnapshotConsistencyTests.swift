import Foundation
import XCTest

@testable import ReaderApp

final class GitSnapshotConsistencyTests: XCTestCase {
    private let inspection = GitInspection()
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try git("init", "-q")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func git(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = root
        process.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    @discardableResult
    private func write(_ source: String, to path: String) throws -> URL {
        let file = root.appendingPathComponent(path)
        try Data(source.utf8).write(to: file)
        return file
    }

    func testRawWorkingCopyStateMatchesDisplayedBytes() async throws {
        let guide = try write("first\nsecond\n", to: "Guide.md")
        let notes = try write("before\n", to: "Notes.md")
        _ = try write("*.md text eol=lf\n", to: ".gitattributes")
        try git("add", ".")
        try git("commit", "-qm", "base")
        try git("update-index", "--assume-unchanged", "Notes.md")
        try Data("first\r\nsecond\r\n".utf8).write(to: guide)
        try Data("after\n".utf8).write(to: notes)
        let index = root.appendingPathComponent(".git/index")
        let config = root.appendingPathComponent(".git/config")
        let indexBefore = try Data(contentsOf: index)
        let configBefore = try Data(contentsOf: config)

        let files = try await inspection.changes(in: root)
        XCTAssertEqual(files.map(\.path), ["Guide.md", "Notes.md"])
        XCTAssertTrue(files.allSatisfy { $0.status == .modified })
        let comparison = try await inspection.snapshot(for: guide)
        XCTAssertEqual(comparison.changes, files)
        XCTAssertEqual(comparison.change.status, .modified)
        XCTAssertEqual(comparison.old, Data("first\nsecond\n".utf8))
        XCTAssertEqual(comparison.new, Data("first\r\nsecond\r\n".utf8))
        XCTAssertTrue(comparison.diff.contains("@@"))
        let hidden = try await inspection.snapshot(for: notes)
        XCTAssertEqual(hidden.changes, files)
        XCTAssertEqual(hidden.old, Data("before\n".utf8))
        XCTAssertEqual(hidden.new, Data("after\n".utf8))
        XCTAssertEqual(try Data(contentsOf: index), indexBefore)
        XCTAssertEqual(try Data(contentsOf: config), configBefore)
        try FileManager.default.removeItem(at: notes)
        let removed = try await inspection.changes(in: root)
        XCTAssertEqual(removed.map(\.status), [.modified, .deleted])
        let missing = try await inspection.snapshot(for: notes)
        XCTAssertEqual(missing.changes, removed)
        XCTAssertNil(missing.new)
    }

    func testRecognizedRenameAndRecreatedSourceUseNetStatus() async throws {
        let original = try write("same passage\n", to: "Old.md")
        let destination = root.appendingPathComponent("New.md")
        try git("add", ".")
        try git("commit", "-qm", "base")
        try git("mv", "Old.md", "New.md")

        let rename = try await inspection.snapshot(for: destination)
        XCTAssertEqual(rename.change.status, .renamed)
        XCTAssertEqual(rename.change.oldPath, "Old.md")
        XCTAssertEqual(rename.old, rename.new)
        let earlier = try await inspection.snapshot(for: original)
        XCTAssertEqual(earlier.changes, rename.changes)
        XCTAssertEqual(earlier.change.status, .deleted)
        XCTAssertEqual(earlier.old, rename.old)
        XCTAssertNil(earlier.new)

        try Data("same passage\n".utf8).write(to: original)
        let restored = try await inspection.snapshot(for: original)
        XCTAssertEqual(restored.change.status, .clean)
        XCTAssertEqual(restored.changes.map(\.path), ["New.md"])
        XCTAssertEqual(restored.changes.first?.status, .added)
        let addition = try await inspection.snapshot(for: destination)
        XCTAssertNil(addition.old)
        XCTAssertEqual(addition.change.status, .added)
        XCTAssertEqual(addition.changes, restored.changes)

        try Data("edited original\n".utf8).write(to: original)
        let modified = try await inspection.snapshot(for: original)
        XCTAssertEqual(modified.changes.map(\.status), [.added, .modified])
        XCTAssertEqual(modified.old, Data("same passage\n".utf8))
        XCTAssertEqual(modified.new, Data("edited original\n".utf8))
    }

    func testCaseOnlyRenameDoesNotTreatDestinationAsARecreatedSource() async throws {
        let original = try write("same passage\n", to: "Guide.md")
        try git("add", ".")
        try git("commit", "-qm", "base")
        try git("mv", "Guide.md", "temporary.md")
        try git("mv", "temporary.md", "guide.md")
        let destination = root.appendingPathComponent("guide.md")

        let rename = try await inspection.snapshot(for: destination)
        XCTAssertEqual(rename.change.status, .renamed)
        XCTAssertEqual(rename.change.oldPath, "Guide.md")
        XCTAssertEqual(rename.changes, [rename.change])
        let earlier = try await inspection.snapshot(for: original)
        XCTAssertEqual(earlier.change.status, .deleted)
        XCTAssertEqual(earlier.old, rename.old)
        XCTAssertNil(earlier.new)
        XCTAssertEqual(earlier.changes, rename.changes)
    }

    func testEmptySnapshotsRemainDistinctFromAbsentVersions() async throws {
        let deleted = try write("", to: "Deleted.md")
        let clean = try write("", to: "Clean.md")
        try git("add", ".")
        try git("commit", "-qm", "base")
        try FileManager.default.removeItem(at: deleted)
        let added = try write("", to: "Added.md")

        let unchanged = try await inspection.snapshot(for: clean)
        XCTAssertEqual(unchanged.change.status, .clean)
        XCTAssertEqual(unchanged.old, Data())
        XCTAssertEqual(unchanged.new, Data())
        XCTAssertEqual(unchanged.diff, "")
        let removal = try await inspection.snapshot(for: deleted)
        XCTAssertEqual(removal.change.status, .deleted)
        XCTAssertEqual(removal.old, Data())
        XCTAssertNil(removal.new)
        XCTAssertTrue(removal.diff.contains("+++ /dev/null"))
        let addition = try await inspection.snapshot(for: added)
        XCTAssertEqual(addition.change.status, .untracked)
        XCTAssertNil(addition.old)
        XCTAssertEqual(addition.new, Data())
        XCTAssertTrue(addition.diff.contains("--- /dev/null"))
        XCTAssertEqual(addition.changes, removal.changes)
    }

    func testModeOnlyChangeAndSparseCheckoutPath() async throws {
        let guide = try write("unchanged text\n", to: "Guide.md")
        let sparse = try write("sparse text\n", to: "Sparse.md")
        try git("add", ".")
        try git("commit", "-qm", "base")
        try git("config", "core.filemode", "true")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: guide.path)
        try git("update-index", "--skip-worktree", "Sparse.md")
        try FileManager.default.removeItem(at: sparse)

        let result = try await inspection.snapshot(for: guide)
        XCTAssertEqual(result.change.status, .modified)
        XCTAssertEqual(result.old, result.new)
        XCTAssertEqual(result.changes, [result.change])
        XCTAssertEqual(result.diff, "--- a/Guide.md\n+++ b/Guide.md\n")
        do {
            _ = try await inspection.snapshot(for: sparse)
            XCTFail("Expected intentionally absent sparse-checkout file to be unavailable")
        } catch GitInspectionError.unsupported {}
    }

    func testBranchContextPinsSourceAndUsesRepositoryPaths() async throws {
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("docs"), withIntermediateDirectories: false)
        let guide = try write("shared\n", to: "docs/Guide.md")
        try git("add", ".")
        try git("commit", "-qm", "base")
        try git("branch", "-M", "main")
        try git("checkout", "-qb", "review")
        try Data("committed review\n".utf8).write(to: guide)
        try git("add", ".")
        try git("commit", "-qm", "review")

        // A committed document's working directory can be replaced by a symlink.
        try FileManager.default.removeItem(at: root.appendingPathComponent("docs"))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("other"), withIntermediateDirectories: false)
        _ = try write("unrelated disk file\n", to: "other/Guide.md")
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("docs"),
            withDestinationURL: root.appendingPathComponent("other"))
        let context = try await inspection.comparisonOptions(for: guide, root: root)
        XCTAssertEqual(context.source, "review")
        XCTAssertNotNil(context.sourceCommit)
        let symlinked = try await inspection.snapshot(
            for: guide, baseline: .branch("refs/heads/main"), context: context)
        XCTAssertEqual(symlinked.change.path, "docs/Guide.md")
        XCTAssertEqual(symlinked.new, Data("committed review\n".utf8))
        let working = try await inspection.snapshot(for: guide, context: context)
        XCTAssertEqual(working.change.status, .deleted)
        XCTAssertNil(working.new)
        XCTAssertEqual(working.old, Data("committed review\n".utf8))
        try git("checkout", "-qf", "main")
        let snapshot = try await inspection.snapshot(for: guide, baseline: .branch("refs/heads/main"), context: context)
        XCTAssertEqual(snapshot.currentCommit, context.sourceCommit)
        XCTAssertEqual(snapshot.change.path, "docs/Guide.md")
        XCTAssertEqual(snapshot.old, Data("shared\n".utf8))
        XCTAssertEqual(snapshot.new, Data("committed review\n".utf8))
        XCTAssertEqual(snapshot.changes, [snapshot.change])
        do {
            _ = try await inspection.snapshot(for: guide, context: context)
            XCTFail("Expected stale working-tree checkout to be rejected")
        } catch GitInspectionError.failed {}
        do {
            _ = try await inspection.snapshot(for: guide, baseline: .branch("refs/heads/review~1"))
            XCTFail("Expected branch names to reject revision expressions")
        } catch GitInspectionError.branchUnavailable {}
    }

    func testSaveDuringStatusReadKeepsCapturedSelectionConsistent() async throws {
        let guide = try write("base\n", to: "Guide.md")
        try git("add", ".")
        try git("commit", "-qm", "base")
        let wrapper = try write(
            """
            #!/bin/sh
            for arg in "$@"; do
                if [ "$arg" = diff ] && [ -f Guide.md ]; then
                    printf 'saved during inspection\\n' > Guide.md
                    break
                fi
            done
            exec /usr/bin/git "$@"
            """, to: "inspection-git")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
        let result = try await GitInspection(executable: wrapper).snapshot(for: guide)
        XCTAssertEqual(result.change.status, .clean)
        XCTAssertEqual(result.old, Data("base\n".utf8))
        XCTAssertEqual(result.new, result.old)
        XCTAssertFalse(result.changes.contains { $0.path == "Guide.md" })
        XCTAssertEqual(result.diff, "")
        let refreshed = try await inspection.snapshot(for: guide)
        XCTAssertEqual(refreshed.change.status, .modified)
        XCTAssertEqual(refreshed.new, Data("saved during inspection\n".utf8))
    }
}

extension GitSnapshotConsistencyTests {
    @MainActor
    func testOverviewPinsEachDocumentAndIgnoresLaterWorkingChanges() async throws {
        let plan = try write("Wait 30 seconds.\n", to: "Plan.md")
        try write("Roll back manually.\n", to: "Steps.md")
        try write("Before\n", to: "Large.md")
        try git("add", ".")
        try git("commit", "-qm", "base")
        try git("branch", "-M", "main")
        try git("checkout", "-qb", "review")
        try write("Wait 90 seconds.\n", to: "Plan.md")
        try write("Roll back automatically.\n", to: "Steps.md")
        try write(String(repeating: "large ", count: 1200), to: "Large.md")
        try write("Private code", to: "ignored.swift")
        try git("add", ".")
        try git("commit", "-qm", "review")
        let snapshot = try await inspection.snapshot(for: plan, baseline: .branch("refs/heads/main"))
        XCTAssertEqual(snapshot.targetCommit, snapshot.baseCommit)
        try write("Never put this in the request", to: "Plan.md")
        let overview = BranchOverview()
        overview.update(snapshot)
        XCTAssertEqual(overview.nextCount, 3)
        overview.start { _ in
            XCTFail("No batch has been previewed")
            return ""
        }
        XCTAssertFalse(overview.running)
        overview.prepare()
        try await waitForOverview(overview)
        let approved = overview.preview.compactMap(\.prompt)
        XCTAssertEqual(overview.preview.count, 3)
        XCTAssertEqual(approved.count, overview.preview.count)
        XCTAssertTrue(overview.answers.isEmpty)
        overview.stop()
        XCTAssertTrue(overview.preview.isEmpty)
        overview.prepare()
        try await waitForOverview(overview)
        XCTAssertEqual(approved, overview.preview.compactMap(\.prompt))
        overview.start { prompt in
            XCTAssertTrue(approved.contains(prompt))
            XCTAssertFalse(prompt.contains("Never put this"))
            XCTAssertFalse(prompt.contains("Private code"))
            if prompt.contains("Large.md") {
                XCTAssertTrue(prompt.contains(String(repeating: "large ", count: 1200)))
                XCTAssertFalse(prompt.contains("Plan.md"))
                XCTAssertFalse(prompt.contains("Steps.md"))
                throw AppleAssistant.Failure.context
            }
            XCTAssertFalse(prompt.contains("large large"))
            if prompt.contains("Plan.md") {
                XCTAssertTrue(prompt.contains("-Wait 30 seconds."))
                XCTAssertTrue(prompt.contains("+Wait 90 seconds."))
                XCTAssertFalse(prompt.contains("Steps.md"))
                return "30 → 90 seconds"
            }
            XCTAssertTrue(prompt.contains("Steps.md"))
            XCTAssertFalse(prompt.contains("Wait 90 seconds"))
            return "Automatic rollback"
        }
        try await waitForOverview(overview)
        XCTAssertEqual(overview.answers["Plan.md"]?.text, "30 → 90 seconds")
        XCTAssertEqual(overview.answers["Steps.md"]?.text, "Automatic rollback")
        XCTAssertEqual(overview.answers["Large.md"]?.generated, false)
        XCTAssertEqual(overview.nextCount, 0)
        overview.update(snapshot)
        XCTAssertEqual(overview.answers.count, 3)
        var moved = snapshot
        moved.targetCommit = snapshot.currentCommit
        overview.update(moved)
        XCTAssertTrue(overview.answers.isEmpty)
        overview.prepare()
        try await waitForOverview(overview)
        overview.start { _ in throw AppleAssistant.Failure.unavailable }
        try await waitForOverview(overview)
        XCTAssertEqual(overview.failure, AppleAssistant.Failure.unavailable.message)
        overview.prepare()
        try await waitForOverview(overview)
        overview.start { _ in "stale" }
        overview.stop()
        XCTAssertFalse(overview.running)
        overview.reset()
        XCTAssertNil(overview.revision)
        XCTAssertTrue(overview.answers.isEmpty)
        XCTAssertNil(overview.failure)
    }

    @MainActor
    private func waitForOverview(_ overview: BranchOverview) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(8))
        while overview.running && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(overview.running)
    }
}
