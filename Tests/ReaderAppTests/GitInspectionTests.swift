import AppKit
import Foundation
import ReaderRendering
import XCTest

@testable import ReaderApp

final class GitInspectionTests: XCTestCase {
    private let inspection = GitInspection()
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try git("init", "-q")
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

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

    func testLocalOnlyNestedCheckoutCannotUseParentGitHubOrigin() async throws {
        try git("remote", "add", "origin", "https://github.com/editor/docs.git")
        try git("init", "-q", "Atlas")
        let nested = root.appendingPathComponent("Atlas", isDirectory: true)
        let docs = nested.appendingPathComponent("Operations/Runbooks", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        XCTAssertEqual(GitInspection.root(containing: docs), nested)
        let options = try await inspection.comparisonOptions(for: docs.appendingPathComponent("rollout.md"))
        XCTAssertEqual(options.root, nested)
        let client = GitHubReviewClient(root: nested)
        let local = try? await client.origin()
        XCTAssertNil(local)
        try git("-C", "Atlas", "remote", "add", "origin", "git@github.com:editor/Atlas.git")
        let origin = try await client.origin()
        XCTAssertEqual(origin, "editor/Atlas")
        try git("-C", "Atlas", "remote", "set-url", "--add", "origin", "git@github.com:someone/other.git")
        let ambiguous = try? await client.origin()
        XCTAssertNil(ambiguous)
        try FileManager.default.removeItem(at: nested.appendingPathComponent(".git"))
        let stale = try? await client.origin()
        XCTAssertNil(stale, "A cached client must never silently use the parent remote")
        XCTAssertThrowsError(try inspection.run(["rev-parse", "--show-toplevel"], in: nested))
        try FileManager.default.createSymbolicLink(
            at: nested.appendingPathComponent(".git"), withDestinationURL: root.appendingPathComponent(".git"))
        XCTAssertNil(GitInspection.root(containing: docs))
        let redirected = try? await client.origin()
        XCTAssertNil(redirected)
    }

    @MainActor
    func testLocalGitCommandsStayAvailableWhileOriginChanges() async throws {
        _ = NSApplication.shared
        let doc = root.appendingPathComponent("README.md")
        try Data("# Atlas".utf8).write(to: doc)
        let reader = try ReaderWindow(url: doc)
        defer { reader.close() }
        func verify(gitHub: Bool) {
            let menu = NSMenu()
            reader.populateReviewMenu(menu)
            XCTAssertNotNil(menu.item(withTitle: guidanceString("Review Changed Files")))
            let open = menu.item(withTitle: PullRequestWorkspace.Action.open.title)
            XCTAssertEqual(open != nil, gitHub)
            if let open {
                XCTAssertEqual(open.keyEquivalent, "p")
                XCTAssertEqual(open.keyEquivalentModifierMask, [.shift, .command])
            }
            XCTAssertEqual(menu.item(withTitle: PullRequestWorkspace.Action.create.title) != nil, gitHub)
            XCTAssertEqual(menu.item(withTitle: PullRequestWorkspace.Action.comments.title) != nil, gitHub)
            XCTAssertEqual(menu.item(withTitle: pullRequestString("createFromFiles")) != nil, gitHub)
            let destinations =
                reader.window?.toolbar?.items.first {
                    $0.itemIdentifier == ReaderToolbar.workspaceID
                } as? NSToolbarItemGroup
            XCTAssertEqual(
                destinations?.subitems.contains { $0.label == ReaderWorkspaceDestination.reviews.title }, gitHub)
            XCTAssertEqual(destinations?.selectedIndex, 0)
        }
        try await waitForReview { reader.changedFiles[doc.path] != nil }
        verify(gitHub: false)
        try git("remote", "add", "origin", "https://github.com/editor/atlas.git")
        reader.refreshChanges(nil)
        try await waitForReview { reader.gitHubOrigin == "editor/atlas" }
        verify(gitHub: true)
        try git("remote", "set-url", "origin", "https://example.invalid/editor/atlas.git")
        reader.refreshChanges(nil)
        try await waitForReview { !reader.canReviewGitHub }
        verify(gitHub: false)
    }

    func testOtherFileBadgesStayOutOfReviewAndRespectBaseline() async throws {
        let doc = root.appendingPathComponent("Guide.md")
        let code = root.appendingPathComponent("Server.swift")
        let diagram = root.appendingPathComponent("Queue.mmd")
        try Data("Before".utf8).write(to: doc)
        try Data("let count = 2".utf8).write(to: code)
        try git("add", ".")
        try git("commit", "-qm", "base")
        try git("branch", "base")
        try Data("After".utf8).write(to: doc)
        try Data("let count = 3".utf8).write(to: code)
        try git("commit", "-qam", "changes")
        try Data("flowchart TD".utf8).write(to: diagram)
        try FileManager.default.removeItem(at: code)
        let project = try await inspection.projectChanges(in: root)
        XCTAssertEqual(project.other, [diagram.path: .untracked, code.path: .deleted])
        XCTAssertTrue(project.markdown.isEmpty)
        let snapshot = try await inspection.snapshot(for: doc, baseline: .branch("refs/heads/base"))
        XCTAssertEqual(snapshot.changes.map(\.url), [doc])
        XCTAssertEqual(snapshot.otherChanges, [code.path: .modified])
    }

    func testPersonalIgnoreRulesApplyToChangesAndUnsupportedRulesDoNotHideThem() async throws {
        let home = root.appendingPathComponent(".home")
        let settings = home.appendingPathComponent(".config/git")
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        try Data("*.private.md\n".utf8).write(to: settings.appendingPathComponent("ignore"))
        for name in ["Diary.private.md", "Guide.md"] {
            try Data("# Note".utf8).write(to: root.appendingPathComponent(name))
        }
        let git = GitInspection(user: .init(home: home, xdg: nil))
        let visible = try await git.projectChanges(in: root)
        XCTAssertEqual(visible.markdown.map(\.path), ["Guide.md"])
        try Data("[core]\nexcludesFile = relative/ignore\n".utf8).write(
            to: home.appendingPathComponent(".gitconfig"))
        let fallback = try await git.projectChanges(in: root)
        XCTAssertEqual(fallback.markdown.map(\.path), ["Diary.private.md", "Guide.md"])
    }

    func testNetEditsIgnoreIndexOnlyDifferences() async throws {
        let file = root.appendingPathComponent("-README [one].md")
        try Data("base\n".utf8).write(to: file)
        try git("add", ".")
        try git("commit", "-qm", "base")
        try git("config", "diff.external", "/usr/bin/false")
        try Data("index\n".utf8).write(to: file)
        try git("add", ".")
        try Data("*.md filter=verify".utf8).write(to: root.appendingPathComponent(".gitattributes"))
        try git("config", "filter.verify.clean", "touch invoked && cat")
        try Data("working\n".utf8).write(to: file)
        let index = root.appendingPathComponent(".git/index")
        let bytes = try Data(contentsOf: index)
        let result = try await inspection.snapshot(for: file)
        XCTAssertNotNil(result.baseCommit)
        XCTAssertNil(result.currentCommit)
        XCTAssertNil(result.targetCommit)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("invoked").path))
        XCTAssertEqual(result.changes, [result.change])
        XCTAssertEqual(result.change.status, .modified)
        XCTAssertEqual(result.old, Data("base\n".utf8))
        XCTAssertEqual(result.new, Data("working\n".utf8))
        XCTAssertTrue(result.diff.contains("-base\n+working"))
        XCTAssertEqual(try Data(contentsOf: index), bytes)
        try Data("base\n".utf8).write(to: file)
        let clean = try await inspection.snapshot(for: file)
        XCTAssertEqual(clean.change.status, .clean)
        XCTAssertEqual(clean.diff, "")
    }

    func testNewRepositoryAndDeletedDirectory() async throws {
        let docs = root.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: false)
        let file = docs.appendingPathComponent("文.markdown")
        try Data("text".utf8).write(to: file)
        try Data().write(to: root.appendingPathComponent("ignored.txt"))
        let untracked = try await inspection.snapshot(for: file)
        XCTAssertNil(untracked.baseCommit)
        XCTAssertNil(untracked.currentCommit)
        XCTAssertEqual(untracked.change.status, .untracked)
        XCTAssertNil(untracked.old)
        XCTAssertTrue(untracked.diff.contains("+text"))
        try git("add", ".")
        let added = try await inspection.changes(in: docs)
        XCTAssertEqual(added.map(\.path), ["docs/文.markdown"])
        XCTAssertEqual(added.first?.status, .added)
        try git("commit", "-qm", "base")
        try FileManager.default.removeItem(at: docs)
        let deleted = try await inspection.snapshot(for: file)
        XCTAssertEqual(deleted.change.status, .deleted)
        XCTAssertNil(deleted.new)
        XCTAssertTrue(deleted.diff.contains("-text"))
    }

    func testLinkedWorktreeAndRename() async throws {
        let file = root.appendingPathComponent("old.md")
        try Data("body".utf8).write(to: file)
        try git("add", ".")
        try git("commit", "-qm", "base")
        let linked = root.appendingPathComponent("linked")
        try git("worktree", "add", "-q", "--detach", linked.path)
        try git("remote", "add", "origin", "git@github.com:editor/linked.git")
        let origin = try await GitHubReviewClient(root: linked).origin()
        XCTAssertEqual(origin, "editor/linked")
        try git("-C", linked.path, "mv", "old.md", "other.md")
        let result = try await inspection.snapshot(for: linked.appendingPathComponent("other.md"))
        XCTAssertEqual(result.change.status, .renamed)
        XCTAssertEqual(result.change.oldPath, "old.md")
        XCTAssertEqual(result.old, result.new)
    }

    func testRawCommitContentIsIndependentOfLocalReplacementRefs() async throws {
        let file = root.appendingPathComponent("Guide.md")
        try Data("first version\n".utf8).write(to: file)
        try git("add", ".")
        try git("commit", "-qm", "base")
        try Data("current version\n".utf8).write(to: file)
        try git("commit", "-qam", "current")
        try git("replace", "HEAD", "HEAD^")
        let snapshot = try await inspection.snapshot(for: file)
        XCTAssertEqual(snapshot.change.status, .clean)
        XCTAssertEqual(snapshot.old, Data("current version\n".utf8))
    }

    func testWorkingFileSharesTheGitObjectByteLimit() throws {
        let file = root.appendingPathComponent("Guide.md")
        let limited = GitInspection(outputLimit: 4)
        try Data("text".utf8).write(to: file)
        XCTAssertEqual(try limited.reviewText(at: file), "text")
        try Data("extra".utf8).write(to: file)
        XCTAssertThrowsError(try limited.reviewText(at: file)) { error in
            guard case GitInspectionError.unsupported = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testOutsideRepository() async throws {
        let outside = root.deletingLastPathComponent()
        do {
            _ = try await inspection.changes(in: outside)
            XCTFail("Expected no repository")
        } catch GitInspectionError.notRepository {}
    }

    func testBranchReviewUsesSharedHistoryAndCommittedFiles() async throws {
        let guide = root.appendingPathComponent("Guide.md")
        let original = root.appendingPathComponent("Old guide.md")
        let renamed = root.appendingPathComponent("New guide.md")
        let removed = root.appendingPathComponent("Removed.md")
        let added = root.appendingPathComponent("Added.md")
        try Data("shared wording\n".utf8).write(to: guide)
        try Data("moved guide\n".utf8).write(to: original)
        try Data("former content\n".utf8).write(to: removed)
        try git("add", ".")
        try git("commit", "-qm", "common ancestor")
        try git("branch", "-M", "main")
        try git("branch", "docs/review")
        try Data("target wording\n".utf8).write(to: guide)
        try Data("target only\n".utf8).write(to: root.appendingPathComponent("Target only.md"))
        try git("add", ".")
        try git("commit", "-qm", "advance target branch")
        try git("update-ref", "refs/remotes/origin/main", "refs/heads/main")
        try git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
        try git("checkout", "-q", "docs/review")
        try Data("committed review wording\n".utf8).write(to: guide)
        try Data("new committed page\n".utf8).write(to: added)
        try git("mv", original.lastPathComponent, renamed.lastPathComponent)
        try git("rm", "-q", removed.lastPathComponent)
        try git("add", ".")
        try git("commit", "-qm", "review changes")

        try Data("staged local wording\n".utf8).write(to: guide)
        try git("add", guide.lastPathComponent)
        let local = Data("working local wording\n".utf8)
        let recreated = Data("locally recreated page\n".utf8)
        try local.write(to: guide)
        try recreated.write(to: removed)
        try FileManager.default.removeItem(at: added)
        let index = root.appendingPathComponent(".git/index")
        let indexBefore = try Data(contentsOf: index)

        let options = try await inspection.comparisonOptions(for: guide)
        XCTAssertEqual(options.root.path, root.path)
        XCTAssertEqual(options.source, "docs/review")
        XCTAssertTrue(options.branches.contains { $0.ref == "refs/heads/main" && $0.name == "main" && !$0.isRemote })
        XCTAssertTrue(
            options.branches.contains {
                $0.ref == "refs/remotes/origin/main" && $0.name == "origin/main" && $0.isRemote
            })
        XCTAssertFalse(options.branches.contains { $0.ref == "refs/remotes/origin/HEAD" })

        let comparison = try await inspection.snapshot(for: guide, baseline: .branch("refs/heads/main"))
        let baseRevision = try XCTUnwrap(comparison.baseCommit)
        let currentRevision = try XCTUnwrap(comparison.currentCommit)
        let targetRevision = try XCTUnwrap(comparison.targetCommit)
        XCTAssertNotEqual(targetRevision, baseRevision)
        try git("diff", "--quiet", targetRevision, "refs/heads/main")
        XCTAssertNotEqual(baseRevision, currentRevision)
        try git("diff", "--quiet", baseRevision, "HEAD^")
        try git("diff", "--quiet", currentRevision, "HEAD")
        XCTAssertEqual(comparison.old, Data("shared wording\n".utf8))
        XCTAssertEqual(comparison.new, Data("committed review wording\n".utf8))
        XCTAssertTrue(comparison.diff.contains("-shared wording\n+committed review wording"))
        XCTAssertEqual(comparison.changes.map(\.path), ["Added.md", "Guide.md", "New guide.md", "Removed.md"])

        let remote = try await inspection.snapshot(for: guide, baseline: .branch("refs/remotes/origin/main"))
        XCTAssertEqual(remote.baseCommit, baseRevision)
        XCTAssertEqual(remote.currentCommit, currentRevision)
        XCTAssertEqual(remote.targetCommit, targetRevision)
        XCTAssertEqual(remote.changes, comparison.changes)
        XCTAssertEqual(remote.diff, comparison.diff)

        let addition = try await inspection.snapshot(for: added, baseline: .branch("refs/heads/main"))
        XCTAssertEqual(addition.change.status, .added)
        XCTAssertNil(addition.old)
        XCTAssertEqual(addition.new, Data("new committed page\n".utf8))
        let deletion = try await inspection.snapshot(for: removed, baseline: .branch("refs/heads/main"))
        XCTAssertEqual(deletion.change.status, .deleted)
        XCTAssertEqual(deletion.old, Data("former content\n".utf8))
        XCTAssertNil(deletion.new)
        let rename = try await inspection.snapshot(for: renamed, baseline: .branch("refs/heads/main"))
        XCTAssertEqual(rename.change.status, .renamed)
        XCTAssertEqual(rename.change.oldPath, original.lastPathComponent)
        XCTAssertEqual(rename.old, rename.new)

        XCTAssertEqual(try Data(contentsOf: index), indexBefore)
        XCTAssertEqual(try Data(contentsOf: guide), local)
        XCTAssertEqual(try Data(contentsOf: removed), recreated)
        XCTAssertFalse(FileManager.default.fileExists(atPath: added.path))
    }

    func testBranchReviewReportsMissingBranchAndUnrelatedHistory() async throws {
        let guide = root.appendingPathComponent("Guide.md")
        try Data("base\n".utf8).write(to: guide)
        try git("add", ".")
        try git("commit", "-qm", "base")
        try git("branch", "-M", "main")
        try git("checkout", "-q", "--orphan", "unrelated")
        try git("commit", "-qm", "unrelated root")
        try git("checkout", "-q", "--detach", "main")

        let options = try await inspection.comparisonOptions(for: guide)
        XCTAssertNil(options.source)
        XCTAssertTrue(options.branches.contains { $0.ref == "refs/heads/main" })
        do {
            _ = try await inspection.snapshot(for: guide, baseline: .branch("refs/heads/unrelated"))
            XCTFail("Expected unrelated histories")
        } catch GitInspectionError.noCommonAncestor {}
        do {
            _ = try await inspection.snapshot(for: guide, baseline: .branch("refs/heads/missing"))
            XCTFail("Expected a missing branch")
        } catch GitInspectionError.branchUnavailable {}
    }

    @MainActor
    func testNativeChangesKeepsReadingSelectionAndUsesBothSnapshots() async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent("Review.md")
        let old = "# Release\n\nKeep the previous version of the map."
        let new = "---\nstatus: draft\n---\n\n# Release\n\nKeep the current version of the map."
        try Data(old.utf8).write(to: file)
        try git("add", ".")
        try git("commit", "-qm", "base")
        try Data(new.utf8).write(to: file)

        let controller = try ReaderWindow(url: file)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(
            split.splitViewItems.compactMap { $0.viewController as? DocumentReviewSession }.first)
        XCTAssertEqual(controller.reader.documentProperties?.items?.first?.key, "status")
        XCTAssertFalse(controller.reader.textView.string.contains("status"))
        let selected = (controller.reader.textView.string as NSString).range(of: "current")
        controller.reader.textView.setSelectedRange(selected)
        controller.toggleChanges(nil)
        for _ in 0..<150 {
            if session.focusedReader !== controller.reader { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.displayMode, .sideBySide)
        session.setDisplayMode(.inline)
        let compared = session.focusedReader
        XCTAssertTrue(session.isActive)
        XCTAssertFalse(compared === controller.reader)
        XCTAssertTrue(compared.textView.string.contains("previous"))
        XCTAssertTrue(compared.textView.string.contains("current"))
        XCTAssertFalse(compared.textView.string.contains("status"))
        XCTAssertTrue(session.hasPropertyChanges)
        let added = (compared.textView.string as NSString).range(of: "current")
        let visibleAddition = try XCTUnwrap(added.location == NSNotFound ? nil : added.location)
        XCTAssertNotNil(
            compared.textView.textStorage?.attribute(.underlineStyle, at: visibleAddition, effectiveRange: nil))
        XCTAssertTrue(controller.reader.textView.string.contains("current"))
        XCTAssertFalse(controller.reader.textView.string.contains("previous"))
        controller.toggleChanges(nil)
        XCTAssertTrue(session.focusedReader === controller.reader)
        XCTAssertEqual(controller.reader.textView.selectedRange(), selected)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), new)
    }

    @MainActor
    func testNativeBranchPickerNavigatesCommittedFilesMissingFromDisk() async throws {
        _ = NSApplication.shared
        let guide = root.appendingPathComponent("Guide.md")
        let offline = root.appendingPathComponent("Offline.md")
        try Data("shared guide\n".utf8).write(to: guide)
        try Data("shared offline page\n".utf8).write(to: offline)
        try git("add", ".")
        try git("commit", "-qm", "common ancestor")
        try git("branch", "-M", "main")
        try git("checkout", "-qb", "docs/review")
        try Data("committed guide\n".utf8).write(to: guide)
        try Data("committed offline page\n".utf8).write(to: offline)
        try git("add", ".")
        try git("commit", "-qm", "review changes")
        try Data("working guide\n".utf8).write(to: guide)
        try FileManager.default.removeItem(at: offline)

        let controller = try ReaderWindow(url: guide)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(
            split.splitViewItems.compactMap { $0.viewController as? DocumentReviewSession }.first)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let base = GitComparisonBaseline.branch("refs/heads/main")
        controller.toggleChanges(nil)
        try await waitForReview {
            session.focusedReader !== controller.reader && session.focusedReader.textView.string.contains("working")
        }
        session.setDisplayMode(.inline)

        let pickers = descendants(of: sidebar.comparisonFooter.view).compactMap { $0 as? NSPopUpButton }
        let picker = try XCTUnwrap(
            pickers.first { popup in
                popup.itemArray.contains { $0.representedObject as? GitComparisonBaseline == base }
            })
        let branch = try XCTUnwrap(picker.itemArray.first { $0.representedObject as? GitComparisonBaseline == base })
        let pick = try XCTUnwrap(picker.action)
        picker.select(branch)
        XCTAssertTrue(NSApp.sendAction(pick, to: picker.target, from: picker))
        try await waitForReview {
            session.focusedReader !== controller.reader && session.focusedReader.textView.string.contains("shared")
        }
        XCTAssertTrue(session.focusedReader.textView.string.contains("committed"))
        XCTAssertFalse(session.focusedReader.textView.string.contains("working"))

        let sidebarViews = descendants(of: sidebar.view)
        let scope = try XCTUnwrap(sidebarViews.compactMap { $0 as? NSPopUpButton }.first)
        scope.selectItem(at: 1)
        let filter = try XCTUnwrap(scope.action)
        XCTAssertTrue(NSApp.sendAction(filter, to: scope.target, from: scope))
        let changes = try XCTUnwrap(
            sidebarViews.compactMap { $0 as? NSOutlineView }.first {
                $0.tableColumns.first?.identifier.rawValue == "repositoryFile"
            })
        let files = sidebar.repositoryNavigation.files
        XCTAssertEqual(changes.numberOfChildren(ofItem: files), 2)
        let offlineRow = try XCTUnwrap(
            (0..<changes.numberOfRows).first { row in
                let cell = changes.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView
                return cell?.textField?.stringValue == offline.lastPathComponent
            })
        changes.selectRowIndexes(IndexSet(integer: offlineRow), byExtendingSelection: false)
        let open = try XCTUnwrap(changes.action)
        XCTAssertTrue(NSApp.sendAction(open, to: changes.target, from: changes))
        try await waitForReview {
            controller.documentURL == offline && session.focusedReader !== controller.reader
        }
        XCTAssertTrue(session.focusedReader.textView.string.contains("offline page"))
        XCTAssertTrue(session.focusedReader.textView.string.contains("committed"))
        XCTAssertEqual(picker.selectedItem?.representedObject as? GitComparisonBaseline, base)
        XCTAssertNil(controller.editor)
        XCTAssertFalse(FileManager.default.fileExists(atPath: offline.path))

        controller.goBack(nil)
        try await waitForReview {
            controller.documentURL == guide && session.focusedReader !== controller.reader
        }
        let working = try XCTUnwrap(
            picker.itemArray.first {
                $0.representedObject as? GitComparisonBaseline == .workingTree
            })
        picker.select(working)
        XCTAssertTrue(NSApp.sendAction(pick, to: picker.target, from: picker))
        try await waitForReview {
            session.focusedReader !== controller.reader && session.focusedReader.textView.string.contains("working")
        }
        XCTAssertFalse(session.focusedReader.textView.string.contains("shared"))
        controller.toggleChanges(nil)
        XCTAssertTrue(session.focusedReader === controller.reader)
        XCTAssertTrue(controller.reader.textView.string.contains("working guide"))
    }

    @MainActor
    func testIndependentReviewModesPreserveSnapshotsAndSynchronizeScrolling() async throws {
        _ = NSApplication.shared
        let guide = root.appendingPathComponent("Guide.md")
        let next = root.appendingPathComponent("Next.md")
        let repeated = (0..<35).map {
            "Paragraph \($0) describes a distinct working procedure and enough text for wrapping.\n\n"
        }.joined()
        let inserted = (0..<12).map { "New instruction \($0) should appear only in the current revision.\n\n" }.joined()
        let old = "# Guide\n\n" + repeated + "## Earlier wording\n\n" + repeated + "## Finish\n\n" + repeated
        let new = "# Guide\n\n" + repeated + "## Updated wording\n\n" + inserted + repeated + "## Finish\n\n" + repeated
        try Data(old.utf8).write(to: guide)
        try Data("# Next\n\nEarlier text\n".utf8).write(to: next)
        try git("add", ".")
        try git("commit", "-qm", "base")
        try Data(new.utf8).write(to: guide)
        try Data("# Next\n\nCurrent text\n".utf8).write(to: next)
        let controller = try ReaderWindow(url: guide)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 1200, height: 760))
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        controller.toggleChanges(nil)
        try await waitForReview { session.isReady }
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(session.renderMode, .rendered)
        XCTAssertEqual(session.displayMode, .sideBySide)
        XCTAssertFalse(session.focusedReader.textView.string.contains("Earlier wording"))
        XCTAssertTrue(session.focusedReader.textView.string.contains("Updated wording"))

        let path = try XCTUnwrap(window.toolbar?.items.compactMap { $0.view as? ReaderBreadcrumb }.first)
        let accessory = try XCTUnwrap(split.splitViewItems[1].topAlignedAccessoryViewControllers.first?.view)
        let modeControl = try XCTUnwrap(
            descendants(of: accessory).compactMap { $0 as? NSSegmentedControl }
                .first { $0.accessibilityLabel() == reviewControlsString("reviewControls.layout") })
        let pathFrame = session.view.convert(path.bounds, from: path)
        let modeFrame = session.view.convert(modeControl.bounds, from: modeControl)
        XCTAssertFalse(path.visibleRect.isEmpty)
        XCTAssertFalse(pathFrame.intersects(modeFrame))
        let header = try XCTUnwrap(
            ([accessory] + descendants(of: accessory)).compactMap { $0 as? ComparisonHeader }.first)
        let group = try XCTUnwrap(
            descendants(of: header).first { $0 is NSGlassEffectView && modeControl.isDescendant(of: $0) })
        XCTAssertEqual(group.convert(group.bounds, to: header).midX, header.bounds.midX, accuracy: 1)

        let modes = controller.fileBar.modes
        XCTAssertTrue(modes.isDescendant(of: accessory))
        XCTAssertEqual(modes.selectedSegment, 2)
        XCTAssertFalse(modes.visibleRect.isEmpty)
        let fileControls = modes.convert(modes.bounds, to: header)
        for choice in descendants(of: header).compactMap({ $0 as? NSSegmentedControl })
        where choice !== modes && !choice.isHiddenOrHasHiddenAncestor {
            XCTAssertFalse(fileControls.intersects(choice.convert(choice.bounds, to: header)))
        }
        try await captureExploreWindow(window, named: "file-bar-comparison")

        func selectSegment(_ key: String, _ index: Int, revision: String? = nil) throws {
            let label = (revision.map { localized($0) + " · " } ?? "") + reviewControlsString(key)
            let control = try XCTUnwrap(
                descendants(of: accessory).compactMap { $0 as? NSSegmentedControl }
                    .first { $0.accessibilityLabel() == label && !$0.isHiddenOrHasHiddenAncestor })
            control.selectedSegment = index
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        try selectSegment("reviewControls.layout", 0)
        XCTAssertTrue(session.focusedReader.textView.string.contains("Earlier wording"))
        try selectSegment("reviewControls.layout", 1)
        XCTAssertEqual(session.renderMode, .rendered)
        XCTAssertEqual(session.displayMode, .sideBySide)
        let current = session.focusedReader
        let prior = try XCTUnwrap(
            descendants(of: session.view).compactMap { $0 as? ReaderView }
                .first { $0 !== current && $0 !== controller.reader })
        XCTAssertTrue(prior.textView.string.contains("Earlier wording"))
        XCTAssertFalse(prior.textView.string.contains("Updated wording"))
        XCTAssertTrue(current.textView.string.contains("Updated wording"))
        XCTAssertFalse(current.textView.string.contains("Earlier wording"))
        XCTAssertEqual(prior.frame.width, current.frame.width, accuracy: 2)
        XCTAssertFalse(current.documentVisibleRect.isEmpty)
        XCTAssertEqual(prior.frame.height, current.frame.height, accuracy: 1)
        let gutter = try XCTUnwrap(descendants(of: session.view).compactMap { $0 as? ComparisonGutter }.first)
        XCTAssertFalse(gutter.isHidden)
        XCTAssertEqual(gutter.frame.width, ComparisonGutter.width, accuracy: 1)
        XCTAssertEqual(
            prior.frame.width + gutter.frame.width + current.frame.width, session.view.bounds.width, accuracy: 3)
        let earlierHeading = (prior.textView.string as NSString).range(of: "Earlier wording")
        prior.restoreScrollPosition(
            CGPoint(x: 0, y: try XCTUnwrap(prior.verticalPosition(for: earlierHeading)) - prior.contentInsets.top - 10))
        XCTAssertFalse(gutter.visibleRibbons().isEmpty)
        let visible = try XCTUnwrap(gutter.visibleRibbons().first)
        let viewport = try XCTUnwrap(gutter.viewport)
        XCTAssertGreaterThanOrEqual(visible.earlier.lowerBound, viewport.lowerBound)
        XCTAssertLessThanOrEqual(visible.current.upperBound, viewport.upperBound)

        prior.restoreScrollPosition(ComparisonScrollLink.position(prior))
        current.restoreScrollPosition(ComparisonScrollLink.position(current))
        let leftFinish = (prior.textView.string as NSString).range(of: "Finish")
        let rightFinish = (current.textView.string as NSString).range(of: "Finish")
        prior.restoreScrollPosition(
            CGPoint(x: 0, y: try XCTUnwrap(prior.verticalPosition(for: leftFinish)) - prior.contentInsets.top))
        for (pane, heading) in [(prior, leftFinish), (current, rightFinish)] {
            let y = try XCTUnwrap(pane.verticalPosition(for: heading))
            XCTAssertTrue(pane.documentVisibleRect.minY...pane.documentVisibleRect.maxY ~= y)
        }
        XCTAssertGreaterThan(current.contentView.bounds.minY, prior.contentView.bounds.minY)
        current.restoreScrollPosition(ComparisonScrollLink.position(current))
        XCTAssertEqual(prior.contentView.bounds.origin.y, -prior.contentInsets.top, accuracy: 2)
        XCTAssertGreaterThan(current.contentInsets.top, 0)
        XCTAssertEqual(viewport.lowerBound, current.contentInsets.top, accuracy: 2)
        XCTAssertEqual(viewport.upperBound, gutter.bounds.height - current.contentInsets.bottom, accuracy: 2)
        current.restoreScrollPosition(ComparisonScrollLink.position(current, fraction: 1))
        for pane in [prior, current] {
            XCTAssertEqual(
                pane.contentView.bounds.maxY - pane.contentInsets.bottom, pane.textView.frame.height, accuracy: 2)
        }

        try selectSegment("reviewControls.rendering", 1, revision: "changes.before")
        XCTAssertTrue(session.hasMixedRendering)
        let rendered = NSMenuItem(
            title: "", action: #selector(ReaderWindow.showRenderedComparison(_:)), keyEquivalent: "")
        let raw = NSMenuItem(
            title: "", action: #selector(ReaderWindow.showRawComparison(_:)), keyEquivalent: "")
        for item in [rendered, raw] {
            XCTAssertTrue(controller.validateMenuItem(item))
            XCTAssertEqual(item.state, .mixed)
        }
        XCTAssertEqual(prior.textView.string, old)
        XCTAssertFalse(current.textView.string.contains("## Updated wording"))
        try selectSegment("reviewControls.layout", 0)
        XCTAssertFalse(session.hasMixedRendering)
        XCTAssertEqual(session.renderMode, .rendered)
        try selectSegment("reviewControls.layout", 1)
        XCTAssertTrue(session.hasMixedRendering)
        XCTAssertEqual(prior.textView.string, old)
        controller.showRenderedComparison(rendered)
        XCTAssertFalse(session.hasMixedRendering)
        XCTAssertTrue(controller.validateMenuItem(rendered))
        XCTAssertEqual(rendered.state, .on)
        XCTAssertTrue(controller.validateMenuItem(raw))
        XCTAssertEqual(raw.state, .off)
        XCTAssertFalse(prior.textView.string.contains("## Earlier wording"))
        try selectSegment("reviewControls.rendering", 1, revision: "changes.current")
        XCTAssertTrue(session.hasMixedRendering)
        XCTAssertFalse(prior.textView.string.contains("## Earlier wording"))
        XCTAssertEqual(current.textView.string, new)
        try selectSegment("reviewControls.rendering", 1, revision: "changes.before")
        XCTAssertFalse(session.hasMixedRendering)
        XCTAssertEqual(session.renderMode, .raw)
        XCTAssertEqual(session.displayMode, .sideBySide)
        XCTAssertEqual(prior.textView.string, old)
        XCTAssertEqual(current.textView.string, new)
        XCTAssertTrue(current.headings.contains { $0.title == "Finish" })
        window.setContentSize(NSSize(width: 940, height: 760))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(path.visibleRect.isEmpty)
        XCTAssertFalse(current.documentVisibleRect.isEmpty)
        XCTAssertEqual(prior.frame.width, current.frame.width, accuracy: 1)
        XCTAssertFalse(
            session.view.convert(path.bounds, from: path).intersects(
                session.view.convert(modeControl.bounds, from: modeControl)))
        window.setContentSize(NSSize(width: 1200, height: 760))
        window.contentView?.layoutSubtreeIfNeeded()
        try selectSegment("reviewControls.layout", 0)
        XCTAssertEqual(session.renderMode, .raw)
        XCTAssertEqual(session.displayMode, .inline)
        XCTAssertTrue(gutter.isHidden)
        XCTAssertTrue(gutter.visibleRibbons().isEmpty)
        XCTAssertTrue(current.textView.string.contains("## Earlier wording"))
        XCTAssertTrue(current.textView.string.contains("## Updated wording"))
        try selectSegment("reviewControls.rendering", 0)
        XCTAssertEqual(session.displayMode, .inline)
        XCTAssertFalse(current.textView.string.contains("## Updated wording"))
        try selectSegment("reviewControls.layout", 1)
        controller.navigate(to: next)
        try await waitForReview { session.isReady && session.focusedReader.textView.string.contains("Current text") }
        XCTAssertEqual(session.displayMode, .sideBySide)
        XCTAssertEqual(session.renderMode, .rendered)
        XCTAssertTrue(prior.textView.string.contains("Earlier text"))
        controller.toggleChanges(nil)
        XCTAssertTrue(session.focusedReader === controller.reader)
        XCTAssertEqual(try String(contentsOf: guide, encoding: .utf8), new)
    }

    @MainActor
    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    @MainActor
    private func waitForReview(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The review window did not reach the expected state")
    }

    func testMissingGitAndUnsupportedContent() async throws {
        do {
            _ = try await GitInspection(executable: root.appendingPathComponent("missing")).changes(in: root)
            XCTFail("Expected missing command")
        } catch GitInspectionError.unavailable {}
        let file = root.appendingPathComponent("binary.md")
        try Data([0, 1]).write(to: file)
        do {
            _ = try await inspection.snapshot(for: file)
            XCTFail("Expected unsupported content")
        } catch GitInspectionError.unsupported {}
    }
}

extension GitInspectionTests {
    @MainActor
    func testGuidedReviewWaitsForGitAndOpensFirstChangeFromCleanDocument() async throws {
        _ = NSApplication.shared
        let clean = root.appendingPathComponent("Guide.md")
        let change = root.appendingPathComponent("Changed.md")
        try Data("Index".utf8).write(to: clean)
        try Data("Before".utf8).write(to: change)
        try git("add", ".")
        try git("commit", "-qm", "base")
        try Data("After".utf8).write(to: change)
        let controller = try ReaderWindow(url: clean)
        defer { controller.close() }
        let menu = NSMenu()
        controller.populateReviewMenu(menu)
        let item = try XCTUnwrap(menu.item(withTitle: guidanceString("Review Changed Files")))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        for _ in 0..<150 where !session.isReady { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(controller.documentURL, change)
        XCTAssertTrue(session.isReady)
        XCTAssertTrue(sidebar.isShowingChangedFiles)
        XCTAssertFalse(sidebar.isShowingNotes)
        XCTAssertNil(controller.activeCommentIntent)
        XCTAssertTrue(session.guidance.isHidden)
        controller.chooseCommentMode(.change)
        XCTAssertFalse(session.guidance.isHidden)
        controller.chooseCommentMode(nil)
        XCTAssertTrue(session.guidance.isHidden)
        XCTAssertTrue(session.isReady)
    }
}

extension GitInspectionTests {
    #if !APP_STORE
        @MainActor
        func testAskAssistantUsesRevealedNotesPaneWithoutTakingKeyboardFocus() async throws {
            _ = NSApplication.shared
            let file = root.appendingPathComponent("Guide.md")
            try Data("Use the **old installer**.".utf8).write(to: file)
            try git("add", ".")
            try git("commit", "-qm", "base")
            try Data("Use the **new installer**.".utf8).write(to: file)
            let store = ReviewStore(document: file)
            defer { _ = try? store.update { $0.removeAll() } }
            let controller = try ReaderWindow(url: file)
            defer { controller.close() }
            controller.toggleChanges(nil)
            let window = try XCTUnwrap(controller.window as? ReaderHostWindow)
            let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
            let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
            let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
            try await waitForReview { session.isReady }
            let previous = try XCTUnwrap(session.reviewContexts.first)
            let left = previous.reader.textView
            let right = try XCTUnwrap(session.reviewContexts.last?.reader.textView)
            left.setSelectedRange((left.string as NSString).range(of: "old installer"))
            var note = try XCTUnwrap(previous.capture())
            note.comment = "Private comment"
            try store.update { $0 = [note] }
            controller.refreshAfterReview()

            left.setSelectedRange(NSRange(location: 0, length: 0))
            right.setSelectedRange((right.string as NSString).range(of: "new installer"))
            XCTAssertTrue(window.makeFirstResponder(right))
            XCTAssertTrue(window.lastFocusedReader === right.enclosingScrollView)
            sidebar.revealNote(note.id)
            XCTAssertTrue(window.firstResponder === right)
            let item = try assistantCommand(controller)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            let panel = try XCTUnwrap(controller.activeAssistant?.panel)
            let preview = try XCTUnwrap(controller.activeAssistant?.sharedContent)
            XCTAssertTrue(panel.transcript.textView.string.isEmpty)
            XCTAssertTrue(preview.hasSuffix("old installer"))
            XCTAssertFalse(preview.contains("new installer"))
            XCTAssertFalse(preview.contains(note.comment))

            panel.source.selectItem(withTitle: assistantString("Current"))
            XCTAssertTrue(
                NSApp.sendAction(try XCTUnwrap(panel.source.action), to: panel.source.target, from: panel.source))
            XCTAssertEqual(panel.source.titleOfSelectedItem, assistantString("Current"))
            sidebar.revealNote(note.id)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            XCTAssertEqual(panel.source.titleOfSelectedItem, assistantString("Selection"))
            XCTAssertEqual(controller.activeAssistant?.sharedContent, preview)
        }
    #endif

    @MainActor
    func testChangeCommentsFollowOriginalPaneThroughInlineAndMixedRendering() async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent("Guide.md")
        try Data("# Guide\n\nUse the **old** installer.\n\n[Policy](old.md)".utf8).write(to: file)
        try git("add", ".")
        try git("commit", "-qm", "base")
        try Data("# Guide\n\nUse the **new** installer.\n\n[Policy](new.md)".utf8).write(to: file)
        let controller = try ReaderWindow(url: file)
        defer { controller.close() }
        controller.toggleChanges(nil)
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        try await waitForReview { session.isReady }
        let prior = try XCTUnwrap(session.reviewContexts.first)
        let current = try XCTUnwrap(session.reviewContexts.last)
        XCTAssertTrue(session.commentTarget(at: 0)?.reader === current.reader)
        XCTAssertEqual(session.commentTitle(at: 0), reviewControlsString("reviewControls.commentCurrent"))
        let menu = NSMenu()
        controller.populateReviewMenu(menu)
        let item = try XCTUnwrap(menu.item(withTitle: reviewControlsString("reviewControls.comment")))
        XCTAssertTrue(controller.validateMenuItem(item))
        prior.reader.textView.setSelectedRange((prior.reader.textView.string as NSString).range(of: "old"))
        let note = try XCTUnwrap(prior.capture())
        let workingCopy = try XCTUnwrap(controller.reader.rawMarkdown)
        session.setDisplayMode(.inline)
        XCTAssertEqual(session.reviewContexts.map(\.side), ["current"])
        XCTAssertNil(prior.reader.rawMarkdown)
        XCTAssertTrue(prior.reader.textView.string.isEmpty)
        XCTAssertEqual(current.reader.rawMarkdown, workingCopy)
        XCTAssertTrue(session.canRevealRevision(note))
        var stale = note
        let source = try XCTUnwrap(note.source)
        stale.source = ReviewSource(
            digest: source.digest, range: source.range, side: source.side, commit: "other", path: source.path)
        XCTAssertFalse(session.canRevealRevision(stale))
        session.revealRevision(note)
        XCTAssertEqual(session.displayMode, .sideBySide)
        XCTAssertTrue(prior.reader.textView.string.contains("old"))
        XCTAssertNotNil(session.reviewContexts.first?.range(for: note, comparing: true))
        session.setRenderMode(.raw)
        current.reader.textView.setSelectedRange((current.reader.textView.string as NSString).range(of: "new.md"))
        let address = try XCTUnwrap(session.reviewContexts.last?.capture())
        session.setRenderMode(.rendered)
        session.revealRevision(address)
        XCTAssertTrue(session.hasMixedRendering)
        XCTAssertNotNil(session.reviewContexts.last?.range(for: address, comparing: true))
        XCTAssertFalse(prior.reader.textView.string.contains("old.md"))
        controller.toggleChanges(nil)
        XCTAssertFalse(session.isActive)
        for pane in [prior.reader, current.reader] {
            XCTAssertNil(pane.rawMarkdown)
            XCTAssertTrue(pane.textView.string.isEmpty)
            XCTAssertTrue(pane.headings.isEmpty)
        }
        XCTAssertEqual(controller.reader.rawMarkdown, workingCopy)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), workingCopy)
    }

    @MainActor
    func testCommentOnRemovalTargetsPreviousAndNeverInventsAnInlineSource() async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent("Guide.md")
        try Data("# Guide\n\nRemove this step.\n".utf8).write(to: file)
        try git("add", ".")
        try git("commit", "-qm", "base")
        try Data("# Guide\n".utf8).write(to: file)
        let controller = try ReaderWindow(url: file)
        defer { controller.close() }
        controller.toggleChanges(nil)
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        try await waitForReview { session.isReady }
        let prior = try XCTUnwrap(session.reviewContexts.first)
        XCTAssertEqual(session.commentTitle(at: 0), reviewControlsString("reviewControls.commentPrevious"))
        var captured: ReviewNote?
        prior.reader.selectionActions = {
            ReaderSelectionActions(
                commentTitle: "Comment", comment: { captured = prior.capture() })
        }
        defer { prior.reader.selectionActions = nil }
        session.commentOnChange(at: 0)
        XCTAssertEqual(captured?.source?.side, "previous")
        XCTAssertEqual(captured?.anchor.quote, "Remove this step.")
        session.setDisplayMode(.inline)
        XCTAssertNil(session.commentTitle(at: 0))
    }
}

