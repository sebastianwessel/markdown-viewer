import Foundation
import XCTest

@testable import ReaderRendering

final class ReviewStoreMoveTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString)
    private var directory: URL { root.appendingPathComponent("private") }
    private var old: URL { root.appendingPathComponent("Guide.md") }
    private var new: URL { root.appendingPathComponent("Über Atlas 🏔.md") }
    private var original: ReviewStore { ReviewStore(pinnedDocument: old, directory: directory) }
    private var destination: ReviewStore { ReviewStore(pinnedDocument: new, directory: directory) }
    private let note = ReviewNote(anchor: .document, comment: "Needs a map", isDocument: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testRenameUpdatesWorkingTreePathsAndKeepsHistoricalNotes() throws {
        func source(_ path: String, side: String = "current", commit: String? = nil) -> ReviewSource {
            ReviewSource(
                digest: "identity", range: NSRange(location: 2, length: 8), side: side, commit: commit,
                path: path, heading: "Climb")
        }
        let nested = "docs/field/"
        var local = ReviewNote(anchor: .document, source: source(nested + old.lastPathComponent), relatedID: note.id)
        var flat = ReviewNote(anchor: .document, source: source(old.lastPathComponent))
        let previous = ReviewNote(anchor: .document, source: source("Original.md", side: "previous", commit: "abc"))
        let pinned = ReviewNote(anchor: .document, source: source(old.lastPathComponent, commit: "def"))
        try original.update { $0 = [note, previous, local, pinned, flat] }
        try Data("Atlas".utf8).write(to: old)
        try original.moveDocument(to: new) {
            XCTAssertTrue(try destination.load().isEmpty)
            XCTAssertEqual(try ReviewStore.documents(in: root, directory: directory), [old])
            try FileManager.default.moveItem(at: old, to: new)
        }
        local.source = source(nested + new.lastPathComponent)
        flat.source = source(new.lastPathComponent)
        XCTAssertEqual(try destination.load(), [note, local, flat])
        XCTAssertEqual(try original.load(), [previous, pinned])
    }

    func testFailedFileMoveLeavesOnlyOriginalRecord() throws {
        try original.update { $0 = [note] }
        XCTAssertThrowsError(
            try original.moveDocument(to: new) {
                XCTAssertTrue(try destination.load().isEmpty)
                throw CocoaError(.fileWriteFileExists)
            }
        ) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteFileExists) }
        XCTAssertEqual(try original.load(), [note])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testRenameCannotOverwriteExistingDestinationNotes() throws {
        let other = ReviewNote(anchor: .document, comment: "Other document", isDocument: true)
        try original.update { $0 = [note] }
        try destination.update { $0 = [other] }
        XCTAssertThrowsError(try original.moveDocument(to: new) { XCTFail("Occupied destination") }) {
            XCTAssertEqual($0 as? ReviewStore.MoveFailure, .occupied)
        }
        XCTAssertEqual(try original.load(), [note])
        XCTAssertEqual(try destination.load(), [other])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }
}
