import AppKit
import ReaderRendering
import XCTest
@testable import ReaderApp

@MainActor
final class AnnotationStateTests: XCTestCase {
    func testCommentCommandsRespectReadingContextAndExistingPrivateReferences() throws {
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
        review.confirmDeletion = { _, _, confirm in confirm() }
        review.openDocument(at: url)
        let comment = review.makeCommentItem(identifier: .init("comment"))
        let menu = NSMenu()
        review.populateMenu(menu)
        XCTAssertNil(menu.item(withTitle: "Highlight Privately"))
        let add = try XCTUnwrap(menu.item(withTitle: reviewString("Add Comment…")))
        let delete = try XCTUnwrap(menu.items.first { $0.title == reviewString("Delete Annotation") })
        let store = ReviewStore(document: url)

        XCTAssertFalse(comment.isEnabled)
        XCTAssertFalse(review.validateMenuItem(add))
        let selection = (reader.textView.string as NSString).range(of: "ridge")
        reader.textView.selectedRanges = [NSValue(range: NSRange(location: 1, length: 3)), NSValue(range: selection)]
        XCTAssertNil(reader.selectionActions?())
        XCTAssertFalse(comment.isEnabled)
        XCTAssertFalse(review.validateMenuItem(add))
        XCTAssertEqual(comment.toolTip, guidanceString("Select one continuous passage to comment."))
        reader.textView.setSelectedRange(selection)
        XCTAssertTrue(comment.isEnabled)
        XCTAssertTrue(review.validateMenuItem(add))
        // References saved by older versions stay private and navigable.
        let prior = try XCTUnwrap(ReviewCaptureContext(reader: reader, raw: source).capture())
        try store.update { $0.append(prior) }
        review.reload()
        sidebar.setNotesVisible(true)
        sidebar.revealNote(prior.id)
        XCTAssertEqual(reader.textView.selectedRange(), selection)
        let saved = try XCTUnwrap(store.load().first)
        XCTAssertEqual(try store.load().count, 1)
        XCTAssertFalse(ReviewDraft.shareable(saved))
        XCTAssertEqual(saved.intent, .note)
        XCTAssertEqual(saved.source?.range, (source as NSString).range(of: "ridge"))
        XCTAssertEqual(saved.source?.heading, "Review")
        XCTAssertEqual(saved.source?.digest, PassageAnchor.fingerprint(source))

        // A pending comparison cannot target a selection in the hidden reader.
        review.isComparisonActive = true
        XCTAssertFalse(comment.isEnabled)
        XCTAssertEqual(
            comment.toolTip, reviewString("Select a passage in one revision. Use Side by Side for removed text."))
        XCTAssertFalse(review.validateMenuItem(add))
        XCTAssertFalse(review.validateMenuItem(delete))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(delete.action), to: delete.target, from: delete))
        XCTAssertEqual(try store.load(), [saved])

        let earlier = ReaderView()
        try earlier.showRawMarkdown(source, at: url)
        let before = ReviewCaptureContext(reader: earlier, raw: source, side: "previous", commit: "a", path: "Guide.md")
        review.comparisonContexts = [before]
        let oldRange = (source as NSString).range(of: "ridge")
        earlier.textView.setSelectedRange(oldRange)
        XCTAssertTrue(comment.isEnabled)
        let older = try XCTUnwrap(before.capture())
        try store.update { $0.append(older) }
        review.reload()
        sidebar.revealNote(older.id)
        let snapshot = try XCTUnwrap(sidebar.selectedNote)
        XCTAssertNotEqual(saved.id, snapshot.id)
        XCTAssertEqual(snapshot.source?.side, "previous")
        XCTAssertEqual(try store.load().count, 2)
        earlier.textView.setSelectedRange(NSRange(location: 0, length: 0))
        sidebar.revealNote(snapshot.id)
        XCTAssertEqual(earlier.textView.selectedRange(), oldRange)
        XCTAssertEqual(reader.textView.selectedRange(), selection)
        review.deleteNote()
        sidebar.revealNote(saved.id)

        let inline = ReaderView()
        try inline.showRawComparison(source, at: url, comparedWith: "Removed text\n")
        review.comparisonContexts = [ReviewCaptureContext(reader: inline, raw: source, path: "Guide.md")]
        let combined = inline.textView.string as NSString
        inline.textView.setSelectedRange(combined.range(of: "Removed"))
        XCTAssertFalse(comment.isEnabled)
        inline.textView.setSelectedRange(NSRange(location: 0, length: combined.length))
        XCTAssertFalse(comment.isEnabled)
        inline.textView.setSelectedRange(combined.range(of: "ridge"))
        XCTAssertTrue(comment.isEnabled)
        XCTAssertEqual(inline.sourceRange(for: inline.textView.selectedRange()), saved.source?.range)

        review.comparisonContexts = []
        review.isComparisonActive = false
        XCTAssertTrue(comment.isEnabled)
        XCTAssertTrue(review.validateMenuItem(delete))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(delete.action), to: delete.target, from: delete))
        XCTAssertTrue(try store.load().isEmpty)
        let whitespace = (reader.textView.string as NSString).range(of: " ")
        reader.textView.setSelectedRange(whitespace)
        XCTAssertFalse(comment.isEnabled)
        XCTAssertFalse(review.validateMenuItem(add))
        review.closeDocument()
        XCTAssertFalse(comment.isEnabled)
        var actions: [String] = []
        review.prepareReview = { actions.append("prepare") }
        review.checkChanges = { actions.append("check") }
        review.populateMenu(menu)
        for title in [
            "Check Changes…", "Edit Comment…", "Attach to Selection", "Import Companion Notes", "Delete Annotation",
        ] {
            XCTAssertTrue(try XCTUnwrap(menu.item(withTitle: reviewString(title))).isHidden)
        }
        let visible = menu.items.filter { !$0.isHidden }
        XCTAssertFalse(visible.last?.isSeparatorItem == true)
        XCTAssertFalse(zip(visible, visible.dropFirst()).contains { $0.isSeparatorItem && $1.isSeparatorItem })
        review.hasReviewHistory = true
        review.populateMenu(menu)
        for title in ["Prepare Review…", "Check Changes…"] {
            let item = try XCTUnwrap(menu.items.first { $0.title == reviewString(title) })
            XCTAssertFalse(item.isHidden)
            XCTAssertTrue(review.validateMenuItem(item))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        XCTAssertEqual(actions, ["prepare", "check"])
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), source)
    }
}
