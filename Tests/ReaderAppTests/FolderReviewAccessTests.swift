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
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Schichtplan.md")
        let tasks = "# Schichtplan\n\n- [ ] Abrechnung prüfen\n- [ ] Prüfe die Änderung der Öffnungszeiten"
        try Data(tasks.utf8).write(to: file)
        for width in [520, 960, 1360] {
            let owner = try ReaderWindow(root: root, document: nil)
            defer { owner.close() }
            let window = try XCTUnwrap(owner.window)
            window.setFrameAutosaveName("")
            window.setContentSize(NSSize(width: width, height: 640))
            owner.showWindow(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            owner.checkFolder(nil)
            let model = try XCTUnwrap(owner.relatedPassages.folder)
            for _ in 0..<300 where model.snapshot == nil { try await Task.sleep(for: .milliseconds(20)) }
            let issue = try XCTUnwrap(model.issues.first { $0.title.contains("Öffnungszeiten") })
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
            editor.insertText("Öffnungs", replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            for _ in 0..<100 where model.selection == nil { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(model.query, "Öffnungs")
            XCTAssertEqual(model.selection, issue.id)
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            for _ in 0..<100 where !model.query.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(model.query, "")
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
        }
    }
}
