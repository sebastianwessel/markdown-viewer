import Darwin
import Foundation
import ReaderRendering
import XCTest

@testable import ReaderApp

final class MarkdownDraftTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var file: URL { folder.appendingPathComponent("Guide.md") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testNewDocumentAndRepeatedSaves() throws {
        var draft = MarkdownDraft()
        XCTAssertNil(draft.fileURL)
        XCTAssertEqual(draft.text, "")
        try draft.save("# Title\r\n\rÉclair 🦊", to: file)
        XCTAssertEqual(draft.fileURL, file)
        XCTAssertEqual(draft.text, "# Title\n\nÉclair 🦊")
        XCTAssertEqual(try Data(contentsOf: file), Data(draft.text.utf8))
        try draft.save("", to: file)
        XCTAssertEqual(try MarkdownDraft(contentsOf: file).text, "")
        try draft.save("Next", to: file)
        XCTAssertEqual(try Data(contentsOf: file), Data("Next".utf8))
    }

    func testSavingOnlyRequiresAccessToTheSelectedFolder() throws {
        // The temporary directory is writable even when its parent is outside the sandbox.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: url) }
        var draft = MarkdownDraft()
        try draft.save("First", to: url)
        try draft.save("Second", to: url)
        XCTAssertEqual(try MarkdownDraft(contentsOf: url).text, "Second")
    }

    func testUTF8BOMAndLineEndingsSurviveEditsAndSaveAs() throws {
        for ending in ["\r\n", "\r", "\n"] {
            let source = "\u{feff}---\(ending)title: Test\(ending)---\(ending)"
            try Data(source.utf8).write(to: file)
            var draft = try MarkdownDraft(contentsOf: file)
            XCTAssertEqual(draft.text, "---\ntitle: Test\n---\n")
            try draft.save(draft.text + "🌱\n", to: file)
            let edited = Data((source + "🌱" + ending).utf8)
            XCTAssertEqual(try Data(contentsOf: file), edited)
            let copy = folder.appendingPathComponent(UUID().uuidString + ".MARKDOWN")
            try draft.save(draft.text, to: copy)
            XCTAssertEqual(try Data(contentsOf: copy), edited)
            XCTAssertEqual(draft.fileURL, copy)
        }
    }

    func testConflictsIncludeByteOnlyChangesAndRemovalAndAllowSavingCopy() throws {
        try Data("a\r\nb".utf8).write(to: file)
        var draft = try MarkdownDraft(contentsOf: file)
        let external = Data("a\nb".utf8)
        try external.write(to: file, options: .atomic)
        XCTAssertThrowsError(try draft.save("mine", to: file, replacingExisting: true)) {
            XCTAssertEqual($0 as? MarkdownDraft.Failure, .conflict)
        }
        XCTAssertEqual(try Data(contentsOf: file), external)
        try FileManager.default.removeItem(at: file)
        XCTAssertThrowsError(try draft.save("mine", to: file)) {
            XCTAssertEqual($0 as? MarkdownDraft.Failure, .conflict)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(draft.text, "a\nb")
        XCTAssertEqual(draft.fileURL, file)
        let copy = folder.appendingPathComponent("Copy.md")
        try draft.save("mine", to: copy)
        XCTAssertEqual(try Data(contentsOf: copy), Data("mine".utf8))
        // Failed replacements and successful writes must both remove their private staging folder.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Copy.md"])
    }

    func testExistingDestinationRequiresExplicitReplacement() throws {
        try Data("original".utf8).write(to: file)
        var draft = MarkdownDraft()
        XCTAssertThrowsError(try draft.save("new", to: file))
        XCTAssertNil(draft.fileURL)
        XCTAssertEqual(try Data(contentsOf: file), Data("original".utf8))
        try draft.save("new", to: file, replacingExisting: true)
        XCTAssertEqual(try Data(contentsOf: file), Data("new".utf8))
    }

    func testRejectsUnsafeReadsAndWrites() throws {
        let manager = FileManager.default
        let link = folder.appendingPathComponent("alias.md")
        let directory = folder.appendingPathComponent("directory.md")
        let pipe = folder.appendingPathComponent("pipe.md")
        let mirror = folder.appendingPathComponent("mirror")
        try Data("private".utf8).write(to: file)
        try manager.createSymbolicLink(at: link, withDestinationURL: file)
        try manager.createSymbolicLink(at: mirror, withDestinationURL: folder)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        var draft = MarkdownDraft()
        for url in [
            link, directory, pipe, mirror.appendingPathComponent("new.md"),
            folder.appendingPathComponent("config.json"), try XCTUnwrap(URL(string: "https://example.org/a.md")),
        ] {
            XCTAssertThrowsError(try MarkdownDraft(contentsOf: url))
            XCTAssertThrowsError(try draft.save("mine", to: url, replacingExisting: true))
        }
        XCTAssertEqual(try Data(contentsOf: file), Data("private".utf8))
        XCTAssertFalse(manager.fileExists(atPath: folder.appendingPathComponent("new.md").path))
        try manager.linkItem(at: file, to: folder.appendingPathComponent("hard.md"))
        XCTAssertThrowsError(try MarkdownDraft(contentsOf: file))
        XCTAssertThrowsError(try draft.save("mine", to: file, replacingExisting: true))
    }

    func testRejectsInvalidUTF8AndEnforcesByteLimitOnReadAndWrite() throws {
        try Data([0xff]).write(to: file)
        XCTAssertThrowsError(try MarkdownDraft(contentsOf: file))
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(ReaderFileData.markdownLimit + 1))
        try handle.close()
        XCTAssertThrowsError(try MarkdownDraft(contentsOf: file))
        var draft = MarkdownDraft()
        let tooLong = String(repeating: "é", count: ReaderFileData.markdownLimit / 2 + 1)
        XCTAssertThrowsError(try draft.save(tooLong, to: file, replacingExisting: true))
        XCTAssertNil(draft.fileURL)
    }
}
