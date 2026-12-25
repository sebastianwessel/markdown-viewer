#if !APP_STORE
    import AppKit
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class AssistantPermissionTests: XCTestCase {
        func testOneTimeDisclosurePreservesLiteralTextAndCannotSavePermission() async throws {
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
            let description = "Codex · Selection\n" + AssistantModelPicker.description(for: .init())
            let popover = AssistantPermission.showContent(content, context: description, from: review)
            defer { popover.close() }
            let stack = try XCTUnwrap(popover.contentViewController?.view as? NSStackView)
            stack.layoutSubtreeIfNeeded()
            let heading = try XCTUnwrap(stack.arrangedSubviews.first as? NSTextField)
            if let window = stack.window { try await captureExploreWindow(window, named: "assistant-sharing-preview") }
            XCTAssertEqual(heading.stringValue, description)
            let singleLine = NSTextField(labelWithString: "Codex · Selection")
            singleLine.font = heading.font
            XCTAssertGreaterThan(heading.frame.height, singleLine.fittingSize.height)
            XCTAssertGreaterThanOrEqual(heading.frame.minX, 12)
            let text = try XCTUnwrap(stack.arrangedSubviews.last as? AssistantTranscript).textView
            XCTAssertTrue(text.string.utf8.elementsEqual(content.utf8))
            XCTAssertFalse(text.isEditable)
            XCTAssertNil(text.textStorage?.attribute(.link, at: text.string.utf16.count - 5, effectiveRange: nil))
            XCTAssertEqual(grant.mode, .ask)
        }

        func testLongProjectScopeKeepsEveryPathInspectableAndActionsOnScreen() async throws {
            _ = NSApplication.shared
            let grant = AssistantPermission(provider: .claude, defaults: .standard)
            let files = (1...AssistantProject.maxItems).map {
                "\($0) · Archive/Regional operations/Annex \($0)/Safety checks and inspections.md"
            }.joined(separator: "\n")
            let context = assistantString("Selected files") + "\n" + AssistantModelPicker.description(for: .init())
            let dialog = grant.alert(context: context, content: "Question", once: true, files: files)
            dialog.layout()
            let options = try XCTUnwrap(dialog.accessoryView)
            let list = try XCTUnwrap(options.subviews.compactMap { $0 as? NSScrollView }.first)
            let text = try XCTUnwrap(list.documentView as? NSTextView)
            XCTAssertFalse(text.isEditable)
            XCTAssertEqual(text.string, files)
            let actions = options.subviews.compactMap { $0 as? NSButton }
            let review = try XCTUnwrap(actions.first { $0.title == assistantString("Review Shared Content") })
            let privacy = try XCTUnwrap(actions.first { $0.title == assistantString("Data use…") })
            XCTAssertEqual(review.frame.midX > privacy.frame.midX, options.userInterfaceLayoutDirection == .rightToLeft)
            XCTAssertTrue(actions.allSatisfy { !list.frame.intersects($0.frame) })
            try await captureAlert(dialog, named: "assistant-project-permission")
            text.scrollToEndOfDocument(nil)
            XCTAssertGreaterThan(list.documentVisibleRect.origin.y, 0)
        }

        func testSharingSheetAllowsOnlyThisChatAndExplainsHowToConnect() throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            XCTAssertEqual(AssistantPermission.Mode.menuChoices, [.ask, .never])
            for provider in AssistantProvider.allCases {
                let grant = AssistantPermission(provider: provider, defaults: defaults)
                let dialog = grant.alert(context: "Selection", content: "sensitive sample")
                let options = try XCTUnwrap(dialog.accessoryView)
                let actions = options.subviews.compactMap { $0 as? NSButton }
                XCTAssertFalse(actions.contains { $0.identifier?.rawValue == "rememberProvider" })
                XCTAssertEqual(dialog.buttons.first?.title, assistantString("Send and Allow This Chat"))
                XCTAssertTrue(dialog.informativeText.contains(provider.title))
                XCTAssertTrue(dialog.informativeText.contains(localized("title", table: "Settings")))
                XCTAssertTrue(grant.menuTitle.contains(provider.title))
                XCTAssertFalse(dialog.informativeText.contains("sensitive sample"))
                XCTAssertTrue(dialog.informativeText.contains("Selection"))
                XCTAssertEqual(dialog.buttons.first?.keyEquivalent, "")
                XCTAssertEqual(dialog.buttons.last?.keyEquivalent, "\u{1b}")
                XCTAssertEqual(dialog.buttons.last?.title, assistantString("Cancel"))
                XCTAssertTrue(actions.contains { $0.title == assistantString("Data use…") })
                XCTAssertTrue(actions.contains { $0.title == assistantString("Review Shared Content") })
                XCTAssertTrue(actions.allSatisfy { options.bounds.contains($0.frame) })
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
            codex.mode = .connected
            let stored = try XCTUnwrap(defaults.persistentDomain(forName: suite))
            XCTAssertEqual(stored as? [String: String], ["AssistantSharing.codex": "connected"])
            let reopenedDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let reopened = AssistantPermission(provider: .codex, defaults: reopenedDefaults)
            XCTAssertEqual(reopened.mode, .connected)
            XCTAssertEqual(claude.mode, .ask)
            claude.mode = .never
            reopened.mode = .ask
            XCTAssertEqual(codex.mode, .ask)
            XCTAssertEqual(AssistantPermission(provider: .claude, defaults: reopenedDefaults).mode, .never)
            claude.mode = .ask
            XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        }

        func testChangingModeNotifiesOpenWindowsExactlyOnce() throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let grant = AssistantPermission(provider: .codex, defaults: defaults)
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
            defaults.set("always", forKey: "AssistantSharing.codex")
            XCTAssertEqual(permission.mode, .always)
            XCTAssertTrue(permission.mode.allowsRoutineRequests)
            XCTAssertNotEqual(permission.mode, .connected)
            defaults.set("never", forKey: "AssistantSharing.codex")
            XCTAssertEqual(permission.mode, .never)
            defaults.set(true, forKey: "AssistantSharing.codex")
            XCTAssertEqual(permission.mode, .ask)
            defaults.set("unknown", forKey: "AssistantSharing.codex")
            XCTAssertEqual(permission.mode, .ask)
        }
    }
#endif
