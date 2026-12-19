import Foundation
import XCTest
@testable import ReaderRendering

final class ReviewNoteTests: XCTestCase {
    private func anchor(_ text: String, quote: String, last: Bool = false) throws -> PassageAnchor {
        let selection = (text as NSString).range(of: quote, options: last ? .backwards : [])
        return try XCTUnwrap(PassageAnchor(text: text, selection: selection, sourceRange: selection,
                                           digest: PassageAnchor.fingerprint(text)))
    }

    @MainActor
    func testReopenFormattedSelectionWithSavedCommentAfterMarkdownEdit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Runbook.md")
        let original = "Please **restart** the [worker](https://example.org)."
        try original.write(to: url, atomically: true, encoding: .utf8)
        let view = ReaderView()
        try view.openDocument(at: url)
        let text = view.textView.string
        let selection = (text as NSString).range(of: "restart the worker")
        let anchor = try XCTUnwrap(PassageAnchor(text: text, selection: selection, sourceRange: view.sourceRange(for: selection),
                                                 digest: PassageAnchor.fingerprint(text)))
        let raw = try XCTUnwrap(anchor.sourceRange)
        XCTAssertTrue((original as NSString).substring(with: raw).contains("** the ["))
        let store = ReviewStore(document: url)
        try store.update { $0.append(ReviewNote(anchor: anchor, comment: "Confirm the worker name.")) }
        let modified = "# New heading\n\n" + original
        try modified.write(to: url, atomically: true, encoding: .utf8)
        try view.openDocument(at: url)
        let saved = try XCTUnwrap(store.load().first)
        XCTAssertEqual(saved.comment, "Confirm the worker name.")
        let rendered = view.textView.string
        let restored = try XCTUnwrap(saved.anchor.resolve(in: rendered, digest: PassageAnchor.fingerprint(rendered)))
        XCTAssertGreaterThan(restored.location, selection.location)
        XCTAssertEqual((rendered as NSString).substring(with: restored), anchor.quote)
    }

    func testEditedDocumentResolvesQuotedUnicodePassage() throws {
        let original = "Alpha 🦊 restart now.\nBeta 🐳 restart now."
        let mark = try anchor(original, quote: "restart", last: true)
        let modified = "Introduction\n" + original
        XCTAssertEqual(mark.resolve(in: modified, digest: PassageAnchor.fingerprint(modified)),
                       (modified as NSString).range(of: "restart", options: .backwards))
    }

    func testAmbiguityAndRemovedPassagesStayUnresolved() throws {
        let original = "Repeat this once.\nRepeat this once."
        let mark = try anchor(original, quote: "this", last: true)
        XCTAssertEqual(mark.resolve(in: original, digest: PassageAnchor.fingerprint(original)),
                       (original as NSString).range(of: "this", options: .backwards))
        let modified = "Intro\nRepeat this once.\nRepeat this once.\n"
        XCTAssertNil(mark.resolve(in: modified, digest: PassageAnchor.fingerprint(modified)))
        XCTAssertNil(mark.resolve(in: "Gone", digest: PassageAnchor.fingerprint("Gone")))
    }

    func testConcurrentReaderUpdatesKeepBothNotes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReviewStore(document: root.appendingPathComponent("notes.md"))
        let passage = try anchor("Try this", quote: "this")
        let notes = [ReviewNote(anchor: passage, comment: "first"), ReviewNote(anchor: passage, comment: "second")]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for note in notes {
                group.addTask { _ = try store.update { $0.append(note) } }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(Set(try store.load().map(\.id)), Set(notes.map(\.id)))
    }

    func testCompanionRoundTripAndCorruptFilePreservation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let md = root.appendingPathComponent("notes.md")
        try "Try this".write(to: md, atomically: true, encoding: .utf8)
        let store = ReviewStore(document: md)
        XCTAssertEqual(try store.load(), [])
        let note = ReviewNote(anchor: try anchor("Try this", quote: "this"), comment: "Check wording")
        try store.update { $0.append(note) }
        XCTAssertEqual(try store.load(), [note])
        XCTAssertEqual(try String(contentsOf: md, encoding: .utf8), "Try this")
        try Data("invalid".utf8).write(to: store.url)
        XCTAssertThrowsError(try store.update { $0 = [] })
        XCTAssertEqual(try Data(contentsOf: store.url), Data("invalid".utf8))
    }
}
