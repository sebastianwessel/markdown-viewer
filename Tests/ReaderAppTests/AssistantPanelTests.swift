import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantPanelTests: XCTestCase {
    func testCompactComposerKeepsQuestionAndActionsVisibleAcrossReplyAndStop() throws {
        _ = NSApplication.shared
        let panel = AssistantPanel(document: URL(fileURLWithPath: "/sample.md"))
        defer { panel.close() }
        panel.contentMinSize = NSSize(width: 400, height: 440)
        let root = try XCTUnwrap(panel.contentView)
        panel.welcome.isHidden = true
        panel.modes.addItems(withTitles: ["Überblick", "Befunde", "Unterhaltung"])
        panel.providers.addItems(withTitles: ["Claude Code", "Auf diesem Mac"])
        panel.source.addItems(withTitles: ["Änderungsausschnitte", "Dokument"])
        panel.progressLabel.stringValue = "13 von 14 noch zu prüfen"
        panel.previousFinding.isHidden = false
        panel.nextFinding.isHidden = false
        panel.scopeMenu.isHidden = false
        panel.replyTitle.stringValue = "Welche Einstellung gilt für die Wartezeit in den ausgewählten Dokumenten?"
        panel.replyFiles.title = "Dateien einbeziehen …"
        panel.submit.title = "An Claude Code senden"
        let primary = try XCTUnwrap(panel.suggestions.arrangedSubviews.first as? NSButton)
        primary.title = "Dokument analysieren"
        XCTAssertEqual(panel.suggestions.arrangedSubviews.count, 1)
        XCTAssertEqual(
            panel.more.menu?.items.dropFirst().map(\.title),
            [
                panel.reset.title
            ])
        XCTAssertFalse(try XCTUnwrap(panel.more.menu).autoenablesItems)
        let editor = try XCTUnwrap(panel.question.enclosingScrollView)
        XCTAssertEqual(editor.borderType, .noBorder)
        XCTAssertFalse(panel.question.drawsBackground)
        if #available(macOS 26, *) {
            let ancestors = sequence(first: editor as NSView, next: { $0.superview })
            XCTAssertTrue(ancestors.contains { $0 is NSGlassEffectView })
        }
        for width: CGFloat in [400, 520] {
            panel.appearance = NSAppearance(named: width == 400 ? .aqua : .darkAqua)
            panel.setContentSize(NSSize(width: width, height: 440))
            for replying in [false, true] {
                panel.replyBanner.isHidden = !replying
                panel.suggestions.isHidden = replying
                panel.updateComposer()
                root.layoutSubtreeIfNeeded()
                let composer = try XCTUnwrap(
                    root.subviews.first { editor.isDescendant(of: $0) })
                let readable = panel.body.convert(panel.body.safeAreaRect, to: root)
                XCTAssertFalse(readable.isEmpty)
                XCTAssertFalse(readable.intersects(composer.frame))
                XCTAssertTrue(composer.frame.contains(editor.convert(editor.bounds, to: root)))
                XCTAssertFalse(editor.documentVisibleRect.isEmpty)
                XCTAssertTrue(panel.question.registeredDraggedTypes.contains(.fileURL))
                if !replying {
                    XCTAssertLessThanOrEqual(
                        editor.convert(editor.bounds, to: root).maxX,
                        primary.convert(primary.bounds, to: root).minX)
                }
                XCTAssertEqual(panel.submit.imagePosition, .imageOnly)
                XCTAssertEqual(panel.submit.accessibilityLabel(), panel.submit.title)
                XCTAssertTrue(panel.status.isHidden)
                XCTAssertGreaterThanOrEqual(panel.source.bounds.width, panel.source.intrinsicContentSize.width)
                XCTAssertGreaterThanOrEqual(panel.providers.bounds.width, panel.providers.intrinsicContentSize.width)
                let items: [NSView] =
                    [
                        panel.providers, panel.source, panel.more, panel.sharing, panel.previousFinding,
                        panel.nextFinding,
                        editor, panel.scopeMenu, panel.submit,
                    ] + (replying ? [panel.replyTitle, panel.replyFiles, panel.replyCancel] : [primary])
                for view in items {
                    XCTAssertFalse(view.isHiddenOrHasHiddenAncestor)
                    XCTAssertFalse(view.visibleRect.isEmpty)
                    if let button = view as? NSButton, let image = button.image {
                        XCTAssertGreaterThanOrEqual(button.bounds.width, image.size.width)
                    }
                    XCTAssertTrue(root.bounds.contains(view.convert(view.bounds, to: root)))
                }
                let actions = replying ? panel.replyFiles : primary
                XCTAssertFalse(
                    actions.convert(actions.bounds, to: root).intersects(
                        panel.submit.convert(panel.submit.bounds, to: root)))
            }
        }
        let previous = panel.submit.image
        panel.submit.title = assistantString("Stop")
        panel.status.stringValue = assistantString("Waiting for a reply…")
        panel.updateComposer()
        root.layoutSubtreeIfNeeded()
        XCTAssertFalse(panel.status.isHidden)
        XCTAssertNotNil(panel.submit.image)
        XCTAssertFalse(panel.submit.image === previous)
        XCTAssertEqual(panel.submit.imagePosition, .imageOnly)
        XCTAssertEqual(panel.submit.toolTip, assistantString("Stop"))
        panel.submit.title = assistantString("Copy Question and Context")
        panel.updateComposer()
        XCTAssertEqual(panel.submit.accessibilityLabel(), panel.submit.title)
    }

    private func settle(_ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), line: line)
    }

    private func choose(_ title: String, on panel: AssistantPanel) throws {
        let control = panel.modes
        XCTAssertFalse(control.isHidden)
        control.selectItem(withTitle: assistantString(title))
        XCTAssertEqual(control.titleOfSelectedItem, assistantString(title))
        XCTAssertTrue(control.sendAction(control.action, to: control.target))
    }

    func testLargeComparisonDoesNotGenerateOverviewOrClarityWhenSwitchingSources() async throws {
        _ = NSApplication.shared
        let text = String(repeating: "Check the connection.\n", count: 850)
        let document = URL(fileURLWithPath: "/tmp/Atlas-\(UUID()).md")
        let sidebar = ContentsSidebar()
        let host = NSWindow(contentViewController: sidebar)
        defer { host.close() }
        host.setContentSize(NSSize(width: 400, height: 480))
        let chat = try XCTUnwrap(
            ReviewAssistant(
                document: document, markdown: nil, diff: "@@ -1 +1 @@\n-Previous\n+Current", selection: nil,
                current: text, previous: "Set the request timeout to 30.\n" + text))
        defer { chat.close() }
        chat.services.availability = { .available }
        chat.services.defaults = UserDefaults(suiteName: UUID().uuidString)!
        #if !APP_STORE
            chat.services.discover = { [] }
        #endif
        chat.configure(summary: sidebar.summary, revision: "large", pull: false, writer: false)
        chat.dock(in: sidebar)
        let panel = chat.panel
        let clarity = assistantString("Clarity")
        XCTAssertFalse(panel.modes.itemTitles.contains(clarity))
        try await settle { panel.ready }
        XCTAssertFalse(panel.modes.itemTitles.contains(clarity))
        func switchTo(_ name: String) {
            panel.source.selectItem(withTitle: assistantString(name))
            XCTAssertEqual(panel.source.titleOfSelectedItem, assistantString(name))
            XCTAssertTrue(panel.source.sendAction(panel.source.action, to: panel.source.target))
        }
        switchTo("Previous")
        XCTAssertFalse(panel.modes.itemTitles.contains(clarity))
        XCTAssertTrue(panel.modes.isHidden)
        switchTo("Current")
        switchTo("Previous")
        switchTo("Current")
        XCTAssertTrue(panel.modes.isHidden)
        XCTAssertFalse(panel.modes.itemTitles.contains(clarity))
    }

    func testExplicitChangeHighlightsPreserveSelectedChatScope() async throws {
        _ = NSApplication.shared
        let sidebar = ContentsSidebar()
        let host = NSWindow(contentViewController: sidebar)
        defer { host.close() }
        host.setContentSize(NSSize(width: 400, height: 480))
        let document = URL(fileURLWithPath: "/tmp/Atlas-\(UUID()).md")
        let path = GitChange(
            root: document.deletingLastPathComponent(), path: document.lastPathComponent, oldPath: nil,
            status: .modified)
        let before = "Wait 5 seconds."
        let after = "Wait 30 seconds."
        let diff = "@@ -1 +1 @@\n-\(before)\n+\(after)"
        let snapshot = GitSnapshot(
            change: path, changes: [path], baseCommit: "base", currentCommit: nil, old: Data(before.utf8),
            new: Data(after.utf8), diff: diff)
        sidebar.summary.update(SummaryInput(id: UUID(), snapshot: snapshot))
        let chat = try XCTUnwrap(
            ReviewAssistant(
                document: document, markdown: nil, diff: diff, selection: after, current: after, previous: before))
        defer { chat.close() }
        chat.services.availability = { .available }
        chat.services.defaults = UserDefaults(suiteName: UUID().uuidString)!
        #if !APP_STORE
            chat.services.discover = { [] }
        #endif
        chat.services.localAnswer = { _ in
            XCTFail("Opening Git changes must not generate a reply")
            return ""
        }
        chat.configure(summary: sidebar.summary, revision: UUID().uuidString, pull: false, writer: false)
        chat.dock(in: sidebar)
        let panel = chat.panel
        try await settle { panel.ready }
        XCTAssertTrue(panel.modes.isHidden)
        let selected = chat.sharedContent
        XCTAssertTrue(selected.contains(after))
        XCTAssertFalse(selected.contains(before))
        chat.showLocal()
        XCTAssertEqual(panel.modes.titleOfSelectedItem, assistantString("Highlights"))
        XCTAssertEqual(panel.source.titleOfSelectedItem, assistantString("Selection"))
        XCTAssertEqual(chat.sharedContent, selected)
        XCTAssertTrue(chat.replaceSelection("30 seconds"))
        try choose("Conversation", on: panel)
        try choose("Highlights", on: panel)
        XCTAssertTrue(chat.sharedContent.hasSuffix("30 seconds"))
        XCTAssertFalse(chat.sharedContent.contains(before))
        XCTAssertFalse(chat.analysis.isAnalysis)
    }

    func testDockedReviewKeepsItsGeometryAndPositionInConversation() async throws {
        _ = NSApplication.shared
        let sidebar = ContentsSidebar()
        sidebar.attachNotes(NSView())
        let host = NSWindow(contentViewController: sidebar)
        defer { host.close() }
        host.setContentSize(NSSize(width: 400, height: 480))
        let root = try XCTUnwrap(host.contentView)
        root.layoutSubtreeIfNeeded()
        let tabs = try XCTUnwrap(root.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        let tabFrame = tabs.frame
        let document = URL(fileURLWithPath: "/tmp/Atlas-\(UUID()).md")
        let path = GitChange(
            root: document.deletingLastPathComponent(), path: document.lastPathComponent, oldPath: nil,
            status: .modified)
        let before = ["Copy", "Verify", "Cutover", "Rollback"].map { "## \($0)\nWait 5 seconds.\n" }.joined()
        let after = before.replacing("5 seconds", with: "30 seconds")
        let diff = "@@ -1 +1 @@\n-Wait 5 seconds.\n+Wait 30 seconds."
        let snapshot = GitSnapshot(
            change: path, changes: [path], baseCommit: "base", currentCommit: nil, old: Data(before.utf8),
            new: Data(after.utf8), diff: diff)
        let summary = sidebar.summary
        summary.update(SummaryInput(id: UUID(), snapshot: snapshot))
        var openings = [String]()
        summary.onShow = { _, item, _ in
            openings.append(item.section)
            return true
        }
        let chat = try XCTUnwrap(
            ReviewAssistant(
                document: document, markdown: nil, diff: diff, selection: nil, current: after, previous: before))
        defer { chat.close() }
        chat.services.availability = { .available }
        chat.services.defaults = UserDefaults(suiteName: UUID().uuidString)!
        #if !APP_STORE
            chat.services.discover = { [] }
        #endif
        chat.services.localAnswer = { _ in
            XCTFail("Changing pages must stay local")
            return ""
        }
        chat.configure(summary: summary, revision: UUID().uuidString, pull: false, writer: false)
        chat.dock(in: sidebar)
        let panel = chat.panel
        try await settle { panel.ready }
        XCTAssertTrue(panel.modes.isHidden)
        XCTAssertNil(summary.brief)
        chat.showLocal()
        try await settle { panel.nextFinding.isEnabled && summary.brief != nil }
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(tabs.frame, tabFrame)
        XCTAssertEqual(panel.modes.titleOfSelectedItem, assistantString("Highlights"))
        let editor = try XCTUnwrap(panel.question.enclosingScrollView)
        let controls =
            [
                panel.providers, panel.source, panel.modes, panel.progressLabel, panel.previousFinding,
                panel.nextFinding, editor, panel.submit, panel.body,
            ] as [NSView]
        func frames() -> [NSRect] {
            root.layoutSubtreeIfNeeded()
            return controls.map { $0.convert($0.bounds, to: root) }
        }
        for width: CGFloat in [400, 526] {
            host.appearance = NSAppearance(named: width == 400 ? .aqua : .darkAqua)
            host.setContentSize(NSSize(width: width, height: 480))
            let initial = frames()
            for title in ["Conversation", "Highlights", "Conversation"] {
                try choose(title, on: panel)
                XCTAssertEqual(frames(), initial)
                XCTAssertTrue(controls.allSatisfy { !$0.isHiddenOrHasHiddenAncestor })
                XCTAssertTrue(panel.more.isHidden, "There is no conversation to clear yet")
                XCTAssertEqual(panel.welcome.isHidden, title == "Highlights")
                XCTAssertEqual(panel.progressLabel.stringValue, summary.progressText)
            }
            panel.status.stringValue = String(repeating: "Source changed. ", count: 6)
            panel.updateComposer()
            XCTAssertEqual(frames().dropLast(), initial.dropLast())
            panel.status.stringValue = ""
            panel.updateComposer()
            try choose("Highlights", on: panel)
        }
        try choose("Conversation", on: panel)
        panel.nextFinding.performClick(nil)
        XCTAssertEqual(summary.position, 1)
        XCTAssertEqual(openings, ["Verify"])
        XCTAssertEqual(panel.modes.titleOfSelectedItem, assistantString("Highlights"))
        XCTAssertTrue(panel.previousFinding.isEnabled)
        panel.nextFinding.performClick(nil)
        panel.nextFinding.performClick(nil)
        XCTAssertEqual(summary.position, 3)
        XCTAssertEqual(summary.visibleCount, 4)
        XCTAssertFalse(panel.nextFinding.isEnabled)
        panel.previousFinding.performClick(nil)
        XCTAssertEqual(summary.position, 2)
        XCTAssertEqual(panel.more.menu?.items.dropFirst().map(\.title), [panel.reset.title])
    }
}
