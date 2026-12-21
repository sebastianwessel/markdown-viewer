#if !APP_STORE
    import AppKit
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class AssistantPermissionTests: XCTestCase {
        private func checkbox(_ alert: NSAlert) throws -> NSButton {
            try XCTUnwrap(
                alert.accessoryView?.subviews.first { $0.identifier?.rawValue == "rememberProvider" } as? NSButton)
        }

        func testOneTimeDisclosurePreservesLiteralTextAndCannotSavePermission() throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let grant = AssistantPermission(provider: .codex, defaults: defaults)
            let content = "Question?\r\n\r\n  [[cite:literal]] **private** [link](https://example.invalid)"
            let dialog = grant.alert(context: "Selection", content: content, once: true)
            XCTAssertTrue(dialog.messageText.contains("OpenAI"))
            XCTAssertFalse(dialog.informativeText.contains(content))
            let buttons = try XCTUnwrap(dialog.accessoryView).subviews.compactMap { $0 as? NSButton }
            XCTAssertFalse(buttons.contains { $0.identifier?.rawValue == "rememberProvider" })
            let review = try XCTUnwrap(buttons.first { $0.title == assistantString("Review Shared Content") })
            dialog.layout()
            dialog.window.orderFront(nil)
            defer { dialog.window.orderOut(nil) }
            let popover = AssistantPermission.showContent(content, context: "Codex · Selection", from: review)
            defer { popover.close() }
            let stack = try XCTUnwrap(popover.contentViewController?.view as? NSStackView)
            stack.layoutSubtreeIfNeeded()
            let heading = try XCTUnwrap(stack.arrangedSubviews.first as? NSTextField)
            XCTAssertEqual(heading.stringValue, "Codex · Selection")
            XCTAssertGreaterThanOrEqual(heading.frame.minX, 12)
            let text = try XCTUnwrap(stack.arrangedSubviews.last as? AssistantTranscript).textView
            XCTAssertTrue(text.string.utf8.elementsEqual(content.utf8))
            XCTAssertFalse(text.isEditable)
            XCTAssertNil(text.textStorage?.attribute(.link, at: text.string.utf16.count - 5, effectiveRange: nil))
            grant.rememberIfRequested(in: dialog)
            XCTAssertEqual(grant.mode, .ask)
        }

        func testRememberingIsExplicitAndExplainsScope() throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            XCTAssertEqual(Set(AssistantPermission.Mode.allCases.map { $0.title }).count, 3)
            for provider in AssistantProvider.allCases {
                let grant = AssistantPermission(provider: provider, defaults: defaults)
                let dialog = grant.alert(context: "Selection", content: "sensitive sample")
                let options = try XCTUnwrap(dialog.accessoryView)
                let remember = try checkbox(dialog)
                let detail = try XCTUnwrap(options.subviews.compactMap { $0 as? NSTextField }.first)
                XCTAssertEqual(remember.state, .off)
                XCTAssertTrue(remember.title.contains(provider.title))
                XCTAssertTrue(detail.stringValue.contains("Git"))
                XCTAssertTrue(grant.menuTitle.contains(provider.title))
                XCTAssertFalse(dialog.informativeText.contains("sensitive sample"))
                XCTAssertTrue(dialog.informativeText.contains("Selection"))
                XCTAssertEqual(dialog.buttons.first?.keyEquivalent, "")
                XCTAssertEqual(dialog.buttons.last?.keyEquivalent, "\u{1b}")
                XCTAssertEqual(dialog.buttons.last?.title, assistantString("Cancel"))
                XCTAssertTrue(options.bounds.contains(remember.frame))
                XCTAssertTrue(options.bounds.contains(detail.frame))
                XCTAssertGreaterThanOrEqual(remember.frame.minY, detail.frame.maxY)
                XCTAssertGreaterThan(detail.frame.height, 20)
                XCTAssertTrue(
                    options.subviews.compactMap { $0 as? NSButton }.contains {
                        $0.title == assistantString("Data use…")
                    })
                grant.rememberIfRequested(in: dialog)
                XCTAssertEqual(grant.mode, .ask)
                let send = try XCTUnwrap(dialog.buttons.first)
                dialog.layout()
                dialog.window.defaultButtonCell = nil
                send.keyEquivalent = ""
                let original = send.title
                remember.performClick(nil)
                XCTAssertEqual(remember.state, .on)
                XCTAssertNotEqual(send.title, original)
                XCTAssertNil(dialog.window.defaultButtonCell)
                XCTAssertEqual(dialog.buttons.last?.keyEquivalent, "\u{1b}")
                XCTAssertEqual(send.keyEquivalent, "")
                XCTAssertEqual(grant.mode, .ask, "Checking the box alone cannot grant access")
                remember.performClick(nil)
                XCTAssertEqual(send.title, original)
                XCTAssertEqual(grant.mode, .ask)
            }
        }

        func testOnlyTheSelectedProviderIsAuthorizedAcrossWindowsAndLaunches() throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let codex = AssistantPermission(provider: .codex, defaults: defaults)
            let claude = AssistantPermission(provider: .claude, defaults: defaults)
            let dialog = codex.alert(context: "Git diff", content: "Private sentence")
            try checkbox(dialog).state = .on
            claude.rememberIfRequested(in: dialog)
            XCTAssertEqual(claude.mode, .ask)
            codex.rememberIfRequested(in: dialog)
            let stored = try XCTUnwrap(defaults.persistentDomain(forName: suite))
            XCTAssertEqual(stored as? [String: String], ["AssistantSharing.codex": "always"])
            let reopenedDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let reopened = AssistantPermission(provider: .codex, defaults: reopenedDefaults)
            XCTAssertEqual(reopened.mode, .always)
            XCTAssertEqual(claude.mode, .ask)
            claude.mode = .never
            reopened.mode = .ask
            XCTAssertEqual(codex.mode, .ask)
            XCTAssertEqual(AssistantPermission(provider: .claude, defaults: reopenedDefaults).mode, .never)
            claude.mode = .ask
            XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        }

        func testChangingModeNotifiesOpenWindowsAndBlocksStaleSheets() throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let grant = AssistantPermission(provider: .codex, defaults: defaults)
            let dialog = grant.alert(context: "Document", content: "A question")
            try checkbox(dialog).state = .on
            let change = expectation(description: "One permission change")
            change.assertForOverFulfill = true
            let observer = NotificationCenter.default.addObserver(
                forName: AssistantPermission.changed, object: defaults, queue: nil
            ) { event in
                XCTAssertEqual(event.userInfo?["provider"] as? AssistantProvider, .codex)
                XCTAssertEqual((event.object as? UserDefaults)?.string(forKey: "AssistantSharing.codex"), "never")
                change.fulfill()
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            grant.mode = .never
            grant.mode = .never
            grant.rememberIfRequested(in: dialog)
            XCTAssertEqual(grant.mode, .never)
            wait(for: [change], timeout: 1)
        }

        func testExistingDocumentGrantAndMalformedPreferencesDoNotBroadenAccess() throws {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(true, forKey: "AssistantPermission.codex.pathDigest")
            let permission = AssistantPermission(provider: .codex, defaults: defaults)
            XCTAssertEqual(permission.mode, .ask)
            defaults.set(true, forKey: "AssistantSharing.codex")
            XCTAssertEqual(permission.mode, .ask)
            defaults.set("unknown", forKey: "AssistantSharing.codex")
            XCTAssertEqual(permission.mode, .ask)
        }
    }
#endif
