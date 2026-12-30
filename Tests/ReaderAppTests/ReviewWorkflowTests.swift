import AppKit
import CoreGraphics
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ReviewWorkflowTests: XCTestCase {
    private func descendants<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        root.subviews.flatMap { child in
            ((child as? T).map { [$0] } ?? []) + descendants(type, in: child)
        }
    }

    private var editor: NSView? {
        for window in NSApp.windows where window.isVisible {
            guard let content = window.contentView else { continue }
            if content.identifier == CommentSheet.editorID { return content }
            if let editor = descendants(NSView.self, in: content).first(where: {
                $0.identifier == CommentSheet.editorID
            }) {
                return editor
            }
        }
        return nil
    }

    private func composer() async throws -> (NSTextView, NSButton) {
        for _ in 0..<100 where editor == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        let root = try XCTUnwrap(editor)
        let field = try XCTUnwrap(descendants(NSTextView.self, in: root).first)
        let save = try XCTUnwrap(descendants(NSButton.self, in: root).first { $0.title == reviewString("Save") })
        XCTAssertTrue(root.window?.firstResponder === field)
        XCTAssertTrue(descendants(NSTextField.self, in: root).contains { $0.stringValue == "ridge 🦊 at dawn" })
        return (field, save)
    }

    private func enter(_ value: String, in field: NSTextView) {
        field.selectAll(nil)
        field.insertText(value, replacementRange: field.selectedRange())
    }

    private func waitForDismissal() async throws {
        for _ in 0..<150 where editor != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNil(editor)
    }

    /// Drive the same target/actions as the Review menu and the passage marker.
    func testAddEditAndReopenCommentOnFormattedSelection() async throws {
        try XCTSkipIf(
            CGSessionCopyCurrentDictionary() == nil, "Presenting AppKit popovers requires a logged-in desktop session.")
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
        let sidebar = try XCTUnwrap(split.splitViewItems.first)
        sidebar.isCollapsed = true
        window.contentView?.layoutSubtreeIfNeeded()
        let menu = NSMenu()
        controller.populateReviewMenu(menu)
        let command = try XCTUnwrap(menu.item(withTitle: reviewString("Add Comment…")))
        let review = try XCTUnwrap(controller.review)
        XCTAssertFalse(review.validateMenuItem(command))
        let passage = (reader.textView.string as NSString).range(of: "ridge 🦊 at dawn")
        reader.textView.setSelectedRange(passage)
        XCTAssertTrue(review.validateMenuItem(command))
        let store = ReviewStore(document: url)

        let action = try XCTUnwrap(command.action)
        XCTAssertTrue(NSApp.sendAction(action, to: command.target, from: command))
        let (field, save) = try await composer()
        XCTAssertNil(window.attachedSheet)
        XCTAssertFalse(save.isEnabled)
        enter("  \n", in: field)
        XCTAssertFalse(save.isEnabled)
        enter("Review the ridge route.\nCheck it before dawn.", in: field)
        XCTAssertTrue(save.isEnabled)
        save.performClick(nil)
        try await waitForDismissal()
        let created = try XCTUnwrap(store.load().first)
        XCTAssertEqual(created.anchor.quote, "ridge 🦊 at dawn")
        XCTAssertEqual(created.comment, "Review the ridge route.\nCheck it before dawn.")
        XCTAssertTrue(sidebar.isCollapsed)

        reader.onCommentMarker?(created.id)
        let (editing, editSave) = try await composer()
        XCTAssertEqual(editing.string, created.comment)
        enter("Agreed. Take the ridge.", in: editing)
        editSave.performClick(nil)
        try await waitForDismissal()
        XCTAssertEqual(try store.load().map(\.id), [created.id])
        XCTAssertEqual(try store.load().first?.comment, "Agreed. Take the ridge.")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), source)
        XCTAssertTrue(sidebar.isCollapsed)
        controller.close()

        let reopened = try ReaderWindow(url: url)
        defer { reopened.close() }
        let newWindow = try XCTUnwrap(reopened.window)
        newWindow.makeKeyAndOrderFront(nil)
        let newSplit = try XCTUnwrap(newWindow.contentViewController as? NSSplitViewController)
        newSplit.splitViewItems.first?.isCollapsed = true
        newWindow.contentView?.layoutSubtreeIfNeeded()
        reopened.reader.onCommentMarker?(created.id)
        let (saved, _) = try await composer()
        XCTAssertNil(newWindow.attachedSheet)
        XCTAssertEqual(saved.string, "Agreed. Take the ridge.")
        XCTAssertTrue(newSplit.splitViewItems[0].isCollapsed)
        let cancel = try XCTUnwrap(
            descendants(NSButton.self, in: XCTUnwrap(editor)).first { $0.title == reviewString("Cancel") })
        cancel.performClick(nil)
        try await waitForDismissal()
    }
}
