#if !APP_STORE
    import AppKit
    import ReaderRendering
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class PullUpdateSheetTests: XCTestCase {
        private let sha = String(repeating: "b", count: 40)

        private func preview(pending: String? = nil, count: Int = 1, selection: IndexSet = [0]) -> PullUpdatePreview {
            let files =
                [
                    PullUpdateFile(
                        path: "docs/Rollback.md", original: "# Rollback\n\nWait **five** minutes.",
                        current: "# Rollback\n\nWait **two** minutes.")
                ]
                + (1..<count).map {
                    PullUpdateFile(
                        path: "guides/step-\($0)/Rollback.md", original: "Before **step \($0)**",
                        current: "After **step \($0)**")
                }
            return PullUpdatePreview(
                root: FileManager.default.temporaryDirectory, files: files, selection: selection,
                repository: "editor/docs", number: 42, branch: "topic",
                head: String(repeating: "a", count: 40), login: "alex", email: "1+alex@users.noreply.github.com",
                pendingCommit: pending, pendingMessage: pending == nil ? nil : "Clarify the rollback delay",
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
                    XCTAssertEqual(snapshot.selectedFiles.map(\.path), [draft.files[0].path])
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
            for text in [
                draft.repository, "#42", draft.branch, draft.files[0].path, draft.email, pullUpdateString("onlyFile"),
                pullUpdateString("eligible"),
            ] {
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
            let draft = preview(selection: [])
            PullUpdateSheet.present(
                on: parent, prepare: { draft },
                publish: { _, _, _ in
                    XCTFail("Cancelled the review")
                    throw PullUpdateError.updateChanged
                }, completion: { _ in XCTFail("No push") })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 }
            let check = try XCTUnwrap(
                visible(NSButton.self, in: panel).first { $0.accessibilityLabel() == draft.files[0].path })
            let push = try button(pullUpdateString("publish"), in: panel)
            XCTAssertFalse(push.isEnabled)
            XCTAssertEqual(check.state, .off)
            check.performClick(nil)
            XCTAssertTrue(push.isEnabled)
            let controls = try visible(NSSegmentedControl.self, in: panel).filter {
                $0.accessibilityLabel()?.contains(reviewControlsString("reviewControls.rendering")) == true
            }
            XCTAssertEqual(controls.count, 2)
            for control in controls {
                control.selectedSegment = DocumentChangesView.RenderMode.raw.rawValue
                XCTAssertTrue(control.sendAction(control.action, to: control.target))
            }
            let panes = try visible(ReaderView.self, in: panel).sorted { $0.frame.minX < $1.frame.minX }
            XCTAssertEqual(panes.map { $0.textView.string }, [draft.files[0].original, draft.files[0].current])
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
            let draft = preview(pending: sha, count: 3, selection: [0, 1, 2])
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
            XCTAssertFalse(try button(pullUpdateString("none"), in: panel).isEnabled)
            for file in draft.files {
                let box = try XCTUnwrap(
                    visible(NSButton.self, in: panel).first { $0.accessibilityLabel() == file.path })
                XCTAssertEqual(box.state, .on)
                XCTAssertFalse(box.isEnabled)
            }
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

        func testInspectFilesIndependentlyAndCommitOnlyCheckedPathsOnce() async throws {
            let parent = try window()
            defer { parent.close() }
            let draft = preview(count: 23, selection: [2])
            var attempts: [String?] = []
            var completion: String?
            PullUpdateSheet.present(
                on: parent, prepare: { draft },
                publish: { [sha] snapshot, message, retry in
                    XCTAssertEqual(snapshot.selectedFiles.map(\.path), [draft.files[0].path, draft.files[1].path])
                    XCTAssertEqual(message, "Revise two guides")
                    attempts.append(retry)
                    return retry == nil ? .committed(sha) : .pushed(sha)
                }, completion: { completion = $0 })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 }
            let table = try XCTUnwrap(
                visible(NSTableView.self, in: panel).first { $0.accessibilityLabel() == pullUpdateString("files") })
            let push = try button(pullUpdateString("publish"), in: panel)
            let all = try button(pullUpdateString("all"), in: panel)
            let none = try button(pullUpdateString("none"), in: panel)
            let fields = try visible(NSTextField.self, in: panel)
            let summary = try XCTUnwrap(fields.first { $0.accessibilityLabel() == pullUpdateString("summary") })
            let panes = try visible(ReaderView.self, in: panel).sorted { $0.frame.minX < $1.frame.minX }
            func checkbox(_ row: Int) throws -> NSButton {
                try XCTUnwrap(
                    visible(NSButton.self, in: panel).first { $0.accessibilityLabel() == draft.files[row].path })
            }
            XCTAssertEqual(table.numberOfRows, draft.files.count)
            XCTAssertTrue(table.enclosingScrollView?.hasVerticalScroller == true)
            XCTAssertEqual(table.selectedRow, 2)
            XCTAssertEqual(try checkbox(2).state, .on)
            XCTAssertEqual(try checkbox(1).state, .off)
            XCTAssertEqual(summary.stringValue, draft.message)
            XCTAssertTrue(
                fields.contains { $0.stringValue == String(format: pullUpdateString("selected"), 1, draft.files.count) }
            )
            let raw = try XCTUnwrap(
                visible(NSSegmentedControl.self, in: panel).first {
                    $0.accessibilityLabel()?.contains(pullUpdateString("saved")) == true
                })
            raw.selectedSegment = DocumentChangesView.RenderMode.raw.rawValue
            XCTAssertTrue(raw.sendAction(raw.action, to: raw.target))
            table.selectRowIndexes([1], byExtendingSelection: false)
            XCTAssertEqual(panes.map { $0.textView.string }, ["Before step 1\n", draft.files[1].current])
            XCTAssertEqual(try checkbox(2).state, .on)
            XCTAssertEqual(try checkbox(1).state, .off)
            all.performClick(nil)
            XCTAssertEqual(summary.stringValue, pullRequestString("updateMultiple"))
            XCTAssertFalse(all.isEnabled)
            none.performClick(nil)
            XCTAssertFalse(push.isEnabled)
            XCTAssertFalse(none.isEnabled)
            XCTAssertEqual(table.selectedRow, 1)
            let space = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                    context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
            table.keyDown(with: space)
            XCTAssertEqual(try checkbox(1).state, .on)
            XCTAssertEqual(summary.stringValue, draft.message)
            summary.stringValue = "Revise two guides"
            summary.delegate?.controlTextDidChange?(
                Notification(name: NSControl.textDidChangeNotification, object: summary))
            try checkbox(0).performClick(nil)
            XCTAssertEqual(try checkbox(0).state, .on)
            XCTAssertEqual(table.selectedRow, 1)
            XCTAssertEqual(summary.stringValue, "Revise two guides")
            XCTAssertTrue(push.isEnabled)
            panel.setContentSize(panel.contentMinSize)
            panel.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(panes.allSatisfy { $0.bounds.width > 180 && $0.bounds.height > 70 })
            push.performClick(nil)
            try await wait { push.title == pullUpdateString("retry") }
            XCTAssertEqual(attempts, [nil])
            XCTAssertFalse(all.isEnabled)
            XCTAssertFalse(none.isEnabled)
            XCTAssertFalse(try checkbox(1).isEnabled)
            XCTAssertTrue(fields.contains { $0.stringValue == pullUpdateString("local") })
            table.selectRowIndexes([3], byExtendingSelection: false)
            table.keyDown(with: space)
            XCTAssertEqual(try checkbox(3).state, .off)
            XCTAssertEqual(panes.last?.textView.string, draft.files[3].current)
            push.performClick(nil)
            try await wait { push.isHidden }
            XCTAssertFalse(table.isEnabled)
            XCTAssertEqual(attempts, [nil, sha])
            try button(gitHubReviewString("Done"), in: panel).performClick(nil)
            try await wait { completion == self.sha }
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
