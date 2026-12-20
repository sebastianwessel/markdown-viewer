import AppKit
import MermaidLayout
import MermaidRender
import PDFKit
import XCTest

@testable import ReaderRendering

final class FlowchartLayoutTests: XCTestCase {
    @MainActor
    func testReviewFlowSelectsLessObstructedRoutesAndDrawsThemInPDF() throws {
        let source = try mermaidFixture("review")
        let diagram = try XCTUnwrap(MermaidParser.parse(source))
        let measure = MermaidRender.MermaidRenderer.textMeasurer
        let baseline = DiagramScene.lower(diagram, measure: measure)
        let layout = FlowchartLayoutSelection(for: diagram, source: source)
        XCTAssertEqual(layout.drawingSource, source)
        let spacing = layout.spacing
        let selected = DiagramScene.lower(diagram, measure: measure, spacing: spacing)
        XCTAssertLessThan(
            FlowchartLayoutSelection.crossingCount(in: selected),
            FlowchartLayoutSelection.crossingCount(in: baseline))
        XCTAssertTrue(DiagramLayoutLinter.lint(selected).isEmpty)
        XCTAssertEqual(selected.nodes.map(\.id), baseline.nodes.map(\.id))
        XCTAssertEqual(selected.edges.map(\.label), baseline.edges.map(\.label))

        let image = try ReaderRendering.MermaidRenderer(source).image(dark: false)
        let referencePDF = try XCTUnwrap(
            MermaidRender.MermaidRenderer.pdfData(
                source: source, theme: DiagramTheme(prefersDark: false), spacing: spacing
            ))
        XCTAssertEqual(image.size, NSPDFImageRep(data: referencePDF)?.size)
        let representation = try XCTUnwrap(image.representations.first as? NSPDFImageRep)
        let labels = try XCTUnwrap(PDFDocument(data: representation.pdfRepresentation)?.page(at: 0)?.string)
        for label in [
            "Review", "Editor", "Intake", "Triage", "Check", "Draft", "Notify", "Archive",
            "assign", "verify", "store",
        ] {
            XCTAssertTrue(labels.contains(label), "Missing diagram label: \(label)")
        }
    }

    @MainActor
    func testDeploymentMergeUsesAnExtraRankWithoutChangingTheGraph() throws {
        let source = try mermaidFixture("deployment")
        let original = try XCTUnwrap(MermaidParser.parseWithMetadata(source))
        let layout = FlowchartLayoutSelection(for: original.diagram, source: source)
        let drawing = try XCTUnwrap(MermaidParser.parseWithMetadata(layout.drawingSource))
        guard case .flowchart(let before) = original.diagram, case .flowchart(var after) = drawing.diagram
        else { return XCTFail("Expected flowcharts") }
        XCTAssertEqual(drawing.metadata, original.metadata)
        guard after.edges.count == before.edges.count else { return XCTFail("Edge count changed") }
        let changed = after.edges.indices.filter { after.edges[$0] != before.edges[$0] }
        XCTAssertEqual(changed.count, 1)
        let index = try XCTUnwrap(changed.first)
        after.edges[index].length -= 1
        XCTAssertEqual(after, before)

        let measure = MermaidRender.MermaidRenderer.textMeasurer
        let regular = DiagramScene.lower(original.diagram, measure: measure)
        let selected = DiagramScene.lower(drawing.diagram, measure: measure, spacing: layout.spacing)
        XCTAssertGreaterThan(FlowchartLayoutSelection.crossingCount(in: regular), 0)
        XCTAssertEqual(FlowchartLayoutSelection.crossingCount(in: selected), 0)
        XCTAssertTrue(DiagramLayoutLinter.lint(selected).isEmpty)
        XCTAssertEqual(selected.nodes.min { $0.frame.minY < $1.frame.minY }?.id, "Build")
        let expected = try XCTUnwrap(
            MermaidRender.MermaidRenderer.pdfData(
                source: layout.drawingSource, theme: DiagramTheme(prefersDark: false), spacing: layout.spacing))
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try "```mermaid\n".appending(source + "```\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = ReaderView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 480), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.contentView = reader
        window.appearance = NSAppearance(named: .aqua)
        try reader.openDocument(at: url)
        let storage = try XCTUnwrap(reader.textView.textStorage)
        let attachment = try XCTUnwrap(storage.attribute(.attachment, at: 0, effectiveRange: nil) as? MediaAttachment)
        let image = try XCTUnwrap(attachment.resolvedImage)
        XCTAssertEqual(image.size, NSPDFImageRep(data: expected)?.size)
        XCTAssertTrue(image.accessibilityDescription?.contains("Production deployment") == true)
    }

    func testAmbiguousArrowsFallBackToOriginalSource() throws {
        let source = try mermaidFixture("deployment").replacingOccurrences(
            of: "flowchart TD", with: "flowchart TD\n    %% An arrow --> inside a comment")
        let diagram = try XCTUnwrap(MermaidParser.parse(source))
        let layout = FlowchartLayoutSelection(for: diagram, source: source)
        XCTAssertEqual(layout.drawingSource, source)
    }

    func testCleanAndNonFlowchartLayoutsUseRegularSpacing() throws {
        for source in ["flowchart TD\n A --> B --> C", "sequenceDiagram\n Alice->>Bob: Hello"] {
            let diagram = try XCTUnwrap(MermaidParser.parse(source))
            XCTAssertEqual(FlowchartLayoutSelection(for: diagram, source: source).spacing, .regular)
        }
    }
}
