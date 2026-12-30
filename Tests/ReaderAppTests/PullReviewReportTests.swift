import AppKit
import SwiftUI
import XCTest

@testable import ReaderApp

@MainActor
final class PullReviewReportTests: XCTestCase {
    private let path = "Delivery/Friday.md"

    #if !APP_STORE
        /// Explicitly opted in, read-only. Report counts only. No PR text goes
        /// to an Assistant, no checkout occurs and no feedback is posted.
        func testLiveConversationPreservesEveryMessage() async throws {
            guard let url = ProcessInfo.processInfo.environment["MD_READ_REVIEW_URL"],
                url.hasPrefix("https://github.com/")
            else { throw XCTSkip("Set MD_READ_REVIEW_URL to a PR in this checkout to test live reading.") }
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().resolvingSymlinksInPath()
            let client = GitHubReviewClient(root: root)
            let repository = try await client.origin()
            let target = try PullRequestTarget(input: url, repository: repository)
            let list = try await client.allFeedback(target)
            let conversation = try XCTUnwrap(list.conversation)
            XCTAssertFalse(conversation.partial)
            XCTAssertEqual(Set(conversation.messages.map(\.id)).count, conversation.messages.count)
            XCTAssertEqual(conversation.messages.map(\.timestamp), conversation.messages.map(\.timestamp).sorted())
            let roots = list.items.filter { $0.inReplyTo == nil }
            let replies = list.items.count - roots.count
            print("PR conversations", roots.count, "replies", replies, "other messages", conversation.messages.count)
            guard list.canCompare else {
                XCTAssertFalse(list.isCheckedOut)
                return
            }
            let pull = list.pull
            let git = GitInspection()
            let files = try await git.pullRequestFiles(in: root, base: pull.base.sha, head: pull.head.sha)
            guard let file = files.first else { return }
            let source = GitComparisonBranch(
                ref: "refs/pull/\(pull.number)/head", name: pull.head.ref, isRemote: true, pinnedCommit: pull.head.sha)
            let base = GitComparisonBranch(
                ref: "refs/remotes/origin/\(pull.base.ref)", name: pull.base.ref, isRemote: true,
                pinnedCommit: pull.base.sha)
            let snapshot = try await git.snapshot(
                for: file.url, baseline: .pair(source: source, target: base),
                context: GitComparisonOptions(root: root, source: nil, branches: []))
            let view = PullReviewReport(pull: pull, input: SummaryInput(id: UUID(), snapshot: snapshot))
            view.update(list, failed: false)
            let displayed = (view.conversations + view.resolved).flatMap { [$0] + view.replies(to: $0) }
            XCTAssertEqual(displayed.count, list.items.count)
            XCTAssertEqual(Set(displayed.map(\.id)), Set(list.items.map(\.id)))
            for question in roots {
                XCTAssertEqual(
                    view.replies(to: question).map(\.id), list.items.filter { $0.inReplyTo == question.id }.map(\.id))
            }
            print("PR report", files.count, "files", view.conversations.count, "open", view.resolved.count, "resolved")
        }
    #endif

    private func report() -> PullReviewReport {
        let pull = GitHubReviewClient.Pull(
            number: 73, title: "Friday deliveries", state: "open",
            head: .init(ref: "route", sha: String(repeating: "e", count: 40), repo: .init(name: "reader/docs")),
            base: .init(ref: "main", sha: "old", repo: .init(name: "reader/docs")), user: .init(login: "dispatch"))
        let change = GitChange(root: URL(fileURLWithPath: "/tmp"), path: path, oldPath: nil, status: .modified)
        let snapshot = GitSnapshot(
            change: change, changes: [change], baseCommit: "old", currentCommit: pull.head.sha,
            old: Data("Deliver on Thursday.".utf8), new: Data("Deliver on Friday.".utf8),
            diff: "@@ -1 +1 @@\n-Deliver on Thursday.\n+Deliver on Friday.")
        return PullReviewReport(pull: pull, input: SummaryInput(id: UUID(), snapshot: snapshot))
    }

    private func message(_ id: Int, _ author: String, _ body: String, parent: Int? = nil) -> PullRequestComment {
        PullRequestComment(
            id: id, path: path, body: body, user: .init(login: author), line: 1, originalLine: nil,
            side: "RIGHT", commit: String(repeating: "e", count: 40), startLine: nil, startSide: nil, kind: nil,
            inReplyTo: parent)
    }

