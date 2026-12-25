import AppKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
func captureExploreWindow(_ window: NSWindow, named name: String) async throws {
    guard let path = ProcessInfo.processInfo.environment["MD_EXPLORE_CAPTURE"], !path.isEmpty else { return }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    if let appearance = ProcessInfo.processInfo.environment["MD_EXPLORE_APPEARANCE"] {
        window.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
    }
    window.makeKeyAndOrderFront(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(500))
    if ProcessInfo.processInfo.environment["MD_EXPLORE_CONTENT_ONLY"] == "1" {
        // Inspect mounted AppKit views without requiring Screen Recording.
        // The compositor's glass and selected text can be transparent here.
        func capture(_ view: NSView, suffix: String) throws {
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            // Detached system materials cache with an empty backdrop. Use the
            // actual window color behind transparent pixels so labels stay legible.
            if let context = NSGraphicsContext(bitmapImageRep: bitmap) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                view.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    NSRect(origin: .zero, size: bitmap.size).fill(using: .destinationOver)
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: folder.appendingPathComponent(name + suffix + ".png"))
        }
        try capture(XCTUnwrap(window.contentView), suffix: "-content")
        if let titlebar = window.standardWindowButton(.closeButton)?.superview, !titlebar.bounds.isEmpty {
            try capture(titlebar, suffix: "-titlebar")
        }
        return
    }
    let shot = Process()
    shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    shot.arguments = [
        "-x", "-o", "-l", String(window.windowNumber), folder.appendingPathComponent(name + ".png").path,
    ]
    try shot.run()
    shot.waitUntilExit()
    XCTAssertEqual(shot.terminationStatus, 0)
}

@MainActor
func captureAlert(_ alert: NSAlert, named name: String) async throws {
    guard ProcessInfo.processInfo.environment["MD_EXPLORE_CAPTURE"]?.isEmpty == false else { return }
    alert.layout()
    defer { alert.window.orderOut(nil) }
    try await captureExploreWindow(alert.window, named: name)
}

@MainActor
func exploreControl(_ owner: ReaderWindow) throws -> NSToolbarItem {
    try XCTUnwrap(owner.window?.toolbar?.items.first { $0.itemIdentifier == ReaderToolbar.exploreID })
}

@MainActor
func toggleExplore(_ owner: ReaderWindow) throws {
    let item = try exploreControl(owner)
    XCTAssertFalse(item.isHidden)
    XCTAssertTrue(item.isEnabled)
    XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    owner.window?.contentView?.layoutSubtreeIfNeeded()
}

@MainActor
final class ExploreToolbarTests: XCTestCase {
    private let phrase = "Collect the audience survey after the evening performance."

