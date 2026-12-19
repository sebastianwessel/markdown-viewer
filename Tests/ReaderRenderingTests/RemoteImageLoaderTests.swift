import XCTest
@testable import ReaderRendering

final class RemoteImageLoaderTests: XCTestCase {
    func testOnlySuccessfulBoundedHTTPSResponsesAreAccepted() throws {
        func response(_ scheme: String, _ status: Int, _ length: Int) throws -> HTTPURLResponse {
            try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(URL(string: "\(scheme)://example.com/image.png")),
                                         statusCode: status, httpVersion: nil,
                                         headerFields: ["Content-Length": String(length)]))
        }
        XCTAssertTrue(RemoteImageLoader.accepts(try response("https", 200, RemoteImageLoader.maximumBytes)))
        XCTAssertFalse(RemoteImageLoader.accepts(try response("https", 200, RemoteImageLoader.maximumBytes + 1)))
        XCTAssertFalse(RemoteImageLoader.accepts(try response("http", 200, 1)))
        XCTAssertFalse(RemoteImageLoader.accepts(try response("https", 404, 1)))
    }

    func testRejectsNonHTTPSWithoutFetching() async {
        let url = URL(string: "http://example.com/image.png")!
        let result = await RemoteImageLoader.load(url)
        XCTAssertNil(result)
    }
}
