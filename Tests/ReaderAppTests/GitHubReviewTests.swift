import AppKit
import Foundation
import ReaderRendering
import XCTest

@testable import ReaderApp

private let reviewHeadID = String(repeating: "a", count: 40)
private let reviewBaseID = String(repeating: "b", count: 40)

final class GitHubReviewTests: XCTestCase {
    let patch = """
        @@ -1,3 +1,4 @@
         Title 🦊
        -old
        +new
        +more
         after
        @@ -12 +13 @@
        -before
        +later
        """

    func testGitHubRemoteIsLimitedToLiteralRepositoryNames() {
        for remote in [
            "https://github.com/editor/docs.git", "git@github.com:editor/docs", "ssh://git@github.com/editor/docs.git",
            "https://GitHub.com:443/editor/docs.git/", "ssh://git@github.com:22/editor/docs.git",
            "ssh://git@ssh.github.com:443/editor/docs.git", "git@GitHub.com:editor/docs",
        ] {
            XCTAssertEqual(GitHubReviewClient.repository(remote), "editor/docs")
        }
        for remote in [
            "https://github.com.evil/editor/docs", "git@github.com:editor/..", "https://github.com/editor/repo?x",
            "file:///editor/docs", "https://github.com/editor/docs/another", "https://secret@github.com/editor/docs",
            "ssh://git@github.com:443/editor/docs.git", "ssh://git@ssh.github.com.evil:443/editor/docs.git",
            "https://github.com:8443/editor/docs", "https://github.com:443/editor/docs#foo",
        ] {
            XCTAssertNil(GitHubReviewClient.repository(remote))
        }
    }

    func testRawUTF16CoordinatesMustFitOneDiffHunk() {
        let source = "Title 🦊\r\nnew\r\nmore\r\nafter\r\nelsewhere"
        func lines(_ selection: String, previous: Bool = false) -> ClosedRange<Int>? {
            GitHubReviewPreview.lines(
                for: (source as NSString).range(of: selection), in: source, patch: patch, previous: previous)
        }
        XCTAssertEqual(lines("new\r\nmore\r\n"), 2...3)
        XCTAssertEqual(lines("🦊"), 1...1)
        XCTAssertEqual(lines("after"), 4...4)
        XCTAssertNil(lines("elsewhere"))
        XCTAssertNil(lines("new", previous: true))
        XCTAssertNil(lines("🦊", previous: true))
        XCTAssertNil(lines("missing"))
        let old = "Title 🦊\nold\nafter"
        XCTAssertEqual(
            GitHubReviewPreview.lines(for: (old as NSString).range(of: "old"), in: old, patch: patch, previous: true),
            2...2)
    }
}

extension GitHubReviewTests {
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let current = "Title 🦊\nnew\nmore\nafter\nPrivate context"
        let previous = "Title 🦊\nold\nafter\nPrivate context"
        var remoteHead = reviewHeadID
        var localHead = reviewHeadID
        var pending = false
        var multiplePulls = false
        var localBase = reviewBaseID
        var confirm = true
        var rejected = false
        var posts = [Data]()

        func draft(comment: String, previous old: Bool = false, commit: String? = nil, intent: ReviewIntent = .change)
            throws -> ReviewDraft
        {
            let text = old ? previous : current
            let digest = PassageAnchor.fingerprint(text)
            let range = (text as NSString).range(of: old ? "old" : "new\nmore")
            let anchor = try XCTUnwrap(PassageAnchor(text: text, selection: range, sourceRange: range, digest: digest))
            let source = ReviewSource(
                digest: digest, range: range, side: old ? "previous" : "current",
                commit: commit, path: old ? "old.md" : "guide.md", comparisonHead: old ? reviewHeadID : nil)
            let note = ReviewNote(anchor: anchor, comment: comment, intent: intent, source: source)
            return ReviewDraft(url: root.appendingPathComponent("guide.md"), note: note, source: text)
        }

