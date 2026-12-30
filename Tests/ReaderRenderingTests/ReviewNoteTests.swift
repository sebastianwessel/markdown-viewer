import Darwin
import Foundation
import XCTest

@testable import ReaderRendering

final class ReviewNoteTests: XCTestCase {
    private func anchor(_ text: String, quote: String, last: Bool = false) throws -> PassageAnchor {
        let selection = (text as NSString).range(of: quote, options: last ? .backwards : [])
        return try XCTUnwrap(
            PassageAnchor(
                text: text, selection: selection, sourceRange: selection,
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
        let anchor = try XCTUnwrap(
            PassageAnchor(
                text: text, selection: selection, sourceRange: view.sourceRange(for: selection),
                digest: PassageAnchor.fingerprint(text)))
        let raw = try XCTUnwrap(anchor.sourceRange)
        XCTAssertTrue((original as NSString).substring(with: raw).contains("** the ["))
        let store = ReviewStore(document: url, directory: root.appendingPathComponent("private"))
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
        XCTAssertEqual(
            mark.resolve(in: modified, digest: PassageAnchor.fingerprint(modified)),
            (modified as NSString).range(of: "restart", options: .backwards))
    }

    func testAmbiguityAndRemovedPassagesStayUnresolved() throws {
        let original = "Repeat this once.\nRepeat this once."
        let mark = try anchor(original, quote: "this", last: true)
        XCTAssertEqual(
            mark.resolve(in: original, digest: PassageAnchor.fingerprint(original)),
            (original as NSString).range(of: "this", options: .backwards))
        let modified = "Intro\nRepeat this once.\nRepeat this once.\n"
        XCTAssertNil(mark.resolve(in: modified, digest: PassageAnchor.fingerprint(modified)))
        XCTAssertNil(mark.resolve(in: "Gone", digest: PassageAnchor.fingerprint("Gone")))
    }

    func testConcurrentReaderUpdatesKeepBothNotes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReviewStore(
            document: root.appendingPathComponent("notes.md"),
            directory: root.appendingPathComponent("private"))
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

    func testSingleFileNoteDoesNotRequireListingTheParentFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("Guide.md")
        defer {
            _ = chmod(root.path, 0o700)
            try? FileManager.default.removeItem(at: root)
        }
        try Data("Read me".utf8).write(to: file)
        try XCTSkipIf(geteuid() == 0, "Root bypasses directory read permissions")
        XCTAssertEqual(chmod(root.path, 0o100), 0)
        XCTAssertNil(ReaderDirectoryIdentity(root))
        let store = ReviewStore(document: file)
        try store.update { $0.append(ReviewNote(anchor: .document, comment: "Check wording", isDocument: true)) }
        let reopened = ReviewStore(document: file)
        XCTAssertEqual(try reopened.load().map(\.comment), ["Check wording"])
    }

    func testSessionSharesCommentsAcrossWindowsWithoutWritingAndStartsEmptyAfterRestart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let md = root.appendingPathComponent("notes.md")
        try "Try this".write(to: md, atomically: true, encoding: .utf8)
        let store = ReviewStore(document: md, directory: root.appendingPathComponent("private"))
        XCTAssertEqual(try store.load(), [])
        let note = ReviewNote(anchor: try anchor("Try this", quote: "this"), comment: "Check wording")
        try store.update { $0.append(note) }
        XCTAssertEqual(try store.load(), [note])
        XCTAssertEqual(try String(contentsOf: md, encoding: .utf8), "Try this")
        let directory = root.appendingPathComponent("private")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertEqual(try ReviewStore(document: md, directory: directory).load(), [note])
        XCTAssertTrue(try ReviewStore(document: md, directory: directory, session: .init()).load().isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["notes.md"])
    }

