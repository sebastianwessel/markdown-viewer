import CoreGraphics
import MermaidLayout
import MermaidRender

/// Compare the geometry that MermaidKit actually draws. More room for a rank
/// can separate a crossing or move a label off a neighboring connector.
enum FlowchartLayoutSelection {
    static func spacing(for diagram: MermaidDiagram) -> DiagramSpacing {
        // Scene lint and route comparison are pairwise. Keep the extra passes
        // bounded while retaining the engine's full routing for larger charts.
        guard case .flowchart(let chart) = diagram, (2...48).contains(chart.edges.count),
              chart.nodes.count + chart.subgraphs.count <= 32 else { return .regular }

        var best = DiagramSpacing.regular
        var bestScore = score(diagram, spacing: best)
        for candidate in [DiagramSpacing.comfortable, DiagramSpacing(nodeGap: 60, layerGap: 100), .compact] {
            if bestScore == (0, 0, 0) { break }
            let candidateScore = score(diagram, spacing: candidate)
            if candidateScore < bestScore {
                best = candidate
                bestScore = candidateScore
            }
        }
        return best
    }

    /// Keep boxes, edges and labels legible first, then minimize crossings.
    /// Ties retain the earlier candidate, starting with the original layout.
    private static func score(_ diagram: MermaidDiagram, spacing: DiagramSpacing) -> (Int, Int, Int) {
        let scene = DiagramScene.lower(diagram, measure: MermaidRender.MermaidRenderer.textMeasurer, spacing: spacing)
        let findings = DiagramLayoutLinter.lint(scene)
        let defects = findings.filter { $0.severity == .error }.count
        let warnings = findings.filter { $0.severity == .warning && $0.kind != "edge-crossings" }.count
        return (defects, warnings, crossingCount(in: scene))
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
