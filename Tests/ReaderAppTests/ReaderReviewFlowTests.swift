import AppKit
import ReaderRendering
import ReviewTransport
import XCTest

@testable import ReaderApp

@MainActor
final class ReaderReviewFlowTests: XCTestCase {
    private let original = "# Atlas 🦊\r\n\r\nKeep backups for **7 days**.\r\n\r\n[Guide](old.md)\r\n"

    private func fixture() throws -> (URL, URL, ReviewNote) {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Guide.md")
        try Data(original.utf8).write(to: url)
        let digest = PassageAnchor.fingerprint(original)
        let range = (original as NSString).range(of: "7 days")
        let anchor = try XCTUnwrap(PassageAnchor(text: original, selection: range, sourceRange: range, digest: digest))
        let request = ReviewNote(
            anchor: anchor, comment: "Please set 30 days", intent: .change,
            source: .init(digest: digest, range: range, heading: "Atlas 🦊"))
        try ReviewStore(document: url).update {
            $0 = [request, ReviewNote(anchor: anchor, comment: "Personal reminder"), ReviewNote(anchor: anchor)]
        }
        return (root, url, request)
    }

    func testPrivacyAndRevalidationAfterChangesInAnotherWindow() throws {
        let (root, url, request) = try fixture()
        let other = root.appendingPathComponent("Other.md")
        try Data("other".utf8).write(to: other)
        try ReviewStore(document: other).update {
            $0 = [
                ReviewNote(anchor: .document, comment: "Why?", intent: .question, isDocument: true),
                ReviewNote(anchor: .document, comment: "Keep it", intent: .preserve, isDocument: true),
            ]
        }
        let drafts = try ReviewDraft.collect(root: root)
        XCTAssertEqual(drafts.count, 3)
        XCTAssertEqual(try ReviewDraft.collect(root: root, restrictedTo: url).map(\.id), [request.id])
        let preview = ReviewDraft.markdown(drafts, root: root)
        for included in ["Question", "Preserve", "Guide.md:3", "7 days", "30 days", request.id.uuidString] {
            XCTAssertTrue(preview.contains(included), preview)
        }
        for excluded in [root.path, "old.md", "Personal reminder"] { XCTAssertFalse(preview.contains(excluded)) }
        XCTAssertEqual(drafts.first?.path(in: other), "Guide.md")
        let history = ReviewCheckpointStore(root: root)
        let checkpoint = try history.capture(drafts)
        XCTAssertNoThrow(try ReviewDraft.validate(drafts))
        XCTAssertTrue(try history.staleRequests(in: checkpoint).isEmpty)
        try ReviewStore(document: url).update { $0[0].intent = .note }
        XCTAssertThrowsError(try ReviewDraft.validate(drafts)) { XCTAssertFalse($0.localizedDescription.isEmpty) }
        XCTAssertEqual(try history.staleRequests(in: checkpoint), [request.id])
        XCTAssertThrowsError(try ReviewDraft.setResolved(true, for: request, at: url))
        XCTAssertEqual(try ReviewDraft.collect(root: root).count, 2)
        XCTAssertEqual(try Data(contentsOf: url), Data(original.utf8))
        try ReviewStore(document: other).update { $0[0] = request }
        try ReviewStore(document: url).update { $0[0] = request }
        XCTAssertThrowsError(try ReviewDraft.collect(root: root))
    }

