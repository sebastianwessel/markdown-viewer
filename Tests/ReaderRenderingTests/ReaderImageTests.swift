import AppKit
import XCTest
import os

@testable import ReaderRendering

final class ReaderImageTests: XCTestCase {

    @MainActor
    func testPixelLimitCatchesAnOversizedPNGAndKeepsLinkedAlternativeText() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 32769, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertLessThan(png.count, RemoteImageLoader.maximumBytes)
        XCTAssertNil(ReaderImage.decode(png))
        try png.write(to: directory.appendingPathComponent("wide.png"))
        let source = "A [![Route map](wide.png)](map.md) in context."
        let document = try MarkdownDocument(source: source, directory: directory)
        XCTAssertEqual(document.text.string.trimmingCharacters(in: .newlines), "A Route map in context.")
        let position = document.text.mutableString.range(of: "Route map")
        XCTAssertNotEqual(position.location, NSNotFound)
        if position.location != NSNotFound {
            XCTAssertEqual(
                (document.text.attribute(.link, at: position.location, effectiveRange: nil) as? URL)?.path, "map.md")
        }
    }

    @MainActor
    func testOversizedVectorCanvasCannotBypassTheBitmapLimit() {
        let svg =
            #"<svg xmlns="http://www.w3.org/2000/svg" width="65536" height="100"><rect width="1" height="1"/></svg>"#
        XCTAssertNil(ReaderImage.decode(Data(svg.utf8)))
    }

    @MainActor
    func testBadgeDimensionsOnlyApplyOnceTheImageArrives() throws {
        let badge = MediaAttachment(image: nil, title: "Build status")
        badge.displayWidth = 12
        func frame() -> NSRect {
            badge.attachmentBounds(
                for: nil, proposedLineFragment: NSRect(x: 0, y: 0, width: 440, height: 100),
                glyphPosition: .zero, characterIndex: 0)
        }
        XCTAssertEqual(frame().size, try XCTUnwrap(badge.image?.size))
        let placeholder = frame()
        badge.install(NSImage(size: NSSize(width: 80, height: 40)))
        XCTAssertEqual(frame().size, NSSize(width: 12, height: 6))
        XCTAssertGreaterThan(placeholder.height, frame().height)
    }

    func testPixelLimitsAndOverflow() {
        XCTAssertTrue(ReaderImage.accepts(width: 8000, height: 8000))
        XCTAssertTrue(ReaderImage.accepts(width: 32768, height: 4))
        XCTAssertFalse(ReaderImage.accepts(width: 8000, height: 8001))
        XCTAssertFalse(ReaderImage.accepts(width: .max, height: .max))
        XCTAssertFalse(ReaderImage.accepts(width: 0, height: 1))
        XCTAssertTrue(ReaderImage.accepts(width: 10, height: 10, budget: 100))
        XCTAssertFalse(ReaderImage.accepts(width: 10, height: 10, budget: 99))
    }

    @MainActor
    func testRepeatedRequestsShareOneFetchPerURLButKeepDistinctAccessibleNames() async throws {
        _ = NSApplication.shared
        let source = """
            ![A](https://example.org/a.png) ![B](https://example.org/b.png)
            ![C](https://example.org/a.png) ![D](https://example.org/b.png)
            """
        let document = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
        let requests = document.downloads
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        var installed: [NSRange] = []
        await RemoteImageLoader.fill(
            requests,
            fetch: { url in
                calls.withLock { $0.append(url.lastPathComponent) }
                return url.lastPathComponent == "a.png" ? nil : NSImage(size: NSSize(width: 50, height: 30))
            }, didInstall: { installed.append($0) })
        XCTAssertEqual(calls.withLock { $0.sorted() }, ["a.png", "b.png"])
        XCTAssertEqual(installed, requests.filter { $0.url.lastPathComponent == "b.png" }.map(\.range))
        XCTAssertEqual(requests.compactMap { $0.attachment.resolvedImage?.accessibilityDescription }, ["B", "D"])
        XCTAssertEqual(requests.compactMap { $0.attachment.image?.accessibilityDescription }, ["A", "B", "C", "D"])
    }

    @MainActor
    func testUnloadingInsideOutlineDeliveryCancelsImagesBeforeTheFirstFetch() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Checklist.md")
        var pending: Task<Void, Never>?
        reader.onOutline = { [weak reader] _ in
            XCTAssertNil(reader?.imageLoad)
            reader?.remoteImageAction?.load()
            pending = reader?.imageLoad
            reader?.unloadDocument()
        }
        // Stay on the main actor until the queued download has been cancelled.
        defer { reader.cancelImageLoading() }
        try reader.showDocument("# Map\n\n![Map](https://example.invalid/map.png)", at: file)
        XCTAssertTrue(try XCTUnwrap(pending).isCancelled)
        XCTAssertNil(reader.imageLoad)
        XCTAssertNil(reader.rawMarkdown)
        XCTAssertTrue(reader.textView.string.isEmpty)
        reader.onOutline = nil
        try reader.showDocument("# Tasks", at: file)
        XCTAssertEqual(reader.headings.map(\.title), ["Tasks"])
    }

    @MainActor
    func testImageActionExpiresOnReloadAndRespectsOfflineSurfaces() throws {
        let reader = ReaderView()
        let file = URL(fileURLWithPath: "/tmp/example.md")
        try reader.showDocument("![First](https://one.example/a.png)", at: file)
        let first = try XCTUnwrap(reader.remoteImageAction)
        XCTAssertEqual(first.hosts, ["one.example"])
        XCTAssertNil(reader.imageLoad)
        try reader.showDocument("![Next](https://two.example/b.png)", at: file)
        first.load()
        XCTAssertNil(reader.imageLoad)
        let next = try XCTUnwrap(reader.remoteImageAction)
        reader.allowsRemoteImages = false
        XCTAssertNil(reader.remoteImageAction)
        next.load()
        XCTAssertNil(reader.imageLoad)
    }

    @MainActor
    func testCancelledLoadCannotReplaceTheNextDocumentsImages() async throws {
        let document = try MarkdownDocument(
            source: "![Picture](https://example.org/a.png)",
            directory: FileManager.default.temporaryDirectory)
        let task = Task {
            await RemoteImageLoader.fill(
                document.downloads,
                fetch: { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return NSImage(size: NSSize(width: 50, height: 30))
                }, didInstall: { _ in XCTFail("Cancelled document received an update") })
        }
        await task.value
        XCTAssertNil(try XCTUnwrap(document.downloads.first).attachment.resolvedImage)
    }
}
