#if !APP_STORE
    import AppKit
    import ReaderRendering
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class PullUpdateSheetTests: XCTestCase {
        private let sha = String(repeating: "b", count: 40)

        private func preview(pending: String? = nil) -> PullUpdatePreview {
            PullUpdatePreview(
                root: FileManager.default.temporaryDirectory, path: "docs/Rollback.md",
                repository: "editor/docs", number: 42, branch: "topic",
                head: String(repeating: "a", count: 40), login: "alex", email: "1+alex@users.noreply.github.com",
                original: "# Rollback\n\nWait **five** minutes.", current: "# Rollback\n\nWait **two** minutes.",
                pendingCommit: pending, message: "Clarify the rollback delay",
                base: .init(ref: "main", sha: String(repeating: "c", count: 40), repo: .init(name: "editor/docs")))
        }

        private func window() throws -> NSWindow {
            _ = NSApplication.shared
            try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a logged-in macOS desktop.")
            let parent = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 840, height: 580),
                styleMask: [.titled], backing: .buffered, defer: false)
            parent.isReleasedWhenClosed = false
            parent.makeKeyAndOrderFront(nil)
            return parent
        }

        private func visible<T: NSView>(_ type: T.Type, in panel: NSWindow) throws -> [T] {
            let root = try XCTUnwrap(panel.contentView)
            root.layoutSubtreeIfNeeded()
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            return descendants(root).filter { !$0.isHiddenOrHasHiddenAncestor }.compactMap { $0 as? T }
        }

        private func button(_ title: String, in panel: NSWindow) throws -> NSButton {
            try XCTUnwrap(visible(NSButton.self, in: panel).first { $0.title == title })
        }

        private func wait(for condition: () throws -> Bool) async throws {
            for _ in 0..<150 {
                if try condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(try condition())
        }

        func testReviewShowsOnlyTheSavedFileAndRetriesWithoutRecommitting() async throws {
            let parent = try window()
            defer { parent.close() }
            let draft = preview()
            var attempts: [String?] = []
            var completion: String?
            PullUpdateSheet.present(
                on: parent, prepare: { draft },
                publish: { [sha] snapshot, message, retry in
                    XCTAssertEqual(snapshot.path, draft.path)
                    XCTAssertEqual(message, "Shorten the wait")
                    attempts.append(retry)
                    return retry == nil ? .committed(sha) : .pushed(sha)
                }, completion: { completion = $0 })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 }
            let panes = try visible(ReaderView.self, in: panel).sorted { $0.frame.minX < $1.frame.minX }
            XCTAssertEqual(panes.map { $0.textView.string.contains("five") }, [true, false])
            XCTAssertTrue(panes.last?.textView.string.contains("two") == true)
            XCTAssertTrue(
                panes.allSatisfy {
                    !$0.allowsRemoteImages && !$0.textView.string.contains("**") && $0.bounds.height > 100
                })
            let fields = try visible(NSTextField.self, in: panel)
            for text in [draft.repository, "#42", draft.branch, draft.path, draft.email, pullUpdateString("onlyFile")] {
                XCTAssertTrue(fields.contains { $0.stringValue.contains(text) }, text)
            }
            let field = try XCTUnwrap(fields.first { $0.accessibilityLabel() == pullUpdateString("summary") })
            XCTAssertEqual(field.stringValue, draft.message)
            let push = try button(pullUpdateString("publish"), in: panel)
            let cancel = try button(reviewString("Cancel"), in: panel)
            XCTAssertEqual(cancel.keyEquivalent, "\u{1b}")
            XCTAssertEqual(push.keyEquivalent, "\r")
            XCTAssertEqual(push.keyEquivalentModifierMask, [.command])
            let plainReturn = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            XCTAssertFalse(panel.performKeyEquivalent(with: plainReturn))
            XCTAssertTrue(attempts.isEmpty)
            for invalid in ["  ", String(repeating: "x", count: 257)] {
                field.stringValue = invalid
                field.delegate?.controlTextDidChange?(
                    Notification(name: NSControl.textDidChangeNotification, object: field))
                XCTAssertFalse(push.isEnabled)
                XCTAssertTrue(fields.contains { $0.stringValue == pullRequestString("invalidSummary") })
            }
            field.stringValue = "  Shorten the wait  "
            field.delegate?.controlTextDidChange?(
                Notification(name: NSControl.textDidChangeNotification, object: field))
            XCTAssertTrue(push.isEnabled)
            XCTAssertTrue(push.sendAction(push.action, to: push.target))
            XCTAssertFalse(push.isEnabled)
            XCTAssertFalse(cancel.isEnabled)
            XCTAssertFalse(field.isEditable)
            _ = push.sendAction(push.action, to: push.target)
            try await wait { push.title == pullUpdateString("retry") }
            panel.setContentSize(panel.contentMinSize)
            panel.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(panes.allSatisfy { $0.bounds.height > 70 })
            XCTAssertEqual(push.keyEquivalent, "\r")
            XCTAssertEqual(push.keyEquivalentModifierMask, [.command])
            XCTAssertEqual(field.stringValue, "Shorten the wait")
            XCTAssertNil(field.currentEditor())
            XCTAssertEqual(attempts, [nil])
            XCTAssertNil(completion)
            XCTAssertTrue(fields.contains { $0.stringValue.contains(sha.prefix(12)) })
            let commandReturn = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.command],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            XCTAssertTrue(panel.performKeyEquivalent(with: commandReturn))
            try await wait { cancel.title == gitHubReviewString("Done") }
            XCTAssertTrue(push.isHidden)
            XCTAssertEqual(attempts, [nil, sha])
            cancel.performClick(nil)
            try await wait { completion == self.sha }
        }

        func testInspectSourceAndCancelBeforeCommitting() async throws {
            let parent = try window()
            defer { parent.close() }
            let draft = preview()
            PullUpdateSheet.present(
                on: parent, prepare: { draft },
                publish: { _, _, _ in
                    XCTFail("Cancelled the review")
                    throw PullUpdateError.updateChanged
                }, completion: { _ in XCTFail("No push") })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 }
            let controls = try visible(NSSegmentedControl.self, in: panel).filter {
                $0.accessibilityLabel()?.contains(reviewControlsString("reviewControls.rendering")) == true
            }
            XCTAssertEqual(controls.count, 2)
            for control in controls {
                control.selectedSegment = DocumentChangesView.RenderMode.raw.rawValue
                XCTAssertTrue(control.sendAction(control.action, to: control.target))
            }
            let panes = try visible(ReaderView.self, in: panel).sorted { $0.frame.minX < $1.frame.minX }
            XCTAssertEqual(panes.map { $0.textView.string }, [draft.original, draft.current])
            let escape = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            XCTAssertTrue(panel.performKeyEquivalent(with: escape))
            try await wait { parent.attachedSheet == nil }
        }

        func testUnconfirmedPushKeepsCommittedMessageAndRechecksOnlyThatCommit() async throws {
            let parent = try window()
            defer { parent.close() }
            let draft = preview(pending: sha)
            var sends = 0
            PullUpdateSheet.present(
                on: parent, prepare: { draft },
                publish: { [sha] _, message, retry in
                    sends += 1
                    XCTAssertEqual(retry, sha)
                    XCTAssertEqual(message, draft.message)
                    return sends == 1 ? .uncertain(sha) : .indexFailure(sha)
                }, completion: { _ in XCTFail("Unconfirmed push reported success") })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait {
                try self.visible(NSButton.self, in: panel).contains { $0.title == pullUpdateString("retry") }
            }
            let push = try button(pullUpdateString("retry"), in: panel)
            let fields = try visible(NSTextField.self, in: panel)
            XCTAssertTrue(fields.contains { !$0.isEditable && $0.stringValue == draft.message })
            push.performClick(nil)
            try await wait {
                fields.contains {
                    $0.stringValue == String(format: pullUpdateString("uncertain"), String(self.sha.prefix(12)))
                }
            }
            XCTAssertTrue(push.isEnabled)
            push.performClick(nil)
            try await wait { push.isHidden }
            XCTAssertEqual(sends, 2)
            XCTAssertTrue(
                fields.contains {
                    $0.stringValue == String(format: pullUpdateString("indexFailure"), String(self.sha.prefix(12)))
                })
            try button(gitHubReviewString("Done"), in: panel).performClick(nil)
            try await wait { parent.attachedSheet == nil }
        }

        func testCancelDuringPreparationAndRefuseStalePreview() async throws {
            let parent = try window()
            defer { parent.close() }
            for cancel in [true, false] {
                PullUpdateSheet.present(
                    on: parent,
                    prepare: {
                        if cancel { try await Task.sleep(for: .seconds(5)) }
                        throw PullUpdateError.updateChanged
                    },
                    publish: { _, _, _ in
                        XCTFail("Missing preview")
                        throw PullUpdateError.updateChanged
                    },
                    completion: { _ in XCTFail("Nothing to publish") })
                let panel = try XCTUnwrap(parent.attachedSheet)
                if !cancel {
                    try await wait {
                        try self.visible(NSTextField.self, in: panel).contains {
                            $0.stringValue == PullUpdateError.updateChanged.errorDescription
                        }
                    }
                }
                XCTAssertFalse(
                    try visible(NSButton.self, in: panel).contains { $0.title == pullUpdateString("publish") })
                try button(cancel ? reviewString("Cancel") : gitHubReviewString("Done"), in: panel).performClick(nil)
                try await wait { parent.attachedSheet == nil }
            }
        }
    }
#endif
