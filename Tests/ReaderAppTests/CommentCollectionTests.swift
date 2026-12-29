import AppKit
import Combine
import ReaderRendering
import XCTest

@testable import ReaderApp

final class CommentCollectionTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func save(_ notes: [ReviewNote], to url: URL) throws {
        let store = ReviewStore(document: url)
        try store.update { $0 = notes }
        addTeardownBlock { _ = try? store.update { $0 = [] } }
    }

    func testOnlyAuthorizedFilesAndNoImplicitParentScope() throws {
        let parent = try folder()
        let root = parent.appendingPathComponent("field", isDirectory: true)
        let file = root.appendingPathComponent("guide.md")
        let nested = root.appendingPathComponent("team/guide.md")
        let other = parent.appendingPathComponent("field-test/guide.md")
        let quote = "Fünf Minuten"
        let anchor = try XCTUnwrap(
            PassageAnchor(
                text: quote,
                selection: NSRange(location: 0, length: quote.utf16.count), sourceRange: nil, digest: "old"))
        let reference = ReviewNote(anchor: anchor)
        var question = ReviewNote(anchor: anchor, comment: "Depuis quand ?", intent: .question)
        question.author = .local
        var suggestion = ReviewNote(anchor: .document, comment: "いつから？", resolved: true, isDocument: true)
        suggestion.author = .assistant
        try save([reference, question], to: file)
        try save([suggestion], to: nested)
        try save([question], to: other)

        XCTAssertTrue(try CommentCollection.load(root: nil, document: nil).isEmpty)
        let single = try CommentCollection.load(root: nil, document: file)
        XCTAssertEqual(single.map(\.note), [reference, question])
        XCTAssertTrue(single[0].isReference)
        XCTAssertNil(single[0].note.author)
        XCTAssertFalse(single[1].isReference)
        let items = try CommentCollection.load(root: root, document: other)
        XCTAssertEqual(items.map(\.path), ["guide.md", "guide.md", "team/guide.md"])
        XCTAssertEqual(items.map(\.note.author), [nil, .local, .assistant])
        XCTAssertTrue(items[2].note.resolved)
        XCTAssertEqual(Set(items.map(\.id)).count, 3)
    }

    func testStaleCommentAndReplacedFolderCannotAuthorizeActions() throws {
        let root = try folder()
        let child = root.appendingPathComponent("school", isDirectory: true)
        let file = child.appendingPathComponent("guide.md")
        let other = try folder()
        let question = ReviewNote(anchor: .document, comment: "Meeting point?", intent: .question, isDocument: true)
        try save([question], to: file)
        let first = try XCTUnwrap(CommentCollection.load(root: root, document: nil).first)
        XCTAssertTrue(CommentCollection.isCurrent([first]))
        try CommentCollection.toggleResolution(first)
        XCTAssertFalse(CommentCollection.isCurrent([first]))
        let done = try XCTUnwrap(CommentCollection.load(root: root, document: nil).first)
        XCTAssertTrue(done.note.resolved)
        try CommentCollection.toggleResolution(done)
        XCTAssertTrue(CommentCollection.isCurrent([first]))
        try ReviewStore(document: file).update { $0[0].comment = "When does the meeting end?" }
        XCTAssertFalse(CommentCollection.isCurrent([first]))
        XCTAssertThrowsError(try CommentCollection.toggleResolution(first))
        let changed = try XCTUnwrap(CommentCollection.load(root: root, document: nil).first)
        XCTAssertFalse(changed.note.resolved)
        try save([changed.note], to: other.appendingPathComponent("guide.md"))
        try FileManager.default.createSymbolicLink(at: child, withDestinationURL: other)
        XCTAssertFalse(CommentCollection.isCurrent([changed]))
        XCTAssertThrowsError(try CommentCollection.toggleResolution(changed))
        XCTAssertThrowsError(try CommentCollection.load(root: child, document: nil))
        XCTAssertTrue(try CommentCollection.load(root: root, document: nil).isEmpty)
    }

    func testOnlyExplicitLinksCreateGroupsAndAmbiguousIDsStaySeparate() throws {
        let root = try folder()
        let one = root.appendingPathComponent("a.md")
        let two = root.appendingPathComponent("b.md")
        let question = ReviewNote(anchor: .document, comment: "Who signs?", isDocument: true)
        let answer = ReviewNote(
            anchor: .document, comment: "The department head.", isDocument: true, relatedID: question.id)
        let other = ReviewNote(anchor: .document, comment: "Meeting time?", isDocument: true)
        try save([question, other], to: one)
        try save([answer], to: two)
        let sections = CommentCollection.sections(try CommentCollection.load(root: root, document: nil))
        XCTAssertEqual(sections.count, 2)
        XCTAssertNil(sections[0].path)
        XCTAssertEqual(sections[0].items.map(\.note), [question, answer])
        let topics = CommentCollection.topicSections(try CommentCollection.load(root: root, document: nil))
        XCTAssertEqual(topics.first?.topic, "Who signs?")
        XCTAssertEqual(topics.first?.items.map(\.note), [question, answer])
        XCTAssertEqual(sections[1].items.map(\.note), [other])
        try save([question], to: root.appendingPathComponent("c.md"))
        let duplicates = try CommentCollection.load(root: root, document: nil)
        XCTAssertEqual(Set(duplicates.map(\.id)).count, 4)
        XCTAssertTrue(CommentCollection.sections(duplicates).allSatisfy { $0.path != nil })
    }

    func testTopicsPreserveSelectionIdentityAndRecheckAllFilesBeforeRenaming() throws {
        let root = try folder()
        let first = root.appendingPathComponent("a.md")
        let second = root.appendingPathComponent("b.md")
        let subject = ReviewSource(digest: "one", range: nil, heading: "Refunds")
        let one = ReviewNote(anchor: .document, comment: "When?", source: subject)
        let other = ReviewNote(anchor: .document, comment: "Shipping policy", isDocument: true)
        let two = ReviewNote(anchor: .document, comment: "Who?", source: subject)
        try save([one, other], to: first)
        try save([two], to: second)
        let all = try CommentCollection.load(root: root, document: nil)
        let grouped = CommentCollection.topicSections(all)
        XCTAssertEqual(grouped.map(\.topic), ["Refunds", "Shipping policy"])
        let selection = grouped[0].items
        XCTAssertEqual(selection.map(\.note), [one, two])
        try CommentCollection.setTopic("  Return\n  window ", for: selection)
        XCTAssertFalse(CommentCollection.isCurrent(selection))
        let renamed = try CommentCollection.load(root: root, document: nil)
        XCTAssertEqual(renamed.map(\.id), all.map(\.id))
        XCTAssertEqual(renamed.map(\.note.topic), ["Return window", nil, "Return window"])
        XCTAssertEqual(renamed[1].note, other)
        let local = try CommentCollection.load(root: nil, document: second)
        XCTAssertEqual(local.map(\.topic), ["Return window"])
        try CommentCollection.toggleResolution(local[0])
        XCTAssertThrowsError(try CommentCollection.setTopic("Not current", for: [renamed[0], renamed[2]]))
        XCTAssertEqual(try ReviewStore(document: first).load().first, renamed[0].note)
        try CommentCollection.setTopic(nil, for: [renamed[0]])
        XCTAssertEqual(try ReviewStore(document: first).load(), [one, other])
    }

    func testDeferredSuggestionAndAdjustedDraftStayPrivateAndBoundToTheOriginalBytes() throws {
        let root = try folder()
        let file = root.appendingPathComponent("policy.md")
        let original = "# Refunds\n\n📦 Return it after two days.\n"
        let bytes = Data(original.utf8)
        try bytes.write(to: file)
        try save([], to: file)
        let range = (original as NSString).range(of: "after two days")
        let source = RelatedPassage(
            url: file, bytes: bytes, range: range, quote: "after two days", heading: "Refunds",
            metadata: "", reason: .selection, score: 0)
        let change = PassageChange(source: source, replacement: "within two days")
        let topic = "Internal return window"
        let deferred = try CommentCollection.saveSuggestion(change, topic: topic)
        XCTAssertEqual(deferred.note.author, .assistant)
        XCTAssertNil(deferred.note.acceptedSuggestion)
        XCTAssertFalse(ReviewDraft.shareable(deferred.note))
        let accepted = AcceptedSuggestion(
            before: source.quote, after: "within two business days", adjusted: true,
            digest: PassageAnchor.fingerprint(original), range: range)
        let updated = try CommentCollection.saveSuggestion(change, topic: topic, accepted: accepted)
        XCTAssertEqual(deferred.id, updated.id)
        XCTAssertEqual(updated.note.acceptedSuggestion, accepted)
        XCTAssertEqual(updated.note.comment, change.replacement)
        XCTAssertEqual(try CommentCollection.load(root: nil, document: file), [updated])
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["policy.md"])
        let batch = try XCTUnwrap(CommentReviewBatch(items: [updated]))
        XCTAssertFalse(batch.questions.contains(topic))
        XCTAssertFalse(batch.questions.contains(accepted.after))
        let outgoing = GitHubCommentBatch(items: [updated], messages: [updated.note.id: "Confirm the deadline?"])
        let draft = try XCTUnwrap(outgoing.prepare(root: root).first)
        XCTAssertNil(draft.note.topic)
        XCTAssertNil(draft.note.acceptedSuggestion)
        XCTAssertFalse(ReviewDraft.markdown([draft], root: root).contains(topic))
        let fake = AcceptedSuggestion(
            before: source.quote, after: "incorrect", adjusted: true, digest: "old", range: range)
        XCTAssertThrowsError(try CommentCollection.saveSuggestion(change, topic: topic, accepted: fake))
        try Data("changed".utf8).write(to: file)
        XCTAssertThrowsError(try CommentCollection.saveSuggestion(change, topic: topic))
        XCTAssertTrue(CommentCollection.isCurrent([updated]))
    }

    func testApprovedPassagesRetainPrivateTopicsAndRejectAmbiguousOrStaleOwners() throws {
        let root = try folder()
        let url = root.appendingPathComponent("Gateway.md")
        let source = "Wait 30 s. Escalate after two attempts. Owner A."
        try Data(source.utf8).write(to: url)
        func evidence(_ quote: String) -> AssistantEvidence {
            AssistantEvidence(
                number: 1, quote: quote, sourceRange: (source as NSString).range(of: quote), markerRange: NSRange())
        }
        let edit = try XCTUnwrap(
            AssistantFileEdit(
                edits: [(evidence("30 s"), "45 s"), (evidence("Owner A"), "Owner B")],
                source: source, number: 1, markerRange: NSRange()))
        let info = ReviewSource(digest: PassageAnchor.fingerprint(source), range: nil)
        var first = ReviewNote(
            anchor: .document, comment: "Confirm defaults", source: info, isDocument: true, topic: "Private timing")
        var second = ReviewNote(
            anchor: .document, comment: "Check who owns this", source: info, isDocument: true, topic: "Staff")
        first.author = .local
        second.author = .local
        try save([first, second], to: url)
        let selected = try CommentCollection.load(root: nil, document: url)
        try CommentCollection.recordApprovals(edit, in: source, at: url, selected: selected, topic: "Ambiguous")
        XCTAssertTrue(CommentCollection.isCurrent(selected))
        try CommentCollection.recordApprovals(edit, in: source, at: url, selected: [selected[0]], topic: nil)
        let updated = try CommentCollection.load(root: nil, document: url)
        XCTAssertEqual(updated.map(\.topic), ["Private timing", "Staff"])
        XCTAssertEqual(updated[0].note.acceptedEdits.map(\.before), ["30 s", "Owner A"])
        XCTAssertEqual(updated[1].note, second)
        XCTAssertThrowsError(
            try CommentCollection.recordApprovals(edit, in: source, at: url, selected: [selected[0]], topic: "Stale"))
        XCTAssertTrue(CommentCollection.isCurrent(updated))
        let saved = "Wait 45 s. Escalate after four attempts. Owner B."
        try Data(saved.utf8).write(to: url)
        let draft = PullUpdatePreview(
            root: root, files: [PullUpdateFile(path: url.lastPathComponent, original: source, current: saved)],
            selection: [0], repository: "team/guide", number: 5, branch: "docs",
            head: String(repeating: "a", count: 40), login: "alex", email: "alex@example.invalid",
            pendingCommit: nil, pendingMessage: nil,
            base: .init(ref: "main", sha: String(repeating: "b", count: 40), repo: .init(name: "team/guide")))
        let topics = CommitTopics(draft, scope: .init(document: url, requested: "Private timing"))
        let submitted = topics.applying(to: draft)
        XCTAssertEqual(try submitted.topicFiles().first?.current, "Wait 45 s. Escalate after two attempts. Owner B.")
        XCTAssertFalse(submitted.message.contains("Private timing"))
    }

    @MainActor
    func testFirstCommentRequiresAnEmptyUnfilteredCollectionEvenAtActivation() async throws {
        let url = try folder().appendingPathComponent("Guide.md")
        try Data("Read this first.".utf8).write(to: url)
        let state = CommentWorkspaceState()
        var composed = false
        state.firstComment = .compose { composed = true }
        state.reload(root: nil, document: url, grant: nil)
        XCTAssertNil(state.commentOnSelection)
        for await loading in state.$loading.values where !loading { break }
        let start = try XCTUnwrap(state.commentOnSelection)
        state.query = "unknown"
        XCTAssertNil(state.commentOnSelection)
        start()
        XCTAssertFalse(composed)
        state.query = ""
        state.done = true
        XCTAssertNil(state.commentOnSelection)
        state.done = false
        state.message = "Comments unavailable"
        XCTAssertNil(state.commentOnSelection)
        state.message = nil
        XCTAssertNotNil(state.commentOnSelection)
        state.items = [
            .init(url: url, note: .init(anchor: .document, comment: "Why?", isDocument: true), path: "Guide.md")
        ]
        XCTAssertNil(state.commentOnSelection)
        start()
        XCTAssertFalse(composed)
    }

    @MainActor
    func testReturningToAFolderKeepsOnlyUnchangedVisibleSelectionsAndPinsAccess() async throws {
        let parent = try folder()
        let root = parent.appendingPathComponent("school", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        let first = root.appendingPathComponent("schedule.md")
        let second = root.appendingPathComponent("office.md")
        let question = ReviewNote(anchor: .document, comment: "Which office opens?", isDocument: true)
        try save([question], to: first)
        try save([question], to: second)
        let state = CommentWorkspaceState()
        state.reload(root: root, document: first, grant: grant)
        for await loading in state.$loading.values where !loading { break }
        state.byTopic = false
        state.query = "office"
        let original = state.visible
        XCTAssertEqual(original.count, 2)
        state.checked = Set(original.map(\.id))
        let unchanged = try XCTUnwrap(original.first { $0.url == second })
        try ReviewStore(document: first).update { $0[0].comment = "Which office closes?" }
        state.reload(root: root, document: second, grant: grant)
        for await loading in state.$loading.values where !loading { break }
        XCTAssertEqual(state.query, "office")
        XCTAssertFalse(state.byTopic)
        XCTAssertEqual(state.checked, [unchanged.id])
        XCTAssertFalse(state.containsVisible(original))
        XCTAssertTrue(state.containsVisible([unchanged]))

        // A replacement folder at the same path cannot inherit private notes.
        // Even a refresh must not silently take a new grant.
        let moved = parent.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: root, to: moved)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        XCTAssertTrue(try ReviewStore(document: second).load().isEmpty)
        let replacement = ReviewNote(anchor: .document, comment: "Which office moved?", isDocument: true)
        try save([replacement], to: second)
        XCTAssertFalse(state.containsVisible([unchanged]))
        state.toggle(unchanged)
        for await loading in state.$loading.values where !loading { break }
        XCTAssertTrue(state.items.isEmpty)
        XCTAssertTrue(state.checked.isEmpty)
        XCTAssertNotNil(state.message)
        XCTAssertEqual(try ReviewStore(document: second).load(), [replacement])
        state.reload(root: root, document: second, grant: grant)
        for await loading in state.$loading.values where !loading { break }
        XCTAssertTrue(state.items.isEmpty)
        try FileManager.default.moveItem(at: root, to: parent.appendingPathComponent("replacement"))
        try FileManager.default.moveItem(at: moved, to: root)
        XCTAssertEqual(try ReviewStore(document: second).load(), [question])
    }

    @MainActor
    func testReturningToTheAppKeepsAnExceptionUntilItsCommentChanges() async throws {
        let root = try folder()
        let url = root.appendingPathComponent("Refunds.md")
        let first = ReviewNote(anchor: .document, comment: "Which office?", isDocument: true)
        let second = ReviewNote(anchor: .document, comment: "Which day?", isDocument: true)
        try save([first, second], to: url)
        let state = CommentWorkspaceState()
        state.reload(root: root, document: url, grant: ProjectFolderIdentity(root))
        for await loading in state.$loading.values where !loading { break }
        let item = try XCTUnwrap(state.items.first { $0.note == first })
        state.checked = [item.id]
        state.blocked = [item.id]
        state.message = "Changed on GitHub"
        state.refresh(automatically: true)
        for await loading in state.$loading.values where !loading { break }
        XCTAssertEqual(state.blocked, [item.id])
        XCTAssertEqual(state.message, "Changed on GitHub")
        try ReviewStore(document: url).update { $0[1].comment = "Which morning?" }
        state.refresh(automatically: true)
        for await loading in state.$loading.values where !loading { break }
        XCTAssertEqual(state.blocked, [item.id])
        try ReviewStore(document: url).update { $0[0].comment = "Which counter?" }
        state.refresh(automatically: true)
        for await loading in state.$loading.values where !loading { break }
        XCTAssertTrue(state.blocked.isEmpty)
        XCTAssertNil(state.message)
        state.blocked = [item.id]
        state.message = "Changed on GitHub"
        state.refresh()
        XCTAssertTrue(state.blocked.isEmpty)
        XCTAssertNil(state.message)
        for await loading in state.$loading.values where !loading { break }
    }

    @MainActor
    func testTopicSelectionIsAtomicAndRejectsLateActionsAfterChangingFiltersOrScope() async throws {
        let root = try folder()
        let url = root.appendingPathComponent("Refunds.md")
        let first = ReviewNote(anchor: .document, comment: "Which office?", topic: "Returns")
        let second = ReviewNote(anchor: .document, comment: "Which day?", topic: "Returns")
        let third = ReviewNote(anchor: .document, comment: "Which address?", topic: "Shipping")
        let saved = ReviewNote(anchor: .document)
        try save([first, second, third, saved], to: url)
        let state = CommentWorkspaceState()
        state.reload(root: root, document: url, grant: ProjectFolderIdentity(root))
        for await loading in state.$loading.values where !loading { break }
        let group = state.visible.filter { $0.topic == "Returns" }
        let other = try XCTUnwrap(state.visible.first { $0.note == third })
        let office = try XCTUnwrap(group.first { $0.note == first })
        XCTAssertFalse(state.setChecked(true, for: state.visible), "A saved passage is not an open comment.")
        XCTAssertTrue(state.checked.isEmpty)
        XCTAssertTrue(state.setChecked(true, for: [other, office]))
        XCTAssertTrue(state.setChecked(true, for: group))
        XCTAssertEqual(state.checked, Set(group.map(\.id)).union([other.id]))
        XCTAssertTrue(state.setChecked(false, for: group))
        XCTAssertEqual(state.checked, [other.id])
        state.query = "office"
        XCTAssertFalse(state.setChecked(true, for: group))
        XCTAssertTrue(state.checked.isEmpty)

        state.query = ""

        let pull = GitHubReviewClient.Pull(
            number: 73, title: "Returns", state: "open",
            head: .init(ref: "returns", sha: "new", repo: .init(name: "reader/docs")),
            base: .init(ref: "main", sha: "old", repo: .init(name: "reader/docs")))
        state.discussion = .init(pull: pull, view: NSView())
        XCTAssertTrue(state.showingPull)
        XCTAssertFalse(state.setChecked(true, for: group))
        try save([first], to: root.appendingPathComponent("private.md"))
        state.reload(root: root, document: url, grant: ProjectFolderIdentity(root))
        XCTAssertTrue(state.showingPull)
        state.reload(root: nil, document: url, grant: nil)
        XCTAssertNil(state.discussion)
        XCTAssertFalse(state.showingPull)
        for await loading in state.$loading.values where !loading { break }
        XCTAssertEqual(Set(state.items.map(\.url)), [url])
        XCTAssertTrue(state.setChecked(true, for: group))
    }

    @MainActor
    func testStatusChoiceAndSelectionFollowCompletedComments() async throws {
        let root = try folder()
        let url = root.appendingPathComponent("Refunds.md")
        let subject = ReviewSource(digest: "one", range: nil, heading: "Refunds for delayed deliveries")
        let question = ReviewNote(
            anchor: .document, comment: "Can I claim a refund after a delivery delay?", source: subject)
        let policy = ReviewNote(
            anchor: .document, comment: "Does the same rule apply to weekend deliveries?", source: subject)
        try save([question, policy], to: url)
        let state = CommentWorkspaceState()
        state.reload(root: root, document: url, grant: ProjectFolderIdentity(root))
        for await loading in state.$loading.values where !loading { break }
        XCTAssertFalse(state.hasCompletedItems)
        let open = try XCTUnwrap(state.visible.first)
        let other = try XCTUnwrap(state.visible.last)
        XCTAssertTrue(state.canDiscuss(state.visible))
        state.checked = Set(state.visible.map(\.id))
        state.blocked = [other.id]
        state.message = flowString("stale")
        XCTAssertFalse(state.canDiscuss(state.visible))
        XCTAssertTrue(state.canDiscuss([open]))
        XCTAssertFalse(state.canDiscuss([]))
        state.checked = [open.id]
        XCTAssertTrue(state.blocked.isEmpty)
        XCTAssertNil(state.message)
        state.checked.removeAll()
        XCTAssertTrue(state.setChecked(true, for: [open]))
        XCTAssertEqual(state.checked, [open.id])
        XCTAssertTrue(state.setChecked(false, for: [open]))
        XCTAssertTrue(state.checked.isEmpty)
        XCTAssertTrue(state.setChecked(true, for: [open]))
        state.toggle(open)
        for await loading in state.$loading.values where !loading { break }
        XCTAssertTrue(state.hasCompletedItems)
        XCTAssertTrue(state.checked.isEmpty)
        XCTAssertFalse(state.containsVisible([open]))
        state.done = true
        XCTAssertEqual(state.visible.map(\.id), [open.id])
        let completed = try XCTUnwrap(state.visible.first)
        XCTAssertFalse(state.canDiscuss([completed]))
        XCTAssertFalse(state.setChecked(true, for: [completed]))
        XCTAssertTrue(state.checked.isEmpty)
        guard ProcessInfo.processInfo.environment["MD_EXPLORE_CAPTURE"] != nil else { return }
        _ = NSApplication.shared
        let workspace = CommentWorkspace(frame: .zero)
        workspace.onShow = { _ in }
        workspace.onAssistant = { _ in }
        workspace.onExplore = { _ in }
        workspace.actions = .init(openPull: {}, share: { _ in })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 390),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = workspace
        window.appearance = NSAppearance(named: .aqua)
        workspace.reload(root: root, document: url, grant: ProjectFolderIdentity(root))
        try await captureExploreWindow(window, named: "comments-status")
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 350, height: 410))
        try await captureExploreWindow(window, named: "comments-status-narrow")

        // A named topic with a saved proposal can show both review and
        // assistant commands. Neither should obscure the subject.
        var grouped = [question, policy]
        for index in grouped.indices { grouped[index].topic = subject.heading }
        grouped[0].acceptedSuggestion = AcceptedSuggestion(
            before: "a week", after: "seven business days", adjusted: true,
            digest: subject.digest, range: NSRange(0..<6))
        try save(grouped, to: url)
        workspace.actions = .init(
            openPull: {}, share: { _ in }, create: { _, _ in }, update: { _, _ in }, draftURL: url)
        workspace.reload(root: root, document: url, grant: ProjectFolderIdentity(root))
        try await captureExploreWindow(window, named: "comments-topic-narrow")
        window.setContentSize(NSSize(width: 720, height: 480))
        try await captureExploreWindow(window, named: "comments-topic")
        XCTAssertEqual(workspace.items.count, grouped.count)
        window.setContentSize(NSSize(width: 350, height: 500))
        workspace.showException(
            [try XCTUnwrap(workspace.items.first)], in: workspace.items, reason: flowString("stale"))
        try await captureExploreWindow(window, named: "comments-recover-narrow")
        let first = try XCTUnwrap(workspace.items.first)
        workspace.showException([first], in: [first], reason: flowString("stale"))
        try await captureExploreWindow(window, named: "comments-topic-mixed")
    }

    @MainActor
    func testFilteringAndChangingScopeNeverIncludesHiddenSelections() async throws {
        let root = try folder()
        let file = root.appendingPathComponent("guide.md")
        let second = root.appendingPathComponent("access.md")
        let question = ReviewNote(anchor: .document, comment: "When does the meeting end?", isDocument: true)
        let other = ReviewNote(anchor: .document, comment: "Wer ist zuständig?", isDocument: true)
        try save([question], to: file)
        try save([other], to: second)
        let state = CommentWorkspaceState()
        XCTAssertTrue(state.byTopic)
        state.reload(root: root, document: file, grant: ProjectFolderIdentity(root))
        for await loading in state.$loading.values where !loading { break }
        XCTAssertEqual(state.visible.count, 2)
        let edit = CommentWorkspaceState.TopicEdit(items: state.visible)
        state.topicEdit = edit
        state.organize(edit, topic: "Schulreise")
        for await loading in state.$loading.values where !loading { break }
        state.query = "schulreise"
        XCTAssertEqual(state.visible.count, 2)
        XCTAssertEqual(state.visible.compactMap(\.note.topic), ["Schulreise", "Schulreise"])
        let reset = CommentWorkspaceState.TopicEdit(items: state.visible)
        state.topicEdit = reset
        state.organize(reset, topic: nil)
        for await loading in state.$loading.values where !loading { break }
        state.query = ""
        let hidden = try XCTUnwrap(state.visible.first { $0.note == question })
        state.checked = Set(state.visible.map(\.id))
        state.query = "zuständig"
        XCTAssertEqual(state.visible.map(\.note), [other])
        XCTAssertFalse(state.setChecked(true, for: [hidden]))
        XCTAssertTrue(state.checked.isEmpty)
        state.checked = Set(state.visible.map(\.id))
        state.done = true
        XCTAssertTrue(state.checked.isEmpty)
        XCTAssertTrue(state.visible.isEmpty)
        state.done = false

        // A failed suggestion can leave a warning with zero checked rows.
        state.blocked = Set(state.visible.map(\.id))
        state.message = flowString("stale")
        state.query = ""
        XCTAssertNil(state.message)
        XCTAssertTrue(state.blocked.isEmpty)
        state.blocked = [hidden.id]
        state.message = flowString("stale")
        state.done = true
        XCTAssertNil(state.message)
        XCTAssertTrue(state.blocked.isEmpty)
        state.done = false
        state.checked = Set(state.visible.map(\.id))
        state.reload(root: nil, document: file, grant: nil)
        for await loading in state.$loading.values where !loading { break }
        XCTAssertTrue(state.checked.isEmpty)
        XCTAssertEqual(state.query, "")
        XCTAssertEqual(state.items.map(\.note), [question])
    }
}
