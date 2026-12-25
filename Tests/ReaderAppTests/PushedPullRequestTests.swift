#if !APP_STORE
    import AppKit
    import XCTest
    @testable import ReaderApp

    final class PushedPullRequestTests: XCTestCase {
        private final class Fixture {
            let head = String(repeating: "a", count: 40)
            let base = String(repeating: "b", count: 40)
            lazy var remoteHead = head
            lazy var remoteBase = base
            var login = "editor"
            var posts = 0
            var postError: GitHubReviewError?
            var readError: GitHubReviewError?
            var sent: Data?
            func client() -> GitHubReviewClient {
                GitHubReviewClient(root: URL(fileURLWithPath: "/")) { [self] command in
                    switch command {
                    case .git(let args):
                        if args.first == "config" { return Data("git@github.com:editor/docs.git".utf8) }
                        if args.first == "symbolic-ref" {
                            return Data((args.last == "HEAD" ? "refs/heads/topic" : "refs/remotes/origin/main").utf8)
                        }
                        if args.first == "check-ref-format" { return Data() }
                        return Data((args.last?.contains("origin/main") == true ? base : head).utf8)
                    case .api(let path, let input):
                        if input != nil {
                            posts += 1
                            sent = input
                            if let postError { throw postError }
                            return Data(
                                "{\"number\":5,\"state\":\"open\",\"title\":\"Docs\",\"head\":{\"ref\":\"topic\",\"sha\":\"\(head)\",\"repo\":{\"full_name\":\"Editor/docs\"}},\"base\":{\"ref\":\"main\",\"sha\":\"\(base)\",\"repo\":{\"full_name\":\"Editor/docs\"}}}"
                                    .utf8)
                        }
                        if let readError { throw readError }
                        if path == "user" { return Data("{\"login\":\"\(login)\"}".utf8) }
                        let sha = path.hasSuffix("/topic") ? remoteHead : remoteBase
                        return Data("{\"object\":{\"sha\":\"\(sha)\"}}".utf8)
                    }
                }
            }
        }

        @MainActor
        func testPushedBranchComposerPreviewsAndPostsOnce() async throws {
            try await exerciseComposer(verified: true)
        }

        @MainActor
        func testUnverifiedBranchOffersOnlyBrowserHandoffAndCancel() async throws {
            try await exerciseComposer(verified: false)
        }

        @MainActor
        private func exerciseComposer(verified: Bool) async throws {
            _ = NSApplication.shared
            let fixture = Fixture()
            if !verified { fixture.remoteHead = fixture.base }
            let sheet = PullRequestWorkspace(action: .create, client: fixture.client())
            let parent = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                styleMask: [.titled], backing: .buffered, defer: false)
            parent.isReleasedWhenClosed = false
            let desktop = CGSessionCopyCurrentDictionary() != nil
            if desktop { parent.makeKeyAndOrderFront(nil) }
            defer { parent.close() }
            sheet.begin(on: parent) { _, _, _ in XCTFail("Unexpected comparison") }
            defer { if parent.attachedSheet === sheet.panel { parent.endSheet(sheet.panel) } }
            let content = try XCTUnwrap(sheet.panel.contentView)
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let primary = pullRequestString(verified ? "publishPull" : "createButton")
            for _ in 0..<150
            where !descendants(content).contains(where: {
                guard let button = $0 as? NSButton else { return false }
                return button.title == primary && button.isEnabled
            }) {
                try await Task.sleep(for: .milliseconds(20))
            }
            let composer = try XCTUnwrap(descendants(content).compactMap { $0 as? PullRequestComposer }.first)
            let buttons = descendants(content).compactMap { $0 as? NSButton }
            let button = try XCTUnwrap(buttons.first { $0.title == primary })
            XCTAssertTrue(button.isEnabled)
            XCTAssertEqual(button.keyEquivalent, "\r")
            if !verified {
                try await captureExploreWindow(sheet.panel, named: "pull-browser-handoff")
                XCTAssertTrue(composer.isHiddenOrHasHiddenAncestor)
                XCTAssertFalse(buttons.contains { $0.title == pullRequestString("publishPull") })
                XCTAssertTrue(button.keyEquivalentModifierMask.isEmpty)
                XCTAssertTrue(buttons.contains { $0.keyEquivalent == "\u{1b}" && $0.isEnabled })
                XCTAssertEqual(fixture.posts, 0)
                return
            }
            try await captureExploreWindow(sheet.panel, named: "pull-composer")
            XCTAssertEqual(composer.title, "topic")
            XCTAssertEqual(button.keyEquivalentModifierMask, [.command])
            let title = try XCTUnwrap(composer.arrangedSubviews.first as? NSTextField)
            title.stringValue = " "
            composer.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            XCTAssertFalse(button.isEnabled)
            title.stringValue = "  Explain rollback  "
            composer.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            XCTAssertTrue(button.isEnabled)
            let input = try XCTUnwrap(descendants(composer).compactMap { $0 as? ReviewDraftTextView }.first)
            input.string = "**Two percent**"
            let mode = try XCTUnwrap(descendants(composer).compactMap { $0 as? NSSegmentedControl }.first)
            mode.selectedSegment = 1
            XCTAssertTrue(mode.sendAction(mode.action, to: mode.target))
            content.layoutSubtreeIfNeeded()
            let rendered = try XCTUnwrap(
                descendants(composer).compactMap { $0 as? NSTextView }.first { !$0.isEditable })
            XCTAssertTrue(rendered.string.contains("Two percent"))
            XCTAssertFalse(rendered.string.contains("**"))
            try await captureExploreWindow(sheet.panel, named: "pull-composer-preview")
            XCTAssertEqual(fixture.posts, 0)
            guard desktop else { return }
            fixture.readError = .offline
            button.performClick(nil)
            for _ in 0..<150 where !button.isEnabled && !button.isHidden {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(button.isEnabled)
            XCTAssertTrue(title.isEditable)
            let outcome = try XCTUnwrap(
                descendants(content).first { $0.identifier?.rawValue == "pullRequest.outcome" } as? NSImageView)
            XCTAssertFalse(outcome.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(outcome.contentTintColor, .systemOrange)
            XCTAssertEqual(composer.title, "Explain rollback")
            XCTAssertEqual(composer.body, "**Two percent**")
            try await captureExploreWindow(sheet.panel, named: "pull-composer-offline")
            XCTAssertEqual(fixture.posts, 0)
            fixture.readError = nil
            button.performClick(nil)
            for _ in 0..<150 where !button.isHidden { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(button.isHidden)
            XCTAssertEqual(outcome.contentTintColor, .systemGreen)
            try await captureExploreWindow(sheet.panel, named: "pull-composer-sent")
            XCTAssertEqual(fixture.posts, 1)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(fixture.sent)) as? [String: String])
            XCTAssertEqual(
                json, ["title": "Explain rollback", "body": "**Two percent**", "head": "topic", "base": "main"])
        }

        func testPushVerificationAndStaleSnapshots() async throws {
            let fixture = Fixture()
            let client = fixture.client()
            let draft = try await client.preparePushedPullRequest()
            fixture.remoteHead = fixture.base
            do {
                _ = try await client.createPushedPullRequest(draft, title: "Update docs", body: "Details")
                XCTFail("stale head")
            } catch {}
            fixture.remoteHead = fixture.head
            fixture.remoteBase = fixture.head
            do {
                _ = try await client.createPushedPullRequest(draft, title: "Update docs", body: "Details")
                XCTFail("stale base")
            } catch {}
            fixture.remoteBase = fixture.base
            fixture.login = "someone-else"
            do {
                _ = try await client.createPushedPullRequest(draft, title: "Update docs", body: "Details")
                XCTFail("changed account")
            } catch {}
            XCTAssertEqual(fixture.posts, 0)
            fixture.login = "editor"
            fixture.postError = .rejected
            do {
                _ = try await client.createPushedPullRequest(draft, title: "Update docs", body: "Details")
                XCTFail("rejection")
            } catch GitHubReviewError.rejected {}
            fixture.postError = .uncertain
            do {
                _ = try await client.createPushedPullRequest(draft, title: "Update docs", body: "Details")
                XCTFail("uncertain")
            } catch GitHubReviewError.uncertain {}
            XCTAssertEqual(fixture.posts, 2)
            fixture.postError = nil
            let result = try await client.createPushedPullRequest(draft, title: "Update docs", body: "Details")
            XCTAssertEqual(result.absoluteString, "https://github.com/editor/docs/pull/5")
            XCTAssertEqual(fixture.posts, 3)
        }
    }
#endif
