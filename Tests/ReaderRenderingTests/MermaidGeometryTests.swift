import AppKit
import MermaidLayout
import MermaidRender
import PDFKit
import XCTest

@testable import ReaderRendering

func mermaidFixture(_ name: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    return try String(
        contentsOf: root.appendingPathComponent("Examples/Rendering/Mermaid/\(name).mmd"), encoding: .utf8)
}

final class MermaidGeometryTests: XCTestCase {
    @MainActor
    func testPinnedGeometry() throws {
        for (name, nodes, edges, labels) in [
            ("deployment", 11, 13, 6), ("long-labels", 6, 8, 4), ("routing", 8, 15, 0),
            ("review", 8, 12, 3), ("styling", 3, 2, 0),
        ] {
            let source = try mermaidFixture(name)
            let diagram = try XCTUnwrap(MermaidParser.parse(source))
            let layout = FlowchartLayoutSelection(for: diagram, source: source)
            let spacing = layout.spacing
            let drawing = try XCTUnwrap(MermaidParser.parse(layout.drawingSource))
            let measure = MermaidRender.MermaidRenderer.textMeasurer
            let scene = DiagramScene.lower(drawing, measure: measure, spacing: spacing)
            if name == "routing" {
                XCTAssertEqual(layout.drawingSource, source)
                XCTAssertEqual(spacing, .regular)
                XCTAssertLessThanOrEqual(FlowchartLayoutSelection.crossingCount(in: scene), 14)
            }
            XCTAssertEqual(scene.nodes.count, nodes, name)
            XCTAssertEqual(scene.edges.count, edges, name)
            XCTAssertEqual(scene.labels.count, labels, name)
            let lint = DiagramLayoutLinter.lint(scene).filter { $0.kind != "edge-crossings" }
            XCTAssertTrue(lint.isEmpty, "\(name): \(lint)")
            let boxes = scene.nodes.map(\.frame) + scene.labels.map(\.frame)
            for (index, box) in boxes.enumerated() {
                for other in boxes.dropFirst(index + 1) {
                    XCTAssertTrue(box.intersection(other).isEmpty, "\(name): \(box) intersects \(other)")
                }
            }

            let renderer = try ReaderRendering.MermaidRenderer(source)
            let image = try renderer.image(dark: false)
            let text = try XCTUnwrap(
                (image.representations.first as? NSPDFImageRep)
                    .flatMap { PDFDocument(data: $0.pdfRepresentation)?.string })
            guard case .flowchart(let flow) = diagram else { return XCTFail(name) }
            for label in flow.nodes.map(\.label) + scene.labels.map(\.text) {
                XCTAssertTrue(text.contains(label), "\(name): PDF missing \(label)")
            }
            XCTAssertEqual(image.accessibilityDescription, renderer.accessibilityDescription)
            XCTAssertFalse(renderer.accessibilityDescription.isEmpty)
            let dark = try renderer.image(dark: true)
            XCTAssertEqual(dark.accessibilityDescription, image.accessibilityDescription)
            XCTAssertEqual(dark.size, image.size)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let geometry = try encoder.encode(scene)
            for _ in 0..<2 {
                let fresh = try XCTUnwrap(MermaidParser.parse(source))
                let repeated = FlowchartLayoutSelection(for: fresh, source: source)
                XCTAssertEqual(repeated.drawingSource, layout.drawingSource)
                let chosen = repeated.spacing
                XCTAssertEqual(chosen, spacing)
                let repeatScene = DiagramScene.lower(
                    try XCTUnwrap(MermaidParser.parse(repeated.drawingSource)), measure: measure, spacing: chosen)
                XCTAssertEqual(try encoder.encode(repeatScene), geometry)
            }

            if ProcessInfo.processInfo.environment["MERMAID_BENCHMARK"] == "1" {
                var samples: [Double] = []
                for _ in 0..<7 {
                    let start = ProcessInfo.processInfo.systemUptime
                    _ = try ReaderRendering.MermaidRenderer(source).image(dark: false)
                    samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                }
                let regular = DiagramScene.lower(diagram, measure: measure)
                print(
                    name, spacing.fingerprint, scene.size, "regular", metrics(regular), "selected", metrics(scene),
                    "ms", samples.sorted().map { String(format: "%.2f", $0) })
            }
        }
    }

