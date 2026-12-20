import CoreGraphics
import MermaidLayout
import MermaidRender

/// Compare the geometry that MermaidKit actually draws. More room for a rank
/// can separate a crossing or move a label off a neighboring connector.
struct FlowchartLayoutSelection {
    private(set) var spacing = DiagramSpacing.regular
    private(set) var findings: [LayoutViolation] = []

    init(for diagram: MermaidDiagram) {
        // Scene lint and route comparison are pairwise. Limit the search to
        // four layouts, retaining the engine's full routing for larger charts.
        guard case .flowchart(let chart) = diagram, (2...48).contains(chart.edges.count),
            chart.nodes.count + chart.subgraphs.count <= 32
        else { return }

        func evaluate(_ spacing: DiagramSpacing) -> (score: (Int, Int, Int), findings: [LayoutViolation]) {
            let scene = DiagramScene.lower(
                diagram, measure: MermaidRender.MermaidRenderer.textMeasurer, spacing: spacing)
            let findings = DiagramLayoutLinter.lint(scene).filter { $0.kind != "edge-crossings" }
            let errors = findings.count { $0.severity == .error }
            return ((errors, findings.count - errors, Self.crossingCount(in: scene)), findings)
        }

        // Snapping can separate connectors sharing a lane even when more
        // space alone doesn't. Only try it when regular has geometric defects.
        var best = evaluate(spacing)
        let alternatives: [DiagramSpacing] =
            best.score.0 > 0
            ? [.init(gridSnap: 4), .comfortable, .init(nodeGap: 60, layerGap: 100)]
            : [.comfortable, .init(nodeGap: 60, layerGap: 100), .compact]
        for candidate in alternatives {
            if best.score == (0, 0, 0) { break }
            let result = evaluate(candidate)
            if result.score < best.score {
                spacing = candidate
                best = result
            }
        }
        findings = best.findings
    }

    /// The linter emits one warning above a threshold. Count intersections
    /// individually so improvements below or above that threshold still matter.
    static func crossingCount(in scene: DiagramScene) -> Int {
        func side(of segment: (CGPoint, CGPoint), at point: CGPoint) -> CGFloat {
            let (a, b) = segment
            return (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
        }
        let routes = scene.edges.map { Array(zip($0.polyline, $0.polyline.dropFirst())) }
        var count = 0
        for (index, route) in routes.enumerated() {
            for other in routes.dropFirst(index + 1) {
                for segment in route {
                    for crossing in other {
                        // A shared endpoint or collinear run is not a crossing.
                        if side(of: segment, at: crossing.0) * side(of: segment, at: crossing.1) < 0,
                           side(of: crossing, at: segment.0) * side(of: crossing, at: segment.1) < 0 {
                            count += 1
                        }
                    }
                }
            }
        }
        return count
    }
}