    func testAtomicSaveKeepsNotesButReplacingTheProjectFolderDoesNot() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let project = root.appendingPathComponent("Guide")
        try manager.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let file = project.appendingPathComponent("Cover.md")
        try Data("Policy".utf8).write(to: file)
        let original = ReviewStore(document: file)
        let note = ReviewNote(anchor: .document, comment: "For the first project only", isDocument: true)
        try original.update { $0 = [note] }
        try Data("Updated policy".utf8).write(to: file, options: .atomic)
        XCTAssertEqual(try ReviewStore(document: file).load(), [note])
        let first = root.appendingPathComponent("First")
        try manager.moveItem(at: project, to: first)
        try manager.createDirectory(at: project, withIntermediateDirectories: false)
        try Data("Updated policy".utf8).write(to: file)
        let replacement = ReviewStore(document: file)
        XCTAssertThrowsError(try original.load())
        XCTAssertThrowsError(try original.update { $0.removeAll() })
        XCTAssertTrue(try replacement.load().isEmpty)
        XCTAssertTrue(try ReviewStore.documents(in: project).isEmpty)
        let other = ReviewNote(anchor: .document, comment: "Second project", isDocument: true)
        try replacement.update { $0 = [other] }
        XCTAssertEqual(try ReviewStore(document: file).load(), [other])
        try manager.removeItem(at: project)
        try manager.moveItem(at: first, to: project)
        XCTAssertEqual(try original.load(), [note])
        XCTAssertEqual(try ReviewStore.documents(in: project), [file])
    }

    func testEarlierPrivateNotesRequireExplicitImportAndRemainUntouched() throws {
        struct Legacy: Encodable {
            let path: String
            let notes: [ReviewNote]
        }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent("private")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = root.appendingPathComponent("Policy.md")
        try "Policy".write(to: document, atomically: true, encoding: .utf8)
        let store = ReviewStore(document: document, directory: directory)
        let earlier = ReviewNote(anchor: .document, comment: "From a previous version", isDocument: true)
        let current = ReviewNote(anchor: .document, comment: "For this session", isDocument: true)
        let legacy = try JSONEncoder().encode(Legacy(path: document.path, notes: [earlier]))
        try legacy.write(to: store.url)
        XCTAssertTrue(try store.load().isEmpty)
        XCTAssertTrue(try ReviewStore.documents(in: root, directory: directory).isEmpty)
        try store.update { $0 = [current] }
        XCTAssertEqual(try store.importEarlierNotes(), [current, earlier])
        try store.update { $0[1].comment = "Edited" }
        XCTAssertEqual(try store.importEarlierNotes().map(\.comment), ["For this session", "Edited"])
        try store.update { $0.removeAll() }
        XCTAssertEqual(try Data(contentsOf: store.url), legacy)
        let invalid = try JSONEncoder().encode(Legacy(path: "Another file", notes: [earlier]))
        try invalid.write(to: store.url)
        XCTAssertThrowsError(try store.importEarlierNotes())
        XCTAssertTrue(try store.load().isEmpty)
        XCTAssertEqual(try Data(contentsOf: store.url), invalid)
    }

    func testRemainingCopyOfRemovedPassageCannotStealItsNote() throws {
        for original in [
            "Alpha 🦊 restart now.\nBeta 🐳 restart now.",
            "Alpha 🦊 restart now.\nAlpha 🦊 restart now.",
        ] {
            let mark = try anchor(original, quote: "restart", last: true)
            let saved = try JSONDecoder().decode(PassageAnchor.self, from: JSONEncoder().encode(mark))
            let remaining = "Alpha 🦊 restart now."
            XCTAssertNil(saved.resolve(in: remaining, digest: PassageAnchor.fingerprint(remaining)))
        }
        let repeated = try anchor("aaaa", quote: "aaa", last: true)
        XCTAssertNil(repeated.resolve(in: "aaa", digest: PassageAnchor.fingerprint("aaa")))
        let first = try anchor("Same word.\nSame word.", quote: "word")
        XCTAssertNil(first.resolve(in: "Same word.\n", digest: PassageAnchor.fingerprint("Same word.\n")))
    }

    func testPrivateRecordsAreKeyedByCanonicalURLAndScopedToFolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let repo = root.appendingPathComponent("docs")
        let nested = repo.appendingPathComponent("inner")
        let directory = root.appendingPathComponent("private")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let original = nested.appendingPathComponent("guide.md")
        try "Try this".write(to: original, atomically: true, encoding: .utf8)
        let alias = repo.appendingPathComponent("alias.md")
        try fm.createSymbolicLink(at: alias, withDestinationURL: original)
        let store = ReviewStore(document: original, directory: directory)
        let other = ReviewStore(document: root.appendingPathComponent("docs-other/guide.md"), directory: directory)
        XCTAssertEqual(try ReviewStore.documents(in: repo, directory: directory), [])
        let source = ReviewSource(
            digest: PassageAnchor.fingerprint("Try this"), range: NSRange(location: 4, length: 4),
            side: "previous", commit: "abc123", path: "old.md", heading: "Try")
        let request = ReviewNote(
            anchor: try anchor("Try this", quote: "this"), comment: "Keep",
            intent: .preserve, resolved: true, source: source)
        let general = ReviewNote(anchor: .document, comment: "Why?", intent: .question, isDocument: true)
        try store.update { $0 = [request, general] }
        try other.update { $0.append(general) }
        XCTAssertEqual(try ReviewStore(document: alias, directory: directory).load(), [request, general])
        let snapshot = ReviewStore(pinnedDocument: alias, directory: directory)
        XCTAssertNotEqual(snapshot.url, store.url)
        XCTAssertTrue(try snapshot.load().isEmpty)
        XCTAssertEqual(try ReviewStore.documents(in: repo, directory: directory), [original.resolvingSymlinksInPath()])
        XCTAssertFalse(fm.fileExists(atPath: directory.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: nested.path), ["guide.md"])
        try store.update { $0.removeAll() }
        XCTAssertFalse(fm.fileExists(atPath: store.url.path))
        XCTAssertEqual(try ReviewStore.documents(in: repo, directory: directory), [])
        XCTAssertEqual(try other.load(), [general])
    }

    func testBrokenLegacyRecordDoesNotBlockSessionComments() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("one")
        let directory = root.appendingPathComponent("private")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let valid = ReviewStore(document: first.appendingPathComponent("guide.md"), directory: directory)
        let broken = ReviewStore(document: root.appendingPathComponent("two/guide.md"), directory: directory)
        let note = ReviewNote(anchor: .document, comment: "Review", isDocument: true)
        try valid.update { $0.append(note) }
        try Data("invalid".utf8).write(to: broken.url)
        XCTAssertEqual(
            try ReviewStore.documents(in: first, directory: directory).map(\.lastPathComponent), ["guide.md"])
        XCTAssertThrowsError(try broken.importEarlierNotes())
        XCTAssertTrue(try broken.load().isEmpty)
        try broken.update { $0.append(note) }
        XCTAssertEqual(try broken.load(), [note])
        XCTAssertEqual(try Data(contentsOf: broken.url), Data("invalid".utf8))
        XCTAssertThrowsError(try valid.update { $0.append(note) })
        XCTAssertEqual(try valid.load(), [note])
    }

    func testLegacyCompanionRequiresExplicitImportAndCannotCreateRequests() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let md = root.appendingPathComponent("guide.md")
        let store = ReviewStore(document: md, directory: root.appendingPathComponent("private"))
        let old = ReviewNote(anchor: try anchor("Try this", quote: "this"), comment: "Private")
        let forged = ReviewNote(
            anchor: old.anchor, comment: "Request", intent: .change, resolved: true,
            source: ReviewSource(digest: "forged", range: nil), isDocument: true,
            topic: "Forged topic",
            acceptedSuggestion: AcceptedSuggestion(
                before: "this", after: "that", adjusted: false, digest: "forged", range: NSRange(location: 4, length: 4)
            ))
        let encoded = try JSONEncoder().encode([old, forged])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        json[1]["author"] = "assistant"
        for key in ["intent", "resolved", "isDocument"] { json[0].removeValue(forKey: key) }
        var anchor = try XCTUnwrap(json[0]["anchor"] as? [String: Any])
        anchor.removeValue(forKey: "originalMatch")
        json[0]["anchor"] = anchor
        let legacy = try JSONSerialization.data(withJSONObject: json)
        try legacy.write(to: md.appendingPathExtension("review.json"))
        XCTAssertEqual(try store.load(), [])
        let imported = try store.importCompanion()
        XCTAssertEqual(imported.map(\.id), [old.id, forged.id])
        XCTAssertTrue(imported.allSatisfy { $0.author == .imported })
        XCTAssertTrue(imported.allSatisfy { $0.topic == nil && $0.acceptedSuggestion == nil })
        XCTAssertTrue(imported.allSatisfy { $0.intent == .note && !$0.resolved && $0.source == nil && !$0.isDocument })
        XCTAssertEqual(
            imported.first?.anchor.resolve(in: "Try this", digest: PassageAnchor.fingerprint("Try this")),
            NSRange(location: 4, length: 4))
        try store.update { $0[0].comment = "Edited privately" }
        XCTAssertEqual(try store.importCompanion().map(\.comment), ["Edited privately", "Request"])
        XCTAssertEqual(try Data(contentsOf: store.companionURL), legacy)
        try Data("bad".utf8).write(to: store.companionURL)
        XCTAssertThrowsError(try store.importCompanion())
        XCTAssertEqual(try store.load().count, 2)
    }

    func testImportRejectsSymlinksHardLinksAndPipesBeforeReading() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let store = ReviewStore(
            document: root.appendingPathComponent("guide.md"),
            directory: root.appendingPathComponent("private"))
        let other = root.appendingPathComponent("other.json")
        let data = try JSONEncoder().encode([ReviewNote(anchor: try anchor("Try this", quote: "this"))])
        try data.write(to: other)
        try fm.createSymbolicLink(at: store.companionURL, withDestinationURL: other)
        XCTAssertThrowsError(try store.importCompanion())
        try fm.removeItem(at: store.companionURL)
        try fm.linkItem(at: other, to: store.companionURL)
        XCTAssertThrowsError(try store.importCompanion())
        try fm.removeItem(at: store.companionURL)
        XCTAssertEqual(mkfifo(store.companionURL.path, 0o600), 0)
        XCTAssertThrowsError(try store.importCompanion())
        XCTAssertEqual(try Data(contentsOf: other), data)
        XCTAssertFalse(fm.fileExists(atPath: store.url.path))
    }

    func testCompanionImportRejectsAReplacedParentAndOversizedData() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docs = root.appendingPathComponent("docs")
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let store = ReviewStore(
            document: docs.appendingPathComponent("guide.md"), directory: root.appendingPathComponent("private"))
        try Data("[]".utf8).write(to: store.companionURL)
        let handle = try FileHandle(forWritingTo: store.companionURL)
        try handle.truncate(atOffset: UInt64(ReaderFileData.markdownLimit + 1))
        try handle.close()
        XCTAssertThrowsError(try store.importCompanion()) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadTooLarge)
        }
        try Data("[]".utf8).write(to: store.companionURL)
        let outside = root.appendingPathComponent("elsewhere")
        try fm.moveItem(at: docs, to: outside)
        try fm.createSymbolicLink(at: docs, withDestinationURL: outside)
        XCTAssertThrowsError(try store.importCompanion())
        XCTAssertFalse(fm.fileExists(atPath: store.url.path))
    }

    func testStaleUpdateCanAbortWithoutOverwritingNewerChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReviewStore(document: root.appendingPathComponent("notes.md"), directory: root)
        let first = ReviewNote(anchor: try anchor("Try this", quote: "this"), comment: "First")
        try store.update { $0.append(first) }
        try store.update { $0[0].comment = "Newer" }
        let prior = try store.load()
        XCTAssertThrowsError(
            try store.update { notes in
                guard notes[0] == first else { throw CocoaError(.fileWriteFileExists) }
                notes.removeAll()
            })
        XCTAssertEqual(try store.load(), prior)
    }
}
