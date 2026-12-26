import AppKit
import PDFKit
import XCTest

@testable import ReaderRendering

@MainActor
final class SVGRenderingTests: XCTestCase {
    private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Rendering/SVG")
    private let picture = """
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="dark.svg">
          <img src="light.svg" alt="Route marker" width="240">
        </picture>
        """

    private func pixels(_ size: NSSize, draw: () -> Void) throws -> NSBitmapImageRep {
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.clear(NSRect(origin: .zero, size: size))
        draw()
        return bitmap
    }

    func testNativeCanvasPreservesTransparencyAndAuthoredBackgroundAtDifferentScales() throws {
        _ = NSApplication.shared
        for name in ["transparent.svg", "fixed-background.svg"] {
            let image = try XCTUnwrap(ReaderImage.local(name, below: folder))
            XCTAssertEqual(image.size, NSSize(width: 240, height: 120))
            let canvas = MediaCanvas(media: ReaderMedia(title: name, image: image), inline: true)
            for scale in [1, 4] {
                canvas.frame.size = NSSize(width: 240 * scale, height: 120 * scale)
                XCTAssertEqual(canvas.framing.imageRect, canvas.bounds)
                let bitmap = try pixels(canvas.bounds.size) { canvas.draw(canvas.bounds) }
                let sample = try XCTUnwrap(bitmap.colorAt(x: 12 * scale, y: 58 * scale)?.usingColorSpace(.sRGB))
                if name == "transparent.svg" {
                    XCTAssertEqual(sample.alphaComponent, 0)
                    let mountain = try XCTUnwrap(bitmap.colorAt(x: 90 * scale, y: 60 * scale))
                    XCTAssertEqual(mountain.alphaComponent, 1)
                    XCTAssertGreaterThan(mountain.blueComponent, mountain.redComponent)
                } else {
                    XCTAssertEqual(sample.alphaComponent, 1)
                    XCTAssertEqual(sample.redComponent, 1, accuracy: 0.04)
                    XCTAssertEqual(sample.blueComponent, 214 / 255, accuracy: 0.04)
                }
            }
        }
    }

