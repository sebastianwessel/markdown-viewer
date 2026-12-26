import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class FolderReviewAccessTests: XCTestCase {
    private func panel(in view: NSView) -> InspectorHost<FolderReviewPane>? {
        if let host = view as? InspectorHost<FolderReviewPane> { return host }
        for child in view.subviews { if let match = panel(in: child) { return match } }
        return nil
    }

    func testCheckFolderFocusAndReturnOpenOnlyTheFirstResult() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
        _ = NSApplication.shared
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = temporary.appendingPathComponent("Schichtplanung", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let file = root.appendingPathComponent("Schichtplan.md")
        let tasks = """
            # Schichtplan

            Prüfe vor Schichtbeginn die [Besetzung](Dienstliste.md).

            - [ ] Abrechnung prüfen
            - [ ] Prüfe die Änderung der Öffnungszeiten
            """
        try Data(tasks.utf8).write(to: file)
        for width in [520, 960, 1360] {
            let owner = try ReaderWindow(root: root, document: nil)
            let sessions = WritingSessions()
            owner.writingSessions = sessions
            defer { withExtendedLifetime(sessions) { owner.close() } }
            let window = try XCTUnwrap(owner.window)
            window.setFrameAutosaveName("")
            window.setContentSize(NSSize(width: width, height: 640))
            owner.showWindow(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            owner.checkFolder(nil)
            let model = try XCTUnwrap(owner.relatedPassages.folder)
            for _ in 0..<300 where model.snapshot == nil { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(model.issues.map(\.kind), [.missingLink, .task, .task])
            let issue = try XCTUnwrap(model.issues.first { $0.title.contains("Öffnungszeiten") })
            XCTAssertNotNil(model.amendment(for: issue))
            let host = try XCTUnwrap(
                NSApp.windows.compactMap(\.contentView).compactMap { panel(in: $0) }
                    .first { $0.rootView.model === model })
            let panelWindow = try XCTUnwrap(host.window)
            for _ in 0..<100 where !(panelWindow.firstResponder is NSTextView) {
                try await Task.sleep(for: .milliseconds(20))
            }
            let editor = try XCTUnwrap(panelWindow.firstResponder as? NSTextView)
            XCTAssertTrue(editor.isFieldEditor)
            XCTAssertTrue(editor.isDescendant(of: host))
            try await captureExploreWindow(panelWindow, named: "folder-overview-\(width)")
            editor.insertText("Öffnungs", replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            for _ in 0..<100 where model.selection == nil { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(model.query, "Öffnungs")
            XCTAssertEqual(model.selection, issue.id)
            try await captureExploreWindow(panelWindow, named: "folder-detail-\(width)")
            XCTAssertTrue(owner.exploreActive)
            XCTAssertNil(owner.documentURL)
            XCTAssertNil(owner.relatedPassages.chat)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: appearance)
                let dark = appearance == .darkAqua
                for _ in 0..<100 where model.dark != dark { try await Task.sleep(for: .milliseconds(20)) }
                XCTAssertEqual(model.dark, dark)
                XCTAssertEqual(model.selection, issue.id)
                XCTAssertFalse(host.visibleRect.isEmpty)
            }
            let escape = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: panelWindow.windowNumber, context: nil, characters: "\u{1b}",
                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            panelWindow.sendEvent(escape)
            for _ in 0..<100 where model.selection != nil { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertNil(model.selection, "Escape should return to the same filtered overview")
            XCTAssertEqual(model.query, "Öffnungs")
            XCTAssertTrue(owner.exploreActive)
            panelWindow.sendEvent(escape)
            for _ in 0..<100 where !model.query.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(model.query, "")
            let first = try XCTUnwrap(model.issues.first)
            let last = try XCTUnwrap(model.issues.last)
            let previous = try XCTUnwrap(model.issues.dropLast().last)
            XCTAssertNotEqual(first.id, previous.id)
            model.selection = last.id
            model.advance(from: last, forward: true)
            XCTAssertEqual(model.selection, last.id, "The end of the list must not wrap or index past its end")
            model.advance(from: first, forward: true)
            XCTAssertEqual(model.selection, last.id, "A button belonging to an earlier selection is stale")
            model.advance(from: last, forward: false)
            XCTAssertEqual(model.selection, previous.id)
            try await captureExploreWindow(panelWindow, named: "folder-navigation-\(width)")
            let previousGroup = try XCTUnwrap(previous.group)
            model.expandedGroups.remove(previousGroup)
            model.returnToResults()
            XCTAssertNil(model.selection)
            XCTAssertEqual(model.position, previous.id)
            XCTAssertTrue(model.expandedGroups.contains(previousGroup))
            let allIDs = model.issues.map(\.id)
            model.filter = .task
            model.query = "No matching task"
            XCTAssertTrue(model.issues.isEmpty)
            if width == 520 { try await captureExploreWindow(panelWindow, named: "folder-no-match") }
            model.showAllResults()
            XCTAssertEqual(model.filter, .all)
            XCTAssertEqual(model.query, "")
            XCTAssertEqual(model.issues.map(\.id), allIDs)
            model.selection = issue.id
            model.hide(issue)
            XCTAssertTrue(model.canReset)
            XCTAssertNil(model.selection)
            XCTAssertFalse(model.issues.contains { $0.id == issue.id })
            model.reset()
            XCTAssertEqual(model.issues.map(\.id), allIDs)
        }
    }
}