    private func reader(folderAccess: Bool) throws -> ReaderWindow {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a macOS desktop")
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Venue.md")
        try Data("# Venue\n\n\(phrase)\n".utf8).write(to: file)
        let owner = try folderAccess ? ReaderWindow(root: folder, document: file) : ReaderWindow(url: file)
        owner.localReview.cancel()
        owner.localReview.ready = { false }

        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1490, height: 820))
        owner.showWindow(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return owner
    }

    private func picker(_ owner: ReaderWindow) throws -> NSToolbarItemGroup {
        try XCTUnwrap(
            owner.window?.toolbar?.items.first {
                $0.itemIdentifier.rawValue == "compareDocument"
            } as? NSToolbarItemGroup)
    }

    private func select(_ index: Int, in group: NSToolbarItemGroup) throws {
        group.selectedIndex = index
        let action = try XCTUnwrap(group.action)
        XCTAssertTrue(NSApp.sendAction(action, to: group.target, from: group))
    }

    private func showsHint(in view: NSView) -> Bool {
        guard !view.isHiddenOrHasHiddenAncestor else { return false }
        if let field = view as? NSTextField, field.stringValue == passageString("choosePassage"),
            !field.visibleRect.isEmpty
        {
            return true
        }
        return view.subviews.contains { showsHint(in: $0) }
    }

    func testExploreBeforeSelectingTextDoesNotPinAnArbitraryPassage() async throws {
        let owner = try reader(folderAccess: true)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        let group = try picker(owner)
        owner.reader.textView.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertTrue(try exploreControl(owner).isEnabled)
        try toggleExplore(owner)
        XCTAssertTrue(owner.exploreActive)
        XCTAssertEqual(group.selectedIndex, 0)
        XCTAssertFalse(owner.relatedPassages.hasWorkspace)
        XCTAssertFalse(owner.relatedPassages.chat?.hasConversation == true)
        let list = try XCTUnwrap(owner.relatedPassages.list)
        for _ in 0..<300 {
            window.contentView?.layoutSubtreeIfNeeded()
            if showsHint(in: list.view) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await captureExploreWindow(window, named: "explore-toolbar-start")
        XCTAssertTrue(showsHint(in: list.view))
        let assistant = try XCTUnwrap(owner.activeAssistant)
        let field = assistant.panel.question
        XCTAssertTrue(field.window === window)
        XCTAssertFalse(field.visibleRect.isEmpty)
        XCTAssertFalse(field.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(assistant.canReplaceDraft)
        try select(0, in: group)
        XCTAssertTrue(owner.exploreActive)
        try toggleExplore(owner)
        XCTAssertFalse(owner.exploreActive)
        XCTAssertEqual(group.selectedIndex, 0)
        XCTAssertFalse(owner.relatedPassages.hasWorkspace)
    }

    func testModeFollowsExplicitFolderAccessInTheSameTab() throws {
        let owner = try reader(folderAccess: false)
        defer { owner.close() }
        let basic =
            [guidanceString("Read"), localized("Edit")]
            + (ReaderDistribution.current.supportsExternalTools ? [guidanceString("Compare")] : [])
        XCTAssertEqual(try picker(owner).subitems.map(\.label), basic)
        XCTAssertTrue(try exploreControl(owner).isHidden)
        owner.openedProjectRoot = try XCTUnwrap(owner.documentURL).deletingLastPathComponent()
        owner.folderAccessChanged()
        XCTAssertEqual(try picker(owner).subitems.map(\.label), basic)
        XCTAssertFalse(try exploreControl(owner).isHidden)
        XCTAssertEqual(try picker(owner).selectedIndex, 0)
        owner.openedProjectRoot = nil
        XCTAssertTrue(try exploreControl(owner).isHidden)
        XCTAssertEqual(try picker(owner).subitems.map(\.label), basic)
        XCTAssertFalse(owner.exploreActive)
    }

    func testReturningToEditKeepsUnsavedTextAndSelection() throws {
        let owner = try reader(folderAccess: true)
        defer { owner.close() }
        let document = try XCTUnwrap(owner.documentURL)
        let saved = try Data(contentsOf: document)
        let sessions = WritingSessions()
        let writer = try sessions.show(MarkdownDraft(contentsOf: document), owner: owner)
        let text = writer.editor
        let range = NSRange(try XCTUnwrap(text.string.range(of: phrase)), in: text.string)
        let draft = "Post the survey at the exit."
        XCTAssertTrue(text.insertLiteral(draft, replacing: range))
        let selection = NSRange(try XCTUnwrap(text.string.range(of: draft)), in: text.string)
        text.setSelectedRange(selection)
        let group = try picker(owner)
        XCTAssertEqual(group.selectedIndex, 1)
        try toggleExplore(owner)
        XCTAssertTrue(owner.exploreActive)
        XCTAssertEqual(group.selectedIndex, 1)
        try toggleExplore(owner)
        XCTAssertEqual(group.selectedIndex, 1)
        XCTAssertFalse(owner.exploreActive)
        XCTAssertTrue(owner.writer === writer)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertTrue(text.string.contains(draft))
        XCTAssertEqual(text.selectedRange(), selection)
        XCTAssertEqual(try Data(contentsOf: document), saved)
        XCTAssertNil(owner.window?.attachedSheet)
    }

    #if !APP_STORE
        func testResumeKeepsQuestionWhenTextChangedAndExplicitReplacementCanBeCancelled() async throws {
            let owner = try reader(folderAccess: true)
            defer { owner.close() }
            try prepareExploreProvider(owner)
            owner.relatedPassages.chatServices.confirm = { _, _ in .cancel }
            let window = try XCTUnwrap(owner.window)
            let modes = try picker(owner)
            let text = owner.reader.textView
            text.setSelectedRange((text.string as NSString).range(of: phrase))
            XCTAssertTrue(window.makeFirstResponder(text))
            try toggleExplore(owner)
            let controller = owner.relatedPassages
            for _ in 0..<300 where controller.chat?.assistant.panel.ready != true {
                try await Task.sleep(for: .milliseconds(10))
            }
            let chat = try XCTUnwrap(controller.chat)
            let question = "When does the audience leave?"
            XCTAssertTrue(chat.assistant.prepareDraft(question))
            let composer = chat.assistant.panel.question
            XCTAssertTrue(window.makeFirstResponder(composer))
            composer.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            XCTAssertFalse(owner.exploreActive)
            XCTAssertTrue(controller.hasWorkspace)
            XCTAssertEqual(composer.string, question)
            try select(0, in: modes)
            let menu = NSMenu()
            owner.populateReviewMenu(menu)
            let resume = try XCTUnwrap(menu.items.first { $0.action == #selector(ReaderWindow.resumeExploration(_:)) })
            XCTAssertEqual(resume.keyEquivalent, "e")
            XCTAssertEqual(resume.keyEquivalentModifierMask, [.command, .option])
            XCTAssertFalse(menu.items.contains { $0.action == #selector(ReaderWindow.showRelatedPassages(_:)) })
            let different = (text.string as NSString).range(of: "Venue")
            text.setSelectedRange(different)
            XCTAssertTrue(window.makeFirstResponder(text))
            try toggleExplore(owner)
            XCTAssertNil(window.attachedSheet)
            XCTAssertTrue(controller.chat === chat)
            XCTAssertEqual(chat.assistant.panel.question.string, question)
            XCTAssertEqual(text.selectedRange(), different)
            let list = try XCTUnwrap(controller.list)
            try select(0, in: modes)
            XCTAssertTrue(controller.list === list)
            try toggleExplore(owner)

            // An explicit passage action is the only gesture here that can replace the draft.
            owner.populateReviewMenu(menu)
            let action = try XCTUnwrap(
                menu.items.first { $0.action == #selector(ReaderWindow.showRelatedPassages(_:)) })
            XCTAssertEqual(action.title, passageString("exploreSelection"))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(action.action), to: action.target, from: action))
            let sheet = try XCTUnwrap(window.attachedSheet)
            func buttons(_ view: NSView) -> [NSButton] {
                if let button = view as? NSButton { return [button] }
                return view.subviews.flatMap(buttons)
            }
            let actions = buttons(try XCTUnwrap(sheet.contentView))
            let cancel = try XCTUnwrap(actions.first { $0.title == reviewString("Cancel") })
            let replace = try XCTUnwrap(actions.first { $0.title == passageString("start") })
            XCTAssertTrue(replace.hasDestructiveAction)
            XCTAssertNotEqual(replace.keyEquivalent, "\r")
            XCTAssertEqual(cancel.keyEquivalent, "\u{1b}")
            cancel.performClick(nil)
            for _ in 0..<300 where window.attachedSheet != nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(window.attachedSheet)
            XCTAssertTrue(controller.chat === chat)
            XCTAssertEqual(chat.assistant.panel.question.string, question)
            XCTAssertEqual(text.selectedRange(), different)

            owner.showRelatedPassages(nil)
            let confirmation = try XCTUnwrap(window.attachedSheet?.contentView)
            try XCTUnwrap(buttons(confirmation).first { $0.title == passageString("start") }).performClick(nil)
            for _ in 0..<300 where controller.chat === chat || controller.chat?.assistant.panel.ready != true {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(window.attachedSheet)
            XCTAssertTrue(owner.exploreActive)
            XCTAssertFalse(controller.chat === chat)
            XCTAssertEqual(controller.list?.rows.first?.quote, "Venue")
            XCTAssertFalse(controller.chat?.hasConversation == true)
        }
    #endif

    func testExploreSelectionSurvivesResizeAndReturnsToTheSameReader() async throws {
        let owner = try reader(folderAccess: true)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        split.splitViewItems.first?.isCollapsed = true
        let group = try picker(owner)
        XCTAssertEqual(group.subitems.count, ReaderDistribution.current.supportsExternalTools ? 3 : 2)
        window.setContentSize(NSSize(width: 520, height: 620))
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        XCTAssertEqual(group.controlRepresentation, .collapsed)
        XCTAssertEqual(try exploreControl(owner).image?.accessibilityDescription, passageString("related"))
        try await captureExploreWindow(window, named: "explore-toolbar-minimum")
        window.setContentSize(NSSize(width: 1490, height: 820))
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        let text = owner.reader.textView
        let range = NSRange(try XCTUnwrap(text.string.range(of: phrase)), in: text.string)
        text.setSelectedRange(range)
        owner.reader.revealRange(range)
        XCTAssertTrue(window.makeFirstResponder(text))
        owner.reader.finishSelection()

        XCTAssertTrue(try exploreControl(owner).isEnabled)
        XCTAssertEqual(try exploreControl(owner).toolTip, passageString("related"))
        let toolbar = try XCTUnwrap(window.toolbar)
        let assistant = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "askAssistant" })
        let find = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "findInDocument" })
        let destinations = try XCTUnwrap(
            toolbar.items.first { $0.itemIdentifier == ReaderToolbar.workspaceID } as? NSToolbarItemGroup)
        XCTAssertFalse(destinations.isHidden)
        XCTAssertFalse(assistant.isHidden)
        try toggleExplore(owner)
        XCTAssertTrue(owner.exploreActive)
        XCTAssertEqual(group.selectedIndex, 0)
        XCTAssertFalse(owner.comparison.isActive)
        XCTAssertTrue(assistant.isHidden)
        XCTAssertFalse(find.isHidden)
        XCTAssertFalse(destinations.isHidden)
        XCTAssertEqual(destinations.selectedIndex, 0)
        XCTAssertNil(owner.writer)
        try await captureExploreWindow(window, named: "explore-toolbar-selected")
        window.setContentSize(NSSize(width: 835, height: 620))
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        XCTAssertEqual(group.controlRepresentation, .expanded)
        XCTAssertTrue(group.subitems.allSatisfy { $0.image != nil && $0.title.isEmpty && !$0.label.isEmpty })
        XCTAssertEqual(group.selectedIndex, 0)
        try await captureExploreWindow(window, named: "explore-toolbar-compact")
        let titlebar = try XCTUnwrap(window.standardWindowButton(.closeButton)?.superview)
        func mountedControls(_ root: NSView) -> [NSView] {
            if root.isHiddenOrHasHiddenAncestor || root.visibleRect.isEmpty { return [] }
            if root is NSSegmentedControl || root.accessibilityRole() == .button { return [root] }
            return root.subviews.flatMap(mountedControls)
        }
        let controls = mountedControls(titlebar)
        let modes = controls.compactMap { $0 as? NSSegmentedControl }
        XCTAssertFalse(modes.isEmpty)
        let exploreLabel = try exploreControl(owner).label
        let labels = [exploreLabel, reviewString("Add Comment")]
        let actions = controls.filter { labels.contains($0.accessibilityLabel() ?? "") }
        XCTAssertTrue(actions.contains { $0.accessibilityLabel() == exploreLabel })
        for action in actions {
            let frame = action.convert(action.bounds, to: titlebar)
            for mode in modes {
                let picker = mode.convert(mode.bounds, to: titlebar)
                XCTAssertFalse(frame.intersects(picker), "\(action.accessibilityLabel() ?? "") \(frame) over \(picker)")
            }
        }
        window.setContentSize(NSSize(width: 1490, height: 820))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(group.controlRepresentation, .expanded)
        XCTAssertEqual(try exploreControl(owner).label, passageString("close"))
        XCTAssertEqual(group.selectedIndex, 0)
        try select(0, in: group)
        XCTAssertTrue(owner.exploreActive)
        try toggleExplore(owner)
        XCTAssertFalse(owner.exploreActive)
        XCTAssertEqual(group.selectedIndex, 0)
        XCTAssertEqual(text.selectedRange(), range)
        XCTAssertFalse(assistant.isHidden)
        XCTAssertEqual(destinations.selectedIndex, 0)
        XCTAssertTrue(owner.relatedPassages.hasWorkspace)
        try toggleExplore(owner)
        XCTAssertTrue(owner.exploreActive)
        XCTAssertEqual(group.selectedIndex, 0)
    }
}