extension GitInspectionTests {
    @MainActor
    func testGuidedSummaryRevealsAndCommentsWithoutLosingReviewProgress() async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent("Terms.md")
        try Data("# Terms\n\nWait 2 minutes.\n\n[Details](old.md)\n".utf8).write(to: file)
        try git("add", ".")
        try git("commit", "-qm", "base")
        try Data("# Terms\n\nWait 5 minutes.\n\n[Details](new.md)\n".utf8).write(to: file)
        let controller = try ReaderWindow(url: file)
        defer { controller.close() }
        let menu = NSMenu()
        controller.populateReviewMenu(menu)
        XCTAssertNotNil(menu.item(withTitle: assistantString("Ask Assistant…")))
        XCTAssertNil(menu.item(withTitle: PullRequestWorkspace.Action.create.title))
        XCTAssertNil(menu.item(withTitle: PullRequestWorkspace.Action.comments.title))
        let action = try XCTUnwrap(menu.item(withTitle: guidanceString("Review Changed Files")))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(action.action), to: action.target, from: action))
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        let inspector = try XCTUnwrap(split.splitViewItems.last?.viewController as? ContentsSidebar)
        let model = inspector.summary
        try await waitForReview { session.isReady && model.brief != nil }
        let assistant = try XCTUnwrap(controller.activeAssistant)
        XCTAssertEqual(assistant.panel.modes.indexOfSelectedItem, 0)
        XCTAssertTrue(assistant.panel.body.subviews.contains { $0 is SummaryHost })
        XCTAssertFalse(model.overview.running)
        let items = try XCTUnwrap(model.brief?.items)
        let id = try XCTUnwrap(model.input?.id)
        let index = try XCTUnwrap(items.firstIndex { $0.current?.contains("5 minutes") == true })
        let link = try XCTUnwrap(items.firstIndex { $0.current?.contains("new.md") == true })
        let current = try XCTUnwrap(session.reviewContexts.last)
        var selected = ""
        current.reader.selectionActions = {
            ReaderSelectionActions(
                commentTitle: "Comment",
                comment: {
                    selected = current.capture()?.anchor.quote ?? ""
                })
        }
        defer { current.reader.selectionActions = nil }
        model.show(index, comment: true)
        XCTAssertTrue(selected.contains("5 minutes"))
        model.markChecked(index, true, snapshot: id)
        session.setDisplayMode(.inline)
        model.show(link, comment: false)
        XCTAssertEqual(model.selected, link)
        XCTAssertTrue(session.hasMixedRendering)
        XCTAssertEqual(model.checked, [index])
        XCTAssertTrue(current.reader.textView.string.contains("new.md"))
        controller.toggleChanges(nil)
        XCTAssertNil(inspector.summary.input)
        XCTAssertFalse(inspector.showsChat)
        XCTAssertNil(model.brief)
        XCTAssertTrue(model.checked.isEmpty)
        XCTAssertFalse(session.revealSummary(id, item: items[index], comment: true))
    }

    @MainActor
    func testReviewFooterPrioritizesBranchAndAgentOverLastHandoff() {
        _ = NSApplication.shared
        let footer = ReviewActionsView()
        var history = 0
        var preparation = 0
        footer.onHistory = { history += 1 }
        footer.onPrepare = { preparation += 1 }
        footer.setChanged(true, historyAvailable: true)
        XCTAssertEqual(footer.primaryTitle, reviewString("Check Changes…"))
        footer.performPrimary()
        footer.setBranch(true)
        XCTAssertEqual(footer.primaryTitle, reviewString("Prepare Review…"))
        footer.performPrimary()
        footer.setAgent("Guide.md")
        XCTAssertEqual(footer.primaryTitle, sidebarString("Preview feedback…"))
        footer.performPrimary()
        XCTAssertEqual(history, 1)
        XCTAssertEqual(preparation, 2)
    }
}

