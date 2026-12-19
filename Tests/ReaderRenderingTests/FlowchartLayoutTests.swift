import AppKit
import MermaidLayout
import MermaidRender
import PDFKit
import XCTest
@testable import ReaderRendering

final class FlowchartLayoutTests: XCTestCase {
    @MainActor
    func testReviewFlowSelectsLessObstructedRoutesAndDrawsThemInPDF() throws {
        let source = """
        flowchart LR
            Review -->|assign| Editor
            Intake --> Triage
            Check --> Review
            Triage --> Draft
            Editor -->|verify| Check
            Intake --> Review
            Notify --> Archive
            Editor --> Notify
            Draft -->|store| Archive
            Archive --> Review
            Notify --> Triage
            Draft --> Notify
        """
        let diagram = try XCTUnwrap(MermaidParser.parse(source))
        let measure = MermaidRender.MermaidRenderer.textMeasurer
        let baseline = DiagramScene.lower(diagram, measure: measure)
        let spacing = FlowchartLayoutSelection.spacing(for: diagram)
        let selected = DiagramScene.lower(diagram, measure: measure, spacing: spacing)
        XCTAssertLessThan(FlowchartLayoutSelection.crossingCount(in: selected),
                          FlowchartLayoutSelection.crossingCount(in: baseline))
        XCTAssertTrue(DiagramLayoutLinter.lint(selected).isEmpty)
        XCTAssertEqual(selected.nodes.map(\.id), baseline.nodes.map(\.id))
        XCTAssertEqual(selected.edges.map(\.label), baseline.edges.map(\.label))

        let image = try ReaderRendering.MermaidRenderer(source).image(dark: false)
        let referencePDF = try XCTUnwrap(MermaidRender.MermaidRenderer.pdfData(
            source: source, theme: DiagramTheme(prefersDark: false), spacing: spacing
        ))
        XCTAssertEqual(image.size, NSPDFImageRep(data: referencePDF)?.size)
        let representation = try XCTUnwrap(image.representations.first as? NSPDFImageRep)
        let labels = try XCTUnwrap(PDFDocument(data: representation.pdfRepresentation)?.page(at: 0)?.string)
        for label in ["Review", "Editor", "Intake", "Triage", "Check", "Draft", "Notify", "Archive",
                      "assign", "verify", "store"] {
            XCTAssertTrue(labels.contains(label), "Missing diagram label: \(label)")
        }
    }

    func testCleanAndNonFlowchartLayoutsUseRegularSpacing() throws {
        for source in ["flowchart TD\n A --> B --> C", "sequenceDiagram\n Alice->>Bob: Hello"] {
            let diagram = try XCTUnwrap(MermaidParser.parse(source))
            XCTAssertEqual(FlowchartLayoutSelection.spacing(for: diagram), .regular)
        }
    }
}
