import AppKit
import CoreGraphics
import ReaderRendering
import XCTest
@testable import ReaderApp

@MainActor
final class ReviewWorkflowTests: XCTestCase {
    private func descendants<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        root.subviews.flatMap { child in
            (child as? T).map { [$0] } ?? [] + descendants(type, in: child)
        }
    }

    /// Drive the same target/actions as the window toolbar, sheet and annotation sidebar.
    func testAddEditAndReopenCommentOnFormattedSelection() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Presenting AppKit sheets requires a logged-in desktop session.")
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Review.md")
        let source = "# Review\n\nChoose the **ridge 🦊** at dawn.\n"
        try source.write(to: url, atomically: true, encoding: .utf8)

        let controller = try ReaderWindow(url: url)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let reader = controller.reader
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let toolbarItem = try XCTUnwrap(window.toolbar?.items.first { $0.label == reviewString("Add Comment") })
        XCTAssertFalse(toolbarItem.isEnabled)
        let passage = (reader.textView.string as NSString).range(of: "ridge 🦊 at dawn")
        reader.textView.setSelectedRange(passage)
        XCTAssertTrue(toolbarItem.isEnabled)
        let store = ReviewStore(document: url)

        func composer() async throws -> (NSWindow, NSTextView, NSButton) {
            for _ in 0..<50 where window.attachedSheet == nil { try await Task.sleep(nanoseconds: 10_000_000) }
            let sheet = try XCTUnwrap(window.attachedSheet)
            let root = try XCTUnwrap(sheet.contentView)
            let field = try XCTUnwrap(descendants(NSTextView.self, in: root).first)
            let save = try XCTUnwrap(descendants(NSButton.self, in: root).first { $0.title == reviewString("Save") })
            XCTAssertTrue(sheet.firstResponder === field)
            XCTAssertTrue(descendants(NSTextField.self, in: root).contains { $0.stringValue == "ridge 🦊 at dawn" })
            return (sheet, field, save)
        }
        func enter(_ value: String, in field: NSTextView) {
            field.selectAll(nil)
            field.insertText(value, replacementRange: field.selectedRange())
        }
        func sheetClosed() async throws {
            // Sheet dismissal involves WindowServer animation. Wait for the
            // observable completion on both local and hosted desktops.
            for _ in 0..<150 {
                if window.attachedSheet == nil && toolbarItem.isEnabled { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTAssertNil(window.attachedSheet, "Comment sheet should close")
            XCTAssertTrue(toolbarItem.isEnabled, "Comment action should be restored after the sheet closes")
        }

        // Retain the selected passage when the sheet takes keyboard focus.
        let action = try XCTUnwrap(toolbarItem.action)
        XCTAssertTrue(NSApp.sendAction(action, to: toolbarItem.target, from: toolbarItem))
        let (_, field, save) = try await composer()
        XCTAssertFalse(save.isEnabled)
        enter("  \n", in: field)
        XCTAssertFalse(save.isEnabled)
        enter("Review the ridge route.\nCheck it before dawn.", in: field)
        XCTAssertTrue(save.isEnabled)
        reader.textView.setSelectedRange(NSRange(location: 0, length: 0))
        save.performClick(nil)
        try await sheetClosed()
        let created = try XCTUnwrap(store.load().first)
        XCTAssertEqual(created.anchor.quote, "ridge 🦊 at dawn")
        XCTAssertEqual(created.comment, "Review the ridge route.\nCheck it before dawn.")
        XCTAssertEqual(sidebar.selectedNote?.id, created.id)
        XCTAssertEqual(reader.textView.selectedRange(), passage)

        let edit = try XCTUnwrap(descendants(NSButton.self, in: sidebar.view).first { $0.title == reviewString("Edit Comment…") })
        edit.performClick(nil)
        let (_, editing, editSave) = try await composer()
        XCTAssertEqual(editing.string, created.comment)
        enter("Agreed. Take the ridge.", in: editing)
        editSave.performClick(nil)
        try await sheetClosed()
        XCTAssertEqual(try store.load().map(\.id), [created.id])
        XCTAssertEqual(try store.load().first?.comment, "Agreed. Take the ridge.")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), source)
        controller.close()

        let reopened = try ReaderWindow(url: url)
        defer { reopened.close() }
        let newSplit = try XCTUnwrap(reopened.window?.contentViewController as? NSSplitViewController)
        let newReader = reopened.reader
        let newSidebar = try XCTUnwrap(newSplit.splitViewItems.first?.viewController as? ReviewSidebar)
        newSplit.splitViewItems.first?.isCollapsed = true
        newReader.onCommentMarker?(created.id)
        XCTAssertFalse(newSplit.splitViewItems[0].isCollapsed)
        XCTAssertEqual(newSidebar.selectedNote?.comment, "Agreed. Take the ridge.")
        XCTAssertEqual(newReader.textView.selectedRange(), passage)
        XCTAssertTrue(descendants(NSTextView.self, in: newSidebar.view).contains { $0.string.contains("Agreed. Take the ridge.") })
    }
}
