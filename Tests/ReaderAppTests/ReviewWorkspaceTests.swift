import AppKit
import ReaderRendering
import ReviewTransport
import XCTest

@testable import ReaderApp

@MainActor
final class ReviewWorkspaceTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/workspace/docs", isDirectory: true)

    private func draft(
        _ file: String, _ comment: String, intent: ReviewIntent = .change,
        resolved: Bool = false
    ) throws -> ReviewDraft {
        let source = "Visible 🦊\nPrivate context"
        let anchor = try XCTUnwrap(
            PassageAnchor(
                text: source, selection: NSRange(location: 0, length: 10),
                sourceRange: nil, digest: PassageAnchor.fingerprint(source)))
        var note = ReviewNote(anchor: anchor, comment: comment)
        note.intent = intent
        note.resolved = resolved
        note.source = ReviewSource(digest: PassageAnchor.fingerprint(source), range: NSRange(location: 0, length: 10))
        return ReviewDraft(url: root.appendingPathComponent(file), note: note, source: source)
    }

    func testWorkspaceUsesFullDeliveryMessageFromReviewTable() {
        // This key is only the first sentence in both languages.
        XCTAssertNotEqual(workspaceString("GitHub review sent."), "GitHub review sent.")
    }

    func testPrepareReviewExcludesPrivateResolvedAndEmptyRequests() throws {
        let first = try draft("guide.md", "Fix this")
        let second = try draft("README.md", "Why?", intent: .question)
        var selection = ReviewSelection(
            root: root,
            drafts: [
                first, try draft("private.md", "Personal", intent: .note), try draft("guide.md", "", intent: .note),
                second, try draft("guide.md", "Done", resolved: true), try draft("guide.md", "  \n"),
            ])
        XCTAssertEqual(selection.drafts.map(\.id), [first.id, second.id])
        XCTAssertEqual(selection.markdown, ReviewDraft.markdown([first, second], root: root))
        selection.toggle(0)
        XCTAssertEqual(selection.markdown, ReviewDraft.markdown([second], root: root))
        selection.toggleAll()
        XCTAssertEqual(selection.selected.count, 2)
        selection.toggleAll()
        XCTAssertEqual(selection.markdown, "")
        XCTAssertTrue(selection.selected.isEmpty)
    }
    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { descendants(type, in: $0) }
    }

    private func press(_ control: NSControl) throws {
        XCTAssertTrue(control.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition())
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func request(in folder: URL, file: String, comment: String) throws -> ReviewDraft {
        let template = try draft(file, comment)
        let url = folder.appendingPathComponent(file)
        try template.source?.write(to: url, atomically: true, encoding: .utf8)
        try ReviewStore(document: url).update { $0 = [template.note] }
        return ReviewDraft(url: url, note: template.note, source: template.source)
    }

    func testLinkPickerPreviewsTheChosenRequestAndReplacesUnavailableChoices() async throws {
        _ = NSApplication.shared
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = try request(in: folder, file: "Pilot.md", comment: "Use which timeout?")
        let first = try request(in: folder, file: "Rollout.md", comment: "Clarify the unit.")
        let second = try request(in: folder, file: "Rollback.md", comment: "When should the operator retry?")
        let picker = ReviewRequestPicker(request: original.note)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 480),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }
        var linked: ReviewDraft?
        picker.present(on: window, root: folder) { linked = $0 }
        let sheet = try XCTUnwrap(window.attachedSheet)
        defer { if sheet.sheetParent === window { window.endSheet(sheet, returnCode: .alertSecondButtonReturn) } }
        let content = try XCTUnwrap(sheet.contentView)
        try await waitFor { picker.targets.count == 2 }
        picker.display([original, first, second], root: folder)
        content.layoutSubtreeIfNeeded()
        let popup = try XCTUnwrap(descendants(NSPopUpButton.self, in: content).first)
        XCTAssertEqual(popup.titleOfSelectedItem, "Rollout.md")
        let button = try XCTUnwrap(descendants(NSButton.self, in: content).first { $0.title == reviewString("Link") })
        XCTAssertTrue(button.isEnabled)
        popup.selectItem(at: 1)
        try press(popup)
        let detail = try XCTUnwrap(
            descendants(NSTextField.self, in: content).first {
                $0.stringValue.contains(second.note.comment)
            })
        XCTAssertTrue(content.bounds.contains(detail.convert(detail.bounds, to: content)))
        try await captureExploreWindow(sheet, named: "review-link-request")
        picker.display([original], root: folder)
        XCTAssertEqual(detail.stringValue, reviewString("No other open requests in this folder."))
        XCTAssertTrue(button.isHiddenOrHasHiddenAncestor)
        try await captureExploreWindow(sheet, named: "review-link-empty")
        picker.display([first], root: folder)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(
            detail.stringValue, reviewString("This note changed elsewhere. Reopen it to see the latest version."))
        XCTAssertTrue(popup.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(button.isEnabled)
        XCTAssertTrue(content.bounds.contains(detail.convert(detail.bounds, to: content)))
        XCTAssertNil(linked)
        try await captureExploreWindow(sheet, named: "review-link-stale")
        picker.display([original, second], root: folder)
        XCTAssertTrue(popup.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(button.isEnabled)
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(
            descendants(NSTextField.self, in: content).contains {
                $0.stringValue == second.url.lastPathComponent && !$0.isHiddenOrHasHiddenAncestor
            })
        try await captureExploreWindow(sheet, named: "review-link-single")
        button.performClick(nil)
        try await waitFor { linked != nil }
        XCTAssertEqual(linked?.id, second.id)
    }

    func testOnlyAvailableRequestIsAlreadyLinked() async throws {
        _ = NSApplication.shared
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try request(in: folder, file: "Guide.md", comment: "Which transfer is covered?")
        let target = try request(in: folder, file: "Schedule.md", comment: "Check the ferry connection.")
        var note = source.note
        note.relatedID = target.id
        try ReviewStore(document: source.url).update { $0 = [note] }
        let picker = ReviewRequestPicker(request: note)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 480),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }
        picker.present(on: window, root: folder) { _ in XCTFail("No new link was requested") }
        let sheet = try XCTUnwrap(window.attachedSheet)
        let content = try XCTUnwrap(sheet.contentView)
        try await waitFor { picker.targets.count == 1 }
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(
            descendants(NSTextField.self, in: content).contains {
                !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == workspaceString("Linked requests")
            })
        let buttons = descendants(NSButton.self, in: content).filter { !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertFalse(buttons.contains { $0.title == reviewString("Link") })
        let done = try XCTUnwrap(buttons.first { $0.title == sidebarString("Done") })
        try await captureExploreWindow(sheet, named: "review-link-existing")
        done.performClick(nil)
        try await waitFor { window.attachedSheet == nil }
    }

    func testAgentPreviewStaysOnTheRequestedFileAndRequiresExplicitCompletion() async throws {
        _ = NSApplication.shared
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let active = try request(in: folder, file: "Guide.md", comment: "Confirm the return deadline.")
        let other = try request(in: folder, file: "Policy.md", comment: "Do not send this request.")
        let controller = try ReaderWindow(url: active.url)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let review = ReviewController(reader: controller.reader, window: window)
        let flow = ReaderReviewFlow()
        defer { flow.close() }
        flow.bind(window: window, sidebar: sidebar, controller: review)
        flow.navigate(root: folder, document: active.url)
        flow.hasGitHubOrigin = { _ in
            XCTFail("An agent handoff does not need a GitHub lookup")
            return false
        }
        window.orderFront(nil)
        func preview() async throws -> NSWindow {
            sidebar.actions.performPrimary()
            try await waitFor { window.attachedSheet != nil }
            return try XCTUnwrap(window.attachedSheet)
        }
        func button(_ title: String, on sheet: NSWindow) throws -> NSButton {
            let content = try XCTUnwrap(sheet.contentView)
            return try XCTUnwrap(descendants(NSButton.self, in: content).first { $0.title == title })
        }

        let initial = try ReviewChannel(documentURL: active.url)
        flow.receive(try XCTUnwrap(ReviewBridge.open(initial.url)))
        let ready = try await preview()
        let text = try XCTUnwrap(descendants(NSTextView.self, in: XCTUnwrap(ready.contentView)).first)
        XCTAssertTrue(text.string.contains(active.note.comment))
        XCTAssertFalse(text.string.contains(other.note.comment))
        try await captureExploreWindow(ready, named: "agent-review-ready")
        try button(workspaceString("Back"), on: ready).performClick(nil)
        try await waitFor { window.attachedSheet == nil }
        XCTAssertTrue(flow.isWaiting)
        let reopened = try await preview()
        try button(workspaceString("Return Feedback"), on: reopened).performClick(nil)
        try await waitFor { !flow.isWaiting && window.attachedSheet == nil }
        guard !flow.isWaiting else { return }
        XCTAssertEqual(try initial.receive(), ReviewDraft.markdown([active], root: folder))
        let store = ReviewCheckpointStore(root: folder)
        for saved in try store.history() { try store.delete(saved) }

        let interrupted = try ReviewChannel(documentURL: active.url)
        flow.receive(try XCTUnwrap(ReviewBridge.open(interrupted.url)))
        _ = try await preview()
        flow.navigate(root: folder, document: other.url)
        try await waitFor { window.attachedSheet == nil }
        XCTAssertThrowsError(try interrupted.receive())

        // A private note never becomes feedback, even if another file has an open request.
        try ReviewStore(document: active.url).update { $0[0].intent = .note }
        flow.navigate(root: folder, document: active.url)
        let empty = try ReviewChannel(documentURL: active.url)
        flow.receive(try XCTUnwrap(ReviewBridge.open(empty.url)))
        let confirmation = try await preview()
        try await captureExploreWindow(confirmation, named: "agent-review-empty")
        let cancel = try button(reviewString("Cancel"), on: confirmation)
        XCTAssertEqual(cancel.keyEquivalent, "\u{1b}")
        cancel.performClick(nil)
        try await waitFor { window.attachedSheet == nil }
        XCTAssertTrue(flow.isWaiting)
        let finish = try await preview()
        try button(sidebarString("Finish Review"), on: finish).performClick(nil)
        try await waitFor { !flow.isWaiting }
        if !flow.isWaiting { XCTAssertEqual(try empty.receive(), "Review complete. No requests were submitted.") }
    }

    func testSwitchingPreviewsRevealsTheRequestNotAnEarlierRelatedID() throws {
        _ = NSApplication.shared
        let last = try draft("z.md", "Final clarification")
        let first = try draft("a.md", "Referenced elsewhere\nID: " + last.id.uuidString)
        var link = first.note
        link.relatedID = last.id
        let start = ReviewDraft(url: first.url, note: link, source: first.source)
        let middle = try (1...15).map { try draft("b.md", "Question \($0) 🦊") }
        let drafts = [start] + middle + [last]
        let payload = ReviewDraft.markdownPreview(drafts, root: root)
        let range = try XCTUnwrap(payload.ranges[last.id])
        let section = "## Change · z.md:1\nID: \(last.id.uuidString)\n\n> Visible 🦊\n\nFinal clarification"
        XCTAssertEqual((payload.text as NSString).substring(with: range), section)
        XCTAssertTrue(payload.text.hasSuffix("Question 15 🦊\n\n" + section))
        let workspace = ReviewWorkspace(root: root, drafts: drafts)
        let panel = try XCTUnwrap(workspace.window)
        panel.setContentSize(NSSize(width: 520, height: 360))
        let view = try XCTUnwrap(panel.contentView)
        let modes = descendants(NSSegmentedControl.self, in: view)
        let mode = try XCTUnwrap(modes.first)
        try press(mode)
        view.layoutSubtreeIfNeeded()
        let switcher = try XCTUnwrap(modes.last)
        let list = try XCTUnwrap(descendants(ReviewWorkspaceList.self, in: view).first)
        let preview = try XCTUnwrap(descendants(NSTextView.self, in: view).first)
        let lastRow = list.numberOfRows - 1
        list.selectRowIndexes(IndexSet(integer: lastRow), byExtendingSelection: false)
        for segment in [1, 0, 1] {
            switcher.selectedSegment = segment
            try press(switcher)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(list.selectedRow, lastRow)
            if segment == 1 { XCTAssertEqual(preview.string, ReviewDraft.markdown(drafts, root: root)) }
            let layout = try XCTUnwrap(preview.layoutManager)
            let container = try XCTUnwrap(preview.textContainer)
            layout.ensureLayout(for: container)
            let range = (preview.string as NSString).range(of: last.note.comment)
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let frame = layout.boundingRect(forGlyphRange: glyphs, in: container)
            XCTAssertTrue(preview.visibleRect.intersects(frame), "\(frame) outside \(preview.visibleRect)")
        }
    }

    func testTogglingOneRequestKeepsRowsSelectionAndKeyboardFocus() throws {
        _ = NSApplication.shared
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let drafts = try ["First", "Second"].map { try request(in: folder, file: $0 + ".md", comment: $0) }
        var selection = ReviewSelection(root: folder, drafts: drafts)
        let list = ReviewWorkspaceList()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = list
        list.onToggle = {
            selection.toggle($0)
            list.display(selection)
        }
        list.display(selection)
        list.layoutSubtreeIfNeeded()
        list.selectRowIndexes([3], byExtendingSelection: false)
        let views = try (0..<4).map { try XCTUnwrap(list.view(atColumn: 0, row: $0, makeIfNecessary: true)) }
        let checkbox = try XCTUnwrap(descendants(NSButton.self, in: views[1]).first)
        // Buttons only accept focus in a test session that navigates all controls.
        let responder: NSView = window.makeFirstResponder(checkbox) ? checkbox : list
        XCTAssertTrue(window.makeFirstResponder(responder))
        try press(checkbox)
        XCTAssertEqual(selection.included, [1])
        XCTAssertEqual(checkbox.state, .off)
        list.layoutSubtreeIfNeeded()
        for row in 0..<4 {
            XCTAssertTrue(list.view(atColumn: 0, row: row, makeIfNecessary: false) === views[row], "row \(row)")
        }
        XCTAssertTrue(window.firstResponder === responder)
        XCTAssertEqual(list.selectedRow, 3)
        selection.toggleAll()
        list.display(selection)
        XCTAssertEqual(checkbox.state, .on)
        // Removing a request changes the layout and reuses the remaining rows' cells.
        let first = ReviewItem(path: "First.md", note: drafts[0].note, range: nil)
        selection.setResolved(true, for: first, allowNew: false)
        list.display(selection)
        XCTAssertEqual(list.numberOfRows, 2)
        XCTAssertEqual(list.selectedRow, 1)
        let remaining = try XCTUnwrap(list.view(atColumn: 0, row: 1, makeIfNecessary: true) as? NSTableCellView)
        XCTAssertEqual(remaining.textField?.stringValue, "Second")
    }

    func testPrepareAndReturnUsesExactPreviewAndRecoversFromErrors() async throws {
        _ = NSApplication.shared
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try request(in: folder, file: "a.md", comment: "Change this")
        let second = try request(in: folder, file: "b.md", comment: "Explain that")
        let store = ReviewCheckpointStore(root: folder)
        let workspace = ReviewWorkspace(root: folder, drafts: [first, second], store: store)
        var returned: String?
        workspace.onReturnFeedback = { _ in throw CocoaError(.fileWriteUnknown) }
        let panel = try XCTUnwrap(workspace.window)
        let view = try XCTUnwrap(panel.contentView)
        let mode = try XCTUnwrap(descendants(NSSegmentedControl.self, in: view).first)
        try press(mode)
        view.layoutSubtreeIfNeeded()
        panel.setContentSize(NSSize(width: 520, height: 360))
        view.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(descendants(ReviewWorkspaceList.self, in: view).first)
        let preview = try XCTUnwrap(descendants(NSTextView.self, in: view).first)
        XCTAssertEqual(view.frame.width, 520, accuracy: 1)
        XCTAssertTrue(table.visibleRect.intersects(table.rect(ofRow: 0)))
        XCTAssertFalse(
            table.convert(table.visibleRect, to: view).intersects(preview.convert(preview.visibleRect, to: view)))
        XCTAssertGreaterThanOrEqual(preview.visibleRect.height, try XCTUnwrap(preview.font).pointSize)
        XCTAssertEqual(table.numberOfRows, 4)
        XCTAssertFalse(preview.isEditable)
        XCTAssertFalse(preview.string.contains("Private context"))
        let switcher = try XCTUnwrap(descendants(NSSegmentedControl.self, in: view).first { $0 !== mode })
        XCTAssertEqual(switcher.selectedSegment, 0)
        XCTAssertTrue(preview.string.contains(first.note.comment))
        XCTAssertTrue(preview.string.contains(second.note.comment))
        XCTAssertTrue(preview.string.contains("Visible 🦊"))
        XCTAssertFalse(preview.string.contains(first.id.uuidString))
        XCTAssertGreaterThanOrEqual(switcher.visibleRect.width, switcher.intrinsicContentSize.width)
        defer { panel.orderOut(nil) }
        try await captureExploreWindow(panel, named: "review-prepare-compact")
        switcher.selectedSegment = 1
        try press(switcher)
        XCTAssertEqual(preview.string, ReviewDraft.markdown([first, second], root: folder))
        func button(_ key: String) throws -> NSButton {
            try XCTUnwrap(descendants(NSButton.self, in: view).first { $0.title == workspaceString(key) })
        }
        let send = try button("Return Feedback")
        XCTAssertTrue(mode.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(try button("Back").isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(try button("Back").keyEquivalent, "\u{1b}")
        try press(button("Deselect All"))
        XCTAssertFalse(send.isEnabled)
        try press(button("Select All"))
        XCTAssertTrue(send.isEnabled)
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
        let checkbox = try XCTUnwrap(descendants(NSButton.self, in: cell).first)
        try press(checkbox)
        XCTAssertEqual(preview.string, ReviewDraft.markdown([second], root: folder))
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let space = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: " ",
                charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        let modified = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0,
                windowNumber: 0, context: nil, characters: "\u{a0}",
                charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        table.keyDown(with: modified)
        XCTAssertEqual(preview.string, ReviewDraft.markdown([second], root: folder))
        table.keyDown(with: space)
        XCTAssertEqual(preview.string, ReviewDraft.markdown([first, second], root: folder))
        let profile = try XCTUnwrap(descendants(NSPopUpButton.self, in: view).first { $0.numberOfItems > 0 })
        for (index, option) in ReviewProfile.allCases.enumerated() {
            profile.selectItem(at: index)
            try press(profile)
            if let instructions = option.instructions { XCTAssertTrue(preview.string.contains(instructions)) }
        }
        let payload = preview.string
        switcher.selectedSegment = 0
        try press(switcher)
        XCTAssertFalse(preview.string.contains(first.id.uuidString))
        try press(send)
        try await waitFor { send.isEnabled }
        XCTAssertTrue(try store.history().isEmpty)
        workspace.onReturnFeedback = { returned = $0 }
        try press(send)
        try await waitFor { returned != nil }
        XCTAssertEqual(returned, payload)
        let saved = try XCTUnwrap(store.history().first)
        XCTAssertEqual(saved.items.map(\.note.id), [first.id, second.id])
        XCTAssertEqual(saved.instructions, ReviewProfile.readiness.instructions)
        returned = nil
        try ReviewStore(document: first.url).update { $0[0].intent = .note }
        try press(send)
        try await waitFor { send.isEnabled }
        XCTAssertNil(returned)
        XCTAssertFalse(preview.string.contains(first.note.comment))
        XCTAssertEqual(try store.history().count, 1)
    }

    func testGitHubPreparationRemovesStaleRequestsAndUnchecksOnlyDeliveredRequests() throws {
        _ = NSApplication.shared
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try request(in: folder, file: "a.md", comment: "Fix this paragraph")
        let second = try request(in: folder, file: "b.md", comment: "Clarify this warning")
        let third = try request(in: folder, file: "c.md", comment: "Withdrawn comment")
        let workspace = ReviewWorkspace(root: folder, drafts: [first, second, third], prefersGitHub: true)
        let panel = try XCTUnwrap(workspace.window)
        defer { panel.close() }
        let view = try XCTUnwrap(panel.contentView)
        var previews: [[UUID]] = []
        var pending = true
        workspace.onGitHub = { _, requests, completion in
            previews.append(requests.map(\.id))
            completion([first], pending)
        }
        try press(XCTUnwrap(descendants(NSSegmentedControl.self, in: view).first))
        let preview = try XCTUnwrap(descendants(NSTextView.self, in: view).first)
        let action = try XCTUnwrap(
            descendants(NSButton.self, in: view).first { $0.title == workspaceString("GitHub PR…") })
        XCTAssertEqual(action.keyEquivalent, "\r")
        XCTAssertEqual(action.keyEquivalentModifierMask, [.command])
        let copy = try XCTUnwrap(
            descendants(NSButton.self, in: view).first { $0.title == workspaceString("Copy Markdown") })
        XCTAssertTrue(copy.keyEquivalent.isEmpty)
        try ReviewStore(document: third.url).update { $0[0].intent = .note }
        try press(action)
        XCTAssertTrue(previews.isEmpty)
        XCTAssertFalse(preview.string.contains(third.note.comment))
        try press(action)
        XCTAssertEqual(previews, [[first.id, second.id]])
        func shows(_ message: String) -> Bool {
            descendants(NSTextField.self, in: view).contains { $0.stringValue == message }
        }
        XCTAssertTrue(shows(gitHubReviewString("created")), "A pending review was not sent yet")
        XCTAssertFalse(shows(workspaceString("GitHub review sent.")))
        XCTAssertFalse(preview.string.contains(first.note.comment))
        XCTAssertTrue(preview.string.contains(second.note.comment))
        XCTAssertEqual(try ReviewStore(document: first.url).load(), [first.note])
        pending = false
        try press(action)
        XCTAssertEqual(previews.last, [second.id])
        XCTAssertTrue(shows(workspaceString("GitHub review sent.")))
    }

    func testTrackedEvidenceFitsNarrowHistoryAndDoesNotEnterFollowUp() async throws {
        _ = NSApplication.shared
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Team handbook")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let question = try request(in: folder, file: "procedure.md", comment: "Can the auditor approve?")
        let policy = folder.appendingPathComponent("internal.md")
        try Data("Only the auditor.".utf8).write(to: policy)
        let store = ReviewCheckpointStore(root: folder, projectGrant: folder)
        let checkpoint = try store.capture([question])
        try store.track(.add([policy]), for: question.id, in: checkpoint)
        try Data("Only the manager.".utf8).write(to: policy)
        let workspace = ReviewWorkspace(root: folder, drafts: [question], checking: true, store: store)
        let panel = try XCTUnwrap(workspace.window)
        let content = try XCTUnwrap(panel.contentView)
        panel.setContentSize(NSSize(width: 520, height: 360))
        let mode = try XCTUnwrap(descendants(NSSegmentedControl.self, in: content).first)
        let text = try XCTUnwrap(descendants(NSTextView.self, in: content).first)
        func control(_ title: String) throws -> NSButton {
            try XCTUnwrap(descendants(NSButton.self, in: content).first { $0.title == title })
        }
        try press(mode)
        try await waitFor { text.string.contains("internal.md") }
        content.layoutSubtreeIfNeeded()
        let action = try control(reviewSourceString("sources"))
        XCTAssertNotNil(action.image)
        XCTAssertFalse(action.isHiddenOrHasHiddenAncestor)
        XCTAssertGreaterThanOrEqual(action.visibleRect.width, try XCTUnwrap(action.image).size.width)
        XCTAssertFalse(workspace.canExport(to: policy))
        defer { panel.orderOut(nil) }
        let date = try XCTUnwrap(
            descendants(NSTextField.self, in: content).first {
                $0.stringValue == checkpoint.created.formatted(date: .numeric, time: .shortened)
            })
        XCTAssertFalse(date.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(descendants(NSPopUpButton.self, in: content).contains { !$0.isHiddenOrHasHiddenAncestor })
        XCTAssertTrue(try control(workspaceString("Next Unchecked")).isHiddenOrHasHiddenAncestor)
        let list = try XCTUnwrap(descendants(ReviewWorkspaceList.self, in: content).first)
        let row = try XCTUnwrap(
            list.view(atColumn: 0, row: list.selectedRow, makeIfNecessary: true) as? NSTableCellView)
        let prompt = try XCTUnwrap(row.textField)
        XCTAssertEqual(prompt.stringValue, question.note.comment)
        XCTAssertGreaterThan(prompt.bounds.height, NSTextField(labelWithString: prompt.stringValue).fittingSize.height)
        let detail = try XCTUnwrap(descendants(NSTextField.self, in: row).first { $0 !== prompt })
        XCTAssertEqual(prompt.frame.minX, detail.frame.minX)
        XCTAssertFalse(prompt.frame.intersects(detail.frame))
        try await captureExploreWindow(panel, named: "review-history-compact")
        try press(control(workspaceString("Follow-up")))
        try await waitFor { action.isHiddenOrHasHiddenAncestor }
        XCTAssertTrue(action.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(text.string.contains("internal.md"))
        XCTAssertFalse(text.string.contains("Only the manager"))
        try press(control(workspaceString("Back")))
        var decided = false
        workspace.onDecision = { _, decision in decided = decision == .accepted }
        try press(control(workspaceString("Resolve")))
        try await waitFor { decided }
        XCTAssertFalse(store.needsReview(try XCTUnwrap(store.latest())))
    }

    func testHistoryChecksEvidenceDecisionsAndFollowUp() async throws {
        _ = NSApplication.shared
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Team handbook")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let first = try request(in: folder, file: "guide.md", comment: "Fix the command")
        let second = try request(in: folder, file: "readme.md", comment: "Clarify the default")
        let store = ReviewCheckpointStore(root: folder)
        let workspace = ReviewWorkspace(root: folder, drafts: [first, second], store: store)
        let panel = try XCTUnwrap(workspace.window)
        let view = try XCTUnwrap(panel.contentView)
        let mode = try XCTUnwrap(descendants(NSSegmentedControl.self, in: view).first)
        let preview = try XCTUnwrap(descendants(NSTextView.self, in: view).first)
        var compared = false
        var decisions: [ReviewDecision] = []
        workspace.onCompare = { _, _, change in compared = change.id == first.id }
        workspace.onDecision = { _, decision in decisions.append(decision) }
        workspace.onGitHub = { _, requests, completion in
            XCTAssertEqual(requests.map(\.id), [first.id, second.id])
            do { _ = try store.capture([first]) } catch { XCTFail(error.localizedDescription) }
            completion([first], false)
        }
        func button(_ key: String) throws -> NSButton {
            try XCTUnwrap(descendants(NSButton.self, in: view).first { $0.title == workspaceString(key) })
        }
        try press(mode)
        view.layoutSubtreeIfNeeded()
        let preparedModeFrame = mode.convert(mode.bounds, to: view)
        try press(button("GitHub PR…"))
        try await waitFor { mode.isEnabled }
        XCTAssertEqual(try store.history().first?.items.map(\.note.id), [first.id])
        var saved = try store.capture([first, second])
        try saved.importResponses("{\"\(first.id)\": \"See the updated command\"}")
        try store.save(&saved)
        try "Updated 🦊\nPrivate context".write(to: first.url, atomically: true, encoding: .utf8)
        mode.selectedSegment = 1
        try press(mode)
        try await waitFor { preview.string.contains("See the updated command") }
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(mode.convert(mode.bounds, to: view), preparedModeFrame)
        XCTAssertGreaterThanOrEqual(mode.visibleRect.width, mode.intrinsicContentSize.width)
        let originalText = preview.string
        let excerpt = (originalText as NSString).range(of: "Visible 🦊")
        func excerptStyle() throws -> NSParagraphStyle {
            try XCTUnwrap(
                preview.textStorage?.attribute(.paragraphStyle, at: excerpt.location, effectiveRange: nil)
                    as? NSParagraphStyle)
        }
        XCTAssertEqual(try excerptStyle().textBlocks.count, 1)
        XCTAssertEqual(try excerptStyle().lineBreakMode, .byWordWrapping)
        let layout = try XCTUnwrap(preview.layoutManager)
        let container = try XCTUnwrap(preview.textContainer)
        layout.ensureLayout(for: container)
        func frame(_ range: NSRange) -> NSRect {
            layout.boundingRect(
                forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
                in: container)
        }
        let current = (originalText as NSString).range(of: "Updated 🦊")
        XCTAssertGreaterThan(frame(current).minX, frame(excerpt).maxX)
        XCTAssertEqual(frame(current).minY, frame(excerpt).minY, accuracy: 3)
        panel.setContentSize(NSSize(width: 520, height: 360))
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.frame.width, 520, accuracy: 1)
        XCTAssertEqual(preview.string, originalText)
        XCTAssertEqual(try excerptStyle().textBlocks.count, 0)
        let history = try XCTUnwrap(descendants(NSPopUpButton.self, in: view).first { $0.numberOfItems == 2 })
        XCTAssertFalse(history.visibleRect.isEmpty)
        XCTAssertNotNil(history.selectedItem)
        XCTAssertFalse(history.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(history.title.isEmpty)
        XCTAssertEqual(history.selectedItem?.subtitle, first.url.lastPathComponent)
        defer { panel.orderOut(nil) }
        try await captureExploreWindow(panel, named: "review-history-picker")
        XCTAssertGreaterThanOrEqual(preview.visibleRect.height, try XCTUnwrap(preview.font).pointSize)
        XCTAssertTrue(preview.string.contains("Updated 🦊"))
        XCTAssertTrue(preview.string.contains("Visible 🦊"))
        try press(button("Next Unchecked"))
        XCTAssertTrue(preview.string.contains(second.note.comment))
        try press(button("Next Unchecked"))
        XCTAssertTrue(preview.string.contains(first.note.comment))
        try press(button("Compare File"))
        XCTAssertTrue(compared)
        try press(button("Resolve"))
        XCTAssertTrue(preview.string.contains(second.note.comment))
        try press(button("Keep Open"))
        XCTAssertEqual(decisions, [.accepted, .reopen])
        let follow = try button("Follow-up")
        try press(follow)
        try await waitFor { follow.title == workspaceString("Back") }
        XCTAssertFalse(preview.string.contains(first.note.comment))
        XCTAssertTrue(preview.string.contains(second.note.comment))
        try press(button("Back"))
        let table = try XCTUnwrap(descendants(ReviewWorkspaceList.self, in: view).first)
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        XCTAssertTrue(preview.string.contains(first.note.comment))
        try press(button("Keep Open"))
        XCTAssertEqual(try store.history().first?.decisions[first.id], .reopen)
        try ReviewStore(document: second.url).update { $0[0].intent = .note }
        try press(follow)
        try await waitFor { follow.title == workspaceString("Back") }
        XCTAssertFalse(preview.string.contains(second.note.comment))
        XCTAssertTrue(preview.string.contains(first.note.comment))
        try press(button("Back"))
        try press(button("Refresh"))
        try await waitFor { preview.string.contains(first.note.comment) }
        let dates = try XCTUnwrap(descendants(NSPopUpButton.self, in: view).first { $0.numberOfItems == 2 })
        dates.selectItem(at: 1)
        try press(dates)
        try await waitFor { dates.isEnabled }
        XCTAssertEqual(table.numberOfRows, 2)
        mode.selectedSegment = 0
        try press(mode)
        XCTAssertTrue(preview.string.contains(first.note.comment))
        XCTAssertFalse(preview.string.contains(second.note.comment))
    }

    func testFollowUpRechecksDocumentsAndLinkedSourcesBeforePreviewAndCopy() async throws {
        _ = NSApplication.shared
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let draft = try request(in: folder, file: "review.md", comment: "Verify this")
        let linked = folder.appendingPathComponent("rule.md")
        try Data("Before noon.".utf8).write(to: linked)
        let store = ReviewCheckpointStore(root: folder, projectGrant: folder)
        let saved = try store.capture([draft])
        try store.track(.add([linked]), for: draft.id, in: saved)
        let workspace = ReviewWorkspace(root: folder, drafts: [draft], checking: true, store: store)
        let view = try XCTUnwrap(workspace.window?.contentView)
        let preview = try XCTUnwrap(descendants(NSTextView.self, in: view).first)
        try press(XCTUnwrap(descendants(NSSegmentedControl.self, in: view).first))
        try await waitFor { preview.string.contains("rule.md") }
        let follow = try XCTUnwrap(
            descendants(NSButton.self, in: view).first { $0.title == workspaceString("Follow-up") })

        try Data("Updated 🦊\nPrivate context".utf8).write(to: draft.url)
        try press(follow)
        try await waitFor { preview.string.contains("Updated 🦊") }
        XCTAssertEqual(follow.title, workspaceString("Follow-up"))

        try press(follow)
        try await waitFor { follow.title == workspaceString("Back") }
        let copy = try XCTUnwrap(
            descendants(NSButton.self, in: view).first { $0.title == workspaceString("Copy Follow-up") })
        try Data("After noon.".utf8).write(to: linked)
        try press(copy)
        try await waitFor { preview.string.contains("rule.md · " + reviewSourceString("changed")) }
        XCTAssertEqual(follow.title, workspaceString("Follow-up"))
        XCTAssertTrue(copy.isHidden)
    }

    func testFollowUpReloadsAfterAnotherWindowDeletesTheReview() async throws {
        _ = NSApplication.shared
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let draft = try request(in: folder, file: "review.md", comment: "Verify this")
        let store = ReviewCheckpointStore(root: folder)
        let saved = try store.capture([draft])
        let workspace = ReviewWorkspace(root: folder, drafts: [draft], checking: true, store: store)
        let view = try XCTUnwrap(workspace.window?.contentView)
        let preview = try XCTUnwrap(descendants(NSTextView.self, in: view).first)
        try press(XCTUnwrap(descendants(NSSegmentedControl.self, in: view).first))
        try await waitFor { preview.string.contains(draft.note.comment) }
        let follow = try XCTUnwrap(
            descendants(NSButton.self, in: view).first { $0.title == workspaceString("Follow-up") })
        try store.delete(saved)
        try press(follow)
        try await waitFor {
            preview.string.contains(
                workspaceString("Prepare a review and copy or export the Markdown to save a comparison point."))
        }
        XCTAssertFalse(preview.string.contains(draft.note.comment))
        XCTAssertTrue(follow.isHidden)
    }

    func testEvidenceEmphasisPreservesSharedPunctuationAndUnicode() {
        let before = "🦊 Keep for 7 days."
        let after = "🦊 Keep for 30 days."
        XCTAssertEqual(ReviewEvidence.changedSpan(in: before, comparedTo: after), (before as NSString).range(of: "7"))
        XCTAssertEqual(ReviewEvidence.changedSpan(in: after, comparedTo: before), (after as NSString).range(of: "30"))
        XCTAssertEqual(ReviewEvidence.changedSpan(in: "👋🏽", comparedTo: "👋").length, "👋🏽".utf16.count)
        XCTAssertEqual(ReviewEvidence.changedSpan(in: "a", comparedTo: "ab").length, 0)
    }

    func testUnavailableEvidenceAndOtherChangesRemainDistinct() {
        for status in [ReviewStatus.uncertain, .removed, .missing, .unchanged, .changed, .other] {
            let item = ReviewEvidence(
                id: UUID(), item: nil, path: "next.md", previousPath: "old.md", status: status,
                line: 1, before: "", after: "", original: nil, current: nil)
            XCTAssertFalse(item.statusTitle.isEmpty)
            let preview = item.preview(response: nil)
            XCTAssertTrue(preview.string.contains("old.md → next.md"))
            for decision in ReviewDecision.allCases {
                XCTAssertFalse(item.label(for: decision).isEmpty)
            }
        }
    }

    func testExportProtectsReviewedActiveAndLinkedDocuments() throws {
        _ = NSApplication.shared
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try request(in: folder, file: "original.md", comment: "Check this")
        let workspace = ReviewWorkspace(root: folder, drafts: [first])
        let active = folder.appendingPathComponent("active.md")
        let alias = folder.appendingPathComponent("alias.md")
        let linked = folder.appendingPathComponent("linked.md")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: first.url)
        try FileManager.default.linkItem(at: first.url, to: linked)
        workspace.activeDocumentURL = active
        for url in [first.url, alias, linked, active] { XCTAssertFalse(workspace.canExport(to: url)) }
        XCTAssertTrue(workspace.canExport(to: folder.appendingPathComponent("feedback.md")))
    }

    func testReopenedHistoryRequestRespectsSingleDocumentScope() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let draft = try request(in: folder, file: "older.md", comment: "Check this")
        let item = ReviewItem(path: "older.md", note: draft.note, range: nil)
        var selection = ReviewSelection(root: folder, drafts: [])
        selection.setResolved(false, for: item, allowNew: false)
        XCTAssertTrue(selection.selected.isEmpty)
        selection.setResolved(false, for: item, allowNew: true)
        XCTAssertEqual(selection.selected.map(\.id), [draft.id])
    }

    func testEmptyReviewShowsGuidanceAndNeverEnablesDelivery() async throws {
        _ = NSApplication.shared
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let workspace = ReviewWorkspace(root: folder, drafts: [], store: .init(root: folder))
        let view = try XCTUnwrap(workspace.window?.contentView)
        let mode = try XCTUnwrap(descendants(NSSegmentedControl.self, in: view).first)
        try press(mode)
        let preview = try XCTUnwrap(descendants(NSTextView.self, in: view).first)
        let copy = try XCTUnwrap(
            descendants(NSButton.self, in: view).first { $0.title == workspaceString("Copy Markdown") })
        XCTAssertFalse(copy.isEnabled)
        XCTAssertTrue(copy.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(preview.string.isEmpty)
        mode.selectedSegment = 1
        try press(mode)
        try await waitFor {
            self.descendants(NSTextField.self, in: view).contains {
                $0.stringValue == workspaceString("No handoffs yet")
            }
        }
        XCTAssertFalse(copy.isEnabled)
        XCTAssertFalse(preview.string.isEmpty)
    }

    func testOverviewGroupsSelectedRequestsWithoutRawSourceOrIDs() throws {
        let first = try draft("guide.md", "Fix the backup example")
        let second = try draft("guide.md", "Keep 30 days", intent: .preserve)
        let third = try draft("README.md", "What is the default?", intent: .question)
        var selection = ReviewSelection(
            root: root,
            drafts: [
                first, third, second, try draft("guide.md", "Private reminder", intent: .note),
            ])
        selection.instructions = ReviewProfile.security.instructions
        let overview = ReviewOverview(selection)
        let body = overview.text.string
        XCTAssertEqual(body.components(separatedBy: "guide.md").count, 2)
        XCTAssertEqual(overview.ranges.count, 3)
        XCTAssertFalse(body.contains("Private"))
        XCTAssertFalse(body.contains(first.id.uuidString))
        XCTAssertTrue(body.contains(try XCTUnwrap(selection.instructions)))
        let range = try XCTUnwrap(overview.ranges[second.id])
        XCTAssertTrue((body as NSString).substring(with: range).contains(second.note.comment))
        selection.toggle(2)
        XCTAssertFalse(ReviewOverview(selection).text.string.contains(second.note.comment))
    }
}