    func testHandoffCheckCompareAndReopenKeepsReviewAndDraftInSync() async throws {
        let (root, url, _) = try fixture()
        let controller = try ReaderWindow(url: url)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let review = ReviewController(reader: controller.reader, window: window)
        let flow = ReaderReviewFlow()
        flow.bind(window: window, sidebar: sidebar, controller: review)
        flow.navigate(root: root, document: url)
        review.openDocument(at: url)
        let drafts = try ReviewDraft.collect(root: root)
        let store = ReviewCheckpointStore(root: root)
        XCTAssertFalse(ReaderReviewFlow.historyStatus(root: root).exists)
        let handoff = try store.capture(drafts)
        XCTAssertTrue(ReaderReviewFlow.historyStatus(root: root).exists)
        XCTAssertFalse(ReaderReviewFlow.historyStatus(root: root).changed)
        let edited = original.replacingOccurrences(of: "7 days", with: "30 days")
            .replacingOccurrences(of: "old.md", with: "new.md")
        try Data(edited.utf8).write(to: url)
        XCTAssertTrue(ReaderReviewFlow.historyStatus(root: root).changed)
        let workspace = flow.makeWorkspace(root: root, drafts: drafts, checking: true)
        XCTAssertNil(workspace.onGitHub)
        XCTAssertNil(workspace.onReturnFeedback)
        let row = try XCTUnwrap(store.verify(handoff).first)
        let sheet = CheckpointComparisonSheet(root: root, evidence: row)
        defer { sheet.close() }
        XCTAssertTrue(sheet.session.isReady)
        let readers = sheet.session.reviewContexts.map { $0.reader.textView.string }
        XCTAssertEqual(readers, [original, edited])
        let comparison = try XCTUnwrap(sheet.window)
        comparison.setContentSize(comparison.contentMinSize)
        try await captureExploreWindow(comparison, named: "review-handoff-compare")
        sheet.session.setRenderMode(.rendered)
        XCTAssertFalse(sheet.session.focusedReader.textView.string.contains("new.md"))
        sheet.session.setRenderMode(.raw)
        XCTAssertTrue(sheet.session.focusedReader.textView.string.contains("new.md"))
        XCTAssertEqual(controller.reader.rawMarkdown, original)
        controller.refreshAfterReview()
        XCTAssertEqual(controller.reader.rawMarkdown, edited)
        let item = try XCTUnwrap(row.item)
        try workspace.onDecision?(item, .accepted)
        XCTAssertTrue(try ReviewDraft.collect(root: root).isEmpty)
        try workspace.onDecision?(item, .reopen)
        XCTAssertEqual(try ReviewDraft.collect(root: root).map(\.id), [item.note.id])
        try ReviewStore(document: url).update { $0.removeFirst() }
        XCTAssertThrowsError(try workspace.onDecision?(item, .accepted))
        workspace.onClose?()
        flow.close()
    }

    func testSingleDocumentAgentRoundTripAndNavigationCancellation() throws {
        let (root, url, _) = try fixture()
        let controller = try ReaderWindow(url: url)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let review = ReviewController(reader: controller.reader, window: window)
        let flow = ReaderReviewFlow()
        flow.bind(window: window, sidebar: sidebar, controller: review)
        flow.navigate(root: root, document: url)
        XCTAssertEqual(review.reviewRoot, root)
        let first = try ReviewChannel(documentURL: url)
        let second = try ReviewChannel(documentURL: url)
        flow.receive(try XCTUnwrap(ReviewBridge.open(first.url)))
        XCTAssertNil(review.reviewRoot)
        flow.receive(try XCTUnwrap(ReviewBridge.open(second.url)))
        XCTAssertThrowsError(try second.receive())
        XCTAssertFalse(sidebar.actions.isHidden)
        let drafts = try ReviewDraft.collect(root: root)
        let workspace = flow.makeWorkspace(root: root, drafts: drafts, checking: false)
        let send = try XCTUnwrap(workspace.onReturnFeedback)
        let markdown = ReviewDraft.markdown(drafts, root: root)
        try send(markdown)
        XCTAssertEqual(try first.receive(), markdown)
        XCTAssertEqual(review.reviewRoot, root)
        XCTAssertThrowsError(try send("stale"))
        let third = try ReviewChannel(documentURL: url)
        flow.receive(try XCTUnwrap(ReviewBridge.open(third.url)))
        flow.navigate(root: root, document: nil)
        XCTAssertThrowsError(try third.receive())
        let last = try ReviewChannel(documentURL: url)
        controller.receiveReviewRequest(try XCTUnwrap(ReviewBridge.open(last.url)))
        sidebar.actions.onCancel?()
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertThrowsError(try last.receive())
        flow.close()
    }

