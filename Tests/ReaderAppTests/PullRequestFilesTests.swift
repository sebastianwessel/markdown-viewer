import AppKit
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

    private let plan = "# Plan 🐈\r\nUpdate **this**.\r\n"

    private func localFeedback() async throws -> (GitHubReviewClient, PullRequestComments, GitComparisonBranch) {
        try git("remote", "add", "origin", "https://github.com/editor/docs.git")
        try git("checkout", "-q", "topic")
        try Data(plan.utf8).write(to: root.appendingPathComponent("Plan.md"))
        try git("commit", "-qm", "Write plan", "--", "Plan.md")
        let head = try git("rev-parse", "HEAD")
        let base = try git("rev-parse", "main")
        let client = GitHubReviewClient(root: root) { [root] command in
            switch command {
            case .git(let args): return try GitInspection().run(args, in: root)
            case .api(let path, let input):
                XCTAssertNil(input)
                if path.contains("/comments") {
                    return Data(
                        """
                        [
                        {"id":19,"path":"Plan.md","body":"Clarify","line":2,"side":"RIGHT","commit_id":"\(head)"},
                        {"id":20,"path":"Plan.md","body":"Old","line":2,"side":"LEFT","commit_id":"\(head)"},
                        {"id":21,"path":"Plan.md","body":"Missing","line":9,"side":"RIGHT","commit_id":"\(head)"},
                        {"id":22,"path":"Plan.md","body":"Suggestion","line":2,"start_line":1,"start_side":"RIGHT","side":"RIGHT","commit_id":"\(head)"}
                        ]
                        """.utf8)
                }
                return Data(
                    """
                    {"state":"open","title":"Review","number":42,"head":{"ref":"topic","sha":"\(head)"},
                     "base":{"ref":"main","sha":"\(base)","repo":{"full_name":"editor/docs"}}}
                    """.utf8)
            }
        }
        let target = try PullRequestTarget(input: "#42", repository: "editor/docs")
        let list = try await client.inlineComments(target)
        let (branch, _) = try await client.comparePullRequest(target)
        return (client, list, branch)
    }

    func testFeedbackRejectsPreviousMissingModifiedAndMovedRevisions() async throws {
        let (client, list, branch) = try await localFeedback()
        func reject(_ item: PullRequestComment) async throws {
            do {
                _ = try await client.localEdit(for: item, in: list, against: branch)
                XCTFail("Unverified feedback opened a local edit")
            } catch PullRequestWorkspaceError.localMismatch {}
        }
        for item in list.items where item.id == 20 || item.id == 21 { try await reject(item) }
        let url = root.appendingPathComponent("Plan.md")
        let modified = plan + "Local addition"
        try Data(modified.utf8).write(to: url)
        try await reject(list.items[0])
        XCTAssertEqual(try Data(contentsOf: url), Data(modified.utf8))
        try Data(plan.utf8).write(to: url)
        try git("commit", "-qm", "Move HEAD")
        try await reject(list.items[0])
    }

    func testMultilineFeedbackEditsVerifiedRange() async throws {
        let (client, list, branch) = try await localFeedback()
        let item = try XCTUnwrap(list.items.first(where: { $0.id == 22 }))
        let edit = try await client.localEdit(for: item, in: list, against: branch)
        XCTAssertEqual((edit.draft.text as NSString).substring(with: edit.selection), "# Plan 🐈\nUpdate **this**.")
    }

    @MainActor
    func testSuggestionParsingAndUndoableReplacement() throws {
        _ = NSApplication.shared
        XCTAssertEqual(
            PullRequestSuggestion.replacement(in: "Please change:\n```suggestion\nNew 🐈\nSecond\n```"), "New 🐈\nSecond")
        XCTAssertEqual(PullRequestSuggestion.replacement(in: "```suggestion\n```"), "")
        let example = "```swift\nlet i = 1\n```"
        let parts = try XCTUnwrap(PullRequestSuggestion.parts(in: "Before\n````suggestion\n\(example)\n````\nAfter"))
        XCTAssertEqual(parts.prose, "Before\nAfter")
        XCTAssertEqual(parts.replacement, example)
        XCTAssertEqual(PullRequestSuggestion.replacement(in: "````suggestion\n\(example)\n````"), example)
        for body in [
            "```suggestion:-1+1\nvalue\n```", "~~~suggestion\nvalue\n~~~",
            "```suggestion\nx\n```\n```suggestion\ny\n```", "```swift\n```suggestion\nx\n```\n```",
        ] {
            XCTAssertNil(PullRequestSuggestion.replacement(in: body))
        }
        let view = MarkdownWritingTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.isRichText = false
        view.allowsUndo = true
        view.string = "One\nOld\nThree"
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeFirstResponder(view)
        let selected = (view.string as NSString).range(of: "Old")
        let range = try XCTUnwrap(PullRequestSuggestion.editRange(selected, in: view.string, replacement: ""))
        XCTAssertTrue(view.insertLiteral("", replacing: range))
        XCTAssertEqual(view.string, "One\nThree")
        let undo = try XCTUnwrap(view.undoManager)
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(view.string, "One\nOld\nThree")
    }

    @MainActor
    func testMultiFileUpdateKeepsUncheckedEditorAndAdvancesItsPullContext() async throws {
        _ = NSApplication.shared
        let (_, list, _) = try await localFeedback()
        let first = root.appendingPathComponent("Plan.md")
        let second = root.appendingPathComponent("Followup.md")
        let secondText = "# Follow-up\nSaved edit\n"
        try Data(secondText.utf8).write(to: second)
        let one = try ReaderWindow(url: first)
        let two = try ReaderWindow(url: second)
        defer {
            one.close()
            two.close()
        }
        let sessions = WritingSessions()
        let firstWriter = sessions.show(try MarkdownDraft(contentsOf: first), owner: one)
        let secondWriter = sessions.show(try MarkdownDraft(contentsOf: second), owner: two)
        firstWriter.reviewComment = NSTitlebarAccessoryViewController()
        secondWriter.reviewComment = NSTitlebarAccessoryViewController()
        firstWriter.reviewPull = list.pull
        secondWriter.reviewPull = list.pull
        var preview = PullUpdatePreview(
            root: root,
            files: [
                PullUpdateFile(path: "Plan.md", original: "before", current: plan),
                PullUpdateFile(path: "Followup.md", original: "before", current: secondText),
            ],
            selection: IndexSet(integersIn: 0..<2), repository: "editor/docs", number: 42, branch: "topic",
            head: list.pull.head.sha, login: "alice", email: "alice@example.invalid", pendingCommit: nil,
            pendingMessage: nil, base: list.pull.base)
        XCTAssertEqual(try sessions.filterPullUpdate(preview, sheetHost: nil).files.count, 2)
        let identities = sessions.pullUpdateWriters(preview)
        XCTAssertTrue(sessions.validatePullUpdate(preview, sheetHost: nil, writers: identities))
        XCTAssertFalse(
            sessions.validatePullUpdate(
                preview, sheetHost: nil, writers: ["Plan.md": ObjectIdentifier(secondWriter)]))
        secondWriter.host?.isDocumentEdited = true
        let filtered = try sessions.filterPullUpdate(preview, sheetHost: nil)
        XCTAssertEqual(filtered.files.map(\.path), ["Plan.md"])
        XCTAssertFalse(sessions.validatePullUpdate(preview, sheetHost: nil, writers: identities))
        let pending = PullUpdatePreview(
            root: root, files: preview.files, selection: IndexSet(integersIn: 0..<2),
            repository: preview.repository, number: preview.number, branch: preview.branch,
            head: preview.head, login: preview.login, email: preview.email,
            pendingCommit: String(repeating: "e", count: 40), pendingMessage: "Retry", base: preview.base)
        XCTAssertThrowsError(try sessions.filterPullUpdate(pending, sheetHost: nil)) {
            XCTAssertEqual($0 as? PullUpdateError, .unsavedDraft)
        }
        secondWriter.host?.isDocumentEdited = false
        preview.selection = IndexSet(integer: 0)
        XCTAssertTrue(sessions.validatePullUpdate(preview, sheetHost: nil))
        let newHead = String(repeating: "d", count: 40)
        sessions.didPublishPullUpdate(preview, head: newHead, sheetHost: nil)
        XCTAssertNil(firstWriter.reviewComment)
        XCTAssertNotNil(secondWriter.reviewComment)
        XCTAssertEqual(secondWriter.reviewPull?.head.sha, newHead)
        XCTAssertEqual(secondWriter.editor.string, secondText)
    }

    @MainActor
    func testFeedbackDoesNotReuseCleanEditorWithDifferentSavedBytes() async throws {
        _ = NSApplication.shared
        let (client, list, branch) = try await localFeedback()
        let url = root.appendingPathComponent("Plan.md")
        try Data(MarkdownDraft.normalized(plan).utf8).write(to: url)
        let stale = try MarkdownDraft(contentsOf: url)
        try Data(plan.utf8).write(to: url)
        let edit = try await client.localEdit(for: list.items[0], in: list, against: branch)
        let original = try ReaderWindow(url: url)
        let tab = try ReaderWindow(url: url)
        defer {
            tab.close()
            original.close()
        }
        let sessions = WritingSessions()
        let writer = sessions.show(stale, owner: tab)
        XCTAssertFalse(writer.hasChanges)
        XCTAssertEqual(writer.editor.string, edit.draft.text)
        sessions.address(edit, from: original) {
            XCTFail("Opened a second editor for the outdated draft")
            return nil
        }
        XCTAssertNil(writer.reviewComment)
        XCTAssertEqual(writer.editor.selectedRange(), NSRange(location: 0, length: 0))
    }

    @MainActor
    func testVerifiedFeedbackUsesSeparateEditorAndPreservesOpenDraftAndIndex() async throws {
        _ = NSApplication.shared
        let (client, list, branch) = try await localFeedback()
        let index = root.appendingPathComponent(".git/index")
        let before = try Data(contentsOf: index)
        let edit = try await client.localEdit(for: list.items[0], in: list, against: branch)
        XCTAssertEqual(edit.thread.absoluteString, "https://github.com/editor/docs/pull/42#discussion_r19")
        let origin = try ReaderWindow(url: edit.url)
        let tab = try ReaderWindow(url: edit.url)
        defer {
            tab.close()
            origin.close()
        }
        let split = try XCTUnwrap(origin.window?.contentViewController as? NSSplitViewController)
        let review = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
        origin.beginPullReview(in: root, target: branch, pull: list.pull)
        for _ in 0..<150 where !review.isReady { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(review.summaryInput?.snapshot.currentCommit, list.pull.head.sha)
        tab.onEditMarkdown = { _, _, _ in }
        let sessions = WritingSessions()
        sessions.onSave = { [weak tab, weak origin] in
            tab?.markdownSaved(at: $0)
            origin?.markdownSaved(at: $0)
        }
        try await sessions.reserveFiles([edit.url]) {
            sessions.address(edit, from: origin) {
                XCTFail("Opened a file during rename")
                return nil
            }
        }
        sessions.address(edit, from: origin) { tab }
        let writer = try XCTUnwrap(tab.writer)
        let host = try XCTUnwrap(tab.window)
        writer.editor.setSelectedRange(NSRange(location: 0, length: 0))
        let previous = try XCTUnwrap(writer.reviewComment)
        sessions.address(edit, from: origin) {
            XCTFail("Duplicated a clean editor")
            return nil
        }
        host.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(host.firstResponder === writer.editor)
        XCTAssertEqual(writer.editor.selectedRange(), (writer.editor.string as NSString).range(of: "Update **this**."))
        let bar = try XCTUnwrap(writer.reviewComment)
        let reviewMenu = NSMenu()
        tab.populateReviewMenu(reviewMenu)
        let update = try XCTUnwrap(reviewMenu.items.first { $0.action == #selector(ReaderWindow.updatePullRequest) })
        XCTAssertTrue(update.target === tab)
        XCTAssertTrue(tab.validateMenuItem(update))
        let create = try XCTUnwrap(reviewMenu.items.first { $0.action == #selector(ReaderWindow.createPullFromFiles) })
        XCTAssertTrue(create.target === tab)
        XCTAssertTrue(tab.validateMenuItem(create))
        XCTAssertTrue(writer.reviewOrigin === origin)
        XCTAssertTrue(writer.reviewPull?.matches(list.pull) == true)
        XCTAssertFalse(host.titlebarAccessoryViewControllers.contains(previous))
        XCTAssertTrue(host.titlebarAccessoryViewControllers.contains(bar))
        let scroll = try XCTUnwrap(writer.editor.enclosingScrollView)
        let editorBounds = scroll.convert(scroll.bounds, to: nil)
        XCTAssertLessThanOrEqual(editorBounds.maxY, bar.view.convert(bar.view.bounds, to: nil).minY)
        XCTAssertNil(origin.writer)
        XCTAssertFalse(origin.window?.titlebarAccessoryViewControllers.contains(bar) == true)
        writer.editor.insertLiteral("Revised", replacing: edit.selection)
        let cursor = writer.editor.selectedRange()
        sessions.address(edit, from: origin) {
            XCTFail("Duplicated a dirty document")
            return nil
        }
        XCTAssertTrue(writer.reviewComment === bar)
        XCTAssertEqual(writer.editor.selectedRange(), cursor)
        XCTAssertTrue(writer.editor.string.contains("Revised"))
        XCTAssertEqual(try Data(contentsOf: edit.url), Data(plan.utf8))
        if let sheet = origin.window?.attachedSheet { origin.window?.endSheet(sheet) }
        let saved = await withCheckedContinuation { result in
            writer.save(asCopy: false) { result.resume(returning: $0) }
        }
        XCTAssertTrue(saved)
        XCTAssertEqual(try Data(contentsOf: edit.url), Data("# Plan 🐈\r\nRevised\r\n".utf8))
        XCTAssertTrue(writer.reviewComment === bar)
        tab.editMarkdown(nil)
        XCTAssertNil(tab.writer)
        XCTAssertFalse(host.titlebarAccessoryViewControllers.contains(bar))
        XCTAssertEqual(review.summaryInput?.snapshot.new, Data(plan.utf8))
        XCTAssertEqual(review.summaryInput?.snapshot.currentCommit, list.pull.head.sha)
        sessions.address(edit, from: origin) {
            XCTFail("Reused feedback after disk changed")
            return nil
        }
        XCTAssertEqual(try Data(contentsOf: index), before)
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