        func run(_ command: GitHubReviewClient.Command) throws -> Data {
            switch command {
            case .git(let args):
                switch args.first {
                case "config": return Data("git@github.com:editor/docs.git\n".utf8)
                case "rev-parse":
                    if args.last == "HEAD^{commit}" { return Data(localHead.utf8) }
                    if args.last == "\(reviewHeadID)^{commit}" { return Data(reviewHeadID.utf8) }
                    if args.last == "\(reviewBaseID)^{commit}" { return Data(localBase.utf8) }
                    throw GitInspectionError.failed
                case "check-ref-format": return Data()
                case "symbolic-ref": return Data("refs/heads/topic".utf8)
                case "merge-base": return Data("ancestor".utf8)
                case "cat-file": return Data((args.last == "ancestor:old.md" ? previous : current).utf8)
                default: XCTFail("Unexpected Git command: \(args)")
                }
            case .api(let path, let input):
                let pull = """
                    {"state":"open","title":"Review","number":42,"head":{"ref":"topic","sha":"\(remoteHead)"},
                     "base":{"ref":"main","sha":"\(reviewBaseID)","repo":{"full_name":"editor/docs"}}}
                    """
                let review = #"{"state":"PENDING","user":{"login":"alice"}}"#
                if let input {
                    XCTAssertEqual(path, "repos/editor/docs/pulls/42/reviews")
                    let checkpoint = try ReviewCheckpointStore(root: root).latest()
                    XCTAssertNotNil(checkpoint)
                    posts.append(input)
                    if rejected { throw GitHubReviewError.rejected }
                    return Data((confirm ? review : "{}").utf8)
                }
                switch path.components(separatedBy: "?").first {
                case "user": return Data(#"{"login":"alice"}"#.utf8)
                case "repos/editor/docs/pulls":
                    guard multiplePulls else { return Data("[\(pull)]".utf8) }
                    let other = pull.replacingOccurrences(of: #""number":42"#, with: #""number":51"#)
                    return Data("[\(pull),\(other),\(pull)]".utf8)
                case "repos/editor/docs/pulls/42": return Data(pull.utf8)
                case "repos/editor/docs/pulls/42/reviews": return Data((pending ? "[\(review)]" : "[]").utf8)
                case "repos/editor/docs/pulls/42/files":
                    return Data(
                        #"[{"filename":"guide.md","previous_filename":"old.md","patch":"@@ -1,3 +1,4 @@\n Title 🦊\n-old\n+new\n+more\n after"}]"#
                            .utf8)
                default: XCTFail("Unexpected endpoint: \(path)")
                }
            }
            throw GitHubReviewError.cannotRead
        }
    }

    func testPreviewAndPendingReviewUseOnlySelectedPublicFeedback() async throws {
        let fixture = Fixture()
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let client = GitHubReviewClient(root: fixture.root, run: fixture.run)
        let session = try await client.discover()
        let pull = try XCTUnwrap(session.pulls.first)
        let branch = try await client.comparison(pull, session: session)
        XCTAssertEqual(branch.ref, "refs/remotes/origin/main")
        let current = try fixture.draft(comment: "Fix this")
        let previous = try fixture.draft(comment: "Why?", previous: true, commit: "ancestor", intent: .question)
        let stale = try fixture.draft(comment: "Out of date", commit: "another")
        let personal = try fixture.draft(comment: "Secret", intent: .note)
        let drafts = [current, previous, stale, personal]
        let store = ReviewStore(document: current.url)
        try store.update { $0 = drafts.map(\.note) }
        defer { _ = try? store.update { $0.removeAll() } }
        let preview = try await client.preview(drafts, pull: pull, session: session)
        XCTAssertTrue(fixture.posts.isEmpty)
        let selected = preview.selectedDrafts(includeSummary: false)
        XCTAssertEqual(selected.map(\.id), [current.id, previous.id])
        let payload = try XCTUnwrap(preview.payload(includeSummary: false))
        XCTAssertNil(payload.body)
        XCTAssertFalse(payload.text.contains("Out of date"))
        XCTAssertEqual(payload.comments.map(\.side), ["RIGHT", "LEFT"])
        // The LEFT request reads old.md at the merge base but belongs to
        // guide.md in the GitHub patch after the rename.
        XCTAssertEqual(payload.comments.map(\.path), ["guide.md", "guide.md"])
        XCTAssertEqual(payload.comments.map(\.line), [3, 2])
        XCTAssertEqual(payload.comments.map(\.startLine), [2, nil])
        XCTAssertTrue(preview.payload(includeSummary: true)?.text.contains("Out of date") == true)
        XCTAssertFalse(preview.payload(includeSummary: true)?.text.contains("Secret") == true)
        try await client.create(payload, pull: pull, session: session, drafts: selected)
        XCTAssertEqual(fixture.posts.count, 1)
        let checkpoint = try XCTUnwrap(ReviewCheckpointStore(root: fixture.root).latest())
        XCTAssertEqual(checkpoint.items.map { $0.note.id }, selected.map(\.id))
        let sent = try XCTUnwrap(fixture.posts.first)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: sent) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["commit_id", "comments"])
        XCTAssertEqual(json["commit_id"] as? String, reviewHeadID)
        for value in ["Secret", "Private context", "Out of date", "event", current.url.path, current.id.uuidString] {
            XCTAssertFalse(String(decoding: sent, as: UTF8.self).contains(value))
        }
    }

    func testPreviousFeedbackNeedsTheExactHeadAndOneUnambiguousPatch() throws {
        let fixture = Fixture()
        let draft = try fixture.draft(comment: "Old request", previous: true, commit: "ancestor")
        let file = GitHubReviewPreview.File(filename: "guide.md", previousFilename: "old.md", patch: patch)
        for (head, files) in [("unrelated", [file]), (reviewHeadID, [file, file])] {
            let preview = GitHubReviewPreview(
                root: fixture.root, drafts: [draft], files: files, head: head, mergeBase: "ancestor"
            ) { _, _ in Data(fixture.previous.utf8) }
            XCTAssertNil(preview.payload(includeSummary: false))
            XCTAssertTrue(preview.payload(includeSummary: true)?.body?.contains("Old request") == true)
        }
    }

    func testCancelAtEndOfChecksPreventsPostingAndRemovesSnapshot() async throws {
        let fixture = Fixture()
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let draft = try fixture.draft(comment: "A request")
        let notes = ReviewStore(document: draft.url)
        try notes.update { $0 = [draft.note] }
        defer { _ = try? notes.update { $0.removeAll() } }
        let client = GitHubReviewClient(root: fixture.root, run: fixture.run)
        let session = try await client.discover()
        let pull = try XCTUnwrap(session.pulls.first)
        let preview = try await client.preview([draft], pull: pull, session: session)
        let payload = try XCTUnwrap(preview.payload(includeSummary: false))
        do {
            try await client.create(payload, pull: pull, session: session, drafts: [draft]) {
                throw CancellationError()
            }
            XCTFail("Cancelled review was sent")
        } catch is CancellationError {}
        XCTAssertTrue(fixture.posts.isEmpty)
        XCTAssertNil(try ReviewCheckpointStore(root: fixture.root).latest())
        XCTAssertEqual(try notes.load(), [draft.note])
    }

    func testMakingARequestPrivateDuringFinalChecksCancelsDeliveryAndRemovesSnapshot() async throws {
        let fixture = Fixture()
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let draft = try fixture.draft(comment: "Do not send")
        try Data(fixture.current.utf8).write(to: draft.url)
        let notes = ReviewStore(document: draft.url)
        try notes.update { $0 = [draft.note] }
        defer { _ = try? notes.update { $0.removeAll() } }
        let snapshots = ReviewCheckpointStore(root: fixture.root)
        let client = GitHubReviewClient(root: fixture.root) { command in
            // Simulate a second reader editing this note after the preview
            // has been confirmed and a local comparison point has been made.
            if case .api("user", nil) = command, try snapshots.latest() != nil {
                try notes.update { $0[0].intent = .note }
            }
            return try fixture.run(command)
        }
        let session = try await client.discover()
        let pull = try XCTUnwrap(session.pulls.first)
        let preview = try await client.preview([draft], pull: pull, session: session)
        let payload = try XCTUnwrap(preview.payload(includeSummary: false))
        do {
            try await client.create(payload, pull: pull, session: session, drafts: [draft])
            XCTFail("Changed request was sent")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        XCTAssertEqual(try notes.load().first?.intent, .note)
        XCTAssertTrue(fixture.posts.isEmpty)
        XCTAssertNil(try snapshots.latest())
    }

    func testStaleAndPendingReviewsStopBeforePOSTAndUncertainResponsesAreNeverRetried() async throws {
        let fixture = Fixture()
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let client = GitHubReviewClient(root: fixture.root, run: fixture.run)
        let session = try await client.discover()
        let pull = try XCTUnwrap(session.pulls.first)
        let draft = try fixture.draft(comment: "Change")
        let preview = try await client.preview([draft], pull: pull, session: session)
        let payload = try XCTUnwrap(preview.payload(includeSummary: false))
        let store = ReviewStore(document: draft.url)
        defer { _ = try? store.update { $0.removeAll() } }
        func expect(_ reason: GitHubReviewError) async {
            do {
                try await client.create(payload, pull: pull, session: session, drafts: [draft])
                XCTFail("Unexpected review")
            } catch { XCTAssertEqual(error as? GitHubReviewError, reason) }
        }
        await expect(.stale)  // Deleted request.
        try store.update { $0 = [draft.note] }
        fixture.pending = true
        await expect(.pending)
        XCTAssertNil(try ReviewCheckpointStore(root: fixture.root).latest())
        fixture.pending = false
        fixture.remoteHead = "changed"
        await expect(.stale)
        XCTAssertNil(try ReviewCheckpointStore(root: fixture.root).latest())
        fixture.remoteHead = reviewHeadID
        XCTAssertTrue(fixture.posts.isEmpty)
        fixture.rejected = true
        await expect(.rejected)
        XCTAssertNil(try ReviewCheckpointStore(root: fixture.root).latest())
        fixture.rejected = false
        fixture.confirm = false
        await expect(.uncertain)
        XCTAssertEqual(fixture.posts.count, 2)
        XCTAssertNotNil(try ReviewCheckpointStore(root: fixture.root).latest())
    }
}

