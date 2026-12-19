import AppKit
import ReaderRendering
import XCTest
@testable import ReaderApp

@MainActor
final class AnnotationStateTests: XCTestCase {
    func testAnnotationCommandsFollowReadingContextAndAvoidDuplicateHighlight() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Guide.md")
        let source = "# Review\n\nChoose the **ridge** at dawn.\n"
        try source.write(to: url, atomically: true, encoding: .utf8)
        let reader = ReaderView()
        try reader.openDocument(at: url)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = reader
        defer { window.close() }
        let sidebar = ReviewSidebar()
        let review = ReviewController(reader: reader, window: window)
        review.sidebar = sidebar
        review.load()
        review.openDocument(at: url)
        let comment = review.makeCommentItem(identifier: .init("comment"))
        let menu = NSMenu()
        review.populateMenu(menu)
        let highlight = try XCTUnwrap(menu.items.first { $0.title == reviewString("Highlight Selection") })
        let delete = try XCTUnwrap(menu.items.first { $0.title == reviewString("Delete Annotation") })
        let store = ReviewStore(document: url)

        XCTAssertFalse(comment.isEnabled)
        XCTAssertFalse(review.validateMenuItem(highlight))
        let selection = (reader.textView.string as NSString).range(of: "ridge")
        reader.textView.setSelectedRange(selection)
        XCTAssertTrue(comment.isEnabled)
        XCTAssertTrue(review.validateMenuItem(highlight))
        for _ in 0..<2 {
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(highlight.action), to: highlight.target, from: highlight))
        }
        let saved = try XCTUnwrap(store.load().first)
        XCTAssertEqual(try store.load().count, 1)
        XCTAssertEqual(sidebar.selectedNote?.id, saved.id)

        review.isComparisonActive = true
        XCTAssertFalse(comment.isEnabled)
        XCTAssertEqual(comment.toolTip, reviewString("Return to reading to edit notes."))
        XCTAssertFalse(review.validateMenuItem(highlight))
        XCTAssertFalse(review.validateMenuItem(delete))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(delete.action), to: delete.target, from: delete))
        XCTAssertEqual(try store.load(), [saved])

        review.isComparisonActive = false
        XCTAssertTrue(comment.isEnabled)
        XCTAssertTrue(review.validateMenuItem(delete))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(delete.action), to: delete.target, from: delete))
        XCTAssertTrue(try store.load().isEmpty)
        let whitespace = (reader.textView.string as NSString).range(of: " ")
        reader.textView.setSelectedRange(whitespace)
        XCTAssertFalse(comment.isEnabled)
        XCTAssertFalse(review.validateMenuItem(highlight))
        review.closeDocument()
        XCTAssertFalse(comment.isEnabled)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), source)
    }
}