    func testLinksAppearOnlyWhenBothRequestsAreIncluded() throws {
        let (root, url, _) = try fixture()
        let other = root.appendingPathComponent("Other.md")
        let linked = ReviewNote(anchor: .document, comment: "Keep policy", intent: .preserve, isDocument: true)
        try ReviewStore(document: other).update { $0 = [linked] }
        try ReviewStore(document: url).update { $0[0].relatedID = linked.id }
        let drafts = try ReviewDraft.collect(root: root)
        XCTAssertTrue(ReviewDraft.markdown(drafts, root: root).contains("Related request: " + linked.id.uuidString))
        let restricted = try ReviewDraft.collect(root: root, restrictedTo: url)
        XCTAssertFalse(ReviewDraft.markdown(restricted, root: root).contains(linked.id.uuidString))
        try ReviewStore(document: other).update { $0[0].intent = .note }
        let current = try ReviewDraft.collect(root: root)
        XCTAssertFalse(ReviewDraft.markdown(current, root: root).contains(linked.id.uuidString))
    }

    @discardableResult
    private func git(in root: URL, _ args: String...) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = root
        process.arguments =
            [
                "-c", "core.autocrlf=false", "-c", "commit.gpgsign=false",
                "-c", "user.name=Review", "-c", "user.email=review@example.invalid",
            ] + args
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    func testPrepareReviewIncludesOnlyVerifiedChangesOnTheComparedBranch() async throws {
        let (root, url, _) = try fixture()
        try git(in: root, "init", "-q")
        try git(in: root, "add", "Guide.md")
        try git(in: root, "commit", "-qm", "Base")
        try git(in: root, "branch", "comparison-base")
        try git(in: root, "mv", "Guide.md", "Handbook.md")
        let moved = root.appendingPathComponent("Handbook.md")
        let updated = original + "Review instructions.\n"
        try updated.write(to: moved, atomically: true, encoding: .utf8)
        try git(in: root, "commit", "-qam", "Update")
        let snapshot = try await GitInspection().snapshot(for: moved, baseline: .branch("refs/heads/comparison-base"))
        let scope = ReviewBranchScope(snapshot: snapshot)
        let base = try XCTUnwrap(snapshot.baseCommit)
        let head = try XCTUnwrap(snapshot.currentCommit)
        let prior = ReaderView()
        try prior.showRawMarkdown(original, at: url)
        let context = ReviewCaptureContext(
            reader: prior, raw: original, side: "previous", commit: base,
            path: "Guide.md", comparisonHead: head)
        var old = try XCTUnwrap(context.capture(wholeDocument: true))
        old.intent = .preserve
        old.comment = "Keep this section"
        let other = ReviewCaptureContext(
            reader: prior, raw: original, side: "previous", commit: base,
            path: "Guide.md", comparisonHead: "another-branch")
        var unrelated = try XCTUnwrap(other.capture(wholeDocument: true))
        unrelated.intent = .change
        unrelated.comment = "For another branch"
        XCTAssertFalse(other.matchesRevision(of: old))
        var unassigned = old
        unassigned.source = .init(
            digest: PassageAnchor.fingerprint(original), range: nil, side: "previous",
            commit: base, path: "Guide.md")
        XCTAssertFalse(scope.accepts(unassigned, at: moved))
        XCTAssertFalse(context.matchesRevision(of: unassigned))
        XCTAssertFalse(scope.accepts(old, at: url))
        let current = ReaderView()
        try current.showRawMarkdown(updated, at: moved)
        let after = ReviewCaptureContext(
            reader: current, raw: updated, commit: head,
            path: "Handbook.md", comparisonHead: head)
        var fresh = try XCTUnwrap(after.capture(wholeDocument: true))
        fresh.intent = .question
        fresh.comment = "When does this change?"
        var stale = try XCTUnwrap(after.capture(wholeDocument: true))
        stale.intent = .change
        stale.comment = "Quoted the wrong side"
        stale.source = .init(
            digest: PassageAnchor.fingerprint(original), range: nil,
            commit: head, path: "Handbook.md", comparisonHead: head)
        var personal = try XCTUnwrap(after.capture(wholeDocument: true))
        personal.comment = "Personal"
        var closed = try XCTUnwrap(after.capture(wholeDocument: true))
        closed.intent = .change
        closed.comment = "Already handled"
        closed.resolved = true
        var local = try XCTUnwrap(ReviewCaptureContext(reader: current, raw: updated).capture(wholeDocument: true))
        local.intent = .question
        local.comment = "Working copy"
        try ReviewStore(document: moved).update { $0 = [old, fresh, unrelated, personal, closed, local, stale] }
        try "Later edit".write(to: moved, atomically: true, encoding: .utf8)
        let drafts = try ReviewDraft.collect(root: root, branch: scope)
        XCTAssertEqual(drafts.map(\.note), [old, fresh])
        XCTAssertEqual(drafts.map(\.source), [original, updated])
        XCTAssertTrue(try ReviewDraft.collect(root: root, branch: .init(snapshot: nil)).isEmpty)
        XCTAssertEqual(try ReviewDraft.collect(root: root, restrictedTo: moved).count, 5)
        XCTAssertEqual(try ReviewDraft.collect(root: root).count, 6)
        let flow = ReaderReviewFlow()
        flow.branchScope = { scope }
        let localOnly = flow.makeWorkspace(root: root, drafts: drafts, checking: false)
        XCTAssertNil(localOnly.onGitHub)
        localOnly.close()
        flow.hasGitHubOrigin = { $0 == root }
        let panel = flow.makeWorkspace(root: root, drafts: drafts, checking: false)
        XCTAssertNotNil(panel.onGitHub)
        panel.close()
    }