    func testDarkReaderPrintsTheLightVariantAndBlockedAlternativeText() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        reader.allowsRemoteImages = false
        reader.appearance = NSAppearance(named: .darkAqua)
        try reader.showDocument(
            picture + "\n\n![Unavailable route](external.svg)", at: folder.appendingPathComponent("Map.md"))
        let storage = try XCTUnwrap(reader.textView.textStorage)
        let index = try XCTUnwrap(storage.string.firstIndex(of: "\u{fffc}"), storage.string)
        let attachment = try XCTUnwrap(
            storage.attribute(
                .attachment, at: index.utf16Offset(in: storage.string), effectiveRange: nil) as? MediaAttachment)
        let dark = try XCTUnwrap(attachment.resolvedImage)
        let screen = try pixels(dark.size) { dark.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1) }
        let background = try XCTUnwrap(screen.colorAt(x: 20, y: 48)?.usingColorSpace(.sRGB))
        XCTAssertEqual(background.redComponent, 25 / 255, accuracy: 0.04)
        XCTAssertEqual(background.blueComponent, 70 / 255, accuracy: 0.04)
        XCTAssertTrue(storage.string.contains("Unavailable route"))

        let pdf = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: pdf) }
        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 600, height: 800)
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = pdf
        let job = try XCTUnwrap(reader.printOperation(printInfo: info))
        job.showsPrintPanel = false
        job.showsProgressPanel = false
        XCTAssertTrue(job.run())
        let document = try XCTUnwrap(PDFDocument(url: pdf))
        // PDFPage can consult its owning document while the thumbnail draws.
        let paper = try withExtendedLifetime(document) {
            XCTAssertEqual(document.pageCount, 1)
            let page = try XCTUnwrap(document.page(at: 0))
            let text = try XCTUnwrap(page.string)
            XCTAssertTrue(text.contains("Unavailable route"), "Blocked images need searchable alternative text.")
            let thumbnail = page.thumbnail(of: info.paperSize, for: .mediaBox)
            return try pixels(info.paperSize) { thumbnail.draw(in: NSRect(origin: .zero, size: info.paperSize)) }
        }
        // Match the authored day marker (#0058AC) and the actual night background.
        // The area covered by either color depends on print scale and page placement.
        let marker = NSColor(srgbRed: 0, green: 88 / 255, blue: 172 / 255, alpha: 1)
        func matches(_ ink: NSColor, _ target: NSColor) -> Bool {
            abs(ink.redComponent - target.redComponent) < 0.04
                && abs(ink.greenComponent - target.greenComponent) < 0.04
                && abs(ink.blueComponent - target.blueComponent) < 0.04
        }
        var foundMarker = false
        var foundNight = false
        for y in stride(from: 0, to: paper.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: paper.pixelsWide, by: 4) {
                guard let ink = paper.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                foundMarker = foundMarker || matches(ink, marker)
                foundNight = foundNight || matches(ink, background)
            }
        }
        XCTAssertTrue(foundMarker, "The daytime marker should be blue on paper.")
        XCTAssertFalse(foundNight, "The night background should stay off the printed page.")
        XCTAssertTrue(attachment.resolvedImage === dark)
    }

    func testExternalSVGUsesTheMarkdownLabelInsteadOfAnEmptyAttachment() throws {
        XCTAssertNil(ReaderImage.local("external.svg", below: folder))
        let doc = try MarkdownDocument(source: "[![Map unavailable](external.svg)](Map.md)", directory: folder)
        XCTAssertEqual(doc.text.string.trimmingCharacters(in: .newlines), "Map unavailable")
        XCTAssertTrue(doc.downloads.isEmpty)
        XCTAssertEqual((doc.text.attribute(.link, at: 0, effectiveRange: nil) as? URL)?.path, "Map.md")
    }

    func testVectorBudgetAppliesBeforeNativeRendering() throws {
        let header = #"<svg xmlns="http://www.w3.org/2000/svg">"#
        let footer = "</svg>"
        let padding = 2 * 1024 * 1024 - header.utf8.count - footer.utf8.count
        let atLimit = Data((header + String(repeating: " ", count: padding) + footer).utf8)
        XCTAssertTrue(ReaderImage.acceptsSVG(atLimit))
        let oversized = atLimit + Data(" ".utf8)
        XCTAssertFalse(ReaderImage.acceptsSVG(oversized))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".svg")
        defer { try? FileManager.default.removeItem(at: file) }
        try oversized.write(to: file)
        XCTAssertNil(ReaderImage.local(file.lastPathComponent, below: file.deletingLastPathComponent()))
        let shapes = String(repeating: "<g/>", count: 9_999)
        XCTAssertTrue(ReaderImage.acceptsSVG(Data((header + shapes + footer).utf8)))
        XCTAssertFalse(ReaderImage.acceptsSVG(Data((header + shapes + "<g/>" + footer).utf8)))
        let nested = String(repeating: "<g>", count: 64) + String(repeating: "</g>", count: 64)
        XCTAssertFalse(ReaderImage.acceptsSVG(Data((header + nested + footer).utf8)))
    }

    func testOnlyLocalReferencesReachTheNativeDecoder() {
        func accepts(_ body: String, prefix: String = "") -> Bool {
            let xml = """
                \(prefix)<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">
                  \(body)
                </svg>
                """
            return ReaderImage.acceptsSVG(Data(xml.utf8))
        }
        XCTAssertTrue(accepts(##"<use xlink:href="#shape" style="fill: url('#gradient')"/>"##))
        XCTAssertTrue(accepts("<style>.x { fill: url(#gradient); }</style><title>Climb &amp; return</title>"))
        for item in [
            #"<image href="https://example.invalid/map.png"/>"#,
            #"<image xlink:href="file:///not-an-image"/>"#,
            #"<use href="&#x2e;./private.svg#map"/>"#,
            ##"<g xml:base="elsewhere/"><use href="#id"/></g>"##,
            #"<script/>"#, #"<foreignObject/>"#,
            #"<set attributeName="href" to="file.png"/>"#,
            #"<rect fill="url(../private.svg#gradient)"/>"#,
            #"<style><![CDATA[@import "foreign.css";]]></style>"#,
            #"<style>.x { fill: u\72l(private.svg); }</style>"#,
            #"<style>.x { fill: u<![CDATA[rl(]]>private.svg); }</style>"#,
            #"<style>@im&#112;ort "foreign.css";</style>"#,
            #"<style>.x { fill: image-set("private.svg" 1x); }</style>"#,
            #"<style>.x { fill: src("private.svg"); }</style>"#,
            #"<style>.x { fill: u/**/rl(private.svg); }</style>"#,
            #"<path style="fill: &#117;rl(../private.svg)"/>"#,
            #"<path fill="&undefined;"/>"#,
            #"<title>&#x110000;</title>"#,
            #"<title>&invalid</title>"#,
        ] {
            XCTAssertFalse(accepts(item), item)
        }
        XCTAssertFalse(accepts("", prefix: #"<?xml-stylesheet href="private.css"?>"#))
        XCTAssertFalse(accepts("", prefix: #"<!DOCTYPE svg SYSTEM "private.dtd">"#))
    }
}