    private func metrics(_ scene: DiagramScene) -> String {
        var pairs = 0
        for (index, edge) in scene.edges.enumerated() {
            for other in scene.edges.dropFirst(index + 1) {
                let pair = DiagramScene(name: scene.name, size: scene.size, nodes: [], edges: [edge, other])
                if FlowchartLayoutSelection.crossingCount(in: pair) > 0 { pairs += 1 }
            }
        }
        let bends = scene.edges.reduce(0) { $0 + max(0, $1.polyline.count - 2) }
        return "\(pairs) pairs, \(FlowchartLayoutSelection.crossingCount(in: scene)) intersections, \(bends) bends, "
            + DiagramLayoutLinter.lint(scene).map(\.kind).joined(separator: ", ")
    }

    @MainActor
    func testAuthoredDescriptionAndStylingArePreserved() throws {
        let renderer = try ReaderRendering.MermaidRenderer(mermaidFixture("deployment"))
        XCTAssertTrue(renderer.accessibilityDescription.hasPrefix("Production deployment"))
        XCTAssertTrue(renderer.accessibilityDescription.contains("restore the last release"))
        XCTAssertTrue(renderer.warnings.isEmpty)
        let styled = try ReaderRendering.MermaidRenderer(mermaidFixture("styling"))
        XCTAssertEqual(styled.warnings.compactMap(\.line), [3, 4, 5, 6])
        XCTAssertTrue(styled.warnings.allSatisfy { !$0.message.isEmpty })
        let interactive = try ReaderRendering.MermaidRenderer(
            "flowchart LR\n A --> B; click A href \"https://example.org\"")
        XCTAssertEqual(interactive.warnings.compactMap(\.line), [2])
        let configured = try ReaderRendering.MermaidRenderer(
            """
            ---
            title: Deployment
            config:
              layout: elk
            ---
            flowchart LR
                Stage --> Release
            """)
        XCTAssertTrue(configured.accessibilityDescription.hasPrefix("Deployment"))
        XCTAssertEqual(configured.warnings.compactMap(\.line), [3, 4])
    }

    @MainActor
    func testDroppedStatementsAndIncompleteMetadataReportProblems() throws {
        for (source, line) in [
            (try mermaidFixture("unsupported"), 3),
            ("flowchart TD\r\n A --> B\r\n C -->", 3),
            ("flowchart TD\n A --> B\n accDescr { not finished", 3),
            ("unknownDiagram\n  A --> B", 1),
            ("sequenceDiagram\n Alice->>Bob: Hello\n Missing approval", nil),
        ] {
            XCTAssertThrowsError(try ReaderRendering.MermaidRenderer(source)) { error in
                let failure = error as? MermaidRenderingError
                XCTAssertEqual(failure?.line, line)
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
        }
    }

    @MainActor
    func testSequenceBoxesAndMetadataAreNotMissingMessages() throws {
        let source = """
            sequenceDiagram
                accTitle: Request
                accDescr {
                    Alice asks Bob
                    to approve the request.
                }
                box Approvers
                participant Alice
                actor Bob
                end
                autonumber
                Alice->>Bob: Check the request
                alt Ready
                    Bob-->>Alice: Approved
                else On hold
                    Note over Alice,Bob: Missing approval
                end
            """
        let diagram = try ReaderRendering.MermaidRenderer(source)
        XCTAssertEqual(diagram.accessibilityDescription, "Request\nAlice asks Bob to approve the request.")
        XCTAssertTrue(diagram.warnings.isEmpty)
    }
}
