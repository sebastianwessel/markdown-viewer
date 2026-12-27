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
        let result = await RemoteImageLoader.load(url, in: RemoteImageLoader.session())
        XCTAssertNil(result)
    }

    private actor Arrivals {
        private(set) var active = 0
        private(set) var most = 0
        func start() {
            active += 1
            most = max(most, active)
        }
        func finish() { active -= 1 }
    }

    @MainActor
    func testSlowImageDoesNotDelayLaterImagesOrExceedTheFetchLimit() async throws {
        let names = (0..<12).map { "image\($0).png" }
        let document = try MarkdownDocument(
            source: names.map { "![\($0)](https://example.com/\($0))" }.joined(separator: " "),
            directory: FileManager.default.temporaryDirectory)
        let arrivals = Arrivals()
        let (gate, open) = AsyncStream<Void>.makeStream()
        var installed: [NSRange] = []
        await RemoteImageLoader.fill(
            document.downloads,
            fetch: { url in
                await arrivals.start()
                // The first image arrives only once every other image is on the page.
                if url.lastPathComponent == "image0.png" { for await _ in gate {} } else { await Task.yield() }
                await arrivals.finish()
                return NSImage(size: NSSize(width: 10, height: 10))
            },
            didInstall: { range in
                installed.append(range)
                if installed.count == names.count - 1 { open.finish() }
            })
        XCTAssertEqual(installed.count, names.count)
        XCTAssertEqual(installed.last, document.downloads.first?.range)
        let most = await arrivals.most
        XCTAssertLessThanOrEqual(most, 4)
        XCTAssertGreaterThan(most, 1)
    }

    @MainActor
    func testCancellingTheLoadStopsFetchesAndInstallsNothing() async throws {
        let document = try MarkdownDocument(
            source: (0..<9).map { "![x](https://example.com/\($0).png)" }.joined(separator: " "),
            directory: FileManager.default.temporaryDirectory)
        let arrivals = Arrivals()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let load = Task {
            await RemoteImageLoader.fill(
                document.downloads,
                fetch: { _ in
                    await arrivals.start()
                    signal.yield()
                    try? await Task.sleep(for: .seconds(60))
                    return NSImage(size: NSSize(width: 10, height: 10))
                }, didInstall: { _ in XCTFail("Installed an image after cancellation") })
        }
        for await _ in started { break }
        load.cancel()
        await load.value
        let count = await arrivals.active
        XCTAssertLessThanOrEqual(count, 4)
    }
}
