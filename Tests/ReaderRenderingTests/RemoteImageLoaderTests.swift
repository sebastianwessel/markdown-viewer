import XCTest
@testable import ReaderRendering

final class RemoteImageLoaderTests: XCTestCase {
    func testRemoteHopsRequireAnHTTPSHostWithoutCredentialsOrLocalNames() throws {
        for address in [
            "https://cdn.example.com/image", "https://EXAMPLE.COM./image", "https://bilder.bücher.de/image",
        ] {
            XCTAssertTrue(RemoteImageLoader.allows(try XCTUnwrap(URL(string: address))), address)
        }
        for address in [
            "https://localhost/", "https://printer/", "https://private.localhost./", "https://PRINTER.Local/",
            "https://foo.internal/", "https://router.home.arpa/", "https://127.0.0.1/", "https://127.1/",
            "https://0x7f.0x1/", "https://[::1]/", "https://[::ffff:127.0.0.1]/", "https://192.168.10.1/",
            "https://name@example.com/", "https://name:secret@example.com/", "http://example.com/image",
        ] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertFalse(RemoteImageLoader.allows(url), address)
            let response = try XCTUnwrap(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            XCTAssertFalse(RemoteImageLoader.accepts(response), address)
        }
    }

    @MainActor
    func testBlockedTargetsKeepAlternativeTextAndStayOutOfDownloadQueue() throws {
        let document = try MarkdownDocument(
            source: "![Printer status](https://printer.local/status.png) ![Build](https://example.com/build.png)",
            directory: FileManager.default.temporaryDirectory)
        XCTAssertTrue(document.text.string.contains("Printer status"))
        XCTAssertEqual(document.downloads.map(\.url.host), ["example.com"])
    }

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
