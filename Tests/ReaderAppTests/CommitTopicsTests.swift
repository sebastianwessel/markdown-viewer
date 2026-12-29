import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

final class CommitTopicsTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let timeouts = "Private operations discussion"
    private let retries = "Private support follow-up"

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("nested"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for url in try ReviewStore.documents(in: root) {
            try ReviewStore(document: url).update { $0 = [] }
        }
        try FileManager.default.removeItem(at: root)
    }

    private func preview(_ files: [PullUpdateFile]) -> PullUpdatePreview {
        PullUpdatePreview(
            root: root, files: files, selection: [0], repository: "team/guide", number: 5, branch: "docs",
            head: String(repeating: "a", count: 40), login: "alex", email: "alex@example.invalid",
            pendingCommit: nil, pendingMessage: nil,
            base: .init(ref: "main", sha: String(repeating: "b", count: 40), repo: .init(name: "team/guide")))
    }

    private func record(
        _ file: PullUpdateFile, _ before: String, _ after: String, topic: String, proposed: String? = nil
    ) throws {
        let url = root.appendingPathComponent(file.path)
        let original = try XCTUnwrap(file.original)
        let bytes = Data(original.utf8)
        try bytes.write(to: url)
        let source = RelatedPassage(
            url: url, bytes: bytes, range: (original as NSString).range(of: before),
            quote: before, heading: "Policy", metadata: "", reason: .selection, score: 0)
        let change = PassageChange(source: source, replacement: proposed ?? after)
        let accepted = try XCTUnwrap(change.acceptance(after))
        try CommentCollection.saveSuggestion(change, topic: topic, accepted: accepted)
        try Data(file.current.utf8).write(to: url)
    }

    private func changes() throws -> PullUpdatePreview {
        let first = PullUpdateFile(
            path: "Guide.md", original: "📡 Wait 30 seconds. Retry twice.\n\nOwner A.\n",
            current: "📡 Wait 45 seconds. Retry once.\n\nOwner B.\n")
        let second = PullUpdateFile(
            path: "nested/Guide.md", original: "Maximum wait 30 s.\n", current: "Maximum wait 45 s.\n")
        try record(first, "30 seconds", "45 seconds", topic: timeouts, proposed: "confidential alternative")
        try record(first, "Retry twice", "Retry once", topic: retries)
        try record(second, "30 s", "45 s", topic: timeouts)
        return preview([first, second])
    }

    func testOneTopicAcrossTwoFilesExcludesAnotherOnTheSameLineAndAllPrivateLabels() throws {
        let draft = try changes()
        var model = CommitTopics(draft, scope: .init(folder: root, requested: timeouts))
        XCTAssertTrue(model.matched)
        XCTAssertFalse(model.initialTopicMissing)
        XCTAssertEqual(model.groups.first?.name, timeouts)
        XCTAssertTrue(model.groups.contains { $0.name == retries })
        XCTAssertFalse(model.groups.contains { $0.title.contains("Private") || $0.title.contains("confidential") })
        let selected = model.applying(to: draft)
        XCTAssertEqual(selected.selectedFiles.map(\.path), ["Guide.md", "nested/Guide.md"])
        XCTAssertEqual(selected.topics.count, 1)
        XCTAssertEqual(selected.topics.first?.edits.map(\.replacement), ["45 seconds", "45 s"])
        let committed = try selected.topicFiles()
        XCTAssertEqual(
            committed.map(\.current), ["📡 Wait 45 seconds. Retry twice.\n\nOwner A.\n", "Maximum wait 45 s.\n"])
        let retry = try XCTUnwrap(model.parts.firstIndex { $0.edit.replacement == "Retry once" })
        model.focused = model.parts[retry].id
        let inspection = try XCTUnwrap(model.inspection(in: draft)?.projection())
        XCTAssertEqual(inspection.original, committed.first?.current)
        XCTAssertEqual(inspection.current, "📡 Wait 45 seconds. Retry once.\n\nOwner A.\n")
        XCTAssertFalse(model.parts[retry].included)
        model.parts[retry].included = true
        let plan = try PullUpdatePlan(model.applying(to: draft))
        XCTAssertEqual(plan.messages.count, 2)
        XCTAssertEqual(try plan.files(at: 1).first?.current, inspection.current)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Guide.md")), Data(draft.files[0].current.utf8))
    }

    func testSingleDocumentAndUnrelatedFolderCannotRevealSiblingTopics() throws {
        let draft = try changes()
        let nested = root.appendingPathComponent("nested/Guide.md")
        for scope in [
            CommitTopics.Scope(document: nested, requested: timeouts),
            CommitTopics.Scope(folder: nested.deletingLastPathComponent(), requested: timeouts),
        ] {
            let model = CommitTopics(draft, scope: scope)
            XCTAssertFalse(model.groups.contains { $0.name == retries })
            XCTAssertEqual(model.applying(to: draft).selectedFiles.map(\.path), ["nested/Guide.md"])
        }
        let noAccess = CommitTopics(draft, scope: .init(requested: timeouts))
        XCTAssertFalse(noAccess.matched)
        XCTAssertTrue(noAccess.initialTopicMissing)
        XCTAssertTrue(noAccess.applying(to: draft).selection.isEmpty)
    }

    func testManualRegroupingOnlyAffectsTheProposedCommits() throws {
        let draft = try changes()
        var model = CommitTopics(draft, scope: .init(folder: root, requested: timeouts))
        let part = try XCTUnwrap(model.parts.first { $0.edit.path == "nested/Guide.md" })
        model.move(part.id, to: nil)
        let split = try XCTUnwrap(model.groups.firstIndex { $0.id == model.focus?.topic })
        XCTAssertNotEqual(model.groups[split].id, part.topic)
        model.groups[split].title = "  Document the service limit  "
        let result = model.applying(to: draft)
        XCTAssertEqual(result.topics.count, 2)
        XCTAssertEqual(result.topics.last?.message, "Document the service limit")
        XCTAssertEqual(result.topics.last?.edits, [part.edit])
        model.move(part.id, to: part.topic)
        XCTAssertEqual(model.applying(to: draft).topics.count, 1)
        let saved = try CommentCollection.load(root: nil, document: root.appendingPathComponent(part.edit.path))
        XCTAssertEqual(saved.map(\.topic), [timeouts])
    }

    @MainActor
    func testInspectionFollowsRepeatedWordingAndRemovedPassagesAcrossTopicSelection() throws {
        let original = "Wait 30 s.\n\n## Export\n\nWait.\n\n## Report\n\nWait 10 s.\n\n## Legacy\n\nRemove this.\n"
        let current = original.replacingOccurrences(of: "Wait.\n", with: "Wait until the queue is empty.\n")
            .replacingOccurrences(of: "Wait 10 s.", with: "Wait 30 s.")
            .replacingOccurrences(of: "Remove this.\n", with: "")
        let file = PullUpdateFile(path: "Steps.md", original: original, current: current)
        let draft = preview([file])
        var topics = CommitTopics(draft, scope: .init())
        let first = try XCTUnwrap(topics.parts.first)
        let second = try XCTUnwrap(topics.parts.first { $0.edit.replacement.contains("30 s.") })
        let removed = try XCTUnwrap(topics.parts.first { $0.edit.replacement.isEmpty })
        topics.move(second.id, to: nil)
        // Inspect both edits in the second commit. Its previous revision must
        // already contain the first commit whenever that change is checked.
        topics.move(removed.id, to: try XCTUnwrap(topics.focus?.topic))
        let model = TopicSelection(topics, draft: draft)
        XCTAssertTrue(removed.caption.contains(localized("comparison.removed")))
        for checked in [true, false] {
            model.include([first.id], checked)
            for entry in [second, removed] {
                model.inspect(entry)
                let inspection = try XCTUnwrap(model.value.inspection(in: draft))
                let snapshot = try XCTUnwrap(inspection.projection())
                let location = try XCTUnwrap(inspection.passage(in: snapshot))
                let deletion = entry.id == removed.id
                XCTAssertEqual(location.side, deletion ? "previous" : "current")
                let text = try XCTUnwrap(deletion ? snapshot.original : snapshot.current)
                let quote = deletion ? entry.edit.original : entry.edit.replacement
                XCTAssertEqual(location.range, (text as NSString).range(of: quote, options: .backwards))
                XCTAssertEqual(text.contains("queue is empty"), checked)
            }
        }
        model.include([removed.id], false)
        model.inspect(second)
        model.frozen = true
        model.inspect(removed)
        XCTAssertEqual(model.value.focused, second.id)
    }

    func testStaleOrRepeatedSuggestionsDoNotSelectAWholeFile() throws {
        let first = PullUpdateFile(path: "a.md", original: "Wait 30 s.\n", current: "Wait 45 s.\n")
        try record(first, "30 s", "45 s", topic: timeouts)
        let changed = PullUpdateFile(
            path: first.path, original: "Other setting 30 s.\n", current: "Other setting 45 s.\n")
        try Data(changed.current.utf8).write(to: root.appendingPathComponent(changed.path))
        let repeated = PullUpdateFile(
            path: "b.md", original: "Wait 30 s.\nRetry 30 s.\n", current: "Wait 45 s.\nRetry 45 s.\n")
        try record(repeated, "30 s", "45 s", topic: timeouts)
        let draft = preview([changed, repeated])
        let model = CommitTopics(draft, scope: .init(folder: root, requested: timeouts))
        XCTAssertTrue(model.initialTopicMissing)
        XCTAssertTrue(model.applying(to: draft).selection.isEmpty)
        XCTAssertFalse(model.parts.isEmpty, "Unmatched changes stay available for manual review.")
    }

    func testRepeatedTopicNameDoesNotIncludeHiddenCommentsOrLoseAnEarlierRevision() throws {
        let path = "Response.md"
        let first = PullUpdateFile(
            path: path, original: "Delay 21 seconds. Retry twice.\n", current: "Delay 35 seconds. Retry twice.\n")
        let second = PullUpdateFile(path: path, original: first.current, current: "Delay 35 seconds. Retry once.\n")
        try record(first, "21 seconds", "35 seconds", topic: timeouts)
        try record(second, "Retry twice", "Retry once", topic: timeouts)
        let url = root.appendingPathComponent(path)
        let items = try CommentCollection.load(root: nil, document: url)
        let visible = try XCTUnwrap(items.first(where: { $0.note.anchor.quote == "Retry twice" }))
        let draft = preview([PullUpdateFile(path: path, original: first.original, current: second.current)])
        let model = CommitTopics(draft, scope: .init(folder: root, requested: timeouts, selectedComments: [visible]))
        let selected = model.applying(to: draft)
        XCTAssertEqual(try selected.topicFiles().map(\.current), ["Delay 21 seconds. Retry once.\n"])
        XCTAssertTrue(selected.fullyIncludedPaths.isEmpty)
    }

    func testUnrelatedValueAtAnotherLocationCannotImpersonateAnApproval() throws {
        let file = PullUpdateFile(
            path: "Notice.md", original: "Delay 10 seconds. Output 2 copies.\n",
            current: "Delay 25 seconds. Output 12 copies.\n")
        try record(file, "10", "12", topic: timeouts)
        let draft = preview([file])
        let model = CommitTopics(draft, scope: .init(folder: root, requested: timeouts))
        XCTAssertTrue(model.initialTopicMissing)
        XCTAssertTrue(model.applying(to: draft).selection.isEmpty)
        XCTAssertEqual(model.parts.count, 1)
    }

    @MainActor
    func testChangingTheSelectionNeverSuggestsPublishingAnExcludedFilename() throws {
        let local = PullUpdateFile(path: "Confidential.md", original: nil, current: "Private")
        let visible = PullUpdateFile(path: "Public.md", original: nil, current: "Public")
        let draft = preview([local, visible])
        let model = TopicSelection(CommitTopics(draft, scope: .init()), draft: draft)
        let first = try XCTUnwrap(model.value.parts.first)
        let second = try XCTUnwrap(model.value.parts.last)
        XCTAssertTrue(model.value.applying(to: draft).message.contains(local.path))
        model.include([second.id], true)
        model.include([first.id], false)
        XCTAssertFalse(model.value.applying(to: draft).message.contains(local.path))
        XCTAssertTrue(model.value.applying(to: draft).message.contains(visible.path))
        model.rename(second.topic, "Our public handbook")
        model.include([first.id], true)
        XCTAssertEqual(model.value.applying(to: draft).message, "Our public handbook")
    }

    @MainActor
    func testSplitPrefillsFromPublishedMarkdownAndNeverFromFencedExamplesOrDraftHeadings() throws {
        let original = """
            ## Admissions

            First line.

            ~~~text
            # Example heading
            ~~~

            Class sizes
            -----------

            Limit twelve students.
            """
        let current = original.replacingOccurrences(of: "First line.", with: "Full admission rules apply.")
            .replacingOccurrences(of: "Limit twelve students.", with: "Limit fifteen students.")
        let file = PullUpdateFile(path: "Handbook.md", original: original, current: current)
        let draft = preview([file])
        let model = TopicSelection(CommitTopics(draft, scope: .init()), draft: draft)
        let rule = try XCTUnwrap(model.value.parts.first { $0.edit.replacement.contains("fifteen") })
        model.move(rule, to: nil)
        let result = model.value.applying(to: draft)
        XCTAssertEqual(
            result.topics.map(\.message),
            ["Admissions", "Class sizes"].map {
                String(format: pullRequestString("updateMessage"), $0)
            })
        XCTAssertEqual(try result.topicFiles().first?.current, current)
        let group = try XCTUnwrap(model.value.focus?.topic)
        model.rename(group, "Describe available places")
        model.include([rule.id], false)
        XCTAssertFalse(model.value.applying(to: draft).suggestedTopicTitle?.contains("available") ?? true)
        model.include([rule.id], true)
        XCTAssertEqual(model.value.applying(to: draft).topics.last?.message, "Describe available places")
    }

    func testManualEditsUseLocalPassagesAndIgnoreImportedAndHistoricalRequests() throws {
        let file = PullUpdateFile(path: "Manual.md", original: "Wait 30 seconds.\n", current: "Wait 45 seconds.\n")
        let url = root.appendingPathComponent(file.path)
        try Data(file.current.utf8).write(to: url)
        let original = try XCTUnwrap(file.original)
        let range = NSRange(0..<original.utf16.count)
        let digest = PassageAnchor.fingerprint(original)
        let anchor = try XCTUnwrap(PassageAnchor(text: original, selection: range, sourceRange: range, digest: digest))
        var local = ReviewNote(
            anchor: anchor, comment: "Not for publication", source: ReviewSource(digest: digest, range: range),
            topic: timeouts)
        local.author = .local
        let store = ReviewStore(document: url)
        let draft = preview([file])
        func selected(_ note: ReviewNote) throws -> PullUpdatePreview {
            try store.update { $0 = [note] }
            return CommitTopics(draft, scope: .init(folder: root, requested: timeouts)).applying(to: draft)
        }
        let result = try selected(local)
        XCTAssertEqual(try result.topicFiles().map(\.current), [file.current])
        XCTAssertFalse(result.message.contains(local.comment))
        var imported = local
        imported.author = .imported
        imported.source = nil
        XCTAssertTrue(try selected(imported).selection.isEmpty)
        var previous = local
        previous.source = ReviewSource(digest: digest, range: range, side: "previous", commit: "abc")
        XCTAssertTrue(try selected(previous).selection.isEmpty)
    }

    @MainActor
    func testDirtyFileCannotReenterTheSelectionViaItsTopic() throws {
        _ = NSApplication.shared
        let draft = try changes()
        let file = root.appendingPathComponent("Guide.md")
        let reader = try ReaderWindow(url: file)
        defer { reader.close() }
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), owner: reader)
        XCTAssertTrue(writer.editor.insertLiteral("Pending edit", replacing: NSRange()))
        defer { writer.undoMarkdown(nil) }
        let filtered = try sessions.filterPullUpdate(draft, sheetHost: nil)
        XCTAssertEqual(filtered.files.map(\.path), ["nested/Guide.md"])
        let scope = CommitTopics.Scope(folder: root, requested: retries)
        let model = CommitTopics(filtered, scope: scope)
        XCTAssertTrue(model.initialTopicMissing)
        XCTAssertTrue(model.applying(to: filtered).selection.isEmpty)
        let late = CommitTopics(draft, scope: scope).applying(to: draft)
        XCTAssertFalse(sessions.validatePullUpdate(late, sheetHost: nil))
    }
}
