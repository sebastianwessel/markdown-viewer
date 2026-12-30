import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ReviewCaptureTests: XCTestCase {
    func testLinkAndUnlinkOpenRequestsAcrossFilesWithoutChangingTarget() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Guide.md")
        let otherURL = folder.appendingPathComponent("Changes.md")
        for file in [url, otherURL] { try "Trail".write(to: file, atomically: true, encoding: .utf8) }
        let reader = ReaderView()
        try reader.openDocument(at: url)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = reader
        defer { window.close() }
        let store = ReviewStore(document: url)
        let other = ReviewStore(document: otherURL)
        let note = ReviewNote(anchor: .document, comment: "Update the trail.", intent: .change, isDocument: true)
        let target = ReviewNote(anchor: .document, comment: "Which trail?", intent: .question, isDocument: true)
        let hidden = ReviewNote(anchor: .document, comment: "Personal", isDocument: true)
        let done = ReviewNote(anchor: .document, comment: "Done", intent: .change, resolved: true, isDocument: true)
        try store.update { $0 = [note, hidden] }
        try other.update { $0 = [target, done] }
        let sidebar = ReviewSidebar()
        let review = ReviewController(reader: reader, window: window)
        review.sidebar = sidebar
        review.load()
        review.openDocument(at: url)
        sidebar.revealNote(note.id)
        let menu = NSMenu()
        review.populateMenu(menu)
        let link = try XCTUnwrap(menu.items.first { $0.title == reviewString("Link to Another Request…") })
        XCTAssertFalse(review.validateMenuItem(link))
        review.reviewRoot = folder
        XCTAssertTrue(review.validateMenuItem(link))
        sidebar.revealNote(hidden.id)
        XCTAssertFalse(review.validateMenuItem(link))
        sidebar.revealNote(note.id)

        let picker = ReviewRequestPicker(request: note)
        picker.display(try ReviewDraft.collect(root: folder), root: folder)
        XCTAssertEqual(picker.targets.map(\.id), [target.id])
        let draft = try XCTUnwrap(picker.targets.first)
        review.link(note, to: draft)
        XCTAssertEqual(try store.load().first?.relatedID, target.id)
        XCTAssertEqual(try other.load(), [target, done])
        review.populateMenu(menu)
        let unlink = try XCTUnwrap(menu.items.first { $0.title == reviewString("Unlink Request") })
        XCTAssertTrue(review.validateMenuItem(unlink))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(unlink.action), to: unlink.target, from: unlink))
        XCTAssertEqual(try store.load(), [note, hidden])

        try other.update { $0[0].intent = .note }
        review.confirmDeletion = { _, _, confirm in confirm() }
        var conflicts = 0
        review.reportError = { _, _ in conflicts += 1 }
        review.link(note, to: draft)
        XCTAssertEqual(conflicts, 1)
        XCTAssertEqual(try store.load(), [note, hidden])
    }

    func testFormattedSelectionAndDocumentDraftStayBoundToTheirRevision() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Review.md")
        let raw = "# Trail\n\nTake the **ridge 🦊** at dawn.\n"
        let reader = ReaderView()
        try reader.showComparedSnapshot(raw, at: url, against: "New", otherURL: url, isCurrent: false, raw: false)
        let before = ReviewCaptureContext(reader: reader, raw: raw, side: "previous", commit: "a", path: "Trail.md")
        let range = (reader.textView.string as NSString).range(of: "ridge 🦊 at dawn")
        reader.textView.setSelectedRange(range)
        let note = try XCTUnwrap(before.capture())
        let source = try XCTUnwrap(note.source)
        XCTAssertEqual(source.digest, PassageAnchor.fingerprint(raw))
        XCTAssertEqual(source.range, (raw as NSString).range(of: "ridge 🦊** at dawn"))
        XCTAssertEqual(source.heading, "Trail")
        XCTAssertEqual(source.side, "previous")
        XCTAssertEqual(source.path, "Trail.md")
        XCTAssertEqual(source.commit, "a")
        XCTAssertEqual(before.range(for: note, comparing: true), range)
        let document = try XCTUnwrap(before.capture(wholeDocument: true))
        XCTAssertTrue(document.isDocument)
        XCTAssertEqual(document.intent, .note)
        XCTAssertEqual(document.source?.commit, "a")
        XCTAssertNil(document.source?.range)
        XCTAssertNil(before.range(for: document, comparing: true))

        let other = ReaderView()
        try other.showRawMarkdown(raw, at: url)
        for (side, commit, file) in [
            ("current", "a", "Trail.md"), ("previous", "b", "Trail.md"), ("previous", "a", "New.md"),
        ] {
            let context = ReviewCaptureContext(reader: other, raw: raw, side: side, commit: commit, path: file)
            XCTAssertNil(context.range(for: note, comparing: true))
        }
        let same = ReviewCaptureContext(reader: other, raw: raw, side: "previous", commit: "a", path: "Trail.md")
        XCTAssertEqual(same.range(for: note, comparing: true), source.range)
        let changed = raw + "A new line.\n"
        try other.showRawMarkdown(changed, at: url)
        let refreshed = ReviewCaptureContext(
            reader: other, raw: changed, side: "previous", commit: "a", path: "Trail.md")
        XCTAssertNil(refreshed.range(for: note, comparing: true))
        XCTAssertEqual(reader.rawMarkdown, raw)
    }

    func testComposerPreservesIntentAndSavesOnlyNonemptyComments() throws {
        _ = NSApplication.shared
        var results: [ReviewIntent] = []
        let sheet = CommentSheet(draft: ReviewNote(anchor: .document, isDocument: true)) { _, intent in
            results.append(intent)
            return true
        }
        let root = try XCTUnwrap(sheet.window?.contentView)
        root.layoutSubtreeIfNeeded()
        let choice = try XCTUnwrap(root.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        let composer = try XCTUnwrap(root.subviews.compactMap { $0 as? MarkdownComposerView }.first)
        let input = composer.textView
        let scroll = try XCTUnwrap(input.enclosingScrollView)
        let buttons = try XCTUnwrap(root.subviews.compactMap { $0 as? NSStackView }.first)
        let save = try XCTUnwrap(buttons.arrangedSubviews.compactMap { $0 as? NSButton }.last)
        XCTAssertFalse(scroll.documentVisibleRect.isEmpty)
        XCTAssertFalse(composer.frame.intersects(buttons.frame))
        XCTAssertEqual(choice.label(forSegment: choice.selectedSegment), ReviewIntent.note.reviewTitle)
        XCTAssertFalse(save.isEnabled)
        input.insertText("   ", replacementRange: input.selectedRange())
        XCTAssertFalse(save.isEnabled)
        input.insertText("Should we keep this?", replacementRange: input.selectedRange())
        XCTAssertTrue(save.isEnabled)
        for index in 0..<choice.segmentCount {
            choice.selectedSegment = index
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(choice.action), to: choice.target, from: choice))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(save.action), to: save.target, from: save))
        }
        XCTAssertEqual(results, [.note, .question, .change, .preserve])
        let existing = ReviewNote(anchor: .document, comment: "Keep it", intent: .preserve, isDocument: true)
        let editing = CommentSheet(draft: existing) { _, _ in true }
        let controls = try XCTUnwrap(editing.window?.contentView).subviews
        let edited = try XCTUnwrap(controls.compactMap { $0 as? NSSegmentedControl }.first)
        XCTAssertEqual(edited.label(forSegment: edited.selectedSegment), ReviewIntent.preserve.reviewTitle)
    }

    func testEarlierPrivateNotesAreImportedExplicitlyAndSiblingChangesAppearOnFocus() throws {
        struct Legacy: Encodable {
            let path: String
            let notes: [ReviewNote]
        }
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a window session.")
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Chapter.md")
        try Data("# Chapter".utf8).write(to: file)
        let store = ReviewStore(document: file)
        let note = ReviewNote(anchor: .document, comment: "Private", isDocument: true)
        let bytes = try JSONEncoder().encode(Legacy(path: file.path, notes: [note]))
        try FileManager.default.createDirectory(at: ReviewStore.directory, withIntermediateDirectories: true)
        try bytes.write(to: store.url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: store.url) }
        let owner = try ReaderWindow(url: file)
        defer { owner.close() }
        let review = try XCTUnwrap(owner.review)
        XCTAssertTrue(review.notes.isEmpty)
        let menu = NSMenu()
        review.populateMenu(menu)
        let item = try XCTUnwrap(menu.item(withTitle: reviewString("Import Earlier Private Notes")))
        XCTAssertFalse(item.isHidden)
        XCTAssertTrue(review.validateMenuItem(item))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertEqual(review.notes, [note])
        let focus = Notification(name: NSWindow.didBecomeKeyNotification, object: owner.window)
        try ReviewStore(document: file).update { $0[0].comment = "Changed" }
        owner.windowDidBecomeKey(focus)
        XCTAssertEqual(review.notes.first?.comment, "Changed")
        XCTAssertFalse(review.refreshSessionComments())
        try store.update { $0.removeAll() }
        owner.windowDidBecomeKey(focus)
        XCTAssertTrue(review.notes.isEmpty)
        XCTAssertEqual(try Data(contentsOf: store.url), bytes)
    }

    func testExplicitImportResolveReopenAndDeleteOperateOnPrivateCopy() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Guide.md")
        let markdown = "First paragraph.\n"
        try markdown.write(to: url, atomically: true, encoding: .utf8)
        let reader = ReaderView()
        try reader.openDocument(at: url)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = reader
        defer { window.close() }
        let store = ReviewStore(document: url)
        reader.textView.setSelectedRange(NSRange(location: 0, length: 5))
        var note = try XCTUnwrap(ReviewCaptureContext(reader: reader, raw: markdown).capture())
        note.intent = .change
        note.relatedID = UUID()
        note.comment = "Original"
        let companion = try JSONEncoder().encode([note])
        try companion.write(to: store.companionURL)
        let sidebar = ReviewSidebar()
        let review = ReviewController(reader: reader, window: window)
        review.sidebar = sidebar
        review.load()
        review.openDocument(at: url)
        XCTAssertTrue(review.notes.isEmpty)
        let menu = NSMenu()
        review.populateMenu(menu)
        let item = try XCTUnwrap(menu.items.first { $0.title == reviewString("Import Companion Notes") })
        XCTAssertTrue(review.validateMenuItem(item))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertEqual(sidebar.selectedNote?.id, note.id)
        XCTAssertEqual(sidebar.selectedNote?.intent, .note)
        XCTAssertNil(sidebar.selectedNote?.source)
        XCTAssertNil(sidebar.selectedNote?.relatedID)
        review.toggleResolved()
        XCTAssertTrue(try XCTUnwrap(store.load().first).resolved)
        review.toggleResolved()
        XCTAssertFalse(try XCTUnwrap(store.load().first).resolved)
        // A different window changes the selected note before Delete arrives.
        try store.update { $0[0].comment = "Edited elsewhere" }
        review.confirmDeletion = { _, _, confirm in confirm() }
        var conflicts = 0
        review.reportError = { _, _ in conflicts += 1 }
        review.deleteNote()
        XCTAssertEqual(conflicts, 1)
        XCTAssertEqual(try store.load().first?.comment, "Edited elsewhere")
        XCTAssertEqual(sidebar.selectedNote?.comment, "Edited elsewhere")
        review.deleteNote()
        XCTAssertTrue(try store.load().isEmpty)
        XCTAssertEqual(try Data(contentsOf: store.companionURL), companion)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), markdown)
    }
}