    private func comments(
        _ report: PullReviewReport, _ items: [PullRequestComment], resolved: [Int: Bool] = [:]
    ) throws -> PullRequestComments {
        var list = PullRequestComments(
            target: try PullRequestTarget(input: "#73", repository: "reader/docs"),
            pull: report.pull, canCompare: true, isCheckedOut: true, items: items, login: "dispatch")
        var threads = [Int: PullRequestThread]()
        for (root, done) in resolved {
            threads[root] = .init(
                comments: .init(nodes: [.init(databaseId: root)]), id: "thread-\(root)",
                isResolved: done, viewerCanResolve: !done, viewerCanUnresolve: done)
        }
        list.setThreads(threads)
        return list
    }

    private func mountedComposer(in host: NSView) async throws -> MarkdownComposerView {
        func editor(_ view: NSView) -> MarkdownComposerView? {
            if let composer = view as? MarkdownComposerView { return composer }
            return view.subviews.compactMap(editor).first
        }
        for _ in 0..<100 where editor(host) == nil { try await Task.sleep(for: .milliseconds(20)) }
        return try XCTUnwrap(editor(host))
    }

    func testValueChangesAreReadTogetherAndAnUnreadableFileAsksForInspection() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let git = GitInspection()
        func run(_ arguments: String...) throws -> String {
            let data = try git.run(
                ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid"] + arguments, in: root)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }
        let paths = (0..<12).map { "Step \($0).md" }
        func write(_ value: Int) throws {
            for path in paths {
                try Data("# Export\n\nSet the export timeout to \(value) seconds.\n".utf8)
                    .write(to: root.appendingPathComponent(path))
            }
            try Data([0xff, UInt8(value)]).write(to: root.appendingPathComponent("Broken.md"))
        }
        _ = try run("init", "-q")
        try write(10)
        _ = try run("add", ".")
        _ = try run("commit", "-qm", "Start")
        let base = try run("rev-parse", "HEAD")
        try write(20)
        _ = try run("mv", "Step 11.md", "Moved.md")
        _ = try run("commit", "-qam", "Change")
        let head = try run("rev-parse", "HEAD")
        var changes = (paths.dropLast() + ["Broken.md"]).map {
            GitChange(root: root, path: $0, oldPath: nil, status: .modified)
        }
        changes.append(GitChange(root: root, path: "Moved.md", oldPath: "Step 11.md", status: .renamed))
        let snapshot = GitSnapshot(
            change: changes[0], changes: changes, baseCommit: base, currentCommit: head, old: nil, new: nil, diff: "")
        let report = PullReviewReport(
            pull: report().pull, input: SummaryInput(id: UUID(), snapshot: snapshot))
        let counted = try CountingGit(in: root)
        await report.loadValueChanges(using: counted.git)
        XCTAssertNil(report.valueChanges[changes[0].path], "The open file is summarized separately")
        XCTAssertEqual(report.valueChanges["Broken.md"], [summaryString("inspect")])
        for path in paths[1..<11] + ["Moved.md"] {
            XCTAssertEqual(
                report.valueChanges[path], ["Set the export timeout to 10 → 20 seconds."], path)
        }
        // Two trees and two batch reads, then the strict attempt at the unreadable file.
        XCTAssertLessThanOrEqual(try counted.launches(), 8)
        let first = try counted.launches()
        await report.loadValueChanges(using: counted.git)
        XCTAssertEqual(try counted.launches(), first, "Reopening the overview reads nothing again")
    }

    func testConversationFooterFollowsTheReplyShortcutsWithoutSending() async throws {
        _ = NSApplication.shared
        let report = report()
        var list = try comments(report, [])
        list.conversation = PullConversation(comments: [], reviews: [])
        report.update(list, failed: false)
        report.drafts.general = "Please confirm Friday."
        report.browsing.composing = true
        let host = NSHostingView(
            rootView: PullConversationView(
                report: report, drafts: report.drafts, list: list, messages: [], ask: nil, refresh: {}))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 360), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        let editor = try await mountedComposer(in: host)
        for _ in 0..<100 where window.firstResponder !== editor.textView {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(window.firstResponder === editor.textView)
        func press(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags) async throws {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            XCTAssertTrue(window.performKeyEquivalent(with: event))
            try await Task.sleep(for: .milliseconds(200))
        }
        try await press("\r", code: 36, [.command])
        XCTAssertNil(editor.window, "Command-Return opens the preview")
        XCTAssertTrue(report.browsing.composing)
        XCTAssertFalse(report.sending)
        try await captureExploreWindow(window, named: "conversation-footer")
        try await press("\u{1b}", code: 53, [])
        XCTAssertFalse(report.browsing.composing)
        XCTAssertEqual(report.drafts.general, "Please confirm Friday.", "Cancel keeps the draft")
    }

    func testConversationUsesLiveAndSourceWithoutSending() async throws {
        _ = NSApplication.shared
        let report = report()
        var list = try comments(report, [])
        list.conversation = PullConversation(comments: [], reviews: [])
        report.update(list, failed: false)
        report.browsing.composing = true
        let drafts = report.drafts
        let host = NSHostingView(
            rootView: PullConversationView(
                report: report, drafts: drafts, list: list, messages: [], ask: nil,
                refresh: { XCTFail("Editing must not send a comment") }))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 350),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        let composer = try await mountedComposer(in: host)
        XCTAssertTrue(composer.textView.live)
        composer.selectPullSource(true)
        let message = "### Friday delivery\n\n- [ ] Verify the **loading dock**.  \nUse the café entrance."
        composer.editPullMarkdown(message)
        composer.selectPullSource(false)
        XCTAssertEqual(composer.textView.accessibilityLabel(), gitHubReviewString("teamMessage"))
        XCTAssertTrue(drafts.general.utf8.elementsEqual(message.utf8))
        XCTAssertTrue(drafts.text.isEmpty)
        let field = PullMessageField()
        field.editor = composer
        let end = NSRange(location: (message as NSString).length, length: 0)
        composer.textView.setMarkedText("東京", selectedRange: NSRange(0..<2), replacementRange: end)
        XCTAssertTrue(composer.isComposing)
        XCTAssertEqual(field.confirmed(drafts.general), message + "東京")
        XCTAssertNil(field.confirmed(message), "Reject a stale draft when confirming the reply")
        report.refreshing = true
        for _ in 0..<100 where composer.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(composer.textView.isEditable)
        XCTAssertFalse(report.sending)
        XCTAssertNil(field.confirmed(drafts.general))
        XCTAssertTrue(drafts.general.utf8.elementsEqual((message + "東京").utf8))
    }

