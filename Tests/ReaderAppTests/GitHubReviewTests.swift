import AppKit
import Foundation
import ReaderRendering
import SwiftUI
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
        var readFailure: GitHubReviewError?
        var multiplePulls = false
        var localBase = reviewBaseID
        var confirm = true
        var responseState = "PENDING"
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
                let review = #"{"id":123,"state":"PENDING","user":{"login":"alice"}}"#
                if let input {
                    XCTAssertEqual(path, "repos/editor/docs/pulls/42/reviews")
                    let checkpoint = try ReviewCheckpointStore(root: root).latest()
                    XCTAssertNotNil(checkpoint)
                    posts.append(input)
                    if rejected { throw GitHubReviewError.rejected }
                    return Data((confirm ? review.replacingOccurrences(of: "PENDING", with: responseState) : "{}").utf8)
                }
                if let readFailure { throw readFailure }
                switch path.components(separatedBy: "?").first {
                case "user": return Data(#"{"login":"alice"}"#.utf8)
                case "repos/editor/docs/pulls":
                    guard multiplePulls else { return Data("[\(pull)]".utf8) }
                    let other = pull.replacingOccurrences(of: #""number":42"#, with: #""number":51"#)
                    return Data("[\(pull),\(other),\(pull)]".utf8)
                case "repos/editor/docs/pulls/42": return Data(pull.utf8)
                case "repos/editor/docs/pulls/51":
                    return Data(pull.replacingOccurrences(of: #""number":42"#, with: #""number":51"#).utf8)
                case "repos/editor/docs/pulls/42/reviews", "repos/editor/docs/pulls/51/reviews":
                    return Data((pending ? "[\(review)]" : "[]").utf8)
                case "repos/editor/docs/pulls/42/files", "repos/editor/docs/pulls/51/files":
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
        let reviewID = try await client.create(payload, pull: pull, session: session, drafts: selected)
        XCTAssertEqual(reviewID, 123)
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

    func testSubmitPublishesOneCommentReviewWithOnlyVerifiedSuggestions() async throws {
        let fixture = Fixture()
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let client = GitHubReviewClient(root: fixture.root, run: fixture.run)
        let session = try await client.discover()
        let pull = try XCTUnwrap(session.pulls.first)
        let current = try fixture.draft(comment: "Use **these** words")
        let old = try fixture.draft(comment: "Removed", previous: true, commit: "ancestor")
        let stale = try fixture.draft(comment: "Unrelated", commit: "other")
        let store = ReviewStore(document: current.url)
        try store.update { $0 = [current.note, old.note, stale.note] }
        defer { _ = try? store.update { $0.removeAll() } }
        let suggested = try fixture.draft(comment: GitHubReviewPreview.suggestionBlock("new wording"))
        let draftPreview = try await client.preview([suggested], pull: pull, session: session)
        let outgoing = try XCTUnwrap(draftPreview.payload(includeSummary: false)?.comments.first)
        XCTAssertTrue(outgoing.body.hasSuffix("\n\n```suggestion\nnew wording\n```"))
        var preview = try await client.preview([current, old, stale], pull: pull, session: session)
        XCTAssertEqual(preview.originalLines(at: 0), "new\nmore")
        XCTAssertFalse(preview.suggest("new\nmore", at: 0))
        XCTAssertFalse(preview.suggest("wrong side", at: 1))
        XCTAssertFalse(preview.suggest("stale", at: 2))
        XCTAssertTrue(preview.suggest("1. `new`\r\n2. more", at: 0))
        let submission = try XCTUnwrap(preview.payload(includeSummary: false, submit: true))
        XCTAssertFalse(try XCTUnwrap(submission.body).isEmpty)
        fixture.responseState = "COMMENTED"
        try await client.create(
            submission, pull: pull, session: session, drafts: preview.selectedDrafts(includeSummary: false))
        XCTAssertEqual(fixture.posts.count, 1)
        let input = try XCTUnwrap(fixture.posts.first)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: input) as? [String: Any])
        XCTAssertEqual(json["event"] as? String, "COMMENT")
        XCTAssertEqual(json["body"] as? String, submission.body)
        let comments = try XCTUnwrap(json["comments"] as? [[String: Any]])
        XCTAssertEqual(comments.count, 2)
        XCTAssertEqual(comments.first?["line"] as? Int, 3)
        XCTAssertEqual(comments.first?["start_line"] as? Int, 2)
        XCTAssertEqual(comments.first?["start_side"] as? String, "RIGHT")
        XCTAssertTrue(
            try XCTUnwrap(comments.first?["body"] as? String).hasSuffix("```suggestion\n1. `new`\n2. more\n```"))
        XCTAssertFalse(String(decoding: input, as: UTF8.self).contains("Unrelated"))
        XCTAssertTrue(preview.suggest("", at: 0))
        let deletion = try XCTUnwrap(preview.payload(includeSummary: false)?.comments.first)
        XCTAssertTrue(deletion.body.hasSuffix("```suggestion\n```"))
        XCTAssertEqual(PullRequestSuggestion.replacement(in: deletion.body), "")
        XCTAssertTrue(preview.suggest(nil, at: 0))
        XCTAssertFalse(try XCTUnwrap(preview.payload(includeSummary: false)).text.contains("```suggestion"))
    }

    func testCombiningMarkAfterPatchMarkerKeepsItsLine() {
        let line = "\u{301}text"
        XCTAssertEqual(
            GitHubReviewPreview.lines(
                for: NSRange(location: 0, length: 1), in: line,
                patch: "@@ -0,0 +1 @@\n+\(line)", previous: false), 1...1)
    }

    func testPartialSelectionUsesCompleteSourceLineAndProtectsFencedMarkdown() throws {
        let fixture = Fixture()
        let source = "intro\r\nKeep 🦊 **here**.\r\nother"
        let range = (source as NSString).range(of: "here")
        let digest = PassageAnchor.fingerprint(source)
        let anchor = try XCTUnwrap(PassageAnchor(text: source, selection: range, sourceRange: range, digest: digest))
        let info = ReviewSource(digest: digest, range: range, side: "current", commit: reviewHeadID, path: "guide.md")
        let note = ReviewNote(anchor: anchor, comment: "Use a code block", intent: .change, source: info)
        let draft = ReviewDraft(url: fixture.root.appendingPathComponent("guide.md"), note: note, source: source)
        let file = GitHubReviewPreview.File(
            filename: "guide.md", previousFilename: nil, patch: "@@ -1,2 +1,3 @@\n intro\n+Keep 🦊 **here**.\n other")
        var preview = GitHubReviewPreview(
            root: fixture.root, drafts: [draft], files: [file], head: reviewHeadID, mergeBase: nil
        ) { _, _ in Data(source.utf8) }
        XCTAssertEqual(preview.originalLines(at: 0), "Keep 🦊 **here**.")
        XCTAssertTrue(preview.suggest("```swift\nlet n = 1\n```", at: 0))
        let comment = try XCTUnwrap(preview.payload(includeSummary: false, submit: true)?.comments.first)
        XCTAssertEqual(PullRequestSuggestion.replacement(in: comment.body), "```swift\nlet n = 1\n```")
        XCTAssertNil(comment.startLine)
        XCTAssertEqual(comment.line, 2)
        XCTAssertTrue(comment.body.hasSuffix("````suggestion\n```swift\nlet n = 1\n```\n````"))
    }

    func testSuggestionRestorationChecksTheMessageAndRevisionInsteadOfTheRow() throws {
        let fixture = Fixture()
        let first = try fixture.draft(comment: "Use a duration")
        let second = try fixture.draft(comment: "Clarify the units")
        func review(_ drafts: [ReviewDraft], head: String = reviewHeadID) -> GitHubReviewPreview {
            GitHubReviewPreview(
                root: fixture.root, drafts: drafts,
                files: [.init(filename: "guide.md", previousFilename: nil, patch: patch)],
                head: head, mergeBase: nil
            ) { _, _ in Data(fixture.current.utf8) }
        }
        var original = review([first, second])
        XCTAssertTrue(original.suggest("30 seconds", at: 1))
        var reordered = review([second, first])
        reordered.restore(original.suggestions)
        XCTAssertEqual(reordered.replacements, [0: "30 seconds"])
        var changed = review([second], head: reviewBaseID)
        changed.restore(original.suggestions)
        XCTAssertTrue(changed.replacements.isEmpty)
        var rewritten = second.note
        rewritten.comment = "Check cost"
        var edited = review([ReviewDraft(url: second.url, note: rewritten, source: second.source)])
        edited.restore(original.suggestions)
        XCTAssertTrue(edited.replacements.isEmpty)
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
    func testSubmitButtonPublishesThePreviewOnceAndPendingRemainsOptional() async throws {
        _ = NSApplication.shared
        let fixture = Fixture()
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let draft = try fixture.draft(comment: "Check **this**")
        let store = ReviewStore(document: draft.url)
        try store.update { $0 = [draft.note] }
        defer { _ = try? store.update { $0.removeAll() } }
        let sheet = GitHubReviewSheet(client: GitHubReviewClient(root: fixture.root, run: fixture.run), drafts: [draft])
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 640),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { parent.close() }
        sheet.begin(on: parent) {}
        defer { if let attached = parent.attachedSheet { parent.endSheet(attached) } }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let root = try XCTUnwrap(sheet.panel.contentView)
        for _ in 0..<150 {
            if descendants(root).contains(where: {
                ($0 as? NSButton)?.title == gitHubReviewString("pendingOption") && !$0.isHiddenOrHasHiddenAncestor
            }) {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let views = descendants(root).filter { !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertTrue(views.contains { ($0 as? NSTextField)?.stringValue == "#42  Review" })
        XCTAssertFalse(views.contains { ($0 as? NSPopUpButton)?.pullsDown == false })
        let buttons = views.compactMap { $0 as? NSButton }
        let open = try XCTUnwrap(buttons.first { $0.title == gitHubReviewString("Open on GitHub") })
        let pending = try XCTUnwrap(buttons.first { $0.title == gitHubReviewString("pendingOption") })
        XCTAssertTrue(pending.isEnabled)
        XCTAssertEqual(pending.state, .off)
        let submit = try XCTUnwrap(buttons.first { $0.title == gitHubReviewString("submit") })
        let text = try XCTUnwrap(views.compactMap { $0 as? NSTextView }.first { !$0.isEditable })
        XCTAssertTrue(text.string.contains("Check this"))
        XCTAssertTrue(text.string.contains(gitHubReviewString("defaultSummary")))
        try await captureExploreWindow(sheet.panel, named: "github-review-preview")
        pending.performClick(nil)
        XCTAssertEqual(submit.title, gitHubReviewString("Create Pending Review"))
        XCTAssertFalse(text.string.contains(gitHubReviewString("defaultSummary")))
        pending.performClick(nil)
        let intro = try XCTUnwrap(views.compactMap { $0 as? MarkdownComposerView }.first)
        let wording = "    Check queue threshold\n\nVerify **rollback**.  \nThen update the drill.\n"
        intro.selectPullSource(true)
        intro.editPullMarkdown(wording)
        intro.selectPullSource(false)
        XCTAssertTrue(text.string.contains("Verify rollback."))
        XCTAssertTrue(fixture.posts.isEmpty)
        fixture.readFailure = .offline
        submit.performClick(nil)
        XCTAssertFalse(open.isEnabled)
        for _ in 0..<150 where submit.title != pullRequestString("retry") {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(submit.title, pullRequestString("retry"))
        XCTAssertTrue(open.isEnabled)
        XCTAssertTrue(submit.isEnabled)
        XCTAssertTrue(fixture.posts.isEmpty)
        let icon = try XCTUnwrap(
            descendants(root).compactMap { $0 as? NSImageView }.first {
                $0.identifier?.rawValue == "GitHubReviewOutcome"
            })
        XCTAssertFalse(icon.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(icon.contentTintColor, .systemOrange)
        try await captureExploreWindow(sheet.panel, named: "github-review-offline")
        fixture.readFailure = nil
        submit.performClick(nil)
        for _ in 0..<150 where !submit.isEnabled || submit.title != gitHubReviewString("submit") {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(submit.isEnabled)
        XCTAssertTrue(icon.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(submit.title, gitHubReviewString("submit"))
        XCTAssertTrue(text.string.contains("Check this"))
        XCTAssertTrue(fixture.posts.isEmpty, "Retry only refreshes the preview")
        fixture.rejected = true
        submit.performClick(nil)
        for _ in 0..<150 where fixture.posts.isEmpty || !submit.isEnabled {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(submit.isEnabled, "A definite rejection keeps the review editable")
        XCTAssertFalse(submit.isHidden)
        XCTAssertTrue(pending.isEnabled)
        XCTAssertEqual(icon.contentTintColor, .systemOrange)
        XCTAssertEqual(intro.string, wording)
        XCTAssertEqual(fixture.posts.count, 1, "Nothing is sent again without another confirmation")
        fixture.posts.removeAll()
        fixture.rejected = false
        fixture.responseState = "COMMENTED"
        submit.performClick(nil)
        XCTAssertFalse(submit.isEnabled)
        let close = try XCTUnwrap(buttons.first { $0.title == reviewString("Cancel") })
        for _ in 0..<150 where close.title != gitHubReviewString("Done") {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(close.title, gitHubReviewString("Done"))
        XCTAssertTrue(open.isEnabled)
        XCTAssertFalse(close.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(submit.isHidden)
        XCTAssertTrue(pending.isHidden)
        XCTAssertTrue(text.string.contains("Check this"))
        XCTAssertFalse(text.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(icon.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(icon.contentTintColor, .systemGreen)
        try await captureExploreWindow(sheet.panel, named: "github-review-submitted")
        XCTAssertEqual(fixture.posts.count, 1)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(fixture.posts.first)) as? [String: Any])
        XCTAssertEqual(json["event"] as? String, "COMMENT")
        XCTAssertEqual(json["body"] as? String, wording)
    }

    @MainActor
    func testFormattedReviewKeepsPunctuationWithTheCommentAndLeavesOtherParagraphsAlone() throws {
        let cases: [(String, String, String, NSWritingDirection)] = [
            ("سؤال", "🦊 **Opening** hours?", "🦊 Opening hours?", .leftToRight),
            ("Question", "10 — متى يفتح؟", "10 — متى يفتح؟", .rightToLeft),
        ]
        for (label, markdown, plain, direction) in cases {
            let prefix = label + " — "
            let body = prefix + markdown + "\n\n" + GitHubReviewPreview.suggestionBlock("Open at 9.")
            let result = GitHubReviewSheet.formattedBody(body, labelled: true)
            XCTAssertTrue(result.string.hasPrefix(prefix + plain + "\n"))
            let note = (result.string as NSString).range(of: plain)
            XCTAssertNotEqual(note.location, NSNotFound)
            guard note.location != NSNotFound else { continue }
            var span = NSRange()
            let attribute = result.attribute(
                .writingDirection, at: NSMaxRange(note) - 1, longestEffectiveRange: &span,
                in: NSRange(location: 0, length: result.length))
            XCTAssertEqual(attribute as? [NSNumber], [NSNumber(value: direction.rawValue)])
            XCTAssertEqual(span, note)
            let copy = GitHubReviewSheet.formattedBody(body, labelled: false)
            XCTAssertTrue(copy.string.utf8.elementsEqual(result.string.utf8))
            XCTAssertNil(copy.attribute(.writingDirection, at: NSMaxRange(note) - 1, effectiveRange: nil))
        }
    }

    @MainActor
    func testUnconfirmedSubmissionKeepsPreviewAndNeverOffersResend() async throws {
        _ = NSApplication.shared
        let fixture = Fixture()
        fixture.confirm = false
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let draft = try fixture.draft(comment: "Please include the opening hours.")
        let store = ReviewStore(document: draft.url)
        try store.update { $0 = [draft.note] }
        defer { _ = try? store.update { $0.removeAll() } }

        // Hold the transport after the preflight. There is no host or account involved.
        let response = DispatchSemaphore(value: 0)
        defer { response.signal() }
        let client = GitHubReviewClient(root: fixture.root) { command in
            if case .api(_, .some) = command { response.wait() }
            return try fixture.run(command)
        }
        let sheet = GitHubReviewSheet(client: client, drafts: [draft])
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 640),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { parent.close() }
        sheet.begin(on: parent) {}
        defer { if let attached = parent.attachedSheet { parent.endSheet(attached) } }
        let root = try XCTUnwrap(sheet.panel.contentView)
        func views(_ view: NSView) -> [NSView] {
            view.isHidden ? [] : [view] + view.subviews.flatMap(views)
        }
        func visibleButton(_ name: String) -> NSButton? {
            views(root).compactMap { $0 as? NSButton }.first { $0.title == name }
        }
        let submitTitle = gitHubReviewString("submit")
        for _ in 0..<150 where visibleButton(submitTitle) == nil { try await Task.sleep(for: .milliseconds(20)) }
        let action = try XCTUnwrap(visibleButton(submitTitle))
        let open = try XCTUnwrap(visibleButton(gitHubReviewString("Open on GitHub")))
        let cancel = try XCTUnwrap(visibleButton(reviewString("Cancel")))
        let status = try XCTUnwrap(views(root).compactMap { $0 as? ReviewStatusLine }.first)
        action.performClick(nil)
        for _ in 0..<150 where cancel.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(action.isEnabled)
        XCTAssertFalse(cancel.isEnabled)
        XCTAssertFalse(open.isEnabled)
        XCTAssertTrue(action.isHidden)
        XCTAssertTrue(cancel.isHidden)
        XCTAssertFalse(views(root).contains { $0 is NSSegmentedControl })
        let preview = try XCTUnwrap(
            views(root).compactMap { $0 as? NSTextView }.first { $0.string.contains(draft.note.comment) })
        let note = (preview.string as NSString).range(of: draft.note.comment)
        let direction = preview.attributedString().attribute(
            .writingDirection, at: NSMaxRange(note) - 1, effectiveRange: nil)
        XCTAssertEqual(direction as? [NSNumber], [NSNumber(value: NSWritingDirection.leftToRight.rawValue)])
        XCTAssertEqual(status.message, gitHubReviewString("sendingReview"))
        let spinner = try XCTUnwrap(views(status).compactMap { $0 as? NSProgressIndicator }.first)
        XCTAssertEqual(spinner.accessibilityLabel(), status.message)
        try await captureExploreWindow(sheet.panel, named: "github-review-sending")
        response.signal()
        for _ in 0..<150 where !cancel.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(status.message, GitHubReviewError.uncertain.message)
        XCTAssertTrue(open.isEnabled)
        XCTAssertTrue(spinner.isHidden)
        XCTAssertTrue(action.isHidden)
        XCTAssertNil(visibleButton(pullRequestString("retry")))
        XCTAssertNotNil(visibleButton(gitHubReviewString("Open on GitHub")))
        XCTAssertNotNil(visibleButton(gitHubReviewString("Done")))
        XCTAssertTrue(views(root).compactMap { $0 as? NSTextView }.contains { $0.string.contains(draft.note.comment) })
        XCTAssertEqual(fixture.posts.count, 1)
        let input = try XCTUnwrap(fixture.posts.first)
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: input) as? [String: Any])
        let comments = try XCTUnwrap(request["comments"] as? [[String: Any]])
        let sent = try XCTUnwrap(comments.first?["body"] as? String)
        let expected = gitHubReviewString("Suggested change") + " — " + draft.note.comment
        XCTAssertTrue(sent.utf8.elementsEqual(expected.utf8))
        try await captureExploreWindow(sheet.panel, named: "github-review-unconfirmed")
        guard CGSessionCopyCurrentDictionary() != nil else { return }
        sheet.panel.openInBrowser = { url in
            XCTAssertEqual(url.absoluteString, "https://github.com/editor/docs/pull/42/files")
            return false
        }
        open.performClick(nil)
        let warning = try XCTUnwrap(sheet.panel.attachedSheet)
        let contents = views(try XCTUnwrap(warning.contentView))
        let done = try XCTUnwrap(
            contents.compactMap { $0 as? NSButton }.first { $0.title == gitHubReviewString("Done") })
        done.performClick(nil)
        for _ in 0..<150 where sheet.panel.attachedSheet != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(sheet.panel.attachedSheet)
        XCTAssertTrue(parent.attachedSheet === sheet.panel)
        XCTAssertEqual(status.message, GitHubReviewError.uncertain.message)
        XCTAssertNil(visibleButton(pullRequestString("retry")))
        XCTAssertEqual(fixture.posts.count, 1)
    }

    @MainActor
    func testSoleDestinationShowsNumberAndPrivateCopyEditorWithoutAnExtraPickerOrWaitingSpinner() async throws {
        _ = NSApplication.shared
        let fixture = Fixture()
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let response = DispatchSemaphore(value: 0)
        defer { response.signal() }
        let client = GitHubReviewClient(root: fixture.root) { command in
            if case .api(let path, nil) = command, path.contains("/files") { response.wait() }
            return try fixture.run(command)
        }
        let draft = try fixture.draft(comment: "Do not send me", intent: .note)
        try fixture.current.write(to: draft.url, atomically: true, encoding: .utf8)
        let item = CommentItem(url: draft.url.resolvingSymlinksInPath(), note: draft.note, path: "guide.md")
        let store = ReviewStore(document: item.url)
        try store.update { $0 = [draft.note] }
        defer { _ = try? store.update { $0.removeAll() } }
        let sheet = GitHubReviewSheet(client: client, drafts: [], items: [item])
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { parent.close() }
        sheet.begin(on: parent) {}
        let panel = try XCTUnwrap(parent.attachedSheet)
        defer { parent.endSheet(panel) }
        let content = try XCTUnwrap(panel.contentView)
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        let controls = descendants(content)
        let progress = try XCTUnwrap(controls.compactMap { $0 as? NSProgressIndicator }.first)
        for _ in 0..<150 where !progress.isHidden { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(progress.isHidden)
        XCTAssertTrue(
            controls.compactMap { $0 as? NSTextField }.contains {
                !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.hasPrefix("#42")
            })
        XCTAssertFalse(
            controls.compactMap { $0 as? NSPopUpButton }.contains { !$0.pullsDown && !$0.isHiddenOrHasHiddenAncestor })
        let editor = try XCTUnwrap(controls.compactMap { $0 as? NSHostingView<GitHubOutgoingComments> }.first)
        XCTAssertFalse(editor.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(editor.rootView.composer.messages.isEmpty)
        let preview = try XCTUnwrap(
            controls.compactMap { $0 as? NSButton }.first { $0.title == gitHubReviewString("Review preview") })
        XCTAssertFalse(preview.isEnabled)
        XCTAssertEqual(preview.toolTip, gitHubReviewString("fillCopies"))
        try await captureExploreWindow(panel, named: "github-review-private-copy")
        content.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(editor.visibleRect.height, 0)
        XCTAssertEqual(panel.contentLayoutRect.height, content.fittingSize.height, accuracy: 1)
        let messageHeight = panel.contentLayoutRect.height
        let composer = editor.rootView.composer
        composer.messages[item.note.id] = "   \n"
        XCTAssertFalse(preview.isEnabled)
        XCTAssertEqual(composer.batch.availableCopy(for: item), draft.note.comment)
        composer.messages[item.note.id] = ""
        XCTAssertFalse(preview.isEnabled)
        for _ in 0..<100 where !descendants(editor).contains(where: { $0 is MarkdownComposerView }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let copy = try XCTUnwrap(descendants(editor).compactMap { $0 as? MarkdownComposerView }.first)
        XCTAssertTrue(copy.string.isEmpty)
        copy.selectPullSource(true)
        let outgoing = "Which **days** are open to visitors?  \nPlease check the calendar."
        copy.editPullMarkdown(outgoing)
        copy.selectPullSource(false)
        XCTAssertEqual(composer.messages[item.note.id], outgoing)
        XCTAssertTrue(preview.isEnabled)
        XCTAssertNil(composer.batch.availableCopy(for: item))
        XCTAssertNil(preview.toolTip)
        try await captureExploreWindow(panel, named: "github-review-message")
        let open = try XCTUnwrap(
            controls.compactMap { $0 as? NSButton }.first { $0.title == gitHubReviewString("Open on GitHub") })
        XCTAssertEqual(panel.contentLayoutRect.height, messageHeight)
        preview.performClick(nil)
        XCTAssertTrue(editor.isHidden)
        XCTAssertTrue(preview.isHidden)
        XCTAssertFalse(open.isEnabled)
        XCTAssertFalse(progress.isHiddenOrHasHiddenAncestor)
        XCTAssertLessThan(panel.contentLayoutRect.height, messageHeight)
        try await captureExploreWindow(panel, named: "github-review-checking-copies")
        response.signal()
        for _ in 0..<150 where !progress.isHidden { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(open.isEnabled)
        XCTAssertEqual(preview.title, gitHubReviewString("submit"))
        XCTAssertTrue(preview.isEnabled)
        let text = try XCTUnwrap(
            descendants(content).compactMap { $0 as? NSTextView }.first {
                !$0.isEditable && !$0.isHiddenOrHasHiddenAncestor && $0.enclosingScrollView is ReviewScrollView
            })
        XCTAssertTrue(text.string.contains("Which days are open to visitors?"))
        XCTAssertFalse(text.string.contains(draft.note.comment))
        XCTAssertEqual(composer.items.first?.note.comment, "Do not send me")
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
        func activePicker() -> NSPopUpButton? {
            descendants(content).compactMap { $0 as? NSPopUpButton }.first { $0.isEnabled && !$0.pullsDown }
        }
        for _ in 0..<150 where activePicker() == nil { try await Task.sleep(for: .milliseconds(20)) }
        let picker = try XCTUnwrap(activePicker())
        XCTAssertTrue(picker.isEnabled)
        XCTAssertEqual(picker.numberOfItems, 3)
        XCTAssertEqual(picker.titleOfSelectedItem, gitHubReviewString("choosePull"))
        XCTAssertEqual(picker.itemArray.dropFirst().map(\.tag), [42, 51])
        try await captureExploreWindow(panel, named: "github-review-choose-pull")
        let visible = descendants(content).filter { !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertFalse(visible.contains { ($0 as? NSButton)?.title == gitHubReviewString("submit") })
        XCTAssertFalse(visible.contains { $0 is NSSegmentedControl })
        XCTAssertLessThan(panel.contentLayoutRect.height, 300)
        picker.selectItem(withTag: 42)
        picker.sendAction(picker.action, to: picker.target)
        for _ in 0..<150 where !picker.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(picker.isEnabled)
        XCTAssertGreaterThanOrEqual(panel.contentLayoutRect.height, 510)
        XCTAssertTrue(descendants(content).contains { ($0 as? NSTextView)?.string.contains("A request") == true })
        let intro = try XCTUnwrap(
            descendants(content).compactMap { $0 as? MarkdownComposerView }.first {
                $0.placeholder == gitHubReviewString("introduction")
            })
        let pending = try XCTUnwrap(
            descendants(content).compactMap { $0 as? NSButton }.first {
                $0.title == gitHubReviewString("pendingOption")
            })
        let wording = "### A summary for this branch\n\n- [ ] Verify **rollback** before release."
        intro.selectPullSource(true)
        intro.editPullMarkdown(wording)
        intro.selectPullSource(false)
        let undo = try XCTUnwrap(intro.textView.undoManager)
        XCTAssertTrue(undo.canUndo)
        pending.performClick(nil)
        for number in [51, 42] {
            picker.selectItem(withTag: number)
            picker.sendAction(picker.action, to: picker.target)
            for _ in 0..<150 where !picker.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(picker.isEnabled)
            XCTAssertEqual(intro.string, number == 42 ? wording : "")
            XCTAssertFalse(undo.canUndo)
            XCTAssertFalse(undo.canRedo)
            XCTAssertEqual(pending.state, number == 42 ? .on : .off)
        }
        XCTAssertTrue(fixture.posts.isEmpty)
    }

    @MainActor
    func testSuggestionEditorOnlyOffersUpdateForAChangedReplacement() async throws {
        _ = NSApplication.shared
        let fixture = Fixture()
        let client = GitHubReviewClient(root: fixture.root, run: fixture.run)
        let session = try await client.discover()
        var preview = try await client.preview(
            [try fixture.draft(comment: "Clarify")], pull: XCTUnwrap(session.pulls.first), session: session)
        XCTAssertTrue(preview.suggest("A replacement", at: 0))
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 640),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.makeKeyAndOrderFront(nil)
        defer { parent.close() }
        let editor = GitHubSuggestionEditor(preview: preview, index: 0)
        let updated = expectation(description: "Draft updated after explicit command")
        var changes: [String] = []
        editor.present(on: parent) { proposal in
            if let text = proposal.replacements[0] { changes.append(text) }
            updated.fulfill()
        }
        let sheet = try XCTUnwrap(parent.attachedSheet)
        defer { if parent.attachedSheet === sheet { parent.endSheet(sheet, returnCode: .cancel) } }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(try XCTUnwrap(sheet.contentView))
        let buttons = views.compactMap { $0 as? NSButton }
        let update = try XCTUnwrap(buttons.first { $0.title == gitHubReviewString("updateSuggestion") })
        let remove = try XCTUnwrap(buttons.first { $0.title == gitHubReviewString("removeSuggestion") })
        let input = try XCTUnwrap(views.compactMap { $0 as? MarkdownComposerView }.first)
        XCTAssertTrue(remove.hasDestructiveAction)
        let cancel = try XCTUnwrap(buttons.first { $0.title == reviewString("Cancel") })
        sheet.contentView?.layoutSubtreeIfNeeded()
        let footer = [remove, cancel, update].map { $0.convert($0.bounds, to: sheet.contentView) }
        XCTAssertTrue(footer.allSatisfy { $0.minY <= footer[0].midY && $0.maxY >= footer[0].midY })
        XCTAssertFalse(footer[0].intersects(footer[1]))
        XCTAssertFalse(footer[1].intersects(footer[2]))
        XCTAssertTrue(remove.keyEquivalent.isEmpty)
        XCTAssertEqual(cancel.keyEquivalent, "\u{1b}")
        XCTAssertEqual(input.textView.accessibilityPlaceholderValue(), pullRequestString("deleteLines"))
        input.selectPullSource(true)
        XCTAssertFalse(update.isEnabled)
        input.editPullMarkdown("")
        XCTAssertTrue(update.hasDestructiveAction)
        XCTAssertEqual(update.title, gitHubReviewString("suggestDeletion"))
        sheet.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(cancel.convert(cancel.bounds, to: sheet.contentView), footer[1])
        try await captureExploreWindow(sheet, named: "github-review-delete-lines")
        input.editPullMarkdown("New replacement")
        XCTAssertTrue(update.isEnabled)
        XCTAssertFalse(update.hasDestructiveAction)
        XCTAssertEqual(update.title, gitHubReviewString("updateSuggestion"))
        try await captureExploreWindow(sheet, named: "github-review-suggestion")
        input.editPullMarkdown("A replacement")
        XCTAssertFalse(update.isEnabled)
        input.editPullMarkdown("**Final** wording")
        input.selectPullSource(false)
        func sendReturn(_ modifiers: NSEvent.ModifierFlags) throws -> Bool {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: sheet.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            return sheet.performKeyEquivalent(with: event)
        }
        XCTAssertFalse(try sendReturn([]))
        XCTAssertTrue(changes.isEmpty)
        XCTAssertTrue(try sendReturn(.command))
        await fulfillment(of: [updated], timeout: 5)
        XCTAssertEqual(changes, ["**Final** wording"])
        XCTAssertTrue(fixture.posts.isEmpty)
    }

    @MainActor
    func testExistingPendingReviewShowsRecoveryWithoutAnotherSendAction() async throws {
        _ = NSApplication.shared
        let fixture = Fixture()
        fixture.pending = true
        let client = GitHubReviewClient(root: fixture.root, run: fixture.run)
        let sheet = GitHubReviewSheet(client: client, drafts: [try fixture.draft(comment: "A request")])
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 640),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { parent.close() }
        sheet.begin(on: parent) {}
        defer { if let attached = parent.attachedSheet { parent.endSheet(attached) } }
        let root = try XCTUnwrap(sheet.panel.contentView)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let reason = GitHubReviewError.pending.message(for: 42)
        for _ in 0..<150 {
            if descendants(root).contains(where: { ($0 as? NSTextField)?.stringValue == reason }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let visible = descendants(root).filter { !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertTrue(visible.contains { ($0 as? NSTextField)?.stringValue == reason })
        let titles = visible.compactMap { ($0 as? NSButton)?.title }
        XCTAssertEqual(Set(titles), [gitHubReviewString("Open on GitHub"), gitHubReviewString("Done")])
        XCTAssertFalse(visible.contains { $0 is NSSegmentedControl || $0 is NSTextView })
        XCTAssertLessThan(sheet.panel.contentLayoutRect.height, 300)
        try await captureExploreWindow(sheet.panel, named: "github-review-pending")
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
        let includeTitle = String(format: gitHubReviewString("includeSummary"), 1)
        for _ in 0..<150 {
            if descendants(content).contains(where: { ($0 as? NSButton)?.title == includeTitle }) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let controls = descendants(content).compactMap { $0 as? NSButton }
        let submit = try XCTUnwrap(controls.first { $0.title == gitHubReviewString("submit") })
        XCTAssertFalse(submit.isEnabled)
        XCTAssertTrue(submit.isHidden)
        XCTAssertEqual(submit.keyEquivalentModifierMask, [.command])
        let include = try XCTUnwrap(controls.first { $0.title == includeTitle })
        XCTAssertEqual(include.state, .off)
        let pending = try XCTUnwrap(controls.first { $0.title == gitHubReviewString("pendingOption") })
        XCTAssertTrue(pending.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(
            descendants(content).contains {
                ($0 as? NSTextField)?.stringValue == gitHubReviewString("noLines") && !$0.isHiddenOrHasHiddenAncestor
            })
        let format = try XCTUnwrap(
            descendants(content).compactMap { $0 as? NSSegmentedControl }.first {
                $0.accessibilityLabel() == gitHubReviewString("Review preview")
            })
        XCTAssertTrue(format.isHiddenOrHasHiddenAncestor)
        try await captureExploreWindow(panel, named: "github-review-unmatched")
        include.performClick(nil)
        XCTAssertTrue(submit.isEnabled)
        XCTAssertFalse(submit.isHidden)
        XCTAssertFalse(pending.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(format.isHiddenOrHasHiddenAncestor)
        let text = try XCTUnwrap(
            descendants(content).compactMap { $0 as? NSTextView }.first {
                !$0.isEditable && $0.accessibilityLabel() == gitHubReviewString("Review preview")
            })
        XCTAssertTrue(text.string.contains("Unmatched request"))
        XCTAssertGreaterThan(text.visibleRect.height, 0)
        XCTAssertTrue(text.usesFindBar)
        try await captureExploreWindow(panel, named: "github-review-summary")
        include.performClick(nil)
        XCTAssertFalse(submit.isEnabled)
        XCTAssertTrue(text.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(text.string.isEmpty)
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

extension GitHubReviewTests {
    @MainActor
    func testSelectedPrivateCommentCreatesAnIndependentMessageAndRevalidatesBeforeSubmit() async throws {
        let fixture = Fixture()
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.localHead = "not-the-reviewed-branch"
        let client = GitHubReviewClient(root: fixture.root, run: fixture.run)
        let session = try await client.commentDestinations(preferred: nil)
        let pull = try XCTUnwrap(session.pulls.first)
        XCTAssertTrue(session.isPinned)
        let privateDraft = try fixture.draft(comment: "Private thinking", intent: .note)
        let other = try fixture.draft(comment: "Unselected question", intent: .question)
        try fixture.current.write(to: privateDraft.url, atomically: true, encoding: .utf8)
        let item = CommentItem(
            url: privateDraft.url.resolvingSymlinksInPath(), note: privateDraft.note, path: "guide.md")
        let store = ReviewStore(document: item.url)
        try store.update { $0 = [privateDraft.note, other.note] }
        defer { _ = try? store.update { $0.removeAll() } }
        let composer = GitHubCommentComposer(items: [item])
        XCTAssertTrue(composer.messages.isEmpty)
        XCTAssertThrowsError(try composer.batch.prepare(root: fixture.root))
        composer.select(42)
        composer.messages[item.note.id] = "When does the return period begin?"
        composer.select(88)
        XCTAssertNil(composer.messages[item.note.id])
        composer.select(42)
        XCTAssertEqual(composer.messages[item.note.id], "When does the return period begin?")
        let batch = composer.batch
        XCTAssertThrowsError(try batch.prepare(root: fixture.root.appendingPathComponent("another-project")))
        let preview = try await client.preview([], pull: pull, session: session, copies: batch)
        let drafts = preview.selectedDrafts(includeSummary: false)
        let payload = try XCTUnwrap(preview.payload(includeSummary: false, submit: true))
        XCTAssertEqual(payload.comments.map(\.body), ["When does the return period begin?"])
        XCTAssertTrue(fixture.posts.isEmpty)
        fixture.responseState = "COMMENTED"
        try await client.create(payload, pull: pull, session: session, drafts: drafts, copies: batch)
        XCTAssertEqual(try store.load().first, privateDraft.note)
        let bytes = String(decoding: try XCTUnwrap(fixture.posts.first), as: UTF8.self)
        XCTAssertFalse(bytes.contains("Private thinking"))
        XCTAssertFalse(bytes.contains("Unselected question"))
        do {
            try await client.create(payload, pull: pull, session: session, drafts: drafts, copies: batch) {
                try store.update { $0[0].resolved = true }
            }
            XCTFail("Posted an outdated draft")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        XCTAssertEqual(fixture.posts.count, 1)
        try store.update { $0[0].resolved = false }
        try "Updated text".write(to: item.url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try batch.prepare(root: fixture.root))
    }

    func testGeneralConversationPreservesDistinctSourcesAndRejectsLateChanges() async throws {
        let fixture = Fixture()
        var comments =
            #"[{"id":7,"user":{"login":"Lin"},"body":"Who can approve this?","created_at":"2026-03-16T15:22:00Z"}]"#
        let reviews =
            #"[{"id":7,"user":{"login":"Jose"},"body":"Review policy","state":"COMMENTED","submitted_at":"2026-03-16T09:10:00Z"},{"id":8,"user":{"login":"alice"},"body":"My draft","state":"PENDING"}]"#
        var posted: [String] = []
        let client = GitHubReviewClient(root: fixture.root) { command in
            if case .api(let endpoint, let input) = command {
                switch endpoint.components(separatedBy: "?").first {
                case "repos/editor/docs/issues/42/comments":
                    if let input {
                        let payload = try JSONDecoder().decode([String: String].self, from: input)
                        posted.append(try XCTUnwrap(payload["body"]))
                        return Data(#"{"id":8,"user":{"login":"alice"},"body":"Our lead approves."}"#.utf8)
                    }
                    return Data(comments.utf8)
                case "repos/editor/docs/pulls/42/reviews": return Data(reviews.utf8)
                case "repos/editor/docs/pulls/42/comments": return Data("[]".utf8)
                default: break
                }
            }
            return try fixture.run(command)
        }
        let target = try PullRequestTarget(input: "#42", repository: "editor/docs")
        let list = try await client.allFeedback(target)
        XCTAssertEqual(list.conversation?.messages.map(\.id), ["review-7", "comment-7"])
        let selected = try XCTUnwrap(list.conversation?.matching("Lin"))
        let context = try XCTUnwrap(PullConversation.context(for: selected, in: list))
        XCTAssertTrue(context.contains("Who can approve this?"))
        XCTAssertFalse(context.contains("Review policy"))
        XCTAssertFalse(context.contains("My draft"))
        XCTAssertTrue(list.items.isEmpty)
        XCTAssertTrue(posted.isEmpty)
        try await client.postConversation("Our lead approves.", in: list)
        comments = "[]"
        do {
            try await client.postConversation("This is obsolete.", in: list)
            XCTFail("Sent a message based on an outdated conversation")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        XCTAssertEqual(posted, ["Our lead approves."])
        comments = "unexpected"
        let partial = try await client.allFeedback(target)
        XCTAssertNil(PullConversation.context(for: selected, in: partial))
        XCTAssertEqual(partial.conversation?.messages.map(\.id), ["review-7"])
        XCTAssertEqual(partial.conversation?.partial, true)
    }
}

extension GitHubReviewTests {
    @MainActor
    func testReceiptsBelongOnlyToIncludedOriginalCommentsAndStoreNoWording() throws {
        let suite = "Receipt." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixture = Fixture()
        let draft = try fixture.draft(comment: "Private thinking", intent: .note)
        let original = CommentItem(url: draft.url, note: draft.note, path: "guide.md")
        let excluded = CommentItem(
            url: draft.url, note: try fixture.draft(comment: "Not included").note, path: "guide.md")
        var copy = draft.note
        copy.comment = "Share this question only"
        let outgoing = ReviewDraft(url: draft.url, note: copy, source: draft.source)
        for state in [GitHubReviewReceipt.State.unconfirmed, .pending, .sent] {
            GitHubReviewReceipt.record(
                items: [original, excluded], sent: [outgoing], root: fixture.root, repository: "team/docs",
                number: 42, state: state, review: 123, defaults: defaults)
            let lookup = try XCTUnwrap(
                GitHubReviewReceipt.latest(for: original, root: fixture.root, defaults: defaults))
            XCTAssertEqual(lookup.state, state)
            let suffix = state == .pending ? "/files" : state == .sent ? "#pullrequestreview-123" : ""
            XCTAssertEqual(lookup.url.absoluteString, "https://github.com/team/docs/pull/42" + suffix)
            XCTAssertNil(GitHubReviewReceipt.latest(for: excluded, root: fixture.root, defaults: defaults))
            let changed = CommentItem(url: draft.url, note: copy, path: "guide.md")
            XCTAssertNil(GitHubReviewReceipt.latest(for: changed, root: fixture.root, defaults: defaults))
            XCTAssertNil(
                GitHubReviewReceipt.latest(
                    for: original, root: fixture.root.deletingLastPathComponent(), defaults: defaults))
        }
        let data = try XCTUnwrap(defaults.persistentDomain(forName: suite)?.values.first as? Data)
        let receipt = String(decoding: data, as: UTF8.self)
        for secret in [copy.comment, draft.note.comment, "guide.md", fixture.current] {
            XCTAssertFalse(receipt.contains(secret))
        }
    }
}
