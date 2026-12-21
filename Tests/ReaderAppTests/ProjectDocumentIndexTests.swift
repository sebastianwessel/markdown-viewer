import Foundation
import XCTest

@testable import ReaderApp

final class ProjectDocumentIndexTests: XCTestCase {
    private typealias Index = ProjectDocumentIndex

    private func fixture(_ paths: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        for path in paths {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        return root
    }

    func testListingIsShallowAndKeepsOrdinaryFiles() throws {
        let docs = ["ReadMe.MD", "a.markdown", "b.mdown", "c.mkd", "Flow.MMD", "Sketch.Mermaid"]
        let others = ["diagram.mmd.png", "sample.swift", "LICENSE"]
        let root = try fixture(docs + others + ["subfolder/note.md", ".private.md"])
        let entries = try XCTUnwrap(Index.entries(in: root)).filter { !$0.excluded }
        XCTAssertEqual(entries.filter(\.isDirectory).map(\.url.lastPathComponent), ["subfolder"])
        let files = entries.filter { !$0.isDirectory }.map(\.url)
        XCTAssertEqual(Set(files.map(\.lastPathComponent)), Set(docs + others))
        XCTAssertEqual(Set(files.filter(Index.isDocument).map(\.lastPathComponent)), Set(docs))
    }

    func testNestedDocumentsAndExcludedSubtrees() throws {
        let root = try fixture([
            "notes/deep/readme.mkd", "design/db/flow.mermaid", "code/script.swift", "code/.private/note.md",
            "code/Node_Modules/guide.md", "code/Example.app/Contents/about.mmd",
        ])
        let notes = root.appendingPathComponent("notes", isDirectory: true)
        let design = root.appendingPathComponent("design", isDirectory: true)
        let code = root.appendingPathComponent("code", isDirectory: true)
        let alias = code.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: notes)
        let entries = try XCTUnwrap(Index.entries(in: code))
        XCTAssertEqual(entries.filter { !$0.excluded }.map(\.url.lastPathComponent), ["script.swift"])
        let result = Index.presence(in: [notes, design, code, alias])
        XCTAssertEqual(result[notes], .present)
        XCTAssertEqual(result[design], .present)
        XCTAssertEqual(result[code], .absent)
        XCTAssertEqual(result[alias], .unknown)
    }

    func testLimitedSearchDoesNotDimUnvisitedFoldersOrStarveSiblings() throws {
        let root = try fixture(["large/a/b/c/d/readme.md", "small/diagram.mmd"])
        let large = root.appendingPathComponent("large", isDirectory: true)
        let small = root.appendingPathComponent("small", isDirectory: true)
        let result = Index.presence(in: [large, small], limit: 6)
        XCTAssertEqual(result[large], .unknown)
        XCTAssertEqual(result[small], .present)
        try FileManager.default.removeItem(at: small)
        XCTAssertNil(Index.entries(in: small))
        XCTAssertEqual(Index.presence(in: [small])[small], .unknown)
    }

    func testCancellationLeavesNoPartialListing() async throws {
        let root = try fixture(["file.md"])
        let cancelled = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return Index.entries(in: root) == nil && Index.presence(in: [root]).isEmpty
        }.value
        XCTAssertTrue(cancelled)
    }
}