    func testConversationCountsAndSearchKeepTheQuestionAndLaterCorrectionTogether() async throws {
        let report = report()
        let root = message(1, "shop", "Which entrance should the courier use on Friday?")
        let earlier = message(2, "buyer", "Please use the café entrance.", parent: 1)
        let latest = message(3, "dispatch", "Correction for Friday. Use the loading dock after 10 am.", parent: 1)
        let resolved = message(4, "shop", "Should the desk request a signature?")
        let general = PullConversation(
            comments: [
                .init(
                    id: 5, user: .init(login: "planning"), state: nil, body: "Please confirm by Thursday.",
                    createdAt: nil, submittedAt: nil)
            ], reviews: [])
        var list = try comments(report, [])
        list.conversation = general
        report.update(list, failed: false)
        XCTAssertEqual(list.help(canEdit: false), gitHubReviewString("conversation"))
        XCTAssertEqual(report.status, String(format: pullRequestString("commentCount"), 1))
        XCTAssertEqual(general.matching(" @PLANNING ").map(\.number), [5])
        list = try comments(report, [root, earlier, latest, resolved], resolved: [1: false, 4: true])
        list.conversation = general
        report.update(list, failed: false)
        XCTAssertEqual(report.status, String(format: pullRequestString("threadCount"), 5, 1))
        XCTAssertTrue(list.hasEditablePassage(root))
        XCTAssertFalse(list.hasEditablePassage(resolved))
        XCTAssertEqual(
            try comments(report, [resolved], resolved: [4: true]).help(canEdit: true), pullRequestString("replyHelp"))
        for search in [" @buyer ", "CAFE"] {
            XCTAssertEqual(list.matching(search).map(\.id), [1, 2, 3])
            XCTAssertEqual(report.matching(report.conversations, search: search).map(\.id), [1])
        }
        XCTAssertTrue(list.matching("signature", openOnly: true).isEmpty)
        XCTAssertEqual(list.matching(" @shop ", openOnly: true).map(\.id), [1, 2, 3])

        guard ProcessInfo.processInfo.environment["MD_EXPLORE_CAPTURE"] != nil else { return }
        _ = NSApplication.shared
        let host = InspectorHost(
            rootView: PullReviewReportView(
                report: report, summary: ReviewSummaryModel(), openFile: { _ in }, comments: {}, inspect: { _ in },
                analyze: nil, reply: { _, _ in }, reviewDecision: { _ in }, refresh: {}, changeResolution: { _ in },
                close: {}, commentsOnly: true, askAssistant: { _ in }, editComment: { _ in }, askConversation: { _ in })
        )
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 750),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        try await captureExploreWindow(window, named: "pull-comments-thread")
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 350, height: 720))
        report.browsing.filter = "@buyer"
        try await captureExploreWindow(window, named: "pull-comments-filter-narrow")
    }

    func testLocalEditingRequiresAnOpenThreadOnTheVerifiedAuthorsCheckout() throws {
        let head = String(repeating: "a", count: 40)
        let pull = GitHubReviewClient.Pull(
            number: 73, title: "Friday deliveries", state: "open",
            head: .init(ref: "route", sha: head, repo: .init(name: "reader/docs")),
            base: .init(ref: "main", sha: String(repeating: "b", count: 40), repo: .init(name: "reader/docs")))
        let view = PullReviewReport(pull: pull, input: report().input)
        let question = PullRequestComment(
            id: 1, path: path, body: "When will the parcel arrive?", user: .init(login: "shop"), line: 1,
            originalLine: nil, side: "RIGHT", commit: head, startLine: nil, startSide: nil, kind: nil, inReplyTo: nil)
        let list = try comments(view, [question])
        func set(_ author: String?, checkedOut: Bool = true, resolved: Bool = false) {
            var pull = list.pull
            pull.user = author.map { .init(login: $0) }
            var next = PullRequestComments(
                target: list.target, pull: pull, canCompare: true, isCheckedOut: checkedOut,
                items: list.items, login: list.login)
            next.setThreads([
                1: .init(
                    comments: .init(nodes: [.init(databaseId: 1)]), id: "discussion",
                    isResolved: resolved, viewerCanResolve: true, viewerCanUnresolve: true)
            ])
            view.update(next, failed: false)
        }
        set(nil)
        XCTAssertFalse(view.ownsCheckout)
        XCTAssertFalse(view.canEdit(question))
        set("reviewer")
        XCTAssertFalse(view.ownsCheckout)
        XCTAssertFalse(view.canEdit(question))
        set("dispatch", checkedOut: false)
        XCTAssertFalse(view.ownsCheckout)
        XCTAssertFalse(view.canEdit(question))
        set("dispatch", resolved: true)
        XCTAssertTrue(view.ownsCheckout)
        XCTAssertFalse(view.canEdit(question))
        set("Dispatch")
        XCTAssertTrue(view.canEdit(question))
    }

    func testReplyFollowsTheDiscussionOnlyForTheSameAccountAndRevision() async throws {
        _ = NSApplication.shared
        let session = PullReplySession()
        let first = report()
        let root = message(1, "maya", "Which unit does the gateway expect?")
        let reply = message(2, "author", "The guide only says 30.", parent: 1)
        let list = try comments(first, [root, reply])
        let drafts = session.drafts(for: list)
        drafts.beginReply(to: reply)
        let host = NSHostingView(
            rootView: PullReplyEditor(
                comment: reply, login: try XCTUnwrap(list.login), enabled: true, drafts: drafts,
                showing: .constant(true), send: { _, _ in XCTFail("Editing must not send a reply") }))
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: host.fittingSize),
            styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        panel.contentView = host
        panel.makeKeyAndOrderFront(nil)
        let editor = try await mountedComposer(in: host)
        let wording = """
            The guide says **30** without a unit. Is the timeout in seconds or milliseconds?

            I’ll check the East Quay gateway settings before we publish.
            """
        editor.selectPullSource(true)
        editor.editPullMarkdown(wording)
        editor.selectPullSource(false)
        XCTAssertEqual(editor.textView.accessibilityLabel(), pullRequestString("replyPrompt"))
        XCTAssertEqual(drafts.text, [root.id: wording])
        XCTAssertTrue(drafts.general.isEmpty)
        try await captureExploreWindow(panel, named: "reply-draft")
        panel.orderOut(nil)
        let reopened = PullReviewReport(pull: first.pull, input: first.input, session: session)
        reopened.refreshing = true
        reopened.update(list, failed: false)
        XCTAssertFalse(reopened.refreshing)
        XCTAssertTrue(reopened.drafts === drafts)
        XCTAssertTrue(session.beginWrite())
        XCTAssertFalse(session.beginWrite())
        session.endWrite()
        func changed(_ login: String?, head: String = String(repeating: "e", count: 40)) -> PullRequestComments {
            let pull = GitHubReviewClient.Pull(
                number: first.pull.number, title: first.pull.title, state: "open",
                head: .init(ref: "route", sha: head, repo: .init(name: "reader/docs")), base: first.pull.base)
            return PullRequestComments(
                target: list.target, pull: pull, canCompare: true, isCheckedOut: true, items: list.items, login: login)
        }
        for other in [changed(nil), changed("driver"), changed(list.login, head: "later")] {
            XCTAssertTrue(session.drafts(for: other).text.isEmpty)
        }
        XCTAssertEqual(changed(nil).help(canEdit: true), discussionString("account"))
        reopened.update(changed(nil), failed: false)
        XCTAssertFalse(reopened.canUse(reply))
        reopened.update(list, failed: false)
        XCTAssertEqual(reopened.drafts.text[root.id], wording)
        drafts.sent("An earlier draft", to: reply)
        XCTAssertEqual(drafts.text[root.id], wording)
        drafts.sent(wording, to: reply)
        XCTAssertTrue(drafts.text.isEmpty)
    }

    func testEarlierDraftsAreReadOnlyAndScopedToTheSameAccountRepositoryAndPull() throws {
        let session = PullReplySession()
        let previous = report()
        let question = message(1, "shop", "Which entrance?")
        let list = try comments(previous, [question])
        let old = session.drafts(for: list)
        old.beginReply(to: question)
        old.text[1] = "Use the loading dock."
        old.general = "Please confirm the new delivery time."
        old.awaitingConfirmation("Use the loading dock.", to: question, in: list)

        func moved(
            _ login: String? = "dispatch", repository: String = "reader/docs", number: Int = 73,
            head: String = String(repeating: "a", count: 40), base: String = "old", items: [PullRequestComment] = []
        ) throws -> PullRequestComments {
            let pull = GitHubReviewClient.Pull(
                number: number, title: previous.pull.title, state: "open",
                head: .init(ref: "route", sha: head, repo: .init(name: repository)),
                base: .init(ref: "main", sha: base, repo: .init(name: repository)))
            return PullRequestComments(
                target: try PullRequestTarget(input: "#\(number)", repository: repository),
                pull: pull, canCompare: true, isCheckedOut: false, items: items, login: login)
        }

        let next = try moved("Dispatch")
        let overview = PullReviewReport(pull: next.pull, input: previous.input, session: session)
        XCTAssertTrue(session.hasPrivateDrafts(for: next))
        overview.update(next, failed: false)
        XCTAssertFalse(overview.drafts.hasDraft)
        XCTAssertEqual(overview.earlierDrafts.map(\.body), ["Use the loading dock.", old.general])
        XCTAssertEqual(overview.earlierDrafts.first?.location, path + ":1")
        XCTAssertEqual(overview.earlierDrafts.first?.head, previous.pull.head.sha)
        XCTAssertEqual(overview.earlierDrafts.first?.base, previous.pull.base.sha)
        XCTAssertEqual(overview.earlierDrafts.first?.unconfirmed, true)
        XCTAssertTrue(session.earlierDrafts(for: list).isEmpty)
        let rebased = try moved(head: previous.pull.head.sha, base: "later")
        XCTAssertEqual(session.earlierDrafts(for: rebased).count, 2)
        for other in try [moved(nil), moved("another"), moved(repository: "other/docs"), moved(number: 74)] {
            XCTAssertFalse(session.hasPrivateDrafts(for: other))
            XCTAssertTrue(session.earlierDrafts(for: other).isEmpty)
        }
        overview.update(nil, failed: true)
        XCTAssertTrue(overview.earlierDrafts.isEmpty)
        let received = message(2, "dispatch", "Use the loading dock.", parent: 1)
        overview.update(try moved(items: [question, received]), failed: false)
        XCTAssertEqual(overview.earlierDrafts.map(\.body), [old.general])
        XCTAssertFalse(overview.drafts.hasDraft)
    }

    func testReturningToCommentsRestoresFilterEarlierAnswersAndGeneralDraftOnlyForSameAccount() throws {
        let session = PullReplySession()
        let example = report()
        let overview = PullReviewReport(pull: example.pull, input: example.input, session: session)
        let root = message(1, "shop", "Which entrance?")
        let early = message(2, "buyer", "The loading dock", parent: 1)
        let latest = message(3, "driver", "Understood", parent: 1)
        let other = message(4, "shop", "Which route?")
        let list = try comments(overview, [root, early, latest, other], resolved: [1: true, 4: false])
        overview.update(list, failed: false)
        overview.browsing.filter = "DOCK"
        overview.browsing.expanded.insert(root.id)
        overview.browsing.resolved = true
        overview.browsing.conversation = true
        overview.drafts.general = "Please confirm the new delivery time."
        XCTAssertTrue(overview.drafts.hasDraft)
        XCTAssertTrue(overview.drafts.text.isEmpty)
        let reopened = PullReviewReport(pull: example.pull, input: example.input, session: session)
        reopened.update(list, failed: false)
        XCTAssertEqual(reopened.browsing, overview.browsing)
        XCTAssertEqual(reopened.matching(reopened.resolved, search: reopened.browsing.filter).map(\.id), [1])
        XCTAssertTrue(reopened.matching(reopened.conversations, search: reopened.browsing.filter).isEmpty)
        XCTAssertEqual(reopened.matching(reopened.conversations, search: "").map(\.id), [4])
        let differentAccount = PullRequestComments(
            target: list.target, pull: list.pull, canCompare: true, isCheckedOut: false,
            items: list.items, login: "someone-else")
        reopened.update(differentAccount, failed: false)
        XCTAssertEqual(reopened.browsing, .init())
        XCTAssertFalse(reopened.drafts.hasDraft)
        reopened.update(nil, failed: true)
        XCTAssertFalse(reopened.acceptsChanges)
        reopened.update(list, failed: false)
        XCTAssertEqual(reopened.browsing, overview.browsing)
        XCTAssertEqual(reopened.drafts.general, overview.drafts.general)
        reopened.update(try comments(overview, [other]), failed: false)
        XCTAssertTrue(reopened.browsing.expanded.isEmpty)
    }

    func testCommentsReturnsToLocalSegmentUntilAnExplicitRequestOrChangedRevision() {
        _ = NSApplication.shared
        let pull = report().pull
        let workspace = CommentWorkspace(frame: .zero)
        workspace.setPullView(NSView(), for: pull)
        XCTAssertTrue(workspace.showingPull)
        workspace.showDiscussion(false)
        workspace.detachDiscussion()
        workspace.setPullView(NSView(), for: pull)
        XCTAssertFalse(workspace.showingPull)
        workspace.showDiscussion(true)
        XCTAssertTrue(workspace.showingPull)
        workspace.showDiscussion(false)
        workspace.detachDiscussion()
        let updated = GitHubReviewClient.Pull(
            number: pull.number, title: pull.title, state: "open",
            head: .init(ref: "route", sha: "next", repo: pull.head.repo), base: pull.base)
        workspace.setPullView(NSView(), for: updated)
        XCTAssertTrue(workspace.showingPull)
    }

    func testUnconfirmedReplyNeedsNewMatchingMessageFromSameAccountInSameThread() async throws {
        let snapshot = report()
        let session = PullReplySession()
        let body = "Still waiting."
        let question = message(1, "shop", "Has the parcel arrived?")
        let earlier = message(2, "dispatch", body, parent: 1)
        let list = try comments(snapshot, [question, earlier])
        let drafts = session.drafts(for: list)
        drafts.text[1] = body
        drafts.awaitingConfirmation(body, to: earlier, in: list)
        let other = message(3, "driver", body, parent: 1)
        let unrelated = message(4, "dispatch", body, parent: 7)
        let refreshed = try comments(snapshot, list.items + [other, unrelated])
        XCTAssertEqual(session.drafts(for: refreshed).text[1], body)
        let delivered = message(5, "dispatch", body, parent: 1)
        let confirmed = try comments(snapshot, refreshed.items + [delivered])
        XCTAssertNil(session.drafts(for: confirmed).text[1])
    }

    func testVerifiedPublishedFileOffersAnEditableReplyOnlyForItsOpenDiscussion() throws {
        let session = PullReplySession()
        let view = report()
        let root = message(1, "shop", "Where should deliveries go?")
        let other = message(2, "buyer", "What time?", parent: nil)
        let list = try comments(view, [root, other], resolved: [1: false, 2: false])
        session.addressing(root, in: list.pull)
        let draft = PullUpdatePreview(
            root: view.input.snapshot.change.root, files: [.init(path: path, original: "East", current: "West")],
            selection: [0], repository: list.target.repository, number: list.pull.number,
            branch: list.pull.head.ref, head: list.pull.head.sha, login: "dispatch", email: "private@example.invalid",
            pendingCommit: nil, pendingMessage: nil, base: list.pull.base)
        let updated = String(repeating: "d", count: 40)
        session.didPublish(draft, head: updated)
        XCTAssertTrue(session.drafts(for: list).suggestedUpdates.isEmpty)
        func refreshed(_ login: String) -> PullRequestComments {
            var next = PullRequestComments(
                target: list.target, pull: list.pull.withHead(updated), canCompare: true, isCheckedOut: true,
                items: list.items, login: login)
            next.setThreads(list.threads)
            return next
        }
        XCTAssertTrue(session.drafts(for: refreshed("other")).suggestedUpdates.isEmpty)
        let fresh = refreshed("dispatch")
        let replies = session.drafts(for: fresh)
        XCTAssertTrue(replies.text.isEmpty)
        XCTAssertNil(replies.suggestedUpdates[2])
        XCTAssertTrue(try XCTUnwrap(replies.suggestedUpdates[1]).contains(updated.prefix(12)))
        replies.beginReply(to: root)
        XCTAssertTrue(try XCTUnwrap(replies.text[1]).contains(updated.prefix(12)))
        replies.text[1] = "Different wording"
        session.drafts(for: fresh).beginReply(to: root)
        XCTAssertEqual(replies.text[1], "Different wording")
    }

    func testOnlyVerifiedAuthorCanProposeLocalEditsFromTeamReply() throws {
        let view = report()
        let root = message(1, "shop", "Where should deliveries go?")
        let reply = message(2, "buyer", "Use the west entrance.", parent: 1)
        let list = try comments(view, [root, reply])
        for login in ["other", "", nil] {
            let reviewer = PullRequestComments(
                target: list.target, pull: list.pull, canCompare: true, isCheckedOut: true,
                items: list.items, login: login)
            view.update(reviewer, failed: false)
            XCTAssertFalse(view.canUse(reply))
            XCTAssertEqual(view.acceptsChanges, login == "other")
        }
        view.update(list, failed: false)
        XCTAssertTrue(view.canUse(reply))
    }

    func testKeepsInterveningRepliesAndSpeakersAndCanUseAnEarlierDecision() async throws {
        let report = report()
        let root = message(1, "shop", "Where should Friday deliveries go?")
        let decision = message(2, "buyer", "Use the west entrance.", parent: 1)
        let followUp = message(3, "driver", "Does that include deliveries after lunch?", parent: 1)
        let clarification = message(4, "buyer", "Only before lunch.", parent: 1)
        let other = message(5, "driver", "Who signs for parcels?")
        let all = [root, decision, other, followUp, clarification]
        report.update(try comments(report, all, resolved: [1: false]), failed: false)
        XCTAssertEqual(report.conversations.map(\.id), [1, 5])
        XCTAssertEqual(report.replies(to: root).map(\.id), [2, 3, 4])
        XCTAssertEqual(report.replies(to: root).compactMap(\.user?.login), ["buyer", "driver", "buyer"])
        XCTAssertTrue(report.canUse(decision))
        XCTAssertTrue(report.canUse(clarification))
        XCTAssertFalse(report.canUse(root))
        XCTAssertNil(report.feedback?.openCount)
        XCTAssertEqual(report.counts[path], 2)
        report.update(try comments(report, all, resolved: [1: true, 5: false]), failed: false)
        XCTAssertEqual(report.resolved.map(\.id), [1])
        XCTAssertEqual(report.conversations.map(\.id), [5])
        XCTAssertEqual(report.counts[path], 1)
        XCTAssertTrue(report.canUse(decision))
        XCTAssertEqual(report.replies(to: root).map(\.id), [2, 3, 4])
        XCTAssertEqual(report.feedback?.openCount, 1)
    }

    func testRefreshingAndSendingRejectStaleActionsButKeepFailedReplyText() async throws {
        let report = report()
        let root = message(1, "shop", "What time should we expect a delivery?")
        let reply = message(2, "driver", "After noon.", parent: 1)
        let changed = message(2, "driver", "Before noon.", parent: 1)
        let list = try comments(report, [root, reply])
        report.update(list, failed: false)
        report.drafts.text[root.id] = "Please ring the bell when you arrive."
        report.sending = true
        XCTAssertFalse(report.canUse(reply))
        report.sending = false
        report.update(try comments(report, [root, changed]), failed: false)
        XCTAssertFalse(report.canUse(reply))
        XCTAssertTrue(report.canUse(changed))
        report.update(nil, failed: true)
        XCTAssertNil(report.feedback)
        XCTAssertTrue(report.conversations.isEmpty)
        XCTAssertTrue(report.resolved.isEmpty)
        XCTAssertFalse(report.canUse(changed))
        XCTAssertEqual(report.drafts.text[root.id], "Please ring the bell when you arrive.")
        report.update(try comments(report, [reply]), failed: false)
        XCTAssertFalse(report.canUse(reply))
    }

    func testWrongDestinationCannotSupplyActionsEvenWhenCommentIDsMatch() async throws {
        let report = report()
        let root = message(1, "shop", "Which date applies?")
        let reply = message(2, "driver", "Friday.", parent: 1)
        let list = try comments(report, [root, reply])
        report.update(list, failed: false)
        XCTAssertTrue(report.canUse(reply))
        let wrong = PullRequestComments(
            target: try PullRequestTarget(input: "#73", repository: "another/docs"),
            pull: report.pull, canCompare: true, isCheckedOut: true, items: list.items, login: "dispatch")
        report.update(wrong, failed: false)
        XCTAssertNil(report.feedback)
        XCTAssertFalse(report.canUse(reply))
    }

    func testClosingWithoutChangingRevisionsKeepsTheDiscussionReadOnly() async throws {
        let report = report()
        let root = message(1, "shop", "Which date applies?")
        let reply = message(2, "driver", "Friday.", parent: 1)
        let list = try comments(report, [root, reply])
        report.update(list, failed: false)
        XCTAssertTrue(report.acceptsChanges)
        let closed = GitHubReviewClient.Pull(
            number: report.pull.number, title: report.pull.title, state: "closed",
            head: report.pull.head, base: report.pull.base)
        report.update(
            PullRequestComments(
                target: list.target, pull: closed, canCompare: true, isCheckedOut: true,
                items: list.items, login: list.login), failed: false)
        XCTAssertFalse(report.acceptsChanges)
        XCTAssertFalse(report.canUse(reply))
        XCTAssertEqual(report.replies(to: root).map(\.body), ["Friday."])
    }
}

