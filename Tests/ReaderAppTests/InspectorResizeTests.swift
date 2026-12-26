import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class InspectorResizeTests: XCTestCase {
    func testReturningFromEditOnlyReopensTheSameReadingScope() throws {
        _ = NSApplication.shared
        let project = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: project) }
        let file = project.appendingPathComponent("Runbook.md")
        try Data("# Pilot\n\nReturn by 09:00.\n\nNext day at 09:00.".utf8).write(to: file)
        let note = ReviewNote(anchor: .document, comment: "Keep private", isDocument: true)
        try ReviewStore(document: file).update { $0 = [note] }
        let reader = try ReaderWindow(root: project, document: file)
        defer { reader.close() }
        reader.localReview.cancel()
        reader.localReview.ready = { false }
        let window = try XCTUnwrap(reader.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1200, height: 740))
        window.contentView?.layoutSubtreeIfNeeded()
        let sessions = WritingSessions()
        let text = reader.reader.textView
        let question = "Which time zone?"
        let time = (text.string as NSString).range(of: "09:00")
        text.setSelectedRange(time)
        XCTAssertTrue(reader.performShortcut(.ask(question)))
        let original = try XCTUnwrap(reader.activeAssistant)
        XCTAssertTrue(original.isDocked)
        let writer = try sessions.show(MarkdownDraft(contentsOf: file), owner: reader)
        XCTAssertNil(reader.activeAssistant)
        writer.editor.setSelectedRange((writer.editor.string as NSString).range(of: "09:00"))
        reader.editMarkdown(nil)
        let returned = try XCTUnwrap(reader.activeAssistant)
        XCTAssertFalse(original === returned)
        XCTAssertEqual(returned.panel.question.string, question)
        XCTAssertEqual(returned.panel.source.titleOfSelectedItem, assistantString("Selection"))
        XCTAssertTrue(returned.sharedContent.hasSuffix("09:00"))
        XCTAssertEqual(text.selectedRange(), time)
        XCTAssertTrue(window.firstResponder === text)
        // The reader can deliberately switch to Document while the text
        // remains selected. That choice takes precedence over the highlight.
        let scope = returned.panel.source
        scope.selectItem(withTitle: assistantString("Document"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(scope.action), to: scope.target, from: scope))
        returned.panel.question.string = "What does this runbook cover?"
        let retained = try sessions.show(MarkdownDraft(contentsOf: file), owner: reader)
        retained.editor.setSelectedRange((retained.editor.string as NSString).range(of: "09:00"))
        reader.editMarkdown(nil)
        XCTAssertEqual(text.selectedRange(), time)
        let document = try XCTUnwrap(reader.activeAssistant)
        XCTAssertEqual(document.panel.question.string, "What does this runbook cover?")
        XCTAssertEqual(document.panel.source.titleOfSelectedItem, assistantString("Document"))
        XCTAssertTrue(document.sharedContent.contains("# Pilot"))
        document.close()
        XCTAssertTrue(reader.performShortcut(.ask(question)))
        let next = try sessions.show(MarkdownDraft(contentsOf: file), owner: reader)
        next.editor.setSelectedRange((next.editor.string as NSString).range(of: "09:00", options: .backwards))
        reader.editMarkdown(nil)
        XCTAssertEqual(text.selectedRange(), (text.string as NSString).range(of: "09:00", options: .backwards))
        XCTAssertNil(reader.activeAssistant, "Identical words elsewhere do not restore the old scope")
        XCTAssertTrue(reader.performShortcut(.ask("")))
        XCTAssertTrue(try XCTUnwrap(reader.activeAssistant?.unsentQuestion).confirmScope)
        let deselected = try sessions.show(MarkdownDraft(contentsOf: file), owner: reader)
        deselected.editor.setSelectedRange(.init(location: 0, length: 0))
        reader.editMarkdown(nil)
        XCTAssertNil(reader.activeAssistant, "Never broaden the previous selection to the document")
        XCTAssertTrue(reader.performShortcut(.ask("")))
        let privateChat = try XCTUnwrap(reader.activeAssistant)
        let item = try XCTUnwrap(privateChat.panel.scopeMenu.item(withTitle: assistantString("Include Private Notes")))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertNil(privateChat.resumeReadingScope)
        privateChat.panel.question.string = "Question about the private note"
        _ = try sessions.show(MarkdownDraft(contentsOf: file), owner: reader)
        XCTAssertNil(reader.activeAssistant)
        reader.editMarkdown(nil)
        XCTAssertNil(reader.activeAssistant)
        XCTAssertTrue(reader.performShortcut(.ask("")))
        XCTAssertEqual(reader.activeAssistant?.panel.question.string, "")
        XCTAssertFalse(try XCTUnwrap(reader.activeAssistant?.sharedContent).contains(note.comment))
    }

    func testInspectorKeepsSelectionAndWidthAroundExploreAndEdit() async throws {
        _ = NSApplication.shared
        let project = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("Atlas", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project.deletingLastPathComponent()) }
        let samples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas/product")
        for name in ["clarity.md", "settings.md"] {
            try FileManager.default.copyItem(
                at: samples.appendingPathComponent(name), to: project.appendingPathComponent(name))
        }
        let file = project.appendingPathComponent("clarity.md")
        #if !APP_STORE
            let git = GitInspection()
            let current = try String(contentsOf: file, encoding: .utf8)
            let previous = current.replacingOccurrences(
                of: "request timeout to 30.", with: "request timeout to 20 seconds.")
            try Data(previous.utf8).write(to: file)
            _ = try git.run(["init", "-q", "--template="], in: project)
            _ = try git.run(["add", "."], in: project)
            _ = try git.run(
                [
                    "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm",
                    "Pilot instructions",
                ],
                in: project)
            try Data(current.utf8).write(to: file)
        #endif
        let note = ReviewNote(
            anchor: .document, comment: "Is the timeout in seconds or milliseconds?", intent: .question,
            isDocument: true)
        try ReviewStore(document: file).update { $0 = [note] }
        let reader = try ReaderWindow(root: project, document: file)
        defer { reader.close() }
        reader.localReview.cancel()
        reader.localReview.ready = { false }
        let window = try XCTUnwrap(reader.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1200, height: 740))
        window.appearance = NSAppearance(named: .aqua)
        let controller = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let inspector = try XCTUnwrap(controller.splitViewItems[2].viewController as? ContentsSidebar)
        let notes = try XCTUnwrap(controller.splitViewItems[0].viewController as? ReviewSidebar)
        let tabs = try XCTUnwrap(inspector.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        let panes = controller.splitView
        func select(_ index: Int) throws {
            tabs.selectedSegment = index
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(tabs.action), to: tabs.target, from: tabs))
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(tabs.selectedSegment, index)
        }
        func resize(_ width: CGFloat) {
            window.contentView?.layoutSubtreeIfNeeded()
            panes.setPosition(panes.bounds.maxX - width, ofDividerAt: 1)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(inspector.view.bounds.width, width, accuracy: 1)
        }
        resize(445)
        // A capture should show the loaded inspector. Keep the local wait out
        // of ordinary navigation tests, which deliberately switch while loading.
        func capture(_ name: String, ready: () -> Bool = { true }) async throws {
            guard ProcessInfo.processInfo.environment["MD_EXPLORE_CAPTURE"] != nil else { return }
            for _ in 0..<600 where !ready() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(ready(), name)
            try await captureExploreWindow(window, named: "inspector-" + name)
        }
        try await capture("outline")
        try select(1)
        notes.selectSilently(note.id)
        XCTAssertEqual(notes.selectedNote, note)
        try await capture("notes")
        try select(2)
        let chat = try XCTUnwrap(reader.activeAssistant)
        XCTAssertEqual(inspector.view.bounds.width, 445, accuracy: 1)
        chat.panel.question.string = "How do I start the pilot?"
        try await capture("assistant") { chat.panel.ready }
        try select(1)
        XCTAssertEqual(inspector.view.bounds.width, 445, accuracy: 1)
        let text = reader.reader.textView
        let selection = (text.string as NSString).range(of: "Set the request timeout to 30.")
        XCTAssertNotEqual(selection.location, NSNotFound)
        text.setSelectedRange(selection)
        reader.enterExploreMode(nil)
        let list = try XCTUnwrap(reader.relatedPassages.list)
        XCTAssertTrue(inspector.showsDiscovery)
        XCTAssertFalse(tabs.isHidden)
        XCTAssertEqual(tabs.selectedSegment, 2)
        XCTAssertNil(notes.selectedNote)
        try await capture("explore") { list.rows.count > 1 }
        XCTAssertEqual(inspector.view.bounds.width, 445, accuracy: 1)
        let investigation = reader.relatedPassages.investigationIdentity
        for tab in [0, 1, 2] {
            try select(tab)
            XCTAssertTrue(reader.exploreActive)
            XCTAssertTrue(reader.relatedPassages.investigationIdentity === investigation)
            XCTAssertTrue(reader.relatedPassages.list === list)
            XCTAssertEqual(inspector.discoveryVisible, tab == 2)
            XCTAssertEqual(list.view.window === window, tab == 2)
            XCTAssertEqual(inspector.view.bounds.width, 445, accuracy: 1)
        }
        list.dismiss?()
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(inspector.view.bounds.width, 445, accuracy: 1)
        XCTAssertFalse(tabs.isHidden)
        XCTAssertEqual(tabs.selectedSegment, 1)
        XCTAssertEqual(notes.selectedNote, note)
        XCTAssertEqual(chat.panel.question.string, "How do I start the pilot?")
        resize(180)
        window.appearance = NSAppearance(named: .darkAqua)
        try await capture("compact")
        XCTAssertTrue(reader.relatedPassages.hasWorkspace)
        XCTAssertTrue(inspector.view.bounds.contains(tabs.frame))
        resize(445)
        let sessions = WritingSessions()
        _ = try sessions.show(MarkdownDraft(contentsOf: file), owner: reader)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(inspector.isEditingDocument)
        XCTAssertEqual(tabs.selectedSegment, 1)
        XCTAssertEqual(inspector.view.bounds.width, 445, accuracy: 1)
        try await capture("edit")
        reader.editMarkdown(nil)
        XCTAssertEqual(notes.selectedNote, note)
        #if !APP_STORE
            reader.toggleChanges(nil)
            for _ in 0..<300 where !reader.comparison.isReady { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(reader.comparison.isReady)
            XCTAssertEqual(tabs.selectedSegment, 2)
            XCTAssertEqual(inspector.view.bounds.width, 445, accuracy: 1)
            try await capture("compare") { reader.activeAssistant?.panel.ready == true }
            reader.toggleChanges(nil)
            XCTAssertEqual(tabs.selectedSegment, 1)
            XCTAssertEqual(inspector.view.bounds.width, 445, accuracy: 1)
        #endif
    }

    func testExploreWithoutSelectionSharesTheDocumentChatAndReturnsToNotes() throws {
        let project = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: project) }
        let file = project.appendingPathComponent("Morning.md")
        try "# Opening\n\nRead the [roster](staff.md).".write(to: file, atomically: true, encoding: .utf8)
        try "Meet at the desk.".write(to: project.appendingPathComponent("staff.md"), atomically: true, encoding: .utf8)
        let reader = try ReaderWindow(root: project, document: file)
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        window.setContentSize(NSSize(width: 1200, height: 740))
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let inspector = try XCTUnwrap(split.splitViewItems[2].viewController as? ContentsSidebar)
        reader.openAssistant(automatic: false)
        let assistant = try XCTUnwrap(reader.activeAssistant)
        let question = assistant.panel.question
        question.string = "Who opens today?"
        inspector.showNotes()
        reader.reader.textView.setSelectedRange(NSRange(location: 0, length: 0))
        reader.enterExploreMode(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(inspector.discoveryVisible)
        XCTAssertTrue(question.window === window)
        XCTAssertTrue(reader.activeAssistant === assistant)
        inspector.showOutline()
        XCTAssertNil(question.window)
        inspector.revealDiscovery()
        XCTAssertTrue(question.window === window)
        XCTAssertEqual(question.string, "Who opens today?")
        reader.leaveExploreMode()
        XCTAssertTrue(inspector.showsNotes)
        inspector.showChat()
        XCTAssertTrue(question.window === window)
        XCTAssertEqual(question.string, "Who opens today?")
        question.string = ""
    }

    func testDividerAndIndependentNavigationAndChatWidths() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Guide.md")
        try Data("# Quick Start\n\nRead this first.".utf8).write(to: url)
        let reader = try ReaderWindow(root: folder, document: url)
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        window.setContentSize(NSSize(width: 1200, height: 700))
        let controller = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let panes = controller.splitView
        let inspector = controller.splitViewItems[2]
        let sidebar = try XCTUnwrap(inspector.viewController as? ContentsSidebar)
        window.contentView?.layoutSubtreeIfNeeded()
        let files = controller.splitViewItems[0].viewController.view
        let review = try XCTUnwrap(controller.splitViewItems[0].viewController as? ReviewSidebar)
        panes.setPosition(240, ofDividerAt: 0)
        window.contentView?.layoutSubtreeIfNeeded()
        let filesWidth = files.frame.width

        func checkWidth(_ width: CGFloat, line: UInt = #line) {
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertFalse(inspector.isCollapsed, line: line)
            XCTAssertEqual(sidebar.view.frame.width, width, accuracy: 1, line: line)
            XCTAssertEqual(files.frame.width, filesWidth, accuracy: 1, line: line)
            if sidebar.showsNotes {
                XCTAssertFalse(review.notesView.isHiddenOrHasHiddenAncestor, line: line)
                XCTAssertEqual(review.notesView.frame.width, width, accuracy: 1, line: line)
            }
            XCTAssertGreaterThanOrEqual(
                controller.splitViewItems[1].viewController.view.frame.width,
                controller.splitViewItems[1].minimumThickness, line: line)
        }
        func resize(to width: CGFloat, line: UInt = #line) {
            panes.setPosition(panes.bounds.maxX - width, ofDividerAt: 1)
            checkWidth(width, line: line)
        }

        resize(to: 460)
        let divider = panes.arrangedSubviews[1].frame.maxX
        for offset in [-4, 4] {
            let point = NSPoint(x: divider + CGFloat(offset), y: panes.bounds.midY)
            XCTAssertTrue(panes.hitTest(panes.convert(point, to: panes.superview)) === panes)
        }
        resize(to: 225)
        XCTAssertTrue(reader.performShortcut(.ask("")))
        XCTAssertTrue(sidebar.showsChat)
        resize(to: 510)
        window.setContentSize(NSSize(width: 1200, height: 680))
        window.contentView?.layoutSubtreeIfNeeded()
        checkWidth(510)
        sidebar.showNotes()
        XCTAssertTrue(sidebar.showsNotes)
        checkWidth(225)
        resize(to: 460)
        resize(to: 180)
        resize(to: 315)
        window.setContentSize(NSSize(width: 1060, height: 650))
        resize(to: 250)
        window.setContentSize(NSSize(width: 1200, height: 700))
        resize(to: 315)
        // Repeated tab switches must not accumulate divider-width offsets.
        for _ in 0..<3 {
            sidebar.showChat()
            checkWidth(510)
            sidebar.showChat()
            checkWidth(510)
            sidebar.showOutline()
            checkWidth(315)
        }
        // A wide Chat preference must fit around Files in a narrower window.
        window.setContentSize(NSSize(width: 1000, height: 650))
        window.contentView?.layoutSubtreeIfNeeded()
        let document = controller.splitViewItems[1]
        let spare = document.viewController.view.frame.width - document.minimumThickness
        let maximumChat = sidebar.view.frame.width + spare
        XCTAssertLessThan(maximumChat, 510)
        sidebar.showChat()
        checkWidth(maximumChat)
        XCTAssertEqual(document.viewController.view.frame.width, document.minimumThickness, accuracy: 1)
        sidebar.showNotes()
        checkWidth(315)
        window.setContentSize(NSSize(width: 1200, height: 700))
        window.contentView?.layoutSubtreeIfNeeded()
        sidebar.showChat()
        checkWidth(510)
        sidebar.showNotes()
        checkWidth(315)
        resize(to: 285)
        reader.activeAssistant?.close()
        checkWidth(285)

        // If even the minimum Chat width would squeeze Files, keep the panes in place.
        window.setContentSize(NSSize(width: 960, height: 650))
        panes.setPosition(340, ofDividerAt: 0)
        window.contentView?.layoutSubtreeIfNeeded()
        let before = panes.arrangedSubviews.map(\.frame.width)
        XCTAssertTrue(reader.performShortcut(.ask("Which step?")))
        let chat = try XCTUnwrap(reader.activeAssistant)
        defer { chat.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(chat.isDocked)
        XCTAssertTrue(chat.panel.parent === window)
        XCTAssertEqual(chat.panel.question.string, "Which step?")
        XCTAssertTrue(sidebar.showsNotes)
        XCTAssertEqual(panes.arrangedSubviews.map(\.frame.width), before)
    }
}
