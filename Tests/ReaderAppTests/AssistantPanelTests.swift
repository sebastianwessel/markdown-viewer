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
                panel.preview.title, panel.reset.title, panel.refresh.title,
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
                XCTAssertGreaterThan(panel.body.bounds.height, 130)
                XCTAssertGreaterThan(editor.bounds.width, width - 60)
                XCTAssertEqual(panel.submit.imagePosition, .imageOnly)
                XCTAssertEqual(panel.submit.accessibilityLabel(), panel.submit.title)
                XCTAssertTrue(panel.status.isHidden)
                let items: [NSView] =
                    [
                        panel.providers, panel.source, panel.more, panel.sharing, panel.previousFinding,
                        panel.nextFinding,
                        editor, panel.scopeMenu, panel.submit,
                    ] + (replying ? [panel.replyTitle, panel.replyFiles, panel.replyCancel] : [primary])
                for view in items {
                    XCTAssertFalse(view.isHiddenOrHasHiddenAncestor)
                    XCTAssertGreaterThanOrEqual(view.frame.width, 22)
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
        panel.submit.title = assistantString("Copy Prompt")
        panel.updateComposer()
        XCTAssertEqual(panel.submit.accessibilityLabel(), panel.submit.title)
    }
}