extension PullReviewReportTests {
    func testDecisionPinsOnlyItsDiscussionIncludingEditsAndNewClarifications() throws {
        let report = report()
        let root = message(1, "shop", "Where do we deliver?")
        let answer = message(2, "buyer", "West entrance.", parent: 1)
        let list = try comments(report, [root, answer], resolved: [1: false])
        let agreed = try XCTUnwrap(PullDiscussion(list, root: 1))
        XCTAssertNil(PullDiscussion(list, root: 2))
        XCTAssertTrue(
            agreed.matches(
                try comments(report, [root, answer, message(3, "driver", "Who signs?")], resolved: [1: false])))
        XCTAssertFalse(agreed.matches(try comments(report, [root, answer], resolved: [1: true])))
        XCTAssertFalse(
            agreed.matches(
                try comments(report, [root, message(2, "buyer", "East entrance.", parent: 1)], resolved: [1: false])))
        XCTAssertFalse(
            agreed.matches(
                try comments(report, [root, message(2, "other", answer.body, parent: 1)], resolved: [1: false])))
        XCTAssertFalse(
            agreed.matches(
                try comments(
                    report, [root, answer, message(4, "buyer", "Only before lunch.", parent: 1)], resolved: [1: false]))
        )
        XCTAssertFalse(agreed.matches(try comments(report, [root], resolved: [1: false])))
    }
    func testFeedbackIsPinnedToCheckoutAndRevisionAndCanOnlySeedOneReopen() throws {
        let view = report()
        let response = try comments(view, [message(7, "alex", "Is Tuesday correct?")])
        let firstRoot = URL(fileURLWithPath: "/tmp/first")
        let secondRoot = URL(fileURLWithPath: "/tmp/second")
        let session = PullFeedbackSession()
        session.bind(root: firstRoot, pull: view.pull)
        XCTAssertFalse(session.receive(response, in: secondRoot, for: view.pull))
        XCTAssertFalse(session.receive(response, in: firstRoot, for: view.pull.withHead("moved")))
        XCTAssertNil(session.feedback)
        XCTAssertTrue(session.receive(response, in: firstRoot, for: view.pull))
        session.display(in: view)
        XCTAssertEqual(view.conversations.map(\.id), [7])
        XCTAssertNil(session.takeInitialComments(in: secondRoot, for: view.pull))
        XCTAssertNotNil(session.takeInitialComments(in: firstRoot, for: view.pull))
        XCTAssertNil(session.takeInitialComments(in: firstRoot, for: view.pull))
        session.bind(root: secondRoot, pull: view.pull)
        XCTAssertNil(session.feedback)
        XCTAssertFalse(session.receive(response, in: firstRoot, for: view.pull))
        XCTAssertTrue(session.receive(nil, in: secondRoot, for: view.pull, notice: "Offline"))
        session.display(in: view)
        XCTAssertTrue(view.conversations.isEmpty)
        XCTAssertEqual(view.notice, "Offline")
        XCTAssertFalse(view.refreshing)
        session.reset()
        XCTAssertFalse(session.receive(response, in: secondRoot, for: view.pull))
    }
}