extension GitHubReviewTests {
    func testPinnedFeedbackIgnoresLocalBranchButRejectsUnrelatedNotesAndUpdatedPR() async throws {
        let fixture = Fixture()
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let client = GitHubReviewClient(root: fixture.root, run: fixture.run)
        let automatic = try await client.discover()
        let pull = try XCTUnwrap(automatic.pulls.first)
        fixture.localHead = reviewBaseID
        let draft = try fixture.draft(comment: "Specific request", commit: reviewHeadID)
        let store = ReviewStore(document: draft.url)
        try store.update { $0 = [draft.note] }
        defer { _ = try? store.update { $0.removeAll() } }
        do {
            _ = try await client.preview([draft], pull: pull, session: automatic)
            XCTFail("An ordinary review must still follow the checked-out commit")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        do {
            _ = try await client.discover()
            XCTFail("Automatic discovery must not infer the destination from an unrelated commit")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .noPull) }
        let pinned = try await client.discover(preferred: pull)
        let unrelated = try fixture.draft(comment: "Wrong branch", commit: reviewBaseID)
        do {
            _ = try await client.preview([unrelated], pull: pull, session: pinned)
            XCTFail("The PR summary must not include unrelated branch feedback")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        let preview = try await client.preview([draft], pull: pull, session: pinned)
        let payload = try XCTUnwrap(preview.payload(includeSummary: false))
        XCTAssertEqual(payload.commitID, reviewHeadID)
        fixture.remoteHead = String(repeating: "e", count: 40)
        do {
            try await client.create(payload, pull: pull, session: pinned, drafts: [draft])
            XCTFail("A force-pushed PR must be reviewed again")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        XCTAssertTrue(fixture.posts.isEmpty)
        fixture.remoteHead = reviewHeadID
        try await client.create(payload, pull: pull, session: pinned, drafts: [draft])
        XCTAssertEqual(fixture.posts.count, 1)
    }

    func testMissingLocalBaseAndUnverifiedSourceFailClosed() async throws {
        let fixture = Fixture()
        let client = GitHubReviewClient(root: fixture.root, run: fixture.run)
        let session = try await client.discover()
        let pull = try XCTUnwrap(session.pulls.first)
        fixture.localBase = "outdated"
        do {
            _ = try await client.comparison(pull, session: session)
            XCTFail("An out-of-date branch cannot be used for this pull request")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .missingRevisions) }
        fixture.localBase = reviewBaseID
        let draft = try fixture.draft(comment: "Check me")
        for text in [nil, fixture.current + " extra content"] {
            let mismatch = ReviewDraft(url: draft.url, note: draft.note, source: text)
            let preview = try await client.preview([mismatch], pull: pull, session: session)
            XCTAssertNil(preview.payload(includeSummary: false))
            XCTAssertTrue(preview.selectedDrafts(includeSummary: false).isEmpty)
            let summary = try XCTUnwrap(preview.payload(includeSummary: true))
            XCTAssertTrue(summary.comments.isEmpty)
            XCTAssertTrue(summary.body?.contains("Check me") == true)
            XCTAssertEqual(preview.selectedDrafts(includeSummary: true).map(\.id), [draft.id])
        }
        XCTAssertTrue(fixture.posts.isEmpty)
    }

    @MainActor
    func testPreviewFindUsesReadOnlyTextAndRequiresLoadedFeedback() async throws {
        _ = NSApplication.shared
        let fixture = Fixture()
        let client = GitHubReviewClient(root: fixture.root, run: fixture.run)
        let sheet = GitHubReviewSheet(client: client, drafts: [try fixture.draft(comment: "Check this")])
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { parent.close() }
        let find = NSMenuItem(title: "", action: #selector(ReaderWindow.findInDocument(_:)), keyEquivalent: "f")
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        XCTAssertFalse(sheet.validateMenuItem(find))
        sheet.begin(on: parent) {}
        defer { if let attached = parent.attachedSheet { parent.endSheet(attached) } }
        for _ in 0..<150 where !sheet.validateMenuItem(find) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(sheet.validateMenuItem(find))
        XCTAssertTrue(sheet.panel.delegate === sheet)
        find.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        XCTAssertFalse(sheet.validateMenuItem(find))
        XCTAssertTrue(fixture.posts.isEmpty)
    }

    @MainActor
    func testMultipleMatchingPRsRequireExplicitSelectionBeforeLoadingFeedback() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a logged-in macOS desktop.")
        _ = NSApplication.shared
        let fixture = Fixture()
        fixture.multiplePulls = true
        let client = GitHubReviewClient(root: fixture.root, run: fixture.run)
        let sheet = GitHubReviewSheet(client: client, drafts: [try fixture.draft(comment: "A request")])
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.makeKeyAndOrderFront(nil)
        defer { parent.close() }
        sheet.begin(on: parent) {}
        let panel = try XCTUnwrap(parent.attachedSheet)
        defer { parent.endSheet(panel) }
        let content = try XCTUnwrap(panel.contentView)
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        let picker = try XCTUnwrap(descendants(content).compactMap { $0 as? NSPopUpButton }.first)
        for _ in 0..<150 where !picker.isEnabled { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(picker.isEnabled)
        XCTAssertEqual(picker.numberOfItems, 3)
        XCTAssertEqual(picker.titleOfSelectedItem, gitHubReviewString("choosePull"))
        XCTAssertEqual(picker.itemArray.dropFirst().map(\.tag), [42, 51])
        let buttons = descendants(content).compactMap { $0 as? NSButton }
        let submit = try XCTUnwrap(buttons.first { $0.title == gitHubReviewString("Create Pending Review") })
        XCTAssertFalse(submit.isEnabled)
        XCTAssertTrue(fixture.posts.isEmpty)
    }

    @MainActor
    func testSheetRequiresExplicitApprovalForSummaryAndCreatingDraft() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a logged-in macOS desktop.")
        _ = NSApplication.shared
        let fixture = Fixture()
        let client = GitHubReviewClient(root: fixture.root, run: fixture.run)
        let draft = try fixture.draft(comment: "Unmatched request", commit: "stale")
        let sheet = GitHubReviewSheet(client: client, drafts: [draft])
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.makeKeyAndOrderFront(nil)
        defer { parent.close() }
        var closed = false
        sheet.begin(on: parent) { closed = true }
        let panel = try XCTUnwrap(parent.attachedSheet)
        let content = try XCTUnwrap(panel.contentView)
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        for _ in 0..<150 {
            if descendants(content).contains(where: { ($0 as? NSButton)?.title.contains("(1)") == true }) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let controls = descendants(content).compactMap { $0 as? NSButton }
        let submit = try XCTUnwrap(controls.first { $0.title == gitHubReviewString("Create Pending Review") })
        XCTAssertFalse(submit.isEnabled)
        XCTAssertEqual(submit.keyEquivalentModifierMask, [.command])
        let include = try XCTUnwrap(controls.first { $0.title.contains("(1)") })
        XCTAssertEqual(include.state, .off)
        include.performClick(nil)
        XCTAssertTrue(submit.isEnabled)
        let text = try XCTUnwrap(descendants(content).compactMap { $0 as? NSTextView }.first)
        XCTAssertTrue(text.string.contains("Unmatched request"))
        XCTAssertGreaterThan(text.visibleRect.height, 0)
        XCTAssertTrue(text.usesFindBar)
        let cancel = try XCTUnwrap(controls.first { $0.title == reviewString("Cancel") })
        XCTAssertEqual(cancel.keyEquivalent, "\u{1b}")
        cancel.performClick(nil)
        for _ in 0..<150 where !closed { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(closed)
        XCTAssertTrue(fixture.posts.isEmpty)
    }
}

extension GitHubReviewTests {
    func testGitHubCLIResponseKeepsAmbiguousAndRejectedOutcomesSeparate() throws {
        for newline in ["\r\n", "\n"] {
            let response = ["HTTP/2.0 200 OK", "Content-Type: application/json", "", "{}"].joined(separator: newline)
            XCTAssertEqual(try GitHubReviewClient.postResponse(Data(response.utf8), exitStatus: 0), Data("{}".utf8))
        }
        for response in ["HTTP/2.0 502 Bad Gateway\n\n{}", "", "HTTP/2.0 200 OK\n"] {
            XCTAssertThrowsError(try GitHubReviewClient.postResponse(Data(response.utf8), exitStatus: 1)) {
                XCTAssertEqual($0 as? GitHubReviewError, .uncertain)
            }
        }
        let rejected = Data("HTTP/2.0 422 Unprocessable Entity\n\n{}".utf8)
        XCTAssertThrowsError(try GitHubReviewClient.postResponse(rejected, exitStatus: 1)) {
            XCTAssertEqual($0 as? GitHubReviewError, .rejected)
        }
    }
}
