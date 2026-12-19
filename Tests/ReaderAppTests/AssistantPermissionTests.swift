#if !APP_STORE
    import AppKit
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class AssistantPermissionTests: XCTestCase {
        private let document = URL(fileURLWithPath: "/private/project/Confidential Plan.md")

        private func checkbox(_ alert: NSAlert) throws -> NSButton {
            try XCTUnwrap(
                alert.accessoryView?.subviews.first { $0.identifier?.rawValue == "rememberDocument" } as? NSButton)
        }

        func testRememberingIsExplicitAndExplainsScope() throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            for provider in AssistantProvider.allCases {
                let grant = AssistantPermission(document: document, provider: provider, defaults: defaults)
                let dialog = grant.alert(context: "Selection", prompt: "sensitive sample")
                let options = try XCTUnwrap(dialog.accessoryView)
                let remember = try checkbox(dialog)
                let detail = try XCTUnwrap(options.subviews.compactMap { $0 as? NSTextField }.first)
                XCTAssertEqual(remember.state, .off)
                XCTAssertTrue(detail.stringValue.contains(provider.title))
                XCTAssertTrue(detail.stringValue.contains("Git"))
                XCTAssertTrue(grant.forgetTitle.contains(provider.title))
                XCTAssertTrue(grant.forgottenMessage.contains(provider.title))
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
                XCTAssertFalse(grant.isRemembered)
                remember.state = .on
                XCTAssertFalse(grant.isRemembered, "Checking the box alone cannot grant access")
            }
        }

        func testRememberedGrantFollowsFileEditsAndOnlyOneProvider() throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent(document.lastPathComponent)
            try "first version".write(to: file, atomically: true, encoding: .utf8)
            let first = AssistantPermission(document: file, provider: .codex, defaults: defaults)
            let second = AssistantPermission(document: file, provider: .claude, defaults: defaults)
            let copy = AssistantPermission(document: document, provider: .codex, defaults: defaults)
            let dialog = first.alert(context: "Git diff", prompt: "Private sentence")
            try checkbox(dialog).state = .on
            copy.rememberIfRequested(in: dialog)
            second.rememberIfRequested(in: dialog)
            XCTAssertFalse(copy.isRemembered)
            XCTAssertFalse(second.isRemembered)
            first.rememberIfRequested(in: dialog)
            let stored = try XCTUnwrap(defaults.persistentDomain(forName: suite))
            let persisted = String(describing: stored)
            XCTAssertEqual(stored.count, 1)
            for privateText in [
                file.path, file.lastPathComponent, folder.lastPathComponent, "Private sentence", "first version",
            ] {
                XCTAssertFalse(persisted.contains(privateText))
            }
            try "second version".write(to: file, atomically: true, encoding: .utf8)
            let reopenedDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let reopened = AssistantPermission(document: file, provider: .codex, defaults: reopenedDefaults)
            XCTAssertTrue(reopened.isRemembered)
            XCTAssertFalse(second.isRemembered)
            XCTAssertFalse(copy.isRemembered)
            let other = second.alert(context: "Document", prompt: "Question")
            try checkbox(other).state = .on
            second.rememberIfRequested(in: other)
            reopened.forget()
            XCTAssertFalse(first.isRemembered)
            XCTAssertTrue(second.isRemembered)
            second.forget()
            XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        }

        func testRemoteURLsAndFoldersCannotGrantDocumentAccess() throws {
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            for url in [
                try XCTUnwrap(URL(string: "https://example.org/Plan.md")), document.deletingLastPathComponent(),
            ] {
                let grant = AssistantPermission(document: url, provider: .codex, defaults: defaults)
                let alert = grant.alert(context: "Selection", prompt: "sample")
                XCTAssertFalse(
                    try XCTUnwrap(alert.accessoryView).subviews.contains {
                        $0.identifier?.rawValue == "rememberDocument"
                    })
                grant.rememberIfRequested(in: alert)
                XCTAssertFalse(grant.isRemembered)
                grant.forget()
            }
        }
    }
#endif