    func testPriorVersionIsPinnedAcrossAWorkingCopyEdit() throws {
        let (root, url, request) = try fixture()
        try git(in: root, "init", "-q")
        try git(in: root, "add", "Guide.md")
        try git(in: root, "commit", "-qm", "Initial")
        let commit = try git(in: root, "rev-parse", "HEAD")
        let info = try XCTUnwrap(request.source)
        try ReviewStore(document: url).update {
            $0[0].source = .init(
                digest: info.digest, range: info.range, side: "previous",
                commit: commit, path: "Guide.md", heading: info.heading)
        }
        try Data("Replacement".utf8).write(to: url)
        let drafts = try ReviewDraft.collect(root: root)
        XCTAssertEqual(drafts.first?.source, original)
        let markdown = ReviewDraft.markdown(drafts, root: root)
        XCTAssertTrue(markdown.contains("previous version · " + commit.prefix(12)))
        XCTAssertTrue(markdown.contains("Guide.md:3"))
        XCTAssertNil(try GitInspection().reviewText(path: "../Guide.md", commit: commit, root: root))
        XCTAssertNil(try GitInspection().reviewText(path: "Guide.md", commit: "HEAD", root: root))
        let controller = try ReaderWindow(url: url)
        defer { controller.close() }
        let menu = NSMenu()
        controller.populateReviewMenu(menu)
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        sidebar.revealNote(request.id)
        let action = try XCTUnwrap(menu.item(withTitle: decisionRecordString("Create Decision Record…")))
        XCTAssertTrue(action.isHidden)
        XCTAssertFalse(controller.validateMenuItem(action))
        try ReviewDraft.setResolved(true, for: XCTUnwrap(drafts.first).note, at: url)
        controller.refreshChanges(nil)
        sidebar.revealNote(request.id)
        XCTAssertTrue(controller.validateMenuItem(action))
        XCTAssertNil(menu.item(withTitle: PullRequestWorkspace.Action.open.title))
        controller.populateReviewMenu(menu)
        XCTAssertEqual(menu.items.filter { !$0.isHidden && $0.action == action.action }.count, 1)
    }
}
