import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class DocumentDropViewTests: XCTestCase {
    func testFeedbackNamesTheDocumentAndDoesNotRestartOrPersistWhenInvalidated() throws {
        _ = NSApplication.shared
        let drop = DocumentDropView(frame: NSRect(x: 0, y: 0, width: 286, height: 300))
        drop.canOpen = { true }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = String(repeating: "Überprüfung ", count: 6) + "Atlas.md"
        let file = folder.appendingPathComponent(name)
        try Data("# Atlas".utf8).write(to: file)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([file as NSURL]))
        XCTAssertEqual(drop.preview(board, actions: .copy), .copy)
        let target = try XCTUnwrap(drop.subviews.first)
        let badge = try XCTUnwrap(target.subviews.first as? NSGlassEffectView)
        XCTAssertTrue(target.bounds.contains(badge.frame))
        let labels = try XCTUnwrap(badge.contentView).subviews.compactMap { $0 as? NSTextField }
        XCTAssertTrue(labels.contains { $0.stringValue == name && $0.lineBreakMode == .byTruncatingMiddle })
        XCTAssertEqual(drop.preview(board, actions: .link), .link)
        XCTAssertTrue(drop.subviews.first === target)
        drop.canOpen = { false }
        XCTAssertEqual(drop.preview(board, actions: .copy), [])
        XCTAssertTrue(drop.subviews.isEmpty)
        XCTAssertFalse(drop.open(board))
    }
}
