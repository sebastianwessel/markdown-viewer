import AppKit
import PDFKit
import XCTest
@testable import ReaderRendering

final class MermaidRendererTests: XCTestCase {
    @MainActor
    func testFlowchartAndSequenceProduceZoomablePDFWithLabels() throws {
        let examples = [
            ("flowchart TD\nStart[Trailhead] --> Fork{Choose a route}\nFork -->|Ridge| View[Lookout]", ["Trailhead", "Ridge", "Lookout"]),
            ("sequenceDiagram\n  Alice->>Bob: Hello", ["Alice", "Bob", "Hello"])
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
}
