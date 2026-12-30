#if !APP_STORE
    import AppKit
    import SwiftUI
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

        private func comparisonPanes(in panel: NSWindow) throws -> [ReaderView] {
            let root = try XCTUnwrap(panel.contentView)
            let panes = try visible(ReaderView.self, in: panel)
            XCTAssertEqual(panes.count, 2)
            return panes.sorted {
                let first = $0.convert($0.bounds, to: root).midX
                let second = $1.convert($1.bounds, to: root).midX
                return root.userInterfaceLayoutDirection == .rightToLeft ? first > second : first < second
            }
        }

        private func outcomeSymbol(in panel: NSWindow) throws -> Data {
            let symbol = try XCTUnwrap(
                visible(NSImageView.self, in: panel).first { $0.identifier?.rawValue == "PullPublicationOutcome" })
            XCTAssertFalse(symbol.visibleRect.isEmpty)
            return try XCTUnwrap(symbol.image?.tiffRepresentation)
        }

        private func checkSidebarResize(_ sidebar: NSView, in panel: NSWindow) {
            func resize(_ size: NSSize) {
                panel.setContentSize(size)
                panel.contentView?.layoutSubtreeIfNeeded()
                XCTAssertEqual(panel.contentView?.bounds.width ?? 0, panel.contentLayoutRect.width, accuracy: 1)
            }
            resize(panel.contentMinSize)
            let compactWidth = sidebar.bounds.width
            resize(NSSize(width: 1032, height: 610))
            XCTAssertGreaterThan(sidebar.bounds.width, compactWidth)
            resize(panel.contentMinSize)
            XCTAssertEqual(sidebar.bounds.width, compactWidth, accuracy: 1)
        }

        private func wait(
            file: StaticString = #filePath, line: UInt = #line, for condition: () throws -> Bool
        ) async throws {
            for _ in 0..<150 {
                if try condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(try condition(), file: file, line: line)
        }

        func testIntegrityWarningRequiresReviewAndClearsAfterIncludingBothPages() async throws {
            let project = try PublicationFolder()
            defer { try? project.remove() }
            let parent = try window()
            defer { parent.close() }
            let draft = project.draft
            var sent: [String] = []
            PullUpdateSheet.present(
                on: parent, integrity: project.grant, prepare: { draft },
                publish: { [sha] proposal, _, _ in
                    sent = proposal.selectedFiles.map(\.path)
                    return .pushed(sha)
                }, completion: { _ in })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait {
                try self.visible(NSButton.self, in: panel).contains { $0.title == pullIntegrityString("continue") }
            }
            panel.setContentSize(panel.contentMinSize)
            let publish = try button(pullUpdateString("publish"), in: panel)
            XCTAssertFalse(publish.isEnabled)
            _ = publish.sendAction(publish.action, to: publish.target)
            XCTAssertTrue(sent.isEmpty)
            let warning = try button(knowledgeString("reviewOptions"), in: panel)
            let keep = try button(pullIntegrityString("continue"), in: panel)
            XCTAssertFalse(warning.visibleRect.isEmpty)
            XCTAssertFalse(keep.visibleRect.isEmpty)
            XCTAssertEqual(keep.state, .off)
            let explanation = try XCTUnwrap(keep.accessibilityHelp())
            XCTAssertEqual(warning.accessibilityHelp(), explanation)
            XCTAssertTrue(explanation.contains(maintenanceString("worthChecking")))
            try await captureExploreWindow(panel, named: "update-integrity-warning")
            let bar = try XCTUnwrap(warning.target as? PullIntegrityBar)
            warning.performClick(nil)
            let options = try XCTUnwrap(bar.popover)
            if let window = options.contentViewController?.view.window {
                try await captureExploreWindow(window, named: "update-integrity-options")
            }
            XCTAssertFalse(publish.isEnabled, "Inspecting the evidence does not accept a conflict.")
            keep.performClick(nil)
            XCTAssertTrue(publish.isEnabled)
            try button(pullUpdateString("all"), in: panel).performClick(nil)
            try await wait {
                try self.visible(NSTextField.self, in: panel).contains {
                    $0.stringValue == pullIntegrityString("clear", 2)
                }
            }
            XCTAssertEqual(keep.state, .off)
            XCTAssertTrue(keep.isHidden)
            XCTAssertNil(keep.accessibilityHelp())
            XCTAssertNil(warning.accessibilityHelp())
            XCTAssertNil(bar.popover, "The old evidence must be retired on selection change.")
            try await wait { !options.isShown }
            XCTAssertTrue(publish.isEnabled)
            XCTAssertTrue(sent.isEmpty)
            try await captureExploreWindow(panel, named: "update-integrity-rechecked")
            publish.performClick(nil)
            try await wait { !sent.isEmpty }
            XCTAssertEqual(sent, draft.files.map(\.path))
            try await wait {
                try self.visible(NSButton.self, in: panel).contains { $0.title == gitHubReviewString("Done") }
            }
            try button(gitHubReviewString("Done"), in: panel).performClick(nil)
            try await wait { parent.attachedSheet == nil }
        }

        func testReviewingIntegrityFixesProtectsPRTextInDetailsAndAfterBack() async throws {
            let project = try PublicationFolder()
            defer { try? project.remove() }
            // Leave the second page unchanged so the outgoing conflict can be fixed on disk.
            try Data(project.original.utf8).write(to: project.policy)
            let setup = project.draft
            let draft = PullUpdatePreview(
                root: setup.root, files: [setup.files[0]], selection: [0], repository: setup.repository,
                number: nil, branch: "records", head: setup.head, login: setup.login, email: setup.email,
                pendingCommit: nil, pendingMessage: nil, base: setup.base)
            let result = try PullUpdateIntegrity.check(draft, scope: project.grant)
            XCTAssertTrue(result.matchesSavedPages)
            let parent = try window()
            defer { parent.close() }
            var reviews = 0
            var submissions = 0
            PullUpdateSheet.presentCreation(
                on: parent, integrity: project.grant, review: { _ in reviews += 1 }, prepare: { draft },
                publish: { _, _, details, _ in
                    submissions += 1
                    XCTAssertEqual(details.branch, "docs/retention")
                    XCTAssertEqual(submissions, 1)
                    throw PullUpdateError.updateChanged
                }, completion: { _ in XCTFail("Nothing should be sent") })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait {
                try self.visible(NSButton.self, in: panel).contains { $0.title == pullIntegrityString("continue") }
            }
            let bar = try XCTUnwrap(visible(PullIntegrityBar.self, in: panel).first)
            func field(_ label: String) throws -> NSTextField {
                try XCTUnwrap(visible(NSTextField.self, in: panel).first { $0.accessibilityLabel() == label })
            }
            func keepEditing() async throws {
                bar.review(result.report)
                let warning = try XCTUnwrap(panel.attachedSheet)
                let discard = try button(writingString("discardAction"), in: warning)
                XCTAssertTrue(discard.hasDestructiveAction)
                XCTAssertTrue(discard.keyEquivalent.isEmpty)
                try button(localized("Keep Editing", table: "Composer"), in: warning).performClick(nil)
                try await wait { panel.attachedSheet == nil }
                XCTAssertTrue(parent.attachedSheet === panel)
                XCTAssertEqual(reviews, 0)
            }
            try button(pullIntegrityString("continue"), in: panel).performClick(nil)
            let next = try button(pullUpdateString("continue"), in: panel)
            next.performClick(nil)
            // The branch alone must still count as a private edit after
            // a stale checkout sends the author back to the file review.
            edit(try field(pullUpdateString("branch")), "docs/retention")
            next.performClick(nil)
            try await wait { next.title == pullRequestString("retry") && next.isEnabled }
            next.performClick(nil)
            try await wait {
                try self.visible(NSButton.self, in: panel).contains { $0.title == pullIntegrityString("continue") }
            }
            try await keepEditing()
            try button(pullIntegrityString("continue"), in: panel).performClick(nil)
            next.performClick(nil)
            XCTAssertEqual(try field(pullUpdateString("branch")).stringValue, "docs/retention")
            let body = try XCTUnwrap(visible(MarkdownComposerView.self, in: panel).first)
            body.editPullMarkdown("Keep the supporting records for longer.")
            try await keepEditing()
            edit(try field(pullRequestString("prTitle")), "Preserve the records")
            try button(pullUpdateString("back"), in: panel).performClick(nil)
            try await keepEditing()
            edit(try field(pullUpdateString("summary")), "Explain the retention period")
            next.performClick(nil)
            XCTAssertEqual(try field(pullUpdateString("branch")).stringValue, "docs/retention")
            XCTAssertEqual(try field(pullRequestString("prTitle")).stringValue, "Preserve the records")
            XCTAssertEqual(
                try visible(MarkdownComposerView.self, in: panel).first?.string,
                "Keep the supporting records for longer.")
            XCTAssertEqual(try field(pullUpdateString("summary")).stringValue, "Explain the retention period")
            bar.review(result.report)
            let warning = try XCTUnwrap(panel.attachedSheet)
            let labels = try visible(NSTextField.self, in: warning).map(\.stringValue)
            XCTAssertTrue(labels.contains(localized("Discard your edits?", table: "Composer")))
            let detail = try XCTUnwrap(labels.first { $0.contains(pullIntegrityString("return")) })
            let lines = detail.components(separatedBy: .newlines)
            for field in ["branch", "details", "summary"] {
                XCTAssertTrue(lines.contains("• " + pullUpdateString(field)))
            }
            try await captureExploreWindow(warning, named: "publish-discard-warning")
            try button(writingString("discardAction"), in: warning).performClick(nil)
            try await wait { parent.attachedSheet == nil && reviews == 1 }
            XCTAssertEqual(submissions, 1)
        }

        func testCreateReviewDoesNotAdvanceWhenCheckFailsAndRetryDoesNotSubmit() async throws {
            let project = try PublicationFolder()
            defer { try? project.remove() }
            let parent = try window()
            defer { parent.close() }
            let setup = project.draft
            let draft = PullUpdatePreview(
                root: setup.root, files: setup.files, selection: [0], repository: setup.repository,
                number: nil, branch: "manual", head: sha, login: setup.login, email: setup.email,
                pendingCommit: nil, pendingMessage: nil, base: setup.base)
            PullUpdateSheet.presentCreation(
                on: parent, integrity: project.grant, prepare: { draft },
                publish: { _, _, _, _ in
                    XCTFail("No approval given")
                    throw PullUpdateError.updateChanged
                }, completion: { _ in XCTFail("Nothing should be sent") })
            let panel = try XCTUnwrap(parent.attachedSheet)
            func failed() throws -> Bool {
                try visible(NSTextField.self, in: panel).contains { $0.stringValue == pullIntegrityString("failed") }
            }
            try await wait { try failed() }
            let next = try button(pullUpdateString("continue"), in: panel)
            XCTAssertFalse(next.isEnabled)
            try button(pullRequestString("retry"), in: panel).performClick(nil)
            try await wait { try failed() }
            XCTAssertFalse(next.isEnabled)
            XCTAssertEqual(try button(pullIntegrityString("continue"), in: panel).state, .off)
            try button(reviewString("Cancel"), in: panel).performClick(nil)
            try await wait { parent.attachedSheet == nil }
        }

        func testTopicReviewSeparatesTwoChangesToTheSameDocumentAndSubmitsOnlyCheckedPassages() async throws {
            let parent = try window()
            defer { parent.close() }
            let original =
                "# Delivery guide\n\nWait for the report.\n\n## Missing reports\n\nTry again.\n\n## Daily updates\n\nCheck once a day.\n"
            let current = original.replacingOccurrences(of: "Wait for", with: "Wait up to 20 seconds for")
                .replacingOccurrences(of: "Try again.", with: "Contact the shift lead.")
                .replacingOccurrences(of: "once a day", with: "at noon")
            let file = PullUpdateFile(path: "Delivery.md", original: original, current: current)
            let draft = PullUpdatePreview(
                root: FileManager.default.temporaryDirectory, files: [file], selection: [0],
                repository: "team/handbook", number: 42, branch: "delivery", head: sha,
                login: "alex", email: "alex@example.invalid", pendingCommit: nil,
                pendingMessage: nil, base: preview().base)
            var submitted: PullUpdatePreview?
            PullUpdateSheet.present(
                on: parent, prepare: { draft },
                publish: { [sha] snapshot, message, retry in
                    XCTAssertEqual(message, "Explain the wait for a report")
                    XCTAssertNil(retry)
                    submitted = snapshot
                    return .pushed(sha)
                }, completion: { _ in })
            let panel = try XCTUnwrap(parent.attachedSheet)
            typealias Sidebar = NSHostingView<CommitTopicSidebar>
            try await wait { try !self.visible(Sidebar.self, in: panel).isEmpty }
            let sidebar = try XCTUnwrap(visible(Sidebar.self, in: panel).first)
            checkSidebarResize(sidebar, in: panel)
            let model = sidebar.rootView.model
            let publish = try button(pullUpdateString("publish"), in: panel)
            let entries = model.value.parts
            guard entries.count == 3 else { return XCTFail("Each passage should be independently reviewable") }
            model.include([entries[2].id], false)
            model.rename(entries[0].topic, "Explain the wait for a report")
            model.move(entries[1], to: nil)
            XCTAssertTrue(publish.isEnabled)
            XCTAssertTrue(model.value.groups.last?.title.contains("Missing reports") == true)
            let newTopic = try XCTUnwrap(model.value.focus?.topic)
            model.rename(newTopic, "   ")
            model.inspect(entries[0])
            XCTAssertFalse(publish.isEnabled)
            XCTAssertFalse(model.frozen)
            model.inspect(entries[1])
            _ = try outcomeSymbol(in: panel)
            try await captureExploreWindow(panel, named: "topic-title-invalid")
            model.rename(newTopic, "Clarify who handles a missing report")
            XCTAssertTrue(publish.isEnabled)
            XCTAssertFalse(
                try visible(NSImageView.self, in: panel).contains {
                    $0.identifier?.rawValue == "PullPublicationOutcome"
                })
            let views = try visible(ReaderView.self, in: panel)
            XCTAssertEqual(views.count, 2)
            XCTAssertTrue(views.allSatisfy { $0.textView.string.contains("20 seconds") })
            XCTAssertTrue(views.allSatisfy { $0.textView.string.contains("once a day") })
            XCTAssertEqual(views.filter { $0.textView.string.contains("shift lead") }.count, 1)
            try await captureExploreWindow(panel, named: "topic-review")
            for pane in views {
                let text = pane.textView.string as NSString
                let instruction = pane.textView.string.contains("shift lead") ? "Contact the shift lead." : "Try again."
                let bounds = pane.verticalSpans(for: [text.range(of: "Missing reports"), text.range(of: instruction)])
                let heading = try XCTUnwrap(bounds[0])
                let change = try XCTUnwrap(bounds[1])
                let viewport = pane.contentView.bounds
                XCTAssertGreaterThanOrEqual(heading.lowerBound, viewport.minY + pane.contentInsets.top)
                XCTAssertLessThanOrEqual(change.upperBound, viewport.maxY - pane.contentInsets.bottom)
            }
            publish.performClick(nil)
            try await wait { submitted != nil }
            let final = try XCTUnwrap(submitted)
            XCTAssertEqual(
                final.topics.map(\.message), ["Explain the wait for a report", "Clarify who handles a missing report"])
            XCTAssertTrue(final.fullyIncludedPaths.isEmpty)
            XCTAssertTrue(try XCTUnwrap(final.topicFiles().first).current.contains("once a day"))
            XCTAssertTrue(model.frozen)
            try button(gitHubReviewString("Done"), in: panel).performClick(nil)
        }

        func testReviewShowsOnlyTheSavedFileAndRetriesWithoutRecommitting() async throws {
            let parent = try window()
            defer { parent.close() }
            let draft = preview()
            var attempts: [String?] = []
            var completion: PullUpdateResult?
            PullUpdateSheet.present(
                on: parent, prepare: { draft },
                publish: { [sha] snapshot, message, retry in
                    XCTAssertEqual(snapshot.selectedFiles.map(\.path), [draft.files[0].path])
                    XCTAssertEqual(message, "Shorten the wait")
                    let sheet = try XCTUnwrap(parent.attachedSheet)
                    let activity = pullUpdateString(retry == nil ? "publishing" : "pushing")
                    XCTAssertTrue(
                        try self.visible(NSProgressIndicator.self, in: sheet).contains {
                            $0.accessibilityLabel() == activity
                        })
                    try await captureExploreWindow(sheet, named: retry == nil ? "update-publishing" : "update-pushing")
                    attempts.append(retry)
                    return retry == nil ? .committed(sha) : .pushed(sha)
                }, completion: { completion = $0 })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 }
            let panes = try comparisonPanes(in: panel)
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
            XCTAssertEqual(cancel.title, gitHubReviewString("Done"))
            XCTAssertTrue(cancel.isEnabled)
            let warning = try outcomeSymbol(in: panel)
            try await captureExploreWindow(panel, named: "update-committed")
            let commandReturn = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.command],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            XCTAssertTrue(panel.performKeyEquivalent(with: commandReturn))
            try await wait { push.isHidden }
            XCTAssertEqual(cancel.title, gitHubReviewString("Done"))
            XCTAssertNotEqual(try outcomeSymbol(in: panel), warning)
            XCTAssertEqual(attempts, [nil, sha])
            cancel.performClick(nil)
            try await wait { completion == .pushed(self.sha) }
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
            let panes = try comparisonPanes(in: panel)
            XCTAssertEqual(
                panes.map { $0.textView.string }, [try XCTUnwrap(draft.files[0].original), draft.files[0].current])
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
            var completion: PullUpdateResult?
            PullUpdateSheet.present(
                on: parent, prepare: { draft },
                publish: { [sha] _, message, retry in
                    sends += 1
                    XCTAssertEqual(retry, sha)
                    XCTAssertEqual(message, draft.message)
                    return sends == 1 ? .uncertain(sha) : .indexFailure(sha)
                }, completion: { completion = $0 })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait {
                try self.visible(NSButton.self, in: panel).contains { $0.title == pullUpdateString("retry") }
            }
            let push = try button(pullUpdateString("retry"), in: panel)
            let fields = try visible(NSTextField.self, in: panel)
            XCTAssertTrue(fields.contains { !$0.isEditable && $0.stringValue == draft.message })
            let titles = try visible(NSButton.self, in: panel).map(\.title)
            XCTAssertTrue(titles.contains(gitHubReviewString("Done")))
            XCTAssertFalse(titles.contains(reviewString("Cancel")))
            XCTAssertFalse(titles.contains(pullUpdateString("all")))
            XCTAssertFalse(titles.contains(pullUpdateString("none")))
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
            try await wait { completion == .indexFailure(self.sha) }
        }

        func testInspectFilesIndependentlyAndCommitOnlyCheckedPathsOnce() async throws {
            let parent = try window()
            defer { parent.close() }
            let draft = preview(count: 23, selection: [2])
            var attempts: [String?] = []
            var completion: PullUpdateResult?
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
            let panes = try comparisonPanes(in: panel)
            XCTAssertEqual(table.accessibilityHelp(), pullUpdateString("fileHelp"))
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
            try await captureExploreWindow(panel, named: "update-nothing-selected")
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
            XCTAssertNil(table.accessibilityHelp())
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
            try await wait { completion == .pushed(self.sha) }
        }

        func testRetryRebasesSelectionAndManualTopicTitlesByPathWithoutSelectingNewFiles() throws {
            let previous = preview(count: 3, selection: [1, 2])
            var topics = CommitTopics(previous, scope: .init())
            let part = try XCTUnwrap(topics.parts.last)
            topics.move(part.id, to: nil)
            for index in topics.groups.indices {
                topics.groups[index].title = "Title \(index)"
                topics.groups[index].automatic = false
            }
            var fresh = try preview(count: 4, selection: [0, 1, 2, 3]).filteringFiles {
                $0.path != previous.files[0].path
            }
            let retry = PullReviewRetry(previous: previous, topics: topics)
            try retry.restore(in: &fresh)
            XCTAssertEqual(fresh.selection, [0, 1])
            XCTAssertEqual(fresh.selectedFiles.map(\.path), previous.selectedFiles.map(\.path))
            var rebased = CommitTopics(fresh, scope: .init())
            retry.restoreTopics(in: &rebased, draft: fresh)
            XCTAssertEqual(rebased.parts.filter(\.included).map(\.topic), topics.parts.filter(\.included).map(\.topic))
            XCTAssertEqual(rebased.applying(to: fresh).topics.map(\.message), topics.groups.map(\.title))
            fresh.branch = "different"
            XCTAssertThrowsError(try retry.restore(in: &fresh))
            var pending = preview(pending: sha)
            XCTAssertThrowsError(try retry.restore(in: &pending))
        }

        func testRetryShowsTheSoleChangedSelectionAfterReorderingAndNeverChecksItInABatch() async throws {
            let parent = try window()
            defer { parent.close() }
            let old = preview(count: 2, selection: [0])
            let target = old.files[0]
            let edited = PullUpdateFile(path: target.path, original: target.original, current: "# New local text")
            func refreshed(_ files: [PullUpdateFile]) -> PullUpdatePreview {
                PullUpdatePreview(
                    root: old.root, files: files, selection: [0], repository: old.repository, number: old.number,
                    branch: old.branch, head: old.head, login: old.login, email: old.email, pendingCommit: nil,
                    pendingMessage: nil, base: old.base)
            }
            let fresh = refreshed([old.files[1], edited])
            var batch = fresh
            let retry = PullReviewRetry(previous: preview(count: 2, selection: [0, 1]), topics: nil)
            XCTAssertTrue(try retry.restore(in: &batch))
            XCTAssertEqual(batch.selectedFiles.map(\.path), [old.files[1].path])
            var ambiguous = refreshed([edited, edited])
            XCTAssertThrowsError(try retry.restore(in: &ambiguous))
            var reads = 0
            PullUpdateSheet.present(
                on: parent,
                prepare: {
                    reads += 1
                    return reads == 1 ? old : fresh
                },
                publish: { _, _, _ in throw PullUpdateError.updateChanged }, completion: { _ in })
            let panel = try XCTUnwrap(parent.attachedSheet)
            defer { parent.endSheet(panel) }
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 }
            let send = try button(pullUpdateString("publish"), in: panel)
            send.performClick(nil)
            try await wait { send.title == pullRequestString("retry") && send.isEnabled }
            send.performClick(nil)
            try await wait { send.title == pullUpdateString("publish") && send.isEnabled && !send.isHidden }
            XCTAssertEqual(try comparisonPanes(in: panel).last?.rawMarkdown, edited.current)
            XCTAssertEqual(try visible(NSTableView.self, in: panel).first?.selectedRow, 1)
            XCTAssertTrue(
                try visible(NSTextField.self, in: panel).contains {
                    $0.stringValue == pullUpdateString("reselect")
                })
            let summary = try XCTUnwrap(
                visible(NSTextField.self, in: panel).first { $0.accessibilityLabel() == pullUpdateString("summary") })
            edit(summary, "")
            XCTAssertFalse(send.isEnabled)
            XCTAssertTrue(
                try visible(NSTextField.self, in: panel).contains {
                    $0.stringValue == pullRequestString("invalidSummary")
                })
        }

        func testReviewRegressionRetryKeepsExcludedFilesOut() async throws {
            let parent = try window()
            defer { parent.close() }
            let draft = preview(count: 2)
            var submitted: [IndexSet] = []
            let message = "Shorten the wait in the second guide"
            PullUpdateSheet.present(
                on: parent, prepare: { draft },
                publish: { [sha] snapshot, summary, retry in
                    submitted.append(snapshot.selection)
                    XCTAssertEqual(summary, message)
                    if submitted.count == 1 { throw PullUpdateError.updateChanged }
                    return .pushed(sha)
                }, completion: { _ in })
            let panel = try XCTUnwrap(parent.attachedSheet)
            defer { if parent.attachedSheet === panel { parent.endSheet(panel) } }
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 }
            func checkbox(_ row: Int) throws -> NSButton {
                try XCTUnwrap(
                    visible(NSButton.self, in: panel).first { $0.accessibilityLabel() == draft.files[row].path })
            }
            try checkbox(1).performClick(nil)
            try checkbox(0).performClick(nil)
            XCTAssertEqual(try checkbox(0).state, .off)
            XCTAssertEqual(try checkbox(1).state, .on)
            let fields = try visible(NSTextField.self, in: panel)
            let summary = try XCTUnwrap(fields.first { $0.accessibilityLabel() == pullUpdateString("summary") })
            edit(summary, message)
            let publish = try button(pullUpdateString("publish"), in: panel)
            publish.performClick(nil)
            try await wait { publish.title == pullRequestString("retry") && publish.isEnabled }
            publish.performClick(nil)
            try await wait { publish.title == pullUpdateString("publish") && publish.isEnabled && !publish.isHidden }
            publish.performClick(nil)
            try await wait { submitted.count == 2 }
            XCTAssertEqual(Array(submitted[0]), [1])
            XCTAssertEqual(Array(submitted[1]), [1])
        }

        func testOfflineRetryKeepsSelectionAndSummaryAndRequiresAnotherConfirmation() async throws {
            let parent = try window()
            defer { parent.close() }
            var draft = preview(count: 2)
            draft.unsavedTabs = 1
            var reads = 0
            var confirmations = 0
            let message = "Shorten the wait in both guides"
            PullUpdateSheet.present(
                on: parent,
                prepare: {
                    reads += 1
                    if reads == 1 { throw GitHubReviewError.offline }
                    return draft
                },
                publish: { [sha] snapshot, summary, retry in
                    confirmations += 1
                    XCTAssertNil(retry)
                    XCTAssertEqual(summary, message)
                    XCTAssertEqual(snapshot.selection, [0, 1])
                    if confirmations == 1 { throw GitHubReviewError.rateLimited }
                    if confirmations == 2 { throw GitHubReviewError.cannotRead }
                    return .pushed(sha)
                }, completion: { [sha] in XCTAssertEqual($0, .pushed(sha)) })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait {
                try self.visible(NSButton.self, in: panel).contains { $0.title == pullRequestString("retry") }
            }
            XCTAssertEqual(reads, 1)
            try await captureExploreWindow(panel, named: "update-offline")
            try button(pullRequestString("retry"), in: panel).performClick(nil)
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 }
            XCTAssertEqual(reads, 2)
            XCTAssertEqual(confirmations, 0)
            let fields = try visible(NSTextField.self, in: panel)
            let notice = String(format: pullUpdateString("unsavedTabs"), 1)
            XCTAssertTrue(fields.contains { $0.stringValue.contains(notice) })
            try button(pullUpdateString("all"), in: panel).performClick(nil)
            let summary = try XCTUnwrap(fields.first { $0.accessibilityLabel() == pullUpdateString("summary") })
            edit(summary, message)
            let publish = try button(pullUpdateString("publish"), in: panel)
            publish.performClick(nil)
            try await wait { fields.contains { $0.stringValue == GitHubReviewError.rateLimited.message } }
            XCTAssertEqual(confirmations, 1)
            try await captureExploreWindow(panel, named: "update-retry")
            XCTAssertTrue(summary.isEditable)
            XCTAssertEqual(summary.stringValue, message)
            XCTAssertTrue(try button(pullUpdateString("none"), in: panel).isEnabled)
            XCTAssertTrue(publish.isEnabled)
            publish.performClick(nil)
            try await wait { fields.contains { $0.stringValue == GitHubReviewError.cannotRead.message } }
            XCTAssertEqual(confirmations, 2)
            XCTAssertTrue(summary.isEditable)
            XCTAssertEqual(summary.stringValue, message)
            publish.performClick(nil)
            try await wait { publish.isHidden }
            XCTAssertEqual(confirmations, 3)
            try button(gitHubReviewString("Done"), in: panel).performClick(nil)
            try await wait { parent.attachedSheet == nil }
        }

        private func creation() -> PullUpdatePreview {
            let item = preview()
            return PullUpdatePreview(
                root: item.root,
                files: [
                    item.files[0],
                    PullUpdateFile(path: "docs/Deploy.md", original: nil, current: "# Deploy\n\nCheck the **queue**."),
                    PullUpdateFile(path: "notes/Private.md", original: nil, current: "Keep locally."),
                ], selection: [0], repository: item.repository, number: nil, branch: "docs/deploy",
                head: item.base.sha, login: item.login, email: item.email, pendingCommit: nil, pendingMessage: nil,
                base: item.base)
        }

        private func edit(_ field: NSTextField, _ value: String) {
            field.stringValue = value
            field.delegate?.controlTextDidChange?(
                Notification(name: NSControl.textDidChangeNotification, object: field))
        }

        func testGroupByTopicKeepsTheReviewedNewRequestIntactThroughBackAndConfirmation() async throws {
            let parent = try window()
            defer { parent.close() }
            let draft = creation()
            let url = try XCTUnwrap(URL(string: "https://github.com/editor/docs/pull/42"))
            var submitted: PullUpdatePreview?
            PullUpdateSheet.presentCreation(
                on: parent, prepare: { draft },
                publish: { [sha] snapshot, message, details, retry in
                    XCTAssertEqual(snapshot.selectedFiles.map(\.path), ["docs/Rollback.md", "docs/Deploy.md"])
                    XCTAssertEqual(snapshot.topics.map(\.message), ["Shorten the wait", "Check the queue"])
                    XCTAssertEqual(message, "Shorten the wait")
                    XCTAssertEqual(details.title, "Shorten the wait · Check the queue")
                    XCTAssertNil(retry)
                    submitted = snapshot
                    return .created(sha, url)
                }, completion: { _ in })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 }
            try button(commitTopicString("separate"), in: panel).performClick(nil)
            let host = try XCTUnwrap(visible(NSHostingView<CommitTopicSidebar>.self, in: panel).first)
            let model = host.rootView.model
            let active = try XCTUnwrap(model.value.focus)
            let added = try XCTUnwrap(model.value.parts.first(where: { $0.edit.path == "docs/Deploy.md" }))
            model.rename(active.topic, "Shorten the wait")
            model.move(added, to: nil)
            model.include([added.id], true)
            model.rename(try XCTUnwrap(model.value.focus?.topic), "Check the queue")
            panel.setContentSize(panel.contentMinSize)
            let next = try button(pullUpdateString("continue"), in: panel)
            next.performClick(nil)
            XCTAssertTrue(model.details)
            XCTAssertNil(submitted)
            let description = try XCTUnwrap(
                visible(NSTextField.self, in: panel).first { $0.stringValue == pullUpdateString("optionalBody") })
            let mode = try XCTUnwrap(visible(MarkdownComposerView.self, in: panel).first).modePicker
            let header = try XCTUnwrap(description.superview)
            header.layoutSubtreeIfNeeded()
            let labelRect = description.convert(description.bounds, to: header)
            let modeRect = mode.convert(mode.bounds, to: header)
            XCTAssertTrue(mode.superview === header)
            XCTAssertTrue(header.bounds.intersects(labelRect))
            XCTAssertTrue(header.bounds.intersects(modeRect))
            XCTAssertEqual(labelRect.midY, modeRect.midY, accuracy: 1)
            if description.userInterfaceLayoutDirection == .rightToLeft {
                XCTAssertLessThan(modeRect.maxX, labelRect.minX)
            } else {
                XCTAssertLessThan(labelRect.maxX, modeRect.minX)
            }
            try await captureExploreWindow(panel, named: "topic-create-request")
            try button(pullUpdateString("back"), in: panel).performClick(nil)
            XCTAssertFalse(model.details)
            XCTAssertEqual(model.value.focus?.edit.path, "docs/Deploy.md")
            XCTAssertEqual(model.value.parts.filter(\.included).count, 2)
            next.performClick(nil)
            XCTAssertTrue(next.isEnabled)
            next.performClick(nil)
            try await wait { submitted != nil }
            try button(gitHubReviewString("Done"), in: panel).performClick(nil)
        }

        func testRecoveringFromOfflineCreationKeepsTheDiffAndReopensTheTopicChecklist() async throws {
            let parent = try window()
            defer { parent.close() }
            let draft = creation()
            let url = try XCTUnwrap(URL(string: "https://github.com/editor/docs/pull/42"))
            var attempts = [[String]]()
            PullUpdateSheet.presentCreation(
                on: parent, prepare: { draft },
                publish: { [sha] snapshot, _, details, retry in
                    XCTAssertNil(retry)
                    XCTAssertEqual(details.title, "Share new instructions")
                    attempts.append(snapshot.selectedFiles.map(\.path))
                    if attempts.count == 1 { throw GitHubReviewError.offline }
                    return .created(sha, url)
                }, completion: { _ in })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 }
            try button(commitTopicString("separate"), in: panel).performClick(nil)
            let host = try XCTUnwrap(visible(NSHostingView<CommitTopicSidebar>.self, in: panel).first)
            let model = host.rootView.model
            let added = try XCTUnwrap(model.value.parts.first { $0.edit.path == draft.files[1].path })
            let text = try XCTUnwrap(
                visible(ReaderView.self, in: panel).first { $0.textView.string.contains("two") }?.textView)
            let range = (text.string as NSString).range(of: "Wait")
            XCTAssertNotEqual(range.location, NSNotFound)
            text.setSelectedRange(range)
            let next = try button(pullUpdateString("continue"), in: panel)
            next.performClick(nil)
            let title = try XCTUnwrap(
                visible(NSTextField.self, in: panel).first { $0.accessibilityLabel() == pullRequestString("prTitle") })
            edit(title, "Share new instructions")
            next.performClick(nil)
            try await wait {
                try self.visible(NSTextField.self, in: panel).contains {
                    $0.stringValue == GitHubReviewError.offline.message
                }
            }
            XCTAssertEqual(attempts, [[draft.files[0].path]])
            try button(pullUpdateString("back"), in: panel).performClick(nil)
            XCTAssertEqual(text.selectedRange(), range)
            XCTAssertFalse(model.frozen)
            model.include([added.id], true)
            XCTAssertEqual(model.value.parts.filter(\.included).count, 2)
            next.performClick(nil)
            XCTAssertEqual(title.stringValue, "Share new instructions")
            XCTAssertEqual(attempts.count, 1)
            next.performClick(nil)
            try await wait { next.isHidden }
            XCTAssertEqual(attempts.last, [draft.files[0].path, draft.files[1].path])
            try button(gitHubReviewString("Done"), in: panel).performClick(nil)
            try await wait { parent.attachedSheet == nil }
        }

        func testCreateReviewsAddedFilesAndRetriesOnlyTheMissingStep() async throws {
            let parent = try window()
            defer { parent.close() }
            let draft = creation()
            let details = PullCreationDetails(
                branch: "docs/queues", title: "Verify rollout", body: "Check the **queue**.")
            let url = try XCTUnwrap(URL(string: "https://github.com/editor/docs/pull/42"))
            var offline = true
            var attempts: [String?] = []
            var completion: PullUpdateResult?
            PullUpdateSheet.presentCreation(
                on: parent, prepare: { draft },
                publish: { [sha] snapshot, message, submitted, retry in
                    XCTAssertEqual(snapshot.selectedFiles.map(\.path), ["docs/Rollback.md", "docs/Deploy.md"])
                    XCTAssertEqual(message, "Document deployment")
                    XCTAssertEqual(submitted, details)
                    if offline {
                        XCTAssertNil(retry)
                        throw GitHubReviewError.offline
                    }
                    attempts.append(retry)
                    switch attempts.count {
                    case 1: return .committed(sha)
                    case 2: return .branchPushed(sha)
                    default: return .created(sha, url)
                    }
                }, completion: { completion = $0 })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 }
            let table = try XCTUnwrap(
                visible(NSTableView.self, in: panel).first { $0.accessibilityLabel() == pullUpdateString("files") })
            let list = try XCTUnwrap(table.enclosingScrollView)
            checkSidebarResize(list, in: panel)
            table.selectRowIndexes([1], byExtendingSelection: false)
            let fields = try visible(NSTextField.self, in: panel)
            for value in [pullUpdateString("new"), pullUpdateString("modified"), draft.base.ref, draft.email] {
                XCTAssertTrue(fields.contains { $0.stringValue.contains(value) }, value)
            }
            let panes = try comparisonPanes(in: panel)
            XCTAssertEqual(panes.first?.textView.string, "")
            XCTAssertTrue(panes.last?.textView.string.contains("Check the queue") == true)
            let check = try XCTUnwrap(
                visible(NSButton.self, in: panel).first { $0.accessibilityLabel() == draft.files[1].path })
            try await captureExploreWindow(panel, named: "publish-new-file")
            check.performClick(nil)
            let summary = try XCTUnwrap(fields.first { $0.accessibilityLabel() == pullUpdateString("summary") })
            edit(summary, "Document deployment")
            let next = try button(pullUpdateString("continue"), in: panel)
            let nextFrame = next.convert(next.bounds, to: panel.contentView)
            next.performClick(nil)
            XCTAssertTrue(attempts.isEmpty)
            XCTAssertEqual(table.numberOfRows, 2)
            let form = try visible(NSTextField.self, in: panel)
            XCTAssertNil(table.accessibilityHelp())
            let fileHeading = try XCTUnwrap(form.first { $0.stringValue == "\(pullUpdateString("files")) (2)" })
            let branch = try XCTUnwrap(form.first { $0.accessibilityLabel() == pullUpdateString("branch") })
            let title = try XCTUnwrap(form.first { $0.accessibilityLabel() == pullRequestString("prTitle") })
            let body = try XCTUnwrap(visible(MarkdownComposerView.self, in: panel).first)
            XCTAssertEqual(branch.stringValue, draft.branch)
            XCTAssertEqual(title.stringValue, "Document deployment")
            XCTAssertEqual(next.title, pullRequestString("publishPull"))
            let publishFrame = next.convert(next.bounds, to: panel.contentView)
            let trailing: KeyPath<NSRect, CGFloat> = next.userInterfaceLayoutDirection == .rightToLeft ? \.minX : \.maxX
            XCTAssertEqual(nextFrame[keyPath: trailing], publishFrame[keyPath: trailing], accuracy: 1)
            XCTAssertEqual(nextFrame.midY, publishFrame.midY, accuracy: 1)
            XCTAssertGreaterThanOrEqual(
                body.textView.visibleRect.height, try XCTUnwrap(body.textView.font).pointSize)
            XCTAssertTrue(form.contains { $0.stringValue == pullUpdateString("createHelp") })
            XCTAssertTrue(next.isEnabled)
            for name in ["main", "docs//invalid"] {
                edit(branch, name)
                XCTAssertFalse(next.isEnabled)
            }
            _ = try outcomeSymbol(in: panel)
            try await captureExploreWindow(panel, named: "publish-branch-invalid")
            edit(branch, details.branch)
            edit(title, " ")
            XCTAssertFalse(next.isEnabled)
            edit(title, details.title)
            XCTAssertTrue(body.textView.live)
            body.selectPullSource(true)
            body.editPullMarkdown(details.body)
            body.selectPullSource(false)
            XCTAssertEqual(body.textView.accessibilityLabel(), pullRequestString("prDescription"))
            let queue = NSRange(try XCTUnwrap(body.string.range(of: "queue")), in: body.string)
            let storage = try XCTUnwrap(body.textView.textStorage)
            let plain = try XCTUnwrap(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            let emphasis = try XCTUnwrap(storage.attribute(.font, at: queue.location, effectiveRange: nil) as? NSFont)
            XCTAssertNotEqual(plain, emphasis)
            XCTAssertTrue(body.string.utf8.elementsEqual(details.body.utf8))
            try await captureExploreWindow(panel, named: "publish-preview")
            try button(pullUpdateString("back"), in: panel).performClick(nil)
            XCTAssertEqual(table.numberOfRows, 3)
            XCTAssertEqual(table.selectedRow, 1)
            XCTAssertTrue(panel.firstResponder === table)
            XCTAssertEqual(table.accessibilityHelp(), pullUpdateString("fileHelp"))
            XCTAssertTrue(form.contains { $0.stringValue == String(format: pullUpdateString("selected"), 2, 3) })
            try await captureExploreWindow(panel, named: "publish-returned")
            next.performClick(nil)
            XCTAssertTrue(attempts.isEmpty)
            next.performClick(nil)
            try await wait { form.contains { $0.stringValue == GitHubReviewError.offline.message } }
            XCTAssertTrue(branch.isEditable && title.isEditable && summary.isEditable && body.textView.isEditable)
            XCTAssertEqual(branch.stringValue, details.branch)
            XCTAssertEqual(title.stringValue, details.title)
            XCTAssertEqual(body.string, details.body)
            XCTAssertEqual(fileHeading.stringValue, "\(pullUpdateString("files")) (2)")
            XCTAssertTrue(attempts.isEmpty)
            offline = false
            next.performClick(nil)
            try await wait { next.title == pullUpdateString("retry") }
            let committedFiles = localized("repository.files")
            XCTAssertEqual(fileHeading.stringValue, "\(committedFiles) (2)")
            XCTAssertEqual(fileHeading.toolTip, fileHeading.stringValue)
            XCTAssertEqual(table.accessibilityLabel(), committedFiles)
            XCTAssertFalse(branch.isEditable || title.isEditable || summary.isEditable || body.textView.isEditable)
            XCTAssertFalse(body.modePicker.isEnabled)
            XCTAssertFalse(body.commands.isEnabled)
            XCTAssertTrue(body.textView.isSelectable)
            for field in [branch, title, summary] {
                XCTAssertTrue(field.isSelectable)
                XCTAssertFalse(field.isBezeled)
            }
            XCTAssertNil(completion)
            next.performClick(nil)
            try await wait { next.title == pullUpdateString("retryCreation") }
            let unconfirmed = try outcomeSymbol(in: panel)
            XCTAssertEqual(fileHeading.stringValue, "\(committedFiles) (2)")
            try await captureExploreWindow(panel, named: "publish-branch-pushed")
            XCTAssertTrue(
                form.contains { $0.stringValue.contains(details.branch) && $0.stringValue.contains(sha.prefix(12)) })
            next.performClick(nil)
            try await wait { next.isHidden }
            XCTAssertEqual(attempts, [nil, sha, sha])
            XCTAssertNotEqual(try outcomeSymbol(in: panel), unconfirmed)
            XCTAssertEqual(fileHeading.stringValue, "\(committedFiles) (2)")
            try await captureExploreWindow(panel, named: "publish-created")
            let open = try button(pullUpdateString("openGitHub"), in: panel)
            XCTAssertEqual(open.toolTip, url.absoluteString)
            let receipt = try XCTUnwrap(visible(ReviewStatusLine.self, in: panel).first).message
            let publication = try XCTUnwrap(panel as? PullRequestPanel)
            publication.openInBrowser = { destination in
                XCTAssertEqual(destination, url)
                return false
            }
            open.performClick(nil)
            let warning = try XCTUnwrap(panel.attachedSheet)
            let link = try XCTUnwrap(visible(CopyableAlertValue.self, in: warning).first)
            XCTAssertEqual(link.field.stringValue, url.absoluteString)
            try button(gitHubReviewString("Done"), in: warning).performClick(nil)
            try await wait { panel.attachedSheet == nil }
            XCTAssertEqual(try visible(ReviewStatusLine.self, in: panel).first?.message, receipt)
            XCTAssertTrue(parent.attachedSheet === panel)
            XCTAssertNil(completion)
            XCTAssertEqual(attempts, [nil, sha, sha])
            try button(gitHubReviewString("Done"), in: panel).performClick(nil)
            try await wait { completion == .created(self.sha, url) }
        }

        func testBranchCollisionCanBeCorrectedAndPartialCloseReportsLocalCommit() async throws {
            let parent = try window()
            defer { parent.close() }
            let draft = creation()
            var completion: PullUpdateResult?
            var attempts = [String]()
            PullUpdateSheet.presentCreation(
                on: parent, prepare: { draft },
                publish: { [sha] _, _, details, retry in
                    attempts.append(details.branch)
                    XCTAssertNil(retry)
                    if details.branch == draft.branch { throw PullUpdateError.branchExists }
                    XCTAssertEqual(details.branch, "docs/recovery")
                    return .uncertain(sha)
                }, completion: { completion = $0 })
            let panel = try XCTUnwrap(parent.attachedSheet)
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 }
            let next = try button(pullUpdateString("continue"), in: panel)
            next.performClick(nil)
            let branch = try XCTUnwrap(
                visible(NSTextField.self, in: panel).first { $0.accessibilityLabel() == pullUpdateString("branch") })
            next.performClick(nil)
            try await wait { branch.isEditable }
            XCTAssertTrue(branch.isBezeled)
            XCTAssertNil(completion)
            XCTAssertFalse(next.isEnabled)
            XCTAssertTrue(panel.firstResponder === branch.currentEditor())
            try await captureExploreWindow(panel, named: "publish-branch-taken")
            let body = try XCTUnwrap(visible(MarkdownComposerView.self, in: panel).first)
            body.editPullMarkdown("Include the deployment instructions.")
            XCTAssertFalse(next.isEnabled)
            let commandReturn = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.command],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            XCTAssertFalse(next.performKeyEquivalent(with: commandReturn))
            XCTAssertTrue(
                try visible(NSTextField.self, in: panel).contains {
                    $0.stringValue == PullUpdateError.branchExists.errorDescription
                })
            try button(pullUpdateString("back"), in: panel).performClick(nil)
            try button(pullUpdateString("all"), in: panel).performClick(nil)
            next.performClick(nil)
            XCTAssertFalse(next.isEnabled)
            XCTAssertEqual(body.string, "Include the deployment instructions.")
            let title = try XCTUnwrap(
                visible(NSTextField.self, in: panel).first { $0.accessibilityLabel() == pullRequestString("prTitle") })
            XCTAssertEqual(title.stringValue, pullRequestString("newFilesMessage"))
            edit(branch, "docs/recovery")
            XCTAssertTrue(next.isEnabled)
            edit(branch, draft.branch)
            XCTAssertFalse(next.isEnabled)
            edit(branch, "docs/recovery")
            XCTAssertTrue(panel.performKeyEquivalent(with: commandReturn))
            try await wait { next.title == pullUpdateString("retry") }
            XCTAssertEqual(attempts, [draft.branch, "docs/recovery"])
            try button(gitHubReviewString("Done"), in: panel).performClick(nil)
            try await wait { completion == .uncertain(self.sha) }
        }

        func testAChangedFileCanBeReviewedAgainWithoutLosingThePullRequestText() async throws {
            let parent = try window()
            defer { parent.close() }
            let first = creation()
            var prepared = 0
            var submitted: (PullUpdatePreview, String, PullCreationDetails)?
            PullUpdateSheet.presentCreation(
                on: parent,
                prepare: {
                    prepared += 1
                    guard prepared > 1 else { return first }
                    let file = first.files[0]
                    return PullUpdatePreview(
                        root: first.root,
                        files: [
                            PullUpdateFile(
                                path: file.path, original: file.original, current: "# Rollback\n\nWait **one**.")
                        ], selection: [0], repository: first.repository, number: nil, branch: first.branch,
                        head: first.head, login: first.login, email: first.email, pendingCommit: nil,
                        pendingMessage: nil, base: first.base)
                },
                publish: { [sha] draft, message, details, retry in
                    XCTAssertNil(retry)
                    if prepared == 1 { throw PullUpdateError.updateChanged }
                    submitted = (draft, message, details)
                    return .uncertain(sha)
                }, completion: { _ in })
            let panel = try XCTUnwrap(parent.attachedSheet)
            defer { if parent.attachedSheet === panel { parent.endSheet(panel) } }
            func field(_ label: String) throws -> NSTextField {
                try XCTUnwrap(visible(NSTextField.self, in: panel).first { $0.accessibilityLabel() == label })
            }
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 }
            try edit(field(pullUpdateString("summary")), "Shorten the wait")
            let next = try button(pullUpdateString("continue"), in: panel)
            next.performClick(nil)
            try edit(field(pullUpdateString("branch")), "docs/wait")
            try edit(field(pullRequestString("prTitle")), "Shorter rollback")
            try XCTUnwrap(visible(MarkdownComposerView.self, in: panel).first).editPullMarkdown("Agreed on Friday.")
            next.performClick(nil)
            try await wait { next.title == pullRequestString("retry") && next.isEnabled }
            XCTAssertNoThrow(try button(reviewString("Cancel"), in: panel))
            XCTAssertNil(submitted)
            next.performClick(nil)
            // The new contents are shown before anything can be published.
            try await wait { try self.visible(ReaderView.self, in: panel).count == 2 && next.isEnabled }
            XCTAssertEqual(prepared, 2)
            XCTAssertNil(submitted)
            XCTAssertTrue(try comparisonPanes(in: panel)[1].textView.string.contains("Wait one."))
            XCTAssertEqual(try field(pullUpdateString("summary")).stringValue, "Shorten the wait")
            try await captureExploreWindow(panel, named: "publish-reviewed-again")
            next.performClick(nil)
            XCTAssertEqual(try field(pullRequestString("prTitle")).stringValue, "Shorter rollback")
            next.performClick(nil)
            try await wait { submitted != nil }
            let result = try XCTUnwrap(submitted)
            XCTAssertEqual(result.0.files.map(\.current), ["# Rollback\n\nWait **one**."])
            XCTAssertEqual(result.1, "Shorten the wait")
            XCTAssertEqual(
                result.2,
                PullCreationDetails(branch: "docs/wait", title: "Shorter rollback", body: "Agreed on Friday."))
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
                    _ = try outcomeSymbol(in: panel)
                } else {
                    XCTAssertTrue(
                        try visible(NSProgressIndicator.self, in: panel).contains {
                            $0.accessibilityLabel() == pullUpdateString("checking")
                        })
                }
                try await captureExploreWindow(panel, named: cancel ? "update-checking" : "update-stale")
                XCTAssertFalse(
                    try visible(NSButton.self, in: panel).contains { $0.title == pullUpdateString("publish") })
                try button(cancel ? reviewString("Cancel") : gitHubReviewString("Done"), in: panel).performClick(nil)
                try await wait { parent.attachedSheet == nil }
            }
        }
    }
#endif