extension GitInspectionTests {
    @MainActor
    func testPullCommentRevealUsesExactSideAndHeadEvenAfterCheckoutEdits() async throws {
        _ = NSApplication.shared
        let file = root.appendingPathComponent("Access.md")
        try Data("# 🔐 Login\r\n\r\nExpire in 2 minutes.\r\n".utf8).write(to: file)
        try git("add", ".")
        try git("commit", "-qm", "base")
        try git("branch", "-M", "main")
        try git("checkout", "-qb", "short-timeout")
        try Data("# 🔐 Login\r\n\r\nExpire in 1 minute.\r\n".utf8).write(to: file)
        try git("commit", "-qam", "shorten")
        try Data("uncommitted draft".utf8).write(to: file)
        let controller = try ReaderWindow(url: file)
        defer { controller.close() }
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let session = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        session.toggle(for: file, baseline: .branch("refs/heads/main"), root: root)
        try await waitForReview { session.isReady }
        let head = try XCTUnwrap(session.summaryInput?.snapshot.currentCommit)
        XCTAssertFalse(session.revealPullComment(path: "Access.md", line: 3, previous: false, head: "different"))
        XCTAssertFalse(session.revealPullComment(path: "Other.md", line: 3, previous: false, head: head))
        XCTAssertFalse(session.revealPullComment(path: "Access.md", line: 1, previous: true, head: head))
        XCTAssertFalse(session.revealPullComment(path: "Access.md", line: 100, previous: false, head: head))
        XCTAssertTrue(session.revealPullComment(path: "Access.md", line: 3, previous: false, head: head))
        XCTAssertEqual(session.reviewContexts.last?.capture()?.anchor.quote, "Expire in 1 minute.")
        session.setDisplayMode(.inline)
        XCTAssertTrue(session.revealPullComment(path: "Access.md", line: 3, previous: true, head: head))
        XCTAssertEqual(session.displayMode, .sideBySide)
        XCTAssertEqual(session.reviewContexts.first?.capture()?.anchor.quote, "Expire in 2 minutes.")
    }
}
