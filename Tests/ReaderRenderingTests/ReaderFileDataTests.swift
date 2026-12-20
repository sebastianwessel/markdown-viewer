import Darwin
import Foundation
import XCTest

@testable import ReaderRendering

final class ReaderFileDataTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testExactLimitAndUTF8SurviveChunkBoundaries() throws {
        let file = root.appendingPathComponent("Guide.md")
        let source = String(repeating: "a", count: 262_143) + "📕\r\n"
        let data = Data(source.utf8)
        try data.write(to: file)
        XCTAssertEqual(try ReaderFileData.text(file), source)
        XCTAssertEqual(try ReaderFileData.read(file, maximumBytes: data.count), data)
        XCTAssertThrowsError(try ReaderFileData.read(file, maximumBytes: data.count - 1)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadTooLarge)
        }
        try Data().write(to: file)
        XCTAssertEqual(try ReaderFileData.text(file), "")
        try Data([0xff]).write(to: file)
        XCTAssertThrowsError(try ReaderFileData.text(file)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadInapplicableStringEncoding)
        }
    }

    func testCanonicalReadsRefuseRedirectedPathsAndSpecialFiles() throws {
        let file = root.appendingPathComponent("Guide.md")
        try Data("private".utf8).write(to: file)
        let link = root.appendingPathComponent("linked.md")
        let folder = root.appendingPathComponent("docs")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: root)
        XCTAssertThrowsError(try ReaderFileData.text(link))
        XCTAssertThrowsError(try ReaderFileData.text(folder.appendingPathComponent("Guide.md")))
        let pipe = root.appendingPathComponent("pipe.md")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        XCTAssertThrowsError(try ReaderFileData.text(pipe))
        XCTAssertThrowsError(try ReaderFileData.text(root))
    }
}
