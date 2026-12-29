import AppKit
import PDFKit
import XCTest

@testable import ReaderRendering

final class MermaidRendererTests: XCTestCase {
    @MainActor
    func testFlowchartAndSequenceProduceZoomablePDFWithLabels() throws {
        let examples = [
            (
                "flowchart TD\nStart[Trailhead] --> Fork{Choose a route}\nFork -->|Ridge| View[Lookout]",
                ["Trailhead", "Ridge", "Lookout"]
            ),
            ("sequenceDiagram\n  Alice->>Bob: Hello", ["Alice", "Bob", "Hello"]),
        ]
        for (source, labels) in examples {
            let image = try MermaidRenderer(source).image()
            let representation = try XCTUnwrap(image.representations.first as? NSPDFImageRep)
            XCTAssertGreaterThan(image.size.width, 0)
            XCTAssertGreaterThan(image.size.height, 0)
            let document = try XCTUnwrap(PDFDocument(data: representation.pdfRepresentation))
            let text = try XCTUnwrap(document.page(at: 0)?.string)
            for label in labels {
                XCTAssertTrue(text.contains(label), "Missing diagram label: \(label)")
            }
        }
    }

    @MainActor
    func testPartialFlowchartFallsBackWhileCosmeticStylesStillRender() {
        let flowchart = "flowchart LR\n  A --> B"
        XCTAssertThrowsError(try MermaidRenderer(flowchart + "\n  this is not mermaid").image())
        XCTAssertNoThrow(try MermaidRenderer(flowchart + "\n  style A fill:#abc").image())
    }

    @MainActor
    func testUnknownDiagramTypePreservesSourceFallback() {
        XCTAssertThrowsError(try MermaidRenderer("unknownDiagram\n  A --> B").image())
    }

    @MainActor
    func testIdenticalSourceReusesTheDrawingWithoutSharingItsLabel() throws {
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let source = "flowchart LR\n  First --> \(UUID().uuidString)"
        let first = try DiagramArtwork(source: source, appearance: light)
        let second = try DiagramArtwork(source: source, appearance: dark)
        XCTAssertTrue(first.drawing === second.drawing)
        let other = try DiagramArtwork(source: source + "\n  Second", appearance: light)
        XCTAssertFalse(first.drawing === other.drawing)
        let image = try first.requiredImage(for: light)
        XCTAssertTrue(first.image(for: light) === image)
        let copy = try second.requiredImage(for: light)
        XCTAssertFalse(copy === image)
        image.accessibilityDescription = "Edited"
        XCTAssertNotEqual(copy.accessibilityDescription, "Edited")
        XCTAssertEqual(
            (copy.representations.first as? NSPDFImageRep)?.pdfRepresentation,
            (image.representations.first as? NSPDFImageRep)?.pdfRepresentation)

        let markdown = "```mermaid\n\(source)\n```"
        let documents = try (0..<2).map { _ in
            try MarkdownDocument(source: markdown, directory: FileManager.default.temporaryDirectory)
        }
        let attachments = documents.compactMap(\.themedMedia.first?.attachment)
        XCTAssertEqual(attachments.count, 2)
        XCTAssertTrue(attachments[0].diagram?.drawing === attachments[1].diagram?.drawing)
        XCTAssertFalse(attachments[0].resolvedImage === attachments[1].resolvedImage)
    }
}
