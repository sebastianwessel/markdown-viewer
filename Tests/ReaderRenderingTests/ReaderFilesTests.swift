import Foundation
import XCTest

@testable import ReaderRendering

final class ReaderFilesTests: XCTestCase {
    func testImagesStayInsideDocumentDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docs = root.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside.png")
        try Data().write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: docs.appendingPathComponent("linked.png"), withDestinationURL: outside)
        XCTAssertNil(ReaderFiles.image("../outside.png", below: docs))
        XCTAssertNil(ReaderFiles.image("linked.png", below: docs))
        XCTAssertNil(ReaderFiles.image("secret.txt", below: docs))
        XCTAssertEqual(ReaderFiles.image("images/diagram.png", below: docs)?.lastPathComponent, "diagram.png")
    }
}
