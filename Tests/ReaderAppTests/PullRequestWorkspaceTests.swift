import AppKit
import SwiftUI
import XCTest

@testable import ReaderApp

private let headID = String(repeating: "a", count: 40)
private let baseID = String(repeating: "b", count: 40)
private let otherID = String(repeating: "c", count: 40)

final class PullRequestWorkspaceTests: XCTestCase {
    private final class Checkout {
        var branch: String? = "refs/heads/topic"
        var origin: String? = "git@github.com:editor/docs.git"
        var hasCommit = true
        var remoteHead: String? = "refs/remotes/origin/main"
        var localHead = headID
        var localBase = baseID
        var remoteCommit = headID
        var state = "open"
        var repository = "editor/docs"
        var includeAlternative = false
        var title = "Review"
        var discoveryError: GitHubReviewError?
        var forcePush = false
        var requests: [String] = []
        var comments: [[String: Any]] = []
        var sentReplies: [(String, String)] = []
        var login = "alice"
        var pullAuthor: String?
        var threadResolved = false
        var mayChange = true
        var mutations = [String]()
        var graphAvailable = true
        var threadHead: String?
        var ambiguous = false

        func graph(_ data: Data?) throws -> Data {
            guard graphAvailable else { throw GitHubReviewError.cannotRead }
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any])
            let query = try XCTUnwrap(json["query"] as? String)
            let variables = try XCTUnwrap(json["variables"] as? [String: Any])
            if query.hasPrefix("mutation") {
                XCTAssertEqual(variables["id"] as? String, "thread-19")
                mutations.append(query)
                threadResolved.toggle()
                if ambiguous { throw GitHubReviewError.uncertain }
                return try JSONSerialization.data(withJSONObject: [
                    "data": ["result": ["thread": ["id": "thread-19", "isResolved": threadResolved]]]
                ])
            }
            XCTAssertEqual(variables["number"] as? Int, 42)
            let last = variables["cursor"] as? String == "next"
            let node: [String: Any] = [
                "id": "thread-19", "isResolved": threadResolved, "viewerCanResolve": mayChange && !threadResolved,
                "viewerCanUnresolve": mayChange && threadResolved, "comments": ["nodes": [["databaseId": 19]]],
            ]
            let connection: [String: Any] = [
                "nodes": last ? [node] : [], "pageInfo": ["hasNextPage": !last, "endCursor": "next"],
            ]
            let pr: [String: Any] = [
                "number": 42, "headRefOid": threadHead ?? remoteCommit,
                "baseRefOid": baseID, "reviewThreads": connection,
            ]
            let result: [String: Any] = [
                "viewer": ["login": login], "repository": ["nameWithOwner": repository, "pullRequest": pr],
            ]
            return try JSONSerialization.data(withJSONObject: ["data": result])
        }

        var postError: GitHubReviewError?

        func client() -> GitHubReviewClient {
            GitHubReviewClient(root: URL(fileURLWithPath: "/"), run: run)
        }

        func run(_ command: GitHubReviewClient.Command) throws -> Data {
            switch command {
            case .git(let args):
                switch args.first {
                case "config":
                    XCTAssertEqual(args, ["config", "--local", "--no-includes", "--get-all", "remote.origin.url"])
                    guard let origin else { throw GitInspectionError.failed }
                    return Data(origin.utf8)
                case "rev-parse":
                    if args.last == "HEAD^{commit}" {
                        guard hasCommit else { throw GitInspectionError.failed }
                        return Data(localHead.utf8)
                    }
                    XCTAssertEqual(Array(args.dropLast()), ["rev-parse", "--verify", "--quiet", "--end-of-options"])
                    if args.last == "\(baseID)^{commit}" { return Data(localBase.utf8) }
                    if args.last == "\(headID)^{commit}" { return Data(headID.utf8) }
                    throw GitInspectionError.failed
                case "check-ref-format": return Data()
                case "symbolic-ref":
                    guard let ref = args.last == "HEAD" ? branch : remoteHead else {
                        throw GitHubReviewError.cannotRead
                    }
                    return Data(ref.utf8)
                default: XCTFail("Unexpected Git command \(args)")
                }
            case .api(let path, let input):
                requests.append(path)
                if path.contains("pulls?state=open"), let discoveryError { throw discoveryError }
                if path == "graphql" { return try graph(input) }
                if let input {
                    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: input) as? [String: String])
                    let body = try XCTUnwrap(json["body"])
                    sentReplies.append((path, body))
                    if let postError { throw postError }
                    return try JSONSerialization.data(withJSONObject: [
                        "id": 80, "body": body, "user": ["login": "alice"],
                    ])
                }
                switch path.lowercased() {
                case "user": return try JSONSerialization.data(withJSONObject: ["login": login])
                case "repos/editor/docs/issues/42/comments?per_page=100&page=1":
                    return Data(#"[{"id":21,"body":"Please check the breakdown","user":{"login":"general"}}]"#.utf8)
                case "repos/editor/docs/pulls/42/reviews?per_page=100&page=1":
                    return Data(
                        #"[{"id":22,"state":"COMMENTED","body":"Please revise","submitted_at":"2020-01-03T00:00:00Z"}]"#
                            .utf8)
                case "repos/editor/docs/pulls/42/comments?per_page=100&page=1":
                    return try JSONSerialization.data(withJSONObject: Array(comments.prefix(100)))
                case "repos/editor/docs/pulls/42/comments?per_page=100&page=2":
                    return try JSONSerialization.data(withJSONObject: Array(comments.dropFirst(100)))
                case "repos/editor/docs/pulls/42", "repos/editor/docs/pulls?state=open&per_page=100&page=1":
                    let user = pullAuthor.map { "{\"login\":\"\($0)\"}" } ?? "null"
                    let body = """
                        {"state":"\(state)","title":"\(title)","number":42,"user":\(user),"head":{"ref":"topic","sha":"\(remoteCommit)","repo":{"full_name":"\(repository)"}},
                        "base":{"ref":"main","sha":"\(baseID)","repo":{"full_name":"\(repository)"}}}
                        """
                    if forcePush { remoteCommit = otherID }
                    if includeAlternative, !path.hasSuffix("/42") {
                        let other = body.replacingOccurrences(of: "42", with: "43")
                            .replacingOccurrences(of: "topic", with: "alternate")
                            .replacingOccurrences(of: title, with: "Update the approval checklist for weekend support")
                        return Data("[\(body),\(other)]".utf8)
                    }
                    return Data((path.hasSuffix("/42") ? body : "[\(body)]").utf8)
                default: XCTFail("Unexpected GitHub endpoint \(path)")
                }
            }
            throw GitHubReviewError.cannotRead
        }
    }

    private func target(_ input: String = "#42") throws -> PullRequestTarget {
        try PullRequestTarget(input: input, repository: "editor/docs")
    }

    func testInputIsCanonicalizedToThisRepositoryConversation() throws {
        for input in [
            " 42\n", "#42", "Editor/docs#42", "https://github.com/editor/docs/pull/42/files/",
            "pull/42", "/pull/42", "/pull/42/files", "pull/42/commits?foo=bar#discussion_r123",
            "https://github.com/editor/docs/pull/42/",
            "https://github.com/Editor/Docs/pull/42/files?ignore=1#discussion_r123",
            "https://github.com/editor/docs/pull/42#issuecomment-330",
        ] {
            let pull = try target(input)
            XCTAssertEqual(pull.number, 42)
            XCTAssertEqual(pull.conversation?.absoluteString, "https://github.com/editor/docs/pull/42")
        }
    }

    func testExternalAndMalformedInputsDoNotBecomeGitHubDestinations() {
        for input in [
            "#", "editor/docs##42", "editor/docs#42#42", "owner/other#42", "0", "-1", "+1", "#1/2",
            "pull/", "pull/0", "//pull/42", "pull//42", "pull/42/../1", "pull/42%2Ffiles", "other/docs/pull/42",
            "99999999999999999999999999", "https://github.com/editor/docs/pull",
            "http://github.com/editor/docs/pull/42", "https://github.com:8080/editor/docs/pull/42",
            "https://github.com.evil/editor/docs/pull/42", "https://secret@github.com/editor/docs/pull/42",
            "https://github.com/editor/docs/issues/42", "https://github.com/editor/docs/pull/42%2Ffiles",
            "https://github.com/editor/docs/pull/42/unknown", "https://github.com/editor/docs/pull/42/../1",
        ] {
            XCTAssertThrowsError(try target(input), input)
        }
        XCTAssertThrowsError(try target("https://github.com/editor/other/pull/42")) { error in
            XCTAssertEqual(error as? PullRequestWorkspaceError, .wrongRepository)
        }
    }

    func testMissingUnsupportedAndUncommittedCheckoutsGiveSpecificRecoveryWithoutNetwork() async throws {
        let checkout = Checkout()
        let client = checkout.client()
        func check(_ expected: GitHubReviewError) async {
            do {
                _ = try await client.checkout()
                XCTFail("Unusable checkout")
            } catch { XCTAssertEqual(error as? GitHubReviewError, expected) }
        }
        checkout.origin = nil
        await check(.noOrigin)
        checkout.origin = "ssh://git@elsewhere.com/owner/project.git"
        await check(.unsupportedOrigin)
        checkout.origin = "ssh://git@ssh.github.com:443/editor/docs.git"
        checkout.hasCommit = false
        await check(.noCommit)
        checkout.hasCommit = true
        let recovered = try await client.checkout()
        XCTAssertEqual(recovered.repository, "editor/docs")
        XCTAssertTrue(checkout.requests.isEmpty)
    }

    @MainActor
    func testRemovedOriginExplainsMissingConnectionWithoutRetryOrNetworkAccess() async throws {
        _ = NSApplication.shared
        let checkout = Checkout()
        checkout.origin = nil
        let sheet = PullRequestWorkspace(action: .open, client: checkout.client())
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 650, height: 480),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer {
            parent.endSheet(sheet.panel)
            parent.close()
        }
        sheet.begin(on: parent) { _, _, _ in XCTFail("No PR should be opened") }
        let content = try XCTUnwrap(sheet.panel.contentView)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(content)
        let fields = views.compactMap { $0 as? NSTextField }
        for _ in 0..<150 where !fields.contains(where: { $0.stringValue == GitHubReviewError.noOrigin.message }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(fields.contains { $0.stringValue == GitHubReviewError.noOrigin.message })
        let buttons = views.compactMap { $0 as? NSButton }.filter { !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertFalse(buttons.contains { $0.title == pullRequestString("retry") })
        XCTAssertTrue(buttons.contains { $0.title == gitHubReviewString("Done") })
        XCTAssertTrue(checkout.requests.isEmpty)
    }

    @MainActor
    func testUnavailableGitHubToolHandsOffOnceAfterClosingTheUneditedPicker() async throws {
        _ = NSApplication.shared
        guard CGSessionCopyCurrentDictionary() != nil else { throw XCTSkip("Sheet completion needs a desktop") }
        let checkout = Checkout()
        checkout.discoveryError = .missingCLI
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 650, height: 480),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { parent.close() }
        parent.makeKeyAndOrderFront(nil)
        var issues = [GitHubReviewError]()
        let sheet = PullRequestWorkspace(action: .open, client: checkout.client()) { issue in
            XCTAssertNil(parent.attachedSheet)
            issues.append(issue)
        }
        sheet.begin(on: parent) { _, _, _ in XCTFail("No PR should be opened") }
        for _ in 0..<150 where issues.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(issues, [.missingCLI])
        XCTAssertEqual(checkout.requests, ["repos/editor/docs/pulls?state=open&per_page=100&page=1"])
    }

    @MainActor
    func testCheckoutOffersTheOnlyMatchingPullWithoutNestedMenus() async throws {
        _ = NSApplication.shared
        let checkout = Checkout()
        let sheet = PullRequestWorkspace(action: .open, client: checkout.client())
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 650, height: 480),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        let hasDesktop = CGSessionCopyCurrentDictionary() != nil
        if hasDesktop { parent.makeKeyAndOrderFront(nil) }
        defer { parent.close() }
        var compared: Int?
        sheet.begin(on: parent) { branch, pull, _ in
            XCTAssertEqual(branch.ref, "refs/remotes/origin/main")
            compared = pull.number
        }
        let panel = sheet.panel
        if hasDesktop { XCTAssertTrue(parent.attachedSheet === panel) }
        defer { if parent.attachedSheet === panel { parent.endSheet(panel) } }
        let content = try XCTUnwrap(panel.contentView)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let primary = try XCTUnwrap(
            descendants(content).compactMap { $0 as? NSButton }.first {
                $0.title == gitHubReviewString("Compare") || $0.title == pullRequestString("retry")
            })
        for _ in 0..<150 where !primary.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(primary.title, gitHubReviewString("Compare"))
        let field = try XCTUnwrap(
            descendants(content).compactMap { $0 as? NSTextField }.first {
                $0.accessibilityLabel() == pullRequestString("input")
            })
        XCTAssertTrue(field.stringValue.isEmpty)
        let picker = try XCTUnwrap(descendants(content).compactMap { $0 as? NSTableView }.first)
        XCTAssertFalse(picker.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(picker.accessibilityLabel(), pullRequestString("matches"))
        XCTAssertEqual(picker.numberOfRows, 1)
        XCTAssertEqual(picker.selectedRow, 0)
        XCTAssertFalse(descendants(content).contains { $0 is NSPopUpButton })
        try await captureExploreWindow(panel, named: "pr-picker")
        XCTAssertEqual(checkout.requests, ["repos/editor/docs/pulls?state=open&per_page=100&page=1"])
        XCTAssertTrue(primary.isEnabled)
        XCTAssertEqual(primary.keyEquivalent, "\r")
        // AppKit runs the sheet completion only for a visible parent.
        guard hasDesktop else { return }
        primary.performClick(nil)
        for _ in 0..<150 where compared == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(compared, 42)
    }

    @MainActor
    func testPullListSearchNavigationAndRefreshKeepOneVerifiedTarget() async throws {
        _ = NSApplication.shared
        let checkout = Checkout()
        checkout.title = "Clarify the handover deadline for regional teams during a weekend shift change"
        checkout.pullAuthor = "marina"
        checkout.includeAlternative = true
        let sheet = PullRequestWorkspace(action: .open, client: checkout.client())
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 650, height: 480),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        if CGSessionCopyCurrentDictionary() != nil { parent.makeKeyAndOrderFront(nil) }
        let panel = sheet.panel
        defer {
            if parent.attachedSheet === panel { parent.endSheet(panel) }
            parent.close()
        }
        sheet.begin(on: parent) { _, _, _ in XCTFail("Selection alone must not open a comparison") }
        let content = try XCTUnwrap(panel.contentView)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let controls = descendants(content)
        let field = try XCTUnwrap(
            controls.compactMap { $0 as? NSSearchField }.first {
                $0.accessibilityLabel() == pullRequestString("input")
            })
        let table = try XCTUnwrap(controls.compactMap { $0 as? NSTableView }.first)
        let buttons = controls.compactMap { $0 as? NSButton }
        let compare = try XCTUnwrap(buttons.first { $0.title == gitHubReviewString("Compare") })
        let refresh = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == pullRequestString("refresh") })
        func awaitList() async throws {
            for _ in 0..<150 where !refresh.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(refresh.isEnabled)
            content.layoutSubtreeIfNeeded()
        }
        func search(_ text: String) {
            field.stringValue = text
            sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        try await awaitList()
        XCTAssertEqual(table.numberOfRows, 2)
        XCTAssertEqual(table.selectedRow, -1, "Two pull requests share HEAD")
        XCTAssertFalse(compare.isEnabled)
        let editor = NSTextView()
        XCTAssertTrue(sheet.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertTrue(compare.isEnabled)
        XCTAssertEqual(table.selectedRow, 0)
        XCTAssertNotNil(table.doubleAction)
        XCTAssertFalse(table.visibleRect.isEmpty)
        XCTAssertTrue(table.visibleRect.contains(table.rect(ofRow: 1)))
        try await captureExploreWindow(panel, named: "pr-list")
        XCTAssertTrue(sheet.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertEqual(table.selectedRow, 1)
        search("CHECKLIST @Marina")
        XCTAssertEqual(table.numberOfRows, 1)
        XCTAssertEqual(table.selectedRow, 0)
        XCTAssertTrue(compare.isEnabled)
        search("alternate")
        XCTAssertEqual(table.numberOfRows, 1)
        XCTAssertTrue(compare.isEnabled)
        search("no such title")
        XCTAssertEqual(table.numberOfRows, 0)
        XCTAssertFalse(compare.isEnabled)
        search("https://github.com/elsewhere/docs/pull/42")
        XCTAssertFalse(compare.isEnabled, "An invalid target must not fall through to a listed PR")
        search("https://github.com/editor/docs/pull/42")
        XCTAssertTrue(compare.isEnabled)
        search("#58")
        XCTAssertTrue(compare.isEnabled, "An unlisted number can still be checked explicitly")
        XCTAssertEqual(table.selectedRow, -1)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        XCTAssertTrue(field.stringValue.isEmpty, "Choosing a row replaces the previous direct entry")
        XCTAssertTrue(compare.isEnabled)
        XCTAssertEqual(checkout.requests.count, 1)
        search("handover")
        checkout.discoveryError = .cannotRead
        XCTAssertTrue(refresh.sendAction(refresh.action, to: refresh.target))
        try await awaitList()
        XCTAssertTrue(
            descendants(content).compactMap { $0 as? NSTextField }.contains {
                $0.stringValue == GitHubReviewError.cannotRead.message
            })
        XCTAssertEqual(field.stringValue, "handover")
        checkout.discoveryError = nil
        XCTAssertTrue(refresh.sendAction(refresh.action, to: refresh.target))
        try await awaitList()
        XCTAssertEqual(field.stringValue, "handover")
        XCTAssertEqual(table.numberOfRows, 1)
        XCTAssertTrue(compare.isEnabled)
        checkout.title = "Review the updated regional support guide"
        XCTAssertTrue(refresh.sendAction(refresh.action, to: refresh.target))
        try await awaitList()
        XCTAssertEqual(table.numberOfRows, 0)
        XCTAssertFalse(compare.isEnabled, "The selected PR no longer matches the filter")
        search("regional")
        XCTAssertTrue(compare.isEnabled)
        checkout.state = "closed"
        XCTAssertTrue(refresh.sendAction(refresh.action, to: refresh.target))
        try await awaitList()
        XCTAssertEqual(table.numberOfRows, 0)
        XCTAssertFalse(compare.isEnabled, "Do not retain a PR that disappeared from the refreshed list")
        search("#42")
        XCTAssertTrue(compare.isEnabled)
    }

    @MainActor
    func testRefreshLosingTheOriginClearsListedAndBrowserDestinations() async throws {
        _ = NSApplication.shared
        let checkout = Checkout()
        let sheet = PullRequestWorkspace(action: .open, client: checkout.client())
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 650, height: 480),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer {
            parent.endSheet(sheet.panel)
            parent.close()
        }
        sheet.begin(on: parent) { _, _, _ in XCTFail("No PR should be opened") }
        let content = try XCTUnwrap(sheet.panel.contentView)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(content)
        let buttons = views.compactMap { $0 as? NSButton }
        let refresh = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == pullRequestString("refresh") })
        let browser = try XCTUnwrap(buttons.first { $0.title == gitHubReviewString("Open on GitHub") })
        let compare = try XCTUnwrap(buttons.first { $0.title == gitHubReviewString("Compare") })
        let table = try XCTUnwrap(views.compactMap { $0 as? NSTableView }.first)
        for _ in 0..<150 where !refresh.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(table.selectedRow, 0)
        XCTAssertFalse(browser.isHidden)
        XCTAssertTrue(compare.isEnabled)
        checkout.origin = nil
        XCTAssertTrue(refresh.sendAction(refresh.action, to: refresh.target))
        for _ in 0..<150 where !refresh.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(table.numberOfRows, 0)
        XCTAssertTrue(browser.isHidden)
        XCTAssertTrue(compare.isHidden)
        XCTAssertFalse(compare.isEnabled)
        XCTAssertEqual(checkout.requests, ["repos/editor/docs/pulls?state=open&per_page=100&page=1"])
    }

    @MainActor
    func testCheckoutActionTracksBranchAndMissingRevisionsAcrossBothTabs() async throws {
        _ = NSApplication.shared
        let checkout = Checkout()
        let client = checkout.client()
        let preferred = try await client.openPulls(in: "editor/docs").first
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 650, height: 480),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { parent.close() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func wait(_ ready: () -> Bool) async throws {
            for _ in 0..<150 where !ready() { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(ready())
        }
        for (branch, base, needsCheckout, cached) in [
            ("topic", baseID, false, false), ("other", baseID, true, false), ("topic", "missing", true, false),
            ("topic", baseID, false, true), ("other", baseID, true, true),
        ] {
            checkout.branch = "refs/heads/" + branch
            checkout.localBase = base
            checkout.includeAlternative = !cached && !needsCheckout
            let comments = cached ? try await client.allFeedback(target()) : nil
            checkout.requests = []
            let sheet = PullRequestWorkspace(
                action: cached ? .comments : .open, client: client, preferredPull: preferred, initialComments: comments)
            sheet.begin(on: parent, writers: WritingSessions()) { _, _, _ in XCTFail("Unexpected comparison") }
            let panel = sheet.panel
            defer { if parent.attachedSheet === panel { parent.endSheet(panel) } }
            let controls = descendants(try XCTUnwrap(panel.contentView))
            let buttons = controls.compactMap { $0 as? NSButton }
            let action = try XCTUnwrap(buttons.first { $0.title == pullRequestString("checkoutAction") })
            let title = cached ? pullRequestString("commentsButton") : gitHubReviewString("Compare")
            let primary = try XCTUnwrap(buttons.first { $0.title == title })
            let indicators = controls.compactMap { $0 as? NSProgressIndicator }
            XCTAssertEqual(indicators.count, 1)
            let progress = try XCTUnwrap(indicators.first)
            let mode = try XCTUnwrap(controls.compactMap { $0 as? NSSegmentedControl }.first)
            let picker = try XCTUnwrap(controls.compactMap { $0 as? NSTableView }.first)
            let field = try XCTUnwrap(
                controls.compactMap { $0 as? NSTextField }.first {
                    $0.accessibilityLabel() == pullRequestString("input")
                })
            try await wait { primary.isEnabled && progress.isHidden && action.isHidden != needsCheckout }
            XCTAssertEqual(!picker.isHiddenOrHasHiddenAncestor, !cached)
            XCTAssertEqual(checkout.requests, cached ? [] : ["repos/editor/docs/pulls?state=open&per_page=100&page=1"])
            for index in cached ? [0] : [1, 0] {
                mode.selectedSegment = index
                XCTAssertTrue(mode.sendAction(mode.action, to: mode.target))
                try await wait { primary.isEnabled }
                XCTAssertEqual(!action.isHidden, needsCheckout)
                XCTAssertEqual(!picker.isHiddenOrHasHiddenAncestor, !cached && index == 0)
                XCTAssertEqual(picker.selectedRow, cached ? -1 : 0)
            }
            if cached { XCTAssertTrue(checkout.requests.isEmpty) }
            if base == "missing" {
                XCTAssertTrue(primary.sendAction(primary.action, to: primary.target))
                try await wait { primary.isEnabled && primary.title == handoffString("download") }
            }
            if checkout.includeAlternative {
                picker.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
                try await wait { !action.isHidden }
                XCTAssertEqual(picker.selectedRow, 1)
            }
            field.stringValue = "#58"
            sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            XCTAssertEqual(primary.title, gitHubReviewString("Compare"))
            XCTAssertTrue(primary.isEnabled)
            XCTAssertFalse(action.isHidden)
        }
    }

    @MainActor
    func testLoadedCommentsUseNativeSearchAndKeepFilterOnRefresh() async throws {
        _ = NSApplication.shared
        let checkout = Checkout()
        checkout.comments = [comment]
        let client = checkout.client()
        let pull = try await client.openPulls(in: "editor/docs").first
        let sheet = PullRequestWorkspace(action: .comments, client: client, preferredPull: pull)
        var counts: [Int] = []
        sheet.commentsUpdated = { _, list in if let list { counts.append(list.items.count) } }
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 650, height: 480),
            styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { parent.close() }
        sheet.begin(
            on: parent, canReveal: true, editComment: { _ in XCTFail("Stale comment opened an editor") },
            completion: { _, _, _ in XCTFail("Search must not open a comparison") })
        let panel = sheet.panel
        defer { if parent.attachedSheet === panel { parent.endSheet(panel) } }
        let content = try XCTUnwrap(panel.contentView)
        content.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let primary = try XCTUnwrap(
            descendants(content).compactMap { $0 as? NSButton }.first {
                $0.title == pullRequestString("commentsButton")
            })
        let find = NSMenuItem(title: "", action: #selector(ReaderWindow.findInDocument(_:)), keyEquivalent: "f")
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        XCTAssertFalse(sheet.validateMenuItem(find))
        for _ in 0..<150 where !sheet.validateMenuItem(find) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(sheet.validateMenuItem(find))
        XCTAssertEqual(counts, [1])
        let threadView = try XCTUnwrap(
            descendants(content).compactMap { $0 as? NSHostingView<PullRequestCommentList?> }.first)
        let before = try XCTUnwrap(threadView.rootView)
        XCTAssertNil(before.edit, "Unknown ownership must not offer a local write.")
        XCTAssertEqual(before.comments.conversation?.matching("general").map(\.number), [21])
        XCTAssertEqual(before.comments.conversation?.matching("revise").map(\.number), [22])
        before.changeResolution(try XCTUnwrap(before.comments.items.first))
        for _ in 0..<150 where !primary.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(threadView.rootView?.comments.openCount, 0)
        XCTAssertEqual(checkout.mutations.count, 1)
        func load() async throws {
            XCTAssertTrue(primary.sendAction(primary.action, to: primary.target))
            for _ in 0..<150 where !primary.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(sheet.validateMenuItem(find))
        }
        content.layoutSubtreeIfNeeded()
        let filter = try XCTUnwrap(
            descendants(content).compactMap { $0 as? NSSearchField }.first {
                $0.accessibilityLabel() == pullRequestString("filter")
            })
        let host = try XCTUnwrap(
            descendants(content).compactMap { $0 as? NSHostingView<PullRequestCommentList?> }.first)
        XCTAssertTrue(primary.keyEquivalent.isEmpty)
        let beforeRefresh = primary.convert(primary.bounds, to: content)
        sheet.findInDocument(find)
        XCTAssertNotNil(filter.currentEditor())
        let fieldFrame = filter.convert(filter.bounds, to: content)
        let comments = host.convert(host.bounds, to: content)
        XCTAssertFalse(host.visibleRect.isEmpty)
        XCTAssertTrue(content.bounds.contains(fieldFrame))
        XCTAssertFalse(comments.intersects(fieldFrame))
        XCTAssertFalse(comments.intersects(beforeRefresh))
        XCTAssertEqual(filter.accessibilityLabel(), pullRequestString("filter"))
        try await captureExploreWindow(panel, named: "pr-comments")
        filter.stringValue = "RAVI"
        XCTAssertTrue(filter.sendAction(filter.action, to: filter.target))
        XCTAssertEqual(host.rootView?.filter, "RAVI")
        let guide = "docs/operations/Financial approvals/Exceptions for international delivery/Guide.md"
        checkout.comments[0]["path"] = guide
        checkout.comments.append(
            checkout.comments[0].merging([
                "id": 20, "in_reply_to_id": 19, "user": ["login": "marina"], "body": "Which team signs off?",
            ]) { _, new in new })
        checkout.pullAuthor = checkout.login
        try await load()
        XCTAssertEqual(counts, [1, 1, 2])
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(primary.convert(primary.bounds, to: content), beforeRefresh)
        XCTAssertEqual(host.rootView?.filter, "RAVI")
        XCTAssertEqual(filter.stringValue, "RAVI")
        let refreshed = try XCTUnwrap(host.rootView)
        let replies = refreshed.comments.matching(refreshed.filter, openOnly: false)
        XCTAssertEqual(replies.map(\.id), [19, 20])
        XCTAssertEqual(replies.map(\.path), [guide, guide])
        try await captureExploreWindow(panel, named: "pr-comments-long-thread")
        // An open popover can retain the old closure after refresh. Even
        // a valid body cannot act on a superseded copy of a discussion.
        let requests = checkout.requests
        before.reply(try XCTUnwrap(before.comments.items.first), "An earlier reply")
        before.changeResolution(try XCTUnwrap(before.comments.items.first))
        XCTAssertTrue(primary.isEnabled)
        XCTAssertEqual(checkout.requests, requests)
        XCTAssertTrue(checkout.sentReplies.isEmpty)
        XCTAssertEqual(checkout.mutations.count, 1)
        let mode = try XCTUnwrap(descendants(content).compactMap { $0 as? NSSegmentedControl }.first)
        for index in [0, 1] {
            mode.selectedSegment = index
            XCTAssertTrue(mode.sendAction(mode.action, to: mode.target))
            for _ in 0..<150 where !primary.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertEqual(filter.stringValue, "RAVI")
        XCTAssertEqual(host.rootView?.filter, "RAVI")
        checkout.login = "another-editor"
        checkout.pullAuthor = checkout.login
        try await load()
        XCTAssertEqual(filter.stringValue, "")
        XCTAssertEqual(host.rootView?.filter, "")
        filter.stringValue = "RAVI"
        XCTAssertTrue(filter.sendAction(filter.action, to: filter.target))
        let rows = try XCTUnwrap(host.rootView)
        checkout.forcePush = true
        let edit = try XCTUnwrap(rows.edit)
        edit(try XCTUnwrap(rows.comments.items.first))
        for _ in 0..<150 where !primary.isEnabled { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(primary.isEnabled)
        XCTAssertEqual(host.rootView?.filter, "RAVI")
        let message = GitHubReviewError.stale.message(for: 42)
        XCTAssertTrue(descendants(content).compactMap { $0 as? NSTextField }.contains { $0.stringValue == message })
        XCTAssertEqual(host.rootView?.canRespond, false)
        try await captureExploreWindow(panel, named: "pr-comments-stale")
        let staleRequests = checkout.requests
        let item = try XCTUnwrap(rows.comments.items.first)
        edit(item)
        rows.reply(item, "Reply to stale instructions")
        rows.changeResolution(item)
        XCTAssertTrue(primary.isEnabled, "Only refresh may reactivate an outdated discussion.")
        XCTAssertEqual(checkout.requests, staleRequests)
        checkout.forcePush = false
        checkout.remoteCommit = headID
        try await load()
        XCTAssertEqual(host.rootView?.canRespond, true)
        XCTAssertEqual(host.rootView?.filter, "RAVI")
    }

    func testRepositoryIdentitySurvivesRedirectsAndOriginChanges() async throws {
        let checkout = Checkout()
        let client = checkout.client()
        checkout.repository = "other/docs"
        do {
            _ = try await client.comparePullRequest(target())
            XCTFail("GitHub redirected this pull to another repository")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        do {
            _ = try await client.inlineComments(target())
            XCTFail("A different repository must not supply comments")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        XCTAssertFalse(checkout.requests.contains(where: { $0.contains("/comments") }))
        checkout.repository = "Editor/Docs"
        let (_, pull) = try await client.comparePullRequest(target())
        checkout.requests = []
        let session = try await client.discover(preferred: pull)
        XCTAssertEqual(session.pulls, [pull])
        XCTAssertEqual(checkout.requests, ["user", "repos/editor/docs/pulls/42"])
        checkout.remoteCommit = otherID
        do {
            _ = try await client.discover(preferred: pull)
            XCTFail("An updated pull must not be used for a previously selected review")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
    }

    func testPaginationStopsInsteadOfUsingAnIncompleteList() async throws {
        let page = try JSONEncoder().encode(Array(0..<100))
        let client = GitHubReviewClient(root: URL(fileURLWithPath: "/")) { _ in page }
        do {
            let _: [Int] = try await client.pages("test")
            XCTFail("An unfinished page sequence must never be treated as complete")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .tooLarge) }
    }

    func testMatchingCommitAndFetchedBaseReturnTheVerifiedPullAndBranch() async throws {
        let checkout = Checkout()
        let (branch, pull) = try await checkout.client().comparePullRequest(target())
        XCTAssertEqual(branch.ref, "refs/remotes/origin/main")
        XCTAssertEqual(pull.number, 42)
        XCTAssertEqual(pull.head.sha, headID)
        XCTAssertEqual(pull.base.sha, baseID)
        XCTAssertEqual(branch.pinnedCommit, baseID)
        XCTAssertEqual(checkout.requests, ["repos/editor/docs/pulls/42", "repos/editor/docs/pulls/42"])
    }

    func testCompareAndRevealUsePRCommitsWhenOnTargetOrAnotherBranchOrWithoutHEAD() async throws {
        let checkout = Checkout()
        let client = checkout.client()
        checkout.comments = [comment]
        for localHead in [baseID, otherID, ""] {
            checkout.hasCommit = !localHead.isEmpty
            checkout.localHead = localHead
            let (branch, pull) = try await client.comparePullRequest(target("pull/42"))
            XCTAssertEqual(branch.pinnedCommit, baseID)
            XCTAssertEqual(pull.head.sha, headID)
            let comments = try await client.inlineComments(target())
            XCTAssertFalse(comments.isCheckedOut)
            XCTAssertEqual(comments.help(canEdit: true), pullRequestString("checkoutHelp"))
            XCTAssertEqual(comments.items.first?.anchor(in: comments)?.line, 7)
            let session = try await client.discover(preferred: pull)
            XCTAssertTrue(session.isPinned)
        }
    }

    func testMissingMalformedClosedAndStalePullRequestsNeverStartComparison() async throws {
        let checkout = Checkout()
        let client = checkout.client()
        checkout.state = "closed"
        do {
            _ = try await client.comparePullRequest(target())
            XCTFail("Expected a closed pull request")
        } catch { XCTAssertEqual(error as? PullRequestWorkspaceError, .closed) }
        checkout.state = "open"
        checkout.remoteCommit = otherID
        do {
            _ = try await client.comparePullRequest(target())
            XCTFail("Expected the missing PR head to prompt a fetch")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .missingRevisions) }
        XCTAssertTrue(GitHubReviewError.missingRevisions.message(for: 42).contains("git fetch origin pull/42/head"))
        checkout.remoteCommit = "HEAD"
        do {
            _ = try await client.comparePullRequest(target())
            XCTFail("A branch name must not be accepted as a revision")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        checkout.remoteCommit = headID
        checkout.forcePush = true
        do {
            _ = try await client.comparePullRequest(target())
            XCTFail("Expected a stale pull request")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        checkout.remoteCommit = headID
        checkout.forcePush = false
        checkout.localBase = "outdated"
        do {
            _ = try await client.comparePullRequest(target())
            XCTFail("Expected a fetch prompt")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .missingRevisions) }
    }

    func testSidebarOpensExactlyTheListedRevisionsAndRejectsChangedOriginOrMissingCommit() async throws {
        let checkout = Checkout()
        let client = checkout.client()
        let listed = try await client.openPulls(in: "editor/docs")
        let pull = try XCTUnwrap(listed.first)
        let (branch, selected) = try await client.comparePullRequest(target(), listed: pull)
        XCTAssertEqual(selected.head.sha, headID)
        XCTAssertEqual(branch.pinnedCommit, baseID)
        checkout.localBase = "missing"
        do {
            _ = try await client.comparePullRequest(target(), listed: pull)
            XCTFail("Missing commits must be fetched first")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .missingRevisions) }
        checkout.origin = "git@github.com:another/project.git"
        do {
            _ = try await client.comparePullRequest(target(), listed: pull)
            XCTFail("Cannot open a listed pull in another repository")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        XCTAssertEqual(checkout.requests, ["repos/editor/docs/pulls?state=open&per_page=100&page=1"])
    }

    func testOriginChangeStopsLookupBeforeContactingGitHub() async throws {
        let checkout = Checkout()
        let other = try PullRequestTarget(input: "42", repository: "other/docs")
        do {
            _ = try await checkout.client().comparePullRequest(other)
            XCTFail("Expected a repository mismatch")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        XCTAssertTrue(checkout.requests.isEmpty)
    }

    func testCreationOnlyBuildsACompareURLForTheCheckedOutBranch() async throws {
        let checkout = Checkout()
        checkout.branch = "refs/heads/docs/issue#42&draft=1"
        let client = checkout.client()
        let creation = try await client.preparePullRequest()
        XCTAssertEqual(creation.branch, "docs/issue#42&draft=1")
        XCTAssertEqual(
            creation.url.absoluteString,
            "https://github.com/editor/docs/compare/main...docs/issue%2342%26draft%3D1?quick_pull=1")
        checkout.remoteHead = nil
        checkout.branch = "refs/heads/topic"
        let noBase = try await client.preparePullRequest()
        XCTAssertEqual(noBase.url.absoluteString, "https://github.com/editor/docs/compare/topic?quick_pull=1")
        checkout.branch = nil
        do {
            _ = try await client.preparePullRequest()
            XCTFail("Expected a detached checkout")
        } catch { XCTAssertEqual(error as? PullRequestWorkspaceError, .detached) }
        XCTAssertTrue(checkout.requests.isEmpty)
    }

    private var comment: [String: Any] {
        [
            "id": 19, "body": "Clarify this paragraph", "user": ["login": "ravi"],
            "path": "docs/Guide.md", "commit_id": headID, "line": 7, "side": "RIGHT",
            "html_url": "https://untrusted.invalid/",
        ]
    }

    func testResolveAndReopenVerifyThreadPermissionsAndRoot() async throws {
        let checkout = Checkout()
        checkout.comments = [comment, comment.merging(["id": 20, "in_reply_to_id": 19]) { _, new in new }]
        let client = checkout.client()
        let list = try await client.feedback(target())
        XCTAssertEqual(list.openCount, 1)
        XCTAssertEqual(list.matching("", openOnly: true).count, 2)
        let root = try XCTUnwrap(list.items.first)
        let reply = try XCTUnwrap(list.items.last)
        XCTAssertEqual(list.thread(for: reply), list.thread(for: root))
        do {
            try await client.changeResolution(of: reply, in: list)
            XCTFail("Reply is not the root")
        } catch GitHubReviewError.stale {}
        checkout.mayChange = false
        do {
            try await client.changeResolution(of: root, in: list)
            XCTFail("Permission changed")
        } catch GitHubReviewError.stale {}
        checkout.mayChange = true
        checkout.login = "other"
        do {
            try await client.changeResolution(of: root, in: list)
            XCTFail("Account changed")
        } catch GitHubReviewError
            .stale
        {}
        checkout.login = "alice"
        checkout.comments[0]["line"] = 9
        do {
            try await client.changeResolution(of: root, in: list)
            XCTFail("The question moved to another line")
        } catch GitHubReviewError.stale {}
        checkout.comments[0]["line"] = 7
        checkout.comments.append(comment.merging(["id": 21, "in_reply_to_id": 19]) { _, new in new })
        do {
            try await client.changeResolution(of: root, in: list)
            XCTFail("Unseen reply")
        } catch GitHubReviewError
            .stale
        {}
        checkout.comments.removeLast()
        XCTAssertTrue(checkout.mutations.isEmpty)
        try await client.changeResolution(of: root, in: list)
        XCTAssertTrue(try XCTUnwrap(checkout.mutations.first).contains("result: resolveReviewThread("))
        do {
            try await client.changeResolution(of: root, in: list)
            XCTFail("Already resolved")
        } catch GitHubReviewError.stale {}
        let resolved = try await client.feedback(target())
        XCTAssertEqual(resolved.openCount, 0)
        XCTAssertNil(resolved.refreshWarning)
        XCTAssertEqual(resolved.matching("", openOnly: true).count, 0)
        try await client.changeResolution(of: root, in: resolved)
        XCTAssertTrue(try XCTUnwrap(checkout.mutations.last).contains("result: unresolveReviewThread("))
        XCTAssertEqual(checkout.mutations.count, 2)
    }

    func testThreadStateFallbackAndUncertainMutation() async throws {
        let checkout = Checkout()
        checkout.comments = [comment]
        let client = checkout.client()
        checkout.graphAvailable = false
        let fallback = try await client.feedback(target())
        XCTAssertEqual(fallback.items.count, 1)
        XCTAssertNil(fallback.openCount)
        XCTAssertEqual(fallback.refreshWarning, pullRequestString("unknownThreads"))
        XCTAssertEqual(fallback.matching("", openOnly: true).count, 1)
        checkout.graphAvailable = true
        checkout.threadHead = otherID
        do {
            _ = try await client.feedback(target())
            XCTFail("A different revision must not be presented as a partial read")
        } catch GitHubReviewError.stale {}
        checkout.threadHead = nil
        checkout.ambiguous = true
        let list = try await client.feedback(target())
        do {
            try await client.changeResolution(of: XCTUnwrap(list.items.first), in: list)
            XCTFail("Uncertain")
        } catch GitHubReviewError.uncertain {}
        XCTAssertEqual(checkout.mutations.count, 1)
    }

    func testReplyUsesRootThreadAndRejectsChangedFeedback() async throws {
        let checkout = Checkout()
        checkout.comments = [
            comment, comment.merging(["id": 20, "body": "Follow-up", "in_reply_to_id": 19]) { _, new in new },
        ]
        let client = checkout.client()
        let list = try await client.inlineComments(target())
        let child = try XCTUnwrap(list.items.first(where: { $0.id == 20 }))
        try await client.postReply("Thanks, fixed.", to: child, in: list)
        XCTAssertEqual(checkout.sentReplies.count, 1)
        XCTAssertEqual(checkout.sentReplies.first?.0, "repos/editor/docs/pulls/42/comments/19/replies")
        XCTAssertEqual(checkout.sentReplies.first?.1, "Thanks, fixed.")
        checkout.comments.append(comment.merging(["id": 21, "in_reply_to_id": 19]) { _, new in new })
        do {
            try await client.postReply("Again", to: child, in: list)
            XCTFail("Read the new answer before posting")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        checkout.comments.removeLast()
        checkout.comments.removeLast()
        do {
            try await client.postReply("Again", to: child, in: list)
            XCTFail("Removed feedback must not receive a reply")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        XCTAssertEqual(checkout.sentReplies.count, 1)
    }

    func testCommentsAcceptOriginAndAPIOwnerCaseDifferences() async throws {
        let checkout = Checkout()
        checkout.origin = "https://github.com/Editor/Docs.git"
        checkout.comments = [comment]
        let mixedCase = try PullRequestTarget(input: "#42", repository: "Editor/Docs")
        let list = try await checkout.client().inlineComments(mixedCase)
        XCTAssertEqual(list.items.count, 1)
        XCTAssertTrue(list.pull.belongs(to: "Editor/Docs"))
    }

    func testReplyRejectsAccountChangeAndDoesNotRetryAmbiguousPost() async throws {
        let checkout = Checkout()
        checkout.comments = [comment]
        let client = checkout.client()
        let list = try await client.inlineComments(target())
        let item = try XCTUnwrap(list.items.first)
        checkout.login = "other"
        do {
            try await client.postReply("Thanks", to: item, in: list)
            XCTFail("Account changed")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .stale) }
        XCTAssertTrue(checkout.sentReplies.isEmpty)
        checkout.login = "alice"
        checkout.postError = .cannotRead
        do {
            try await client.postReply("Thanks", to: item, in: list)
            XCTFail("Ambiguous send")
        } catch { XCTAssertEqual(error as? GitHubReviewError, .uncertain) }
        XCTAssertEqual(checkout.sentReplies.count, 1)
    }

    func testReadOnlyCommentsPaginateFilterAndBuildCanonicalDeepLinks() async throws {
        let checkout = Checkout()
        checkout.comments = Array(repeating: comment, count: 100)
        checkout.comments.append([
            "id": 20, "body": "Removed?", "path": "old.md", "commit_id": headID,
            "line": 8, "side": "LEFT",
        ])
        let comments = try await checkout.client().inlineComments(target())
        XCTAssertTrue(comments.isCheckedOut)
        XCTAssertEqual(comments.help(canEdit: true), pullRequestString("editHelp"))
        XCTAssertEqual(comments.help(canEdit: false), pullRequestString("replyHelp"))
        XCTAssertEqual(comments.items.count, 2)
        XCTAssertEqual(checkout.requests.count, 4)
        XCTAssertEqual(comments.matching("RAVI").map(\.id), [19])
        XCTAssertEqual(comments.matching("paragraph").map(\.id), [19])
        XCTAssertEqual(comments.matching("old.md").map(\.id), [20])
        XCTAssertTrue(comments.matching("unmatched").isEmpty)
        let first = try XCTUnwrap(comments.items.first)
        XCTAssertEqual(
            first.destination(for: comments.target)?.absoluteString,
            "https://github.com/editor/docs/pull/42#discussion_r19")
        let current = try XCTUnwrap(first.anchor(in: comments))
        XCTAssertEqual(current.path, "docs/Guide.md")
        XCTAssertEqual(current.line, 7)
        XCTAssertFalse(current.previous)
        XCTAssertEqual(current.caption, gitHubReviewString("Current") + " · 7")
        var range = current
        range.startLine = 3
        XCTAssertEqual(range.caption, gitHubReviewString("Current") + " · \u{2066}3–7\u{2069}")
        let previous = try XCTUnwrap(comments.items.last?.anchor(in: comments))
        XCTAssertTrue(previous.previous)
        XCTAssertEqual(previous.line, 8)
        XCTAssertEqual(previous.caption, gitHubReviewString("Previous") + " · 8")
    }

    func testBrowserOnlyCommentsShowTheCurrentDiffPositionUntilOutdated() async throws {
        let checkout = Checkout()
        let current = comment.merging(["path": "config.yml", "line": 28, "original_line": 20]) { _, value in value }
        checkout.comments = [
            current,
            current.merging(["id": 20, "side": "LEFT", "start_side": "LEFT", "start_line": 25]) { _, value in value },
            current.merging(["id": 21, "commit_id": otherID]) { _, value in value },
        ]
        let comments = try await checkout.client().inlineComments(target())
        XCTAssertTrue(comments.canCompare)
        XCTAssertEqual(
            comments.items.compactMap { $0.caption(on: comments.pull) },
            [
                gitHubReviewString("Current") + " · 28",
                gitHubReviewString("Previous") + " · \u{2066}25–28\u{2069}",
                pullRequestString("original") + " · 20",
            ])
        for item in comments.items {
            XCTAssertNil(item.anchor(in: comments))
            XCTAssertFalse(comments.hasEditablePassage(item))
            XCTAssertNotNil(item.destination(for: comments.target))
        }
    }

    func testAmbiguousAndUnsafeReferencesAreBrowserOnly() async throws {
        let checkout = Checkout()
        let changes: [[String: Any]] = [
            ["path": "../bad.md"], ["path": "/etc/readme.md"], ["path": "docs//bad.md"],
            ["path": ".git/config.md"], ["path": "script.swift"], ["commit_id": "stale"],
            ["side": "UNKNOWN"], ["start_line": 6], ["line": 0], ["line": NSNull(), "original_line": 7],
            ["subject_type": "file"],
        ]
        checkout.comments = changes.enumerated().map { index, change in
            var item = comment.merging(change) { _, value in value }
            item["id"] = index + 1
            return item
        }
        let comments = try await checkout.client().inlineComments(target())
        XCTAssertEqual(comments.items.count, changes.count)
        XCTAssertEqual(comments.help(canEdit: true), pullRequestString("replyHelp"))
        for item in comments.items {
            XCTAssertNil(item.anchor(in: comments))
            XCTAssertNotNil(item.destination(for: comments.target))
        }
        checkout.comments = [comment.merging(["side": "LEFT"]) { _, value in value }]
        let previous = try await checkout.client().inlineComments(target())
        XCTAssertEqual(previous.help(canEdit: true), pullRequestString("replyHelp"))
        checkout.comments = [comment]
        checkout.remoteCommit = otherID
        let other = try await checkout.client().inlineComments(target())
        XCTAssertFalse(other.canCompare)
        XCTAssertEqual(other.items.count, 1)
        XCTAssertNil(other.items.first?.anchor(in: other))
    }
}
