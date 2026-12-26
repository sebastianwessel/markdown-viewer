import AppKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class DiffAnnotationTests: XCTestCase {
    private let current = "# Route\n\nTake the **ridge 🦊** at dawn.\n\nTake the **ridge 🦊** at dawn."
    private let prior = "# Route\n\nTake the **valley** at dusk."
    private var file: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Route.md") }

    private func split(_ view: ReaderView, raw: Bool, previous: Bool = false) throws -> ReviewCaptureContext {
        let markdown = previous ? prior : current
        try view.showComparedSnapshot(
            markdown, at: file, against: previous ? current : prior, otherURL: file, isCurrent: !previous, raw: raw)
        return ReviewCaptureContext(
            reader: view, raw: markdown, side: previous ? "previous" : "current",
            commit: previous ? "before" : "after", path: previous ? "Original.md" : "Route.md")
    }

    private func select(_ text: String, in view: ReaderView, last: Bool = false) throws -> NSRange {
        let range = (view.textView.string as NSString).range(
            of: text, options: last ? [.literal, .backwards] : .literal)
        guard range.location != NSNotFound else { throw NSError(domain: "Missing fixture passage", code: 1) }
        view.textView.setSelectedRange(range)
        return range
    }

    func testRepeatedQuoteKeepsItsOwnSourceLocationAcrossRenderingAndReading() throws {
        _ = NSApplication.shared
        let view = ReaderView()
        let raw = try split(view, raw: true)
        let rawRange = try select("ridge 🦊** at dawn", in: view, last: true)
        let note = try XCTUnwrap(raw.capture())
        let visible = try split(view, raw: false)
        let expected = try select("ridge 🦊 at dawn", in: view, last: true)
        XCTAssertEqual(visible.range(for: note, comparing: true), expected)
        let renderedNote = try XCTUnwrap(visible.capture())
        let original = try split(view, raw: true)
        XCTAssertEqual(original.range(for: renderedNote, comparing: true), rawRange)
        try view.showDocument(current, at: file)
        let reading = ReviewCaptureContext(reader: view, raw: current)
        XCTAssertEqual(reading.range(for: note, comparing: false), expected)
        let changed = current + "\n\nNew paragraph."
        try view.showDocument(changed, at: file)
        XCTAssertNil(ReviewCaptureContext(reader: view, raw: changed).range(for: note, comparing: false))
    }

    func testInlineCapturesOnlyUnmixedCurrentSource() throws {
        _ = NSApplication.shared
        let view = ReaderView()
        let markdown = "Keep the new terms.\n"
        for raw in [false, true] {
            if raw {
                try view.showRawComparison(markdown, at: file, comparedWith: "Keep the old terms.\n")
            } else {
                try view.showDocument(markdown, at: file, comparedWith: "Keep the old terms.\n")
            }
            let inline = ReviewCaptureContext(reader: view, raw: markdown, path: "Route.md")
            _ = try select("old", in: view)
            XCTAssertNil(inline.capture())
            view.textView.setSelectedRange(NSRange(location: 0, length: view.textView.string.utf16.count))
            XCTAssertNil(inline.capture())
            let added = try select("new", in: view)
            let note = try XCTUnwrap(inline.capture())
            XCTAssertEqual(note.source?.range, (markdown as NSString).range(of: "new"))
            XCTAssertEqual(inline.range(for: note, comparing: true), added)
        }
    }

    func testJumpToHiddenPreviousRestoresItsHighlightAndResolvedStateWithoutLosingCurrent() throws {
        _ = NSApplication.shared
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled],
            backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let reader = ReaderView()
        let left = ReaderView()
        let right = ReaderView()
        let sidebar = ReviewSidebar()
        let controller = ReviewController(reader: reader, window: host)
        let url = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".md")
        let store = ReviewStore(document: url)
        defer { _ = try? store.update { $0.removeAll() } }
        let before = try split(left, raw: false, previous: true)
        let oldRange = try select("valley", in: left)
        var old = try XCTUnwrap(before.capture())
        old.comment = "Why did this change?"
        old.intent = .question
        let after = try split(right, raw: true)
        let newRange = try select("ridge 🦊", in: right, last: true)
        var new = try XCTUnwrap(after.capture())
        new.comment = "Private"
        try store.update { $0 = [old, new] }
        try reader.showDocument(current, at: url)
        controller.sidebar = sidebar
        controller.load()
        controller.openDocument(at: url)
        let leftSurface = try XCTUnwrap(left.textView as? MediaTextView)
        let rightSurface = try XCTUnwrap(right.textView as? MediaTextView)
        let readingSurface = try XCTUnwrap(reader.textView as? MediaTextView)
        XCTAssertEqual(readingSurface.commentMargin.highlights.count, 1)
        var revealed: [UUID] = []
        var navigated: [NSRange] = []
        controller.canRevealRevision = { before.matchesRevision(of: $0) }
        controller.revealRevision = { [weak controller] note in
            revealed.append(note.id)
            controller?.comparisonContexts = [before, after]
        }
        controller.onRevealPassage = { view, range in
            XCTAssertTrue(view === left)
            navigated.append(range)
        }
        controller.isComparisonActive = true
        controller.comparisonContexts = [after]
        XCTAssertTrue(revealed.isEmpty)
        XCTAssertEqual(rightSurface.commentMargin.highlights, [newRange])
        XCTAssertTrue(leftSurface.commentMargin.highlights.isEmpty)
        controller.guidedIntent = .question
        sidebar.showNotes()
        sidebar.selectSilently(old.id)
        let menu = NSMenu()
        controller.populateMenu(menu)
        let attach = try XCTUnwrap(menu.item(withTitle: reviewString("Attach to Selection")))
        XCTAssertFalse(controller.validateMenuItem(attach))
        sidebar.attachSelected?()
        XCTAssertEqual(try store.load().first, old)
        XCTAssertTrue(try XCTUnwrap(right.selectionActions?()).autoCompose)
        sidebar.revealNote(old.id)
        XCTAssertEqual(revealed, [old.id])
        XCTAssertEqual(navigated, [oldRange])
        XCTAssertEqual(leftSurface.commentMargin.highlights, [oldRange])
        XCTAssertEqual(rightSurface.commentMargin.highlights, [newRange])
        controller.toggleResolved()
        XCTAssertTrue(leftSurface.commentMargin.highlights.isEmpty)
        XCTAssertEqual(rightSurface.commentMargin.highlights, [newRange])
        XCTAssertTrue(try XCTUnwrap(store.load().first).resolved)
        controller.toggleResolved()
        XCTAssertEqual(leftSurface.commentMargin.highlights, [oldRange])
        controller.comparisonContexts = []
        controller.isComparisonActive = false
        XCTAssertTrue(leftSurface.commentMargin.highlights.isEmpty)
        XCTAssertTrue(rightSurface.commentMargin.highlights.isEmpty)
        XCTAssertEqual(readingSurface.commentMargin.highlights.count, 1)
        XCTAssertEqual(try store.load(), [old, new])
        controller.closeDocument()
        XCTAssertTrue(readingSurface.commentMargin.highlights.isEmpty)
    }

    func testFreshHighlightOverResolvedFeedbackDoesNotReopenOrReplaceIt() throws {
        _ = NSApplication.shared
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled],
            backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let reader = ReaderView()
        let left = ReaderView()
        let sidebar = ReviewSidebar()
        let controller = ReviewController(reader: reader, window: host)
        let url = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".md")
        let store = ReviewStore(document: url)
        defer { _ = try? store.update { $0.removeAll() } }
        let before = try split(left, raw: false, previous: true)
        let oldRange = try select("valley", in: left)
        var old = try XCTUnwrap(before.capture())
        old.comment = "Already handled"
        old.resolved = true
        try store.update { $0 = [old] }
        controller.sidebar = sidebar
        controller.load()
        controller.readingCopyAvailable = false
        controller.openDocument(at: url)
        controller.isComparisonActive = true
        controller.comparisonContexts = [before]
        let surface = try XCTUnwrap(left.textView as? MediaTextView)
        XCTAssertTrue(surface.commentMargin.highlights.isEmpty)
        var passages: [NSRange] = []
        controller.onRevealPassage = { reader, range in
            XCTAssertTrue(reader === left)
            passages.append(range)
        }
        let actions = try XCTUnwrap(left.selectionActions?())
        let reference = try XCTUnwrap(before.capture())
        try store.update { $0.append(reference) }
        controller.reload()
        XCTAssertTrue(controller.focusComment(reference))
        XCTAssertEqual(passages, [oldRange])
        XCTAssertEqual(try store.load().count, 2)
        XCTAssertEqual(try store.load().first, old)
        XCTAssertEqual(surface.commentMargin.highlights, [oldRange])
        let next = url.appendingPathExtension("md")
        controller.openDocument(at: next)
        defer { _ = try? ReviewStore(document: next).update { $0.removeAll() } }
        XCTAssertTrue(surface.commentMargin.highlights.isEmpty)
        XCTAssertNil(left.selectionActions?())
        try XCTUnwrap(actions.comment)()
        XCTAssertTrue(try ReviewStore(document: next).load().isEmpty)
    }

    func testReadingNotesNeverCrossIntoPreviousOrDisplayOnAReplacedSnapshot() throws {
        _ = NSApplication.shared
        let view = ReaderView()
        try view.showDocument(current, at: file)
        let reading = ReviewCaptureContext(reader: view, raw: current)
        _ = try select("ridge 🦊", in: view, last: true)
        var local = try XCTUnwrap(reading.capture())
        let visible = try split(view, raw: true)
        XCTAssertTrue(visible.matchesRevision(of: local))
        XCTAssertEqual(visible.range(for: local, comparing: true), local.source?.range)
        let earlier = ReviewCaptureContext(
            reader: view, raw: current, side: "previous", commit: "after", path: "Route.md")
        XCTAssertFalse(earlier.matchesRevision(of: local))
        XCTAssertNil(earlier.range(for: local, comparing: true))
        let replacement = ReviewCaptureContext(reader: view, raw: current + "new", path: "Route.md")
        XCTAssertFalse(replacement.matchesRevision(of: local))
        XCTAssertNil(replacement.range(for: local, comparing: true))
        local.source = nil
        XCTAssertFalse(visible.matchesRevision(of: local))
        XCTAssertNil(visible.range(for: local, comparing: true))
    }
}
