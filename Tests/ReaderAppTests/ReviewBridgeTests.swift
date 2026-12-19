import ReviewTransport
import XCTest

@testable import ReaderApp

final class ReviewBridgeTests: XCTestCase {
    @MainActor
    func testOneUseReturnAndCancellation() async throws {
        let document = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
            .resolvingSymlinksInPath()
        try Data("Private document contents".utf8).write(to: document)
        defer { try? FileManager.default.removeItem(at: document) }
        XCTAssertFalse(ReviewBridge.handles(document))
        let first = try ReviewChannel(documentURL: document)
        let second = try ReviewChannel(documentURL: document)
        XCTAssertTrue(ReviewBridge.handles(first.url))
        let send = try XCTUnwrap(ReviewBridge.open(first.url))
        let cancel = try XCTUnwrap(ReviewBridge.open(second.url))
        XCTAssertNil(ReviewBridge.open(first.url))
        XCTAssertEqual(send.documentURL.path, document.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.url.path))
        XCTAssertNil(try first.receive())
        XCTAssertThrowsError(try send.send(String(repeating: "a", count: 4 * 1024 * 1024)))
        try send.send("One\nselected response 🇩🇪")
        XCTAssertThrowsError(try send.send("second response"))
        cancel.cancel()
        XCTAssertThrowsError(try second.receive()) { XCTAssertEqual($0 as? ReviewFailure, .cancelled) }
        XCTAssertEqual(try first.receive(), "One\nselected response 🇩🇪")
    }

    @MainActor
    func testCallerExitWithdrawsRequest() async throws {
        let document = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
            .resolvingSymlinksInPath()
        try Data().write(to: document)
        defer { try? FileManager.default.removeItem(at: document) }
        var caller: ReviewChannel? = try ReviewChannel(documentURL: document)
        let session = try XCTUnwrap(ReviewBridge.open(try XCTUnwrap(caller).url))
        let cancelled = expectation(description: "CLI disconnected")
        session.onCancel = { cancelled.fulfill() }
        caller = nil
        await fulfillment(of: [cancelled], timeout: 3)
        XCTAssertThrowsError(try session.send("too late"))
    }
}
