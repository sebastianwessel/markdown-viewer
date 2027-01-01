import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class DocumentToolbarTests: XCTestCase {
    func testComparisonHeaderWrapsForTheWiderRevisionWithoutChangingTheNavigationCenter() {
        _ = NSApplication.shared
        let controls = NSView()
        let header = ComparisonHeader(path: nil, controls: controls)
        let prior = NSTextField(labelWithString: "Version précédemment publiée")
        let current = NSTextField(labelWithString: "Actuel")
        let first = NSSegmentedControl()
        let second = NSSegmentedControl()
        for view in [prior, first, current, second] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        header.installRevisions(prior, first, current, second)
        header.showControls(true, split: true)
        func arrange(width: CGFloat) -> CGFloat {
            header.updateLayout(for: width, split: true)
            let height = header.fittingSize.height
            header.setFrameSize(NSSize(width: width, height: height))
            header.layoutSubtreeIfNeeded()
            let center = controls.convert(controls.bounds, to: header).midX
            XCTAssertEqual(center, header.bounds.midX, accuracy: 1)
            XCTAssertGreaterThanOrEqual(prior.frame.width, prior.intrinsicContentSize.width)
            return height
        }
        let wide = arrange(width: 1100)
        XCTAssertGreaterThan(arrange(width: 600), wide)
        XCTAssertEqual(arrange(width: 1100), wide)
        prior.stringValue = "Hier"
        header.updateRevisionSizes()
        XCTAssertEqual(arrange(width: 600), wide)
        for showNavigation in [true, false] {
            header.showControls(showNavigation, split: false)
            XCTAssertFalse(first.isDescendant(of: header))
            XCTAssertFalse(second.isDescendant(of: header))
            header.showControls(true, split: true)
            XCTAssertTrue(first.isDescendant(of: header))
            XCTAssertTrue(second.isDescendant(of: header))
            XCTAssertEqual(arrange(width: 600), wide)
        }
    }

    func testMainMenuFollowsTheWriterAndUpdatesLiveSourceControls() throws {
        _ = NSApplication.shared
        let services = NSApp.servicesMenu
        let windows = NSApp.windowsMenu
        let help = NSApp.helpMenu
        defer {
            NSApp.servicesMenu = services
            NSApp.windowsMenu = windows
            NSApp.helpMenu = help
        }
        let app = Application()
        let menu = app.makeMenu()
        let file = try XCTUnwrap(menu.item(withTitle: localized("File"))?.submenu)
        let view = try XCTUnwrap(menu.item(withTitle: localized("View"))?.submenu)
        let save = try XCTUnwrap(file.items.first { $0.action == #selector(WritingWindow.saveMarkdown(_:)) })
        let source = try XCTUnwrap(view.items.first { $0.action == #selector(WritingWindow.toggleSource(_:)) })
        let format = try XCTUnwrap(menu.item(withTitle: writingString("format")))
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Field-Notes.md")
        let owner = try ReaderWindow(url: url)
        defer { owner.close() }
        app.updateDocumentMenus(for: owner)
        XCTAssertTrue(save.isHidden && source.isHidden && format.isHidden)
        XCTAssertEqual(save.keyEquivalent, "s")
        XCTAssertEqual(source.keyEquivalent, "r")
        XCTAssertEqual(source.keyEquivalentModifierMask, [.shift, .command])
        let raw = try XCTUnwrap(view.items.first { $0.action == #selector(ReaderWindow.showRawComparison(_:)) })
        XCTAssertTrue(raw.isHidden)
        XCTAssertFalse(
            try XCTUnwrap(view.items.first { $0.action == #selector(ReaderWindow.toggleChanges(_:)) }).isHidden)
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: url), owner: owner)
        app.updateDocumentMenus(for: owner)
        XCTAssertFalse(save.isHidden || source.isHidden || format.isHidden)
        XCTAssertTrue(save.target === writer)
        XCTAssertTrue(source.target === writer)
        let mode = owner.fileBar.style
        for live in [true, false, true] {
            if live != writer.live {
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(source.action), to: source.target, from: source))
            }
            XCTAssertTrue(writer.validateMenuItem(source))
            XCTAssertEqual(source.title, writingString(live ? "sourceMode" : "liveMode"))
            XCTAssertEqual(mode.selectedSegment, live ? 0 : 1)
        }
        let go = try XCTUnwrap(menu.item(withTitle: localized("Go"))?.submenu)
        let comments = try XCTUnwrap(go.item(withTitle: ReaderWorkspaceDestination.comments.title))
        let work = try XCTUnwrap(go.item(withTitle: ReaderWorkspaceDestination.work.title))
        XCTAssertFalse(comments.isHidden)
        XCTAssertEqual(comments.keyEquivalent, "2")
        XCTAssertEqual(work.keyEquivalent, "1")
        XCTAssertEqual(comments.keyEquivalentModifierMask, [.control, .command])
        XCTAssertEqual(work.keyEquivalentModifierMask, [.control, .command])
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(comments.action), to: comments.target, from: comments))
        app.updateDocumentMenus(for: owner)
        XCTAssertEqual(owner.workspaceDestination, .comments)
        XCTAssertEqual(comments.state, .on)
        XCTAssertTrue(save.isHidden && source.isHidden && format.isHidden)
        XCTAssertNil(save.target)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(work.action), to: work.target, from: work))
        app.updateDocumentMenus(for: owner)
        XCTAssertEqual(owner.workspaceDestination, .work)
        XCTAssertEqual(work.state, .on)
        XCTAssertTrue(save.target === writer)
        XCTAssertTrue(owner.writer === writer)
        owner.editMarkdown(nil)
        app.updateDocumentMenus(for: owner)
        XCTAssertTrue(save.isHidden && source.isHidden && format.isHidden)
        XCTAssertNil(save.target)
    }

    func testFindPlaceholderFitsBetweenTheNativeButtonsAndKeepsItsSpokenName() throws {
        _ = NSApplication.shared
        let toolbar = DocumentFindToolbar { nil }
        let item = toolbar.makeItem(identifier: ReaderToolbar.findID)
        let field = item.searchField
        let cell = try XCTUnwrap(field.cell as? NSSearchFieldCell)
        let title = localized("toolbar.find")
        // A detached toolbar item forces icon width. Lay out its real search
        // field separately to exercise the intermediate and preferred sizes.
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 208, height: 36))
        container.addSubview(field)
        field.translatesAutoresizingMaskIntoConstraints = true
        for width in [CGFloat(208), 160, 132, 208] {
            field.frame = NSRect(x: 0, y: 0, width: width, height: 36)
            field.needsLayout = true
            field.layoutSubtreeIfNeeded()
            let placeholder = try XCTUnwrap(field.placeholderString)
            let font = NSFont.systemFont(ofSize: field.font?.pointSize ?? NSFont.systemFontSize, weight: .semibold)
            let room = cell.searchTextRect(forBounds: field.bounds).width
            XCTAssertFalse(placeholder.isEmpty)
            XCTAssertLessThanOrEqual((placeholder as NSString).size(withAttributes: [.font: font]).width, room)
            if (title as NSString).size(withAttributes: [.font: font]).width + ReaderChrome.gap < room {
                XCTAssertEqual(placeholder, title)
            }
            XCTAssertEqual(field.accessibilityLabel(), title)
            XCTAssertEqual(item.toolTip, title + " (⌘F)")
        }
    }

    func testFindFieldUsesOnlySpaceLeftByTheQueryAndResetsPendingStatus() async throws {
        _ = NSApplication.shared
        let text = NSTextView()
        text.string = "Presentation release management team, Presentation release management team"
        let toolbar = DocumentFindToolbar { text }
        let item = toolbar.makeItem(identifier: .init("find"))
        let field = item.searchField
        let cell = try XCTUnwrap(field.cell as? NSSearchFieldCell)
        let bounds = NSRect(x: 0, y: 0, width: 208, height: 36)
        func search(_ query: String, matching: Bool) async throws -> CGFloat {
            field.stringValue = query
            toolbar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            XCTAssertNil(field.toolTip)
            XCTAssertNil(field.accessibilityHelp())
            let available = cell.searchTextRect(forBounds: bounds).width
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(field.action), to: field.target, from: field))
            for _ in 0..<100 where field.toolTip == nil { try await Task.sleep(for: .milliseconds(10)) }
            let status = matching ? String(format: localized("toolbar.findCount"), 1, 2) : localized("toolbar.noMatch")
            XCTAssertEqual(field.toolTip, status)
            XCTAssertEqual(field.accessibilityHelp(), status)
            return available - cell.searchTextRect(forBounds: bounds).width
        }
        let short = try await search("Pre", matching: true)
        XCTAssertGreaterThan(short, 0)
        XCTAssertLessThan(short, bounds.width / 4)
        let long = try await search("Presentation release management team", matching: true)
        XCTAssertEqual(long, 0)
        let miss = try await search("Missing", matching: false)
        XCTAssertGreaterThan(miss, 0)
        XCTAssertEqual(
            text.selectedRange(), (text.string as NSString).range(of: "Presentation release management team"))
    }

    func testBackgroundRefreshKeepsTheSearchAndCountsTheNewText() async throws {
        _ = NSApplication.shared
        let text = NSTextView()
        text.string = "gate, gate"
        let toolbar = DocumentFindToolbar { text }
        let item = toolbar.makeItem(identifier: .init("find"))
        let field = item.searchField
        let document = URL(fileURLWithPath: "/docs/Garden.md")
        toolbar.update(document: document)
        func search(_ query: String) throws {
            field.stringValue = query
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(field.action), to: field.target, from: field))
        }
        func settle(_ help: String) async throws {
            for _ in 0..<100 where field.accessibilityHelp() != help { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(field.accessibilityHelp(), help)
        }
        try search("gate")
        try await settle(String(format: localized("toolbar.findCount"), 1, 2))
        text.string = "gate, gate, gate"
        text.setSelectedRange(NSRange(location: 6, length: 4))
        toolbar.update(document: document)
        XCTAssertNotNil(field.accessibilityHelp())
        try await settle(String(format: localized("toolbar.findCount"), 2, 3))
        try search("pond")
        toolbar.update(document: document)
        XCTAssertEqual(field.accessibilityHelp(), localized("toolbar.noMatch"))
        toolbar.update(document: URL(fileURLWithPath: "/docs/Pond.md"))
        XCTAssertEqual(field.stringValue, "")
        XCTAssertNil(field.accessibilityHelp())
    }

    func testEditFollowsAnUnfinishedComment() async throws {
        let url = try scheduleFile("# Library garden\n\nOpen the gate at noon.")
        let owner = try ReaderWindow(url: url)
        defer { owner.close() }
        owner.window?.setFrameAutosaveName("")
        owner.showWindow(nil)
        let modes = owner.fileBar.modes
        XCTAssertTrue(modes.isEnabled(forSegment: 1))
        let text = owner.reader.textView
        text.setSelectedRange((text.string as NSString).range(of: "gate"))
        owner.review?.draftComment(in: owner.reader, body: "Which gate?")
        XCTAssertTrue(owner.review?.isComposing == true)
        XCTAssertFalse(owner.canEditMarkdown)
        XCTAssertFalse(modes.isEnabled(forSegment: 1))
        owner.review?.dismissComposer()
        for _ in 0..<100 where !modes.isEnabled(forSegment: 1) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(owner.canEditMarkdown)
        XCTAssertTrue(modes.isEnabled(forSegment: 1))
    }

    func testHistoryWaitsForAnUnfinishedComment() throws {
        let url = try scheduleFile("# Library garden\n\nOpen the gate at noon.\n\n## Closing\n\nAt dusk.")
        let owner = try ReaderWindow(url: url)
        defer { owner.close() }
        owner.window?.setFrameAutosaveName("")
        owner.showWindow(nil)
        for heading in owner.reader.headings { owner.navigate(to: url, fragment: heading.id) }
        owner.goBack(nil)
        let back = NSMenuItem(title: "", action: #selector(ReaderWindow.goBack(_:)), keyEquivalent: "")
        let forward = NSMenuItem(title: "", action: #selector(ReaderWindow.goForward(_:)), keyEquivalent: "")
        XCTAssertTrue(owner.validateMenuItem(back) && owner.validateMenuItem(forward))
        let history = try XCTUnwrap(
            owner.window?.toolbar?.items.first { $0.itemIdentifier.rawValue == "history" } as? NSToolbarItemGroup)
        XCTAssertEqual(history.subitems.map(\.isEnabled), [true, true])
        let text = owner.reader.textView
        text.setSelectedRange((text.string as NSString).range(of: "gate"))
        owner.review?.draftComment(in: owner.reader, body: "Which gate?")
        let position = owner.historyPosition
        XCTAssertFalse(owner.validateMenuItem(back) || owner.validateMenuItem(forward))
        XCTAssertEqual(history.subitems.map(\.isEnabled), [false, false])
        owner.goBack(nil)
        owner.goForward(nil)
        XCTAssertEqual(owner.historyPosition, position)
        owner.review?.dismissComposer()
        XCTAssertTrue(owner.validateMenuItem(back) && owner.validateMenuItem(forward))
        XCTAssertEqual(history.subitems.map(\.isEnabled), [true, true])

        // Papers cover the page. Forward must not move the page underneath.
        let papers = EvidencePages(
            source: RelatedPassage(
                url: url, bytes: Data(), range: NSRange(), quote: "", heading: nil, metadata: "",
                reason: .selection, score: 0),
            related: [], onOpen: { _ in })
        XCTAssertNotNil(owner.presentEvidence(papers, returningTo: "Findings"))
        XCTAssertTrue(owner.validateMenuItem(back))
        XCTAssertFalse(owner.validateMenuItem(forward))
        XCTAssertFalse(history.subitems[1].isEnabled)
        owner.goForward(nil)
        XCTAssertEqual(owner.historyPosition, position)
        owner.goBack(nil)
        XCTAssertNil(owner.evidenceContent)
        XCTAssertTrue(owner.validateMenuItem(forward))
        XCTAssertTrue(history.subitems[1].isEnabled)
    }

    func testDocumentPropertiesFitsShortValuesAndCapsLongMetadataWithoutToolbar() async throws {
        _ = NSApplication.shared
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 480), styleMask: [.titled],
            backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.makeKeyAndOrderFront(nil)
        defer { host.close() }
        let popover = NSPopover()
        popover.animates = false
        let properties = DocumentPropertiesToolbar(popover: popover)
        properties.hostWindow = host
        XCTAssertNil(DocumentActionToolbar.moreItem(in: host))
        func size(_ header: String, expectCompact: Bool) async throws -> NSSize {
            properties.update(ReaderDocumentProperties(markdown: "---\n" + header + "\n---\n# Content"))
            properties.show()
            XCTAssertTrue(popover.isShown)
            let view = try XCTUnwrap(popover.contentViewController?.view)
            view.layoutSubtreeIfNeeded()
            for _ in 0..<100 where expectCompact && view.bounds.height > 200 {
                try await Task.sleep(for: .milliseconds(10))
            }
            let size = view.bounds.size
            if let panel = view.window {
                try await captureExploreWindow(panel, named: expectCompact ? "properties-brief" : "properties-scrolled")
            }
            properties.update(nil)
            return size
        }
        let brief = try await size("title: Release notes", expectCompact: true)
        let long = try await size(
            (1...40).map { "property_\($0): value" }.joined(separator: "\n"), expectCompact: false)
        XCTAssertLessThan(brief.height, long.height)
        XCTAssertLessThan(long.height, host.contentLayoutRect.height)
        XCTAssertEqual(brief.width, long.width)
        XCTAssertLessThan(long.width, host.contentLayoutRect.width)
    }

    func testPropertyChangesMatchNamedFieldsWithinTheirParentAndPreserveWording() throws {
        func properties(_ text: String) throws -> ReaderDocumentProperties {
            let markdown = "\u{FEFF}---\n" + text + "\n---\n# Policies"
            return try XCTUnwrap(
                ReaderDocumentProperties(markdown: markdown.replacingOccurrences(of: "\n", with: "\r\n")))
        }
        let previous = try properties(
            """
            title: Expédition 🚛
            Europe:
              transit: 1 day
              code: 123
            Asia:
              transit: 3 days
            order: [red, blue]
            expired: yes
            """)
        let current = try properties(
            """
            Asia:
              transit: 3 days
            Europe:
              transit: 2 days
              code: "123"
            title: Expédition 🚛
            order: [blue, red]
            approved: true
            """)
        XCTAssertEqual(
            DocumentPropertyChange.compare(previous, current),
            [
                .init(path: ["Europe", "transit"], previous: "1 day", current: "2 days"),
                .init(path: ["Europe", "code"], previous: "123", current: #""123""#),
                .init(path: ["order"], previous: "[red, blue]", current: "[blue, red]"),
                .init(path: ["approved"], previous: nil, current: "true"),
                .init(path: ["expired"], previous: "yes", current: nil),
            ])
        let originalList = try properties("items:\n  - red\n  - blue\n# x\nteam: finance")
        let sameList = try properties("items:\n  - red\n  - blue\n# y\nteam: finance")
        let changedList = try properties("items:\n  - red\n  - green\n# y\nteam: finance")
        XCTAssertTrue(DocumentPropertyChange.compare(originalList, sameList).isEmpty)
        XCTAssertEqual(
            DocumentPropertyChange.compare(originalList, changedList),
            [.init(path: ["items"], previous: "- red\r\n  - blue", current: "- red\r\n  - green")])
        let empty = try properties("field: ''")
        let quotes = try properties(#"field: '""'"#)
        XCTAssertEqual(
            DocumentPropertyChange.compare(empty, quotes),
            [.init(path: ["field"], previous: "''", current: #"'""'"#)])
        let originalOwner = try properties("owners: [{name: Sam, role: Lead}]")
        let sameOwner = try properties("owners: [{role: Lead, name: Sam}]")
        XCTAssertTrue(DocumentPropertyChange.compare(originalOwner, sameOwner).isEmpty)
        let duplicate = try properties("title: First\ntitle: Second")
        XCTAssertNil(duplicate.items)
        XCTAssertTrue(DocumentPropertyChange.compare(duplicate, current).isEmpty)
        XCTAssertTrue(DocumentPropertyChange.compare(previous, nil).isEmpty)
        let first = try properties("owner: Léa\nrole: shared")
        let moved = try properties("role: shared\nowner: Léa")
        XCTAssertTrue(DocumentPropertyChange.compare(first, moved).isEmpty)
    }

    func testChangesPopoverKeepsLongLabelsAndNestedValuesInBothRevisions() async throws {
        _ = NSApplication.shared
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 480), styleMask: [.titled],
            backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.makeKeyAndOrderFront(nil)
        defer { host.close() }
        let popover = NSPopover()
        popover.animates = false
        let properties = DocumentPropertiesToolbar(popover: popover)
        properties.hostWindow = host
        let header = """
            ---
            title: Travel expenses
            department: Operations
            approver: Finance
            contact_for_questions: Office team
            international:
              deadline: 7 days
              policy: Standard
            ---
            # Submit a claim
            """
        let current = header.replacingOccurrences(of: "Finance", with: "Travel desk")
            .replacingOccurrences(of: "7 days", with: "14 days")
        properties.update(
            ReaderDocumentProperties(markdown: current), baseline: ReaderDocumentProperties(markdown: header),
            comparesVersions: true)
        properties.show()
        let panel = try XCTUnwrap(popover.contentViewController?.view.window)
        XCTAssertLessThan(panel.frame.width, host.frame.width)
        try await captureExploreWindow(panel, named: "properties-compare")
        func versionControl(in view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl { return control }
            for child in view.subviews {
                if let control = versionControl(in: child) { return control }
            }
            return nil
        }
        let root = try XCTUnwrap(panel.contentView)
        root.layoutSubtreeIfNeeded()
        let picker = try XCTUnwrap(versionControl(in: root))
        let size = panel.frame.size
        XCTAssertEqual(picker.segmentCount, 3)
        let selected = try XCTUnwrap((0..<picker.segmentCount).first { $0 == picker.selectedSegment })
        XCTAssertEqual(picker.label(forSegment: selected), localized("changes.inline"))
        for page in ["before", "current", "inline"] {
            let segment = try XCTUnwrap(
                (0..<picker.segmentCount).first { picker.label(forSegment: $0) == localized("changes." + page) })
            picker.selectedSegment = segment
            XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
            await Task.yield()
            panel.contentView?.layoutSubtreeIfNeeded()
            try await captureExploreWindow(panel, named: "properties-" + page)
            XCTAssertTrue(popover.isShown)
            XCTAssertEqual(picker.selectedSegment, segment)
            XCTAssertEqual(panel.frame.size, size)
        }
        properties.update(nil)
        XCTAssertFalse(popover.isShown)
        XCTAssertFalse(properties.hasProperties)
    }

    func testFindShowsTheActiveMatchAndReturnsToTheDocument() async throws {
        try await checkFind(width: 1180, prefix: "find")
    }

    func testFindAtCompactDesktopWidth() async throws {
        try await checkFind(width: 1024, prefix: "compact-find")
    }

    private func scheduleFile(_ markdown: String) throws -> URL {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let url = folder.appendingPathComponent("Schedule.md")
        try Data(markdown.utf8).write(to: url)
        return url
    }

    func testFindReactivatesTheReaderFieldAfterEditing() async throws {
        let url = try scheduleFile("# Library garden\n\nOpen the gate at noon. Close the gate at dusk.")
        let owner = try ReaderWindow(url: url)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 860, height: 540))
        owner.showWindow(nil)
        let field = try XCTUnwrap(window.toolbar?.items.compactMap { $0 as? NSSearchToolbarItem }.first?.searchField)
        field.stringValue = "gate"
        let sessions = WritingSessions()
        _ = try sessions.show(MarkdownDraft(contentsOf: url), owner: owner)
        owner.showDraftMode(.read)
        XCTAssertNil(owner.writer)
        let command = NSMenuItem(title: "", action: #selector(ReaderWindow.findInDocument(_:)), keyEquivalent: "f")
        command.tag = NSTextFinder.Action.showFindInterface.rawValue
        owner.findInDocument(command)
        for _ in 0..<100 where field.currentEditor() == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertIdentical(try XCTUnwrap(field.currentEditor()), window.firstResponder)
        XCTAssertEqual(field.stringValue, "gate")
        command.tag = NSTextFinder.Action.nextMatch.rawValue
        owner.findInDocument(command)
        for _ in 0..<100 where field.accessibilityHelp() == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(field.accessibilityHelp(), String(format: localized("toolbar.findCount"), 1, 2))
        owner.findInDocument(command)
        XCTAssertEqual(field.accessibilityHelp(), String(format: localized("toolbar.findCount"), 2, 2))
        let text = owner.reader.textView
        XCTAssertEqual(text.selectedRange(), (text.string as NSString).range(of: "gate", options: .backwards))
        try await captureExploreWindow(window, named: "find-after-edit")
    }

    func testDraftFindUsesTheVisibleFieldAndLastSelectedRevision() async throws {
        let saved = "# Library garden\n\nOpen the gate at noon."
        let url = try scheduleFile(saved)
        let owner = try ReaderWindow(url: url)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1220, height: 640))
        owner.showWindow(nil)
        let sessions = WritingSessions()
        let writer = try sessions.show(MarkdownDraft(contentsOf: url), owner: owner)
        XCTAssertTrue(writer.editor.insertLiteral("dawn", replacing: (saved as NSString).range(of: "noon")))
        owner.showDraftMode(.read)
        let field = try XCTUnwrap(window.toolbar?.items.compactMap { $0 as? NSSearchToolbarItem }.first?.searchField)
        let command = NSMenuItem(title: "", action: #selector(ReaderWindow.findInDocument(_:)), keyEquivalent: "f")
        command.tag = NSTextFinder.Action.showFindInterface.rawValue
        owner.findInDocument(command)
        for _ in 0..<100 where field.currentEditor() == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertIdentical(try XCTUnwrap(field.currentEditor()), window.firstResponder)
        field.stringValue = "dawn"
        command.tag = NSTextFinder.Action.nextMatch.rawValue
        owner.findInDocument(command)
        XCTAssertEqual(writer.visibleText.selectedRange(), (writer.visibleText.string as NSString).range(of: "dawn"))
        owner.showWorkspace(.comments)
        XCTAssertNil(field.currentEditor())
        XCTAssertFalse(owner.validateMenuItem(command))
        owner.showWorkspace(.work)
        owner.showDraftMode(.compare)
        func panes(_ view: NSView) -> [ReaderView] {
            if view.isHidden { return [] }
            if let pane = view as? ReaderView { return [pane] }
            return view.subviews.flatMap(panes)
        }
        let comparison = try XCTUnwrap(writer.presentation?.view)
        let baseline = try XCTUnwrap(panes(comparison).first { $0.textView.string.contains("noon") }?.textView)
        let word = (baseline.string as NSString).range(of: "noon")
        XCTAssertTrue(window.makeFirstResponder(baseline))
        baseline.setSelectedRange(word)
        writer.visibleText.setSelectedRange(NSRange())
        command.tag = NSTextFinder.Action.setSearchString.rawValue
        XCTAssertTrue(owner.validateMenuItem(command))
        owner.findInDocument(command)
        XCTAssertEqual(field.stringValue, "noon")
        baseline.setSelectedRange(NSRange())
        command.tag = NSTextFinder.Action.nextMatch.rawValue
        owner.findInDocument(command)
        XCTAssertEqual(baseline.selectedRange(), word)
        try await captureExploreWindow(window, named: "find-draft-compare")
        XCTAssertEqual(try Data(contentsOf: url), Data(saved.utf8))
    }

    private func checkFind(width: CGFloat, prefix: String) async throws {
        let url = try scheduleFile("# Library\n\nCafé\n\nHours\n\nCafe\n\nموعد في المكتبة")
        let reader = try ReaderWindow(url: url)
        let window = try XCTUnwrap(reader.window)
        defer { reader.close() }
        window.setContentSize(NSSize(width: width, height: 540))
        reader.showWindow(nil)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        // The system can constrain the initial frame to a smaller desktop.
        // Expanding or clearing Find must preserve that actual window size.
        let initialSize = window.frame.size
        let item = try XCTUnwrap(window.toolbar?.items.compactMap { $0 as? NSSearchToolbarItem }.first)
        let field = item.searchField
        let command = NSMenuItem()
        command.tag = NSTextFinder.Action.showFindInterface.rawValue
        let path = try XCTUnwrap(window.toolbar?.items.first { $0.itemIdentifier.rawValue == "documentPath" }?.view)
        try await captureExploreWindow(window, named: prefix + "-start")
        let pathWidth = path.intrinsicContentSize.width
        let workspace = try XCTUnwrap(
            window.toolbar?.items.first { $0.itemIdentifier == ReaderToolbar.workspaceID } as? NSToolbarItemGroup)
        let navigation = workspace.controlRepresentation
        reader.findInDocument(command)
        for _ in 0..<100 where field.currentEditor() == nil { try await Task.sleep(for: .milliseconds(10)) }
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        let coordinator = try XCTUnwrap(field.delegate as? DocumentFindToolbar)
        func search(_ string: String) async throws {
            field.stringValue = string
            coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(field.action), to: field.target, from: field))
            for _ in 0..<100 where field.toolTip == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        try await search("cafe")
        XCTAssertEqual(field.accessibilityHelp(), String(format: localized("toolbar.findCount"), 1, 2))
        try await captureExploreWindow(window, named: prefix + "-match")
        XCTAssertGreaterThan(coordinator.expansionWidth, 0)
        XCTAssertEqual(workspace.controlRepresentation, navigation)
        let visible = field.convert(field.bounds, to: nil)
        XCTAssertLessThanOrEqual(visible.maxX, window.frame.width)
        XCTAssertGreaterThanOrEqual(visible.minX, 0)
        XCTAssertEqual(window.frame.size, initialSize)
        XCTAssertFalse(field.visibleRect.intersection(field.bounds).isEmpty)
        try await search("موعد")
        XCTAssertEqual(field.accessibilityHelp(), String(format: localized("toolbar.findCount"), 1, 1))
        try await captureExploreWindow(window, named: prefix + "-reversed")
        try await search("book")
        XCTAssertEqual(field.accessibilityHelp(), localized("toolbar.noMatch"))
        try await captureExploreWindow(window, named: prefix + "-miss")
        XCTAssertTrue(
            coordinator.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertNil(field.currentEditor())
        XCTAssertEqual(coordinator.expansionWidth, 0)
        XCTAssertTrue(field.stringValue.isEmpty)
        XCTAssertNil(field.accessibilityHelp())
        XCTAssertTrue((window.firstResponder as? NSTextView)?.enclosingScrollView is ReaderView)
        // A collapsed AppKit item can deliver its queued selection after Escape.
        // Replay that callback even when the test host skips toolbar animations.
        field.selectText(nil)
        XCTAssertNil(field.currentEditor())
        try await captureExploreWindow(window, named: prefix + "-dismissed")
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertIdentical(window.firstResponder, reader.reader.textView)
        XCTAssertEqual(coordinator.expansionWidth, 0)
        XCTAssertEqual(path.intrinsicContentSize.width, pathWidth)
        XCTAssertEqual(workspace.controlRepresentation, navigation)
        XCTAssertNil(field.currentEditor())

        // Exercise the toolbar's own entry point as well as the menu shortcut.
        item.beginSearchInteraction()
        for _ in 0..<100 where coordinator.expansionWidth == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertGreaterThan(coordinator.expansionWidth, 0)
        let nativeEditor = try XCTUnwrap(field.currentEditor())
        XCTAssertTrue(window.firstResponder === nativeEditor)
        try await captureExploreWindow(window, named: prefix + "-native")
        let nativeField = field.convert(field.bounds, to: nil)
        XCTAssertLessThanOrEqual(nativeField.maxX, window.frame.width)
        XCTAssertGreaterThanOrEqual(nativeField.minX, 0)
        XCTAssertEqual(window.frame.size, initialSize)
        item.endSearchInteraction()
        for _ in 0..<100 where coordinator.expansionWidth != 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(coordinator.expansionWidth, 0)
        XCTAssertNil(field.currentEditor())
    }

    func testAppearanceMenuTracksAllWindowsAndDefault() throws {
        _ = NSApplication.shared
        let preferences = ReadingPreferences()
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "ReaderTheme")
        let appearance = NSApp.appearance
        defer {
            defaults.set(saved, forKey: "ReaderTheme")
            NSApp.appearance = appearance
        }
        defaults.removeObject(forKey: "ReaderTheme")
        let view = NSMenu()
        preferences.addItems(to: view)
        let menu = try XCTUnwrap(view.items.first?.submenu)
        XCTAssertEqual(menu.items.first?.title, localized("System"))
        XCTAssertEqual(menu.items.first?.state, .on)
        for (index, name) in [(2, NSAppearance.Name.darkAqua), (1, .aqua), (0, nil)]
            as [(Int, NSAppearance.Name?)]
        {
            let more = preferences.makeAppearanceMenu()
            let item = (index == 2 ? menu : more).items[index]
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            XCTAssertEqual(NSApp.appearance?.name, name)
            for choices in [menu, more, preferences.makeAppearanceMenu()] {
                for option in choices.items { XCTAssertTrue(preferences.validateMenuItem(option)) }
                XCTAssertEqual(choices.items.filter { $0.state == .on }.map(\.title), [item.title])
            }
        }
    }

    func testFindFieldAndCommandsWrapAndRefineInUTF16Coordinates() throws {
        _ = NSApplication.shared
        let text = NSTextView()
        text.string = "🏔️ Café then CAFE"
        let toolbar = DocumentFindToolbar { text }
        let item = toolbar.makeItem(identifier: .init("find"))
        let field = item.searchField
        func search(_ query: String) throws {
            field.stringValue = query
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(field.action), to: field.target, from: field))
        }
        let source = text.string as NSString
        let first = source.range(of: "Café")
        let last = source.range(of: "CAFE")
        try search("ca")
        XCTAssertEqual(text.selectedRange().location, first.location)
        try search("cafe")
        XCTAssertEqual(text.selectedRange(), first)
        XCTAssertTrue(
            toolbar.control(field, textView: text, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(text.selectedRange(), last)
        toolbar.perform(.nextMatch)
        XCTAssertEqual(text.selectedRange(), first)
        toolbar.perform(.previousMatch)
        XCTAssertEqual(text.selectedRange(), last)
        try search("missing")
        XCTAssertEqual(field.toolTip, localized("toolbar.noMatch"))
        XCTAssertTrue(
            toolbar.control(
                field, textView: text, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(field.stringValue, "")
        XCTAssertNil(field.toolTip)
    }

    func testRemoteImageMenuRequiresAnExplicitActionForTheCurrentDocument() throws {
        let url = try scheduleFile("![Photo](https://one.example/photo.png) ![Hidden](https://localhost/a)")
        let reader = try ReaderWindow(url: url)
        defer { reader.close() }
        let menu = try XCTUnwrap(DocumentActionToolbar.moreItem(in: try XCTUnwrap(reader.window))?.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        let item = try XCTUnwrap(menu.item(withTitle: localized("images.load")))
        XCTAssertEqual(item.toolTip, "one.example")
        XCTAssertNotNil(item.image)
        XCTAssertNotNil(reader.reader.remoteImageAction)
        // Do not yield the main actor before cancelling. No request should reach the network.
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertNil(reader.reader.remoteImageAction)
        reader.reader.cancelImageLoading()
        XCTAssertNotNil(reader.reader.remoteImageAction)
        try reader.reader.showDocument("# Local only", at: url)
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertNil(menu.item(withTitle: localized("images.load")))
    }

    func testToolbarGroupsModeAndDocumentActions() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("First.md")
        let second = folder.appendingPathComponent("Second.md")
        try Data("---\ntitle: First\n---\n# Start".utf8).write(to: first)
        try Data("# Next".utf8).write(to: second)
        let reader = try ReaderWindow(url: first)
        defer { reader.close() }
        let toolbar = try XCTUnwrap(reader.window?.toolbar)
        let ids = toolbar.items.map { $0.itemIdentifier.rawValue }
        XCTAssertFalse(ids.contains("openPullRequest"))
        let modes = reader.fileBar.modes
        XCTAssertEqual(ids.prefix(3), ["filesSidebar", "history", "documentPath"])
        XCTAssertTrue(Set(ids).isDisjoint(with: ["compareDocument", "askAssistant", "addComment", "explorePassage"]))
        XCTAssertFalse(modes.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(modes.segmentCount, 3)
        XCTAssertEqual(modes.selectedSegment, 0)
        let destinations = try XCTUnwrap(
            toolbar.items.first { $0.itemIdentifier == ReaderToolbar.workspaceID } as? NSToolbarItemGroup)
        XCTAssertEqual(
            destinations.subitems.map(\.label),
            [ReaderWorkspaceDestination.work.title, ReaderWorkspaceDestination.comments.title])
        XCTAssertTrue(toolbar.centeredItemIdentifiers.contains(destinations.itemIdentifier))
        XCTAssertEqual(destinations.selectedIndex, 0)
        XCTAssertTrue(Set(ids).isDisjoint(with: ["shareDocument", "editDocument", "readingAppearance", "properties"]))
        let more = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "more" } as? NSMenuToolbarItem)
        XCTAssertTrue(DocumentActionToolbar.moreItem(in: try XCTUnwrap(reader.window)) === more)
        XCTAssertFalse(more.showsIndicator)
        XCTAssertNotNil(more.image)
        XCTAssertEqual(more.label, localized("More"))
        XCTAssertEqual(more.menu.numberOfItems, 5)
        let overflow = try XCTUnwrap(more.menuFormRepresentation?.submenu)
        func check(_ menu: NSMenu, original: Bool, properties: Bool) throws {
            menu.delegate?.menuNeedsUpdate?(menu)
            let actions = menu.items.filter { !$0.isSeparatorItem }
            XCTAssertEqual(actions.count, 4)
            let edit = try XCTUnwrap(menu.item(withTitle: localized("Open in Editor")))
            XCTAssertFalse(edit.isHidden)
            XCTAssertEqual(edit.isEnabled, original)
            if original { XCTAssertTrue(edit.submenu?.delegate === reader.editor) }
            XCTAssertEqual(actions[1].isEnabled, original)
            let appearance = try XCTUnwrap(menu.item(withTitle: localized("Appearance"))?.submenu)
            XCTAssertEqual(appearance.items.filter { $0.state == .on }.count, 1)
            let info = try XCTUnwrap(menu.item(withTitle: localized("Document properties")))
            XCTAssertEqual(info.action, #selector(ReaderWindow.showDocumentProperties(_:)))
            XCTAssertEqual(info.isEnabled, properties)
        }
        try check(more.menu, original: true, properties: true)
        reader.navigate(to: second)
        try check(overflow, original: true, properties: false)
        try FileManager.default.removeItem(at: second)
        try check(more.menu, original: false, properties: false)
    }

    func testPropertiesFollowRevisionAvailability() {
        let properties = DocumentPropertiesToolbar()
        XCTAssertFalse(properties.hasProperties)
        let previous = ReaderDocumentProperties(markdown: "---\ntitle: Previous\n---\n# Content")
        properties.update(nil, baseline: previous, comparesVersions: true, showsBefore: true)
        XCTAssertTrue(properties.hasProperties)
        properties.update(nil)
        XCTAssertFalse(properties.hasProperties)
    }

    func testTextSizeCommandsUseTheSamePreferenceAndStopAtLimits() throws {
        _ = NSApplication.shared
        let preferences = ReadingPreferences()
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "ReaderTextSize")
        defer { defaults.set(saved, forKey: "ReaderTextSize") }
        defaults.removeObject(forKey: "ReaderTextSize")
        let view = NSMenu()
        preferences.addItems(to: view)
        let sizes = try XCTUnwrap(view.items.last?.submenu)
        var changes: [ReaderTextSize] = []
        preferences.sizeChanged = { changes.append($0) }
        func invoke(_ key: String, enabled: Bool = true) throws {
            let item = try XCTUnwrap(sizes.items.first { $0.keyEquivalent == key })
            XCTAssertEqual(preferences.validateMenuItem(item), enabled)
            if enabled { XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item)) }
        }
        try invoke("-")
        try invoke("-", enabled: false)
        try invoke("0")
        try invoke("+")
        try invoke("+")
        try invoke("+", enabled: false)
        XCTAssertEqual(changes, [.compact, .standard, .large, .extraLarge])
        XCTAssertEqual(ReadingPreferences().textSize, .extraLarge)
    }

    func testReaderTabIdentityFollowsTheProjectAndNewTabKeepsCurrentDocument() throws {
        _ = NSApplication.shared
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
            .appendingPathComponent("Examples/Field-Notes.md")
        let root = file.deletingLastPathComponent()
        let original = try ReaderWindow(root: root, document: file)
        let sibling = try ReaderWindow(root: root)
        let other = try ReaderWindow(root: root.deletingLastPathComponent())
        defer {
            original.close()
            sibling.close()
            other.close()
        }
        let window = try XCTUnwrap(original.window)
        XCTAssertEqual(window.tabbingMode, .automatic)
        XCTAssertEqual(window.tabbingIdentifier, sibling.window?.tabbingIdentifier)
        XCTAssertNotEqual(window.tabbingIdentifier, other.window?.tabbingIdentifier)
        XCTAssertEqual(window.tab.toolTip, file.path)
        var requested = false
        original.onOpenEmptyTab = {
            requested = true
            return nil
        }
        original.newWindowForTab(nil)
        XCTAssertTrue(requested)
        XCTAssertEqual(original.documentURL, file)
    }

    func testReadingPreferenceMenusKeepSingleCurrentChoice() throws {
        _ = NSApplication.shared
        let preferences = ReadingPreferences()
        let viewMenu = NSMenu()
        preferences.addItems(to: viewMenu)
        let menus = viewMenu.items.compactMap(\.submenu)
        XCTAssertEqual(menus.count, 2)
        for menu in menus {
            for item in menu.items {
                item.state = .off
                XCTAssertTrue(preferences.validateMenuItem(item))
            }
            XCTAssertEqual(menu.items.filter { $0.state == .on }.count, 1)
        }
        let sizeMenu = try XCTUnwrap(menus.last)
        let size = try XCTUnwrap(sizeMenu.items.first { $0.tag == preferences.textSize.rawValue })
        XCTAssertEqual(size.state, .on)
        var changed = false
        preferences.sizeChanged = { _ in changed = true }
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(size.action), to: size.target, from: size))
        XCTAssertFalse(changed)
    }
}
