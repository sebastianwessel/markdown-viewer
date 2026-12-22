import CoreGraphics
import MermaidLayout
import MermaidRender

/// Compare the geometry that MermaidKit actually draws.
struct FlowchartLayoutSelection {
    private(set) var spacing = DiagramSpacing.regular
    private(set) var findings: [LayoutViolation] = []
    private(set) var drawingSource: String

    init(for diagram: MermaidDiagram, source: String) {
        drawingSource = source
        // Scene lint and route comparison are pairwise. Limit the search to
        // four layouts, retaining the engine's full routing for larger charts.
        guard case .flowchart(let chart) = diagram, (2...48).contains(chart.edges.count),
            chart.nodes.count + chart.subgraphs.count <= 32
        else { return }

        typealias Score = (Int, Int, Int)
        func evaluate(_ spacing: DiagramSpacing, _ model: MermaidDiagram) -> (
            score: Score, findings: [LayoutViolation], join: Int?
        ) {
            var join: Int?
            let scene = DiagramScene.lower(model, measure: MermaidRender.MermaidRenderer.textMeasurer, spacing: spacing)
            let findings = DiagramLayoutLinter.lint(scene).filter { $0.kind != "edge-crossings" }
            let errors = findings.count { $0.severity == .error }
            let crossings = Self.crossingCount(in: scene) { i, j in
                guard spacing == .regular, join == nil, scene.edges.count == chart.edges.count,
                    chart.edges[i].to == chart.edges[j].to, chart.edges[i].label != nil, chart.edges[j].label != nil
                else { return }
                // A short branch crossing a longer one at a merge may need an
                // extra rank to approach the same box from a different side.
                func length(_ edge: DiagramScene.Edge) -> CGFloat {
                    zip(edge.polyline, edge.polyline.dropFirst()).reduce(0) { total, segment in
                        total + abs(segment.0.x - segment.1.x) + abs(segment.0.y - segment.1.y)
                    }
                }
                join = length(scene.edges[i]) < length(scene.edges[j]) ? i : j
            }
            return ((errors, findings.count - errors, crossings), findings, join)
        }

        var best = evaluate(.regular, diagram)
        guard best.score != (0, 0, 0) else { return }
        var alternatives: [(DiagramSpacing, MermaidDiagram, String)] = [(.comfortable, diagram, source)]
        // Skip the extra caption-clearance pass on dense, unlabelled charts
        // whose only issue is crossings. Keep both standard spacing variants.
        let dense = chart.edges.count > chart.nodes.count && chart.subgraphs.isEmpty
        if !dense || !best.findings.isEmpty || chart.edges.contains(where: { $0.label != nil }) {
            alternatives.append((.init(nodeGap: 60, layerGap: 100), diagram, source))
        }
        if best.score.0 > 0 {
            // Snapping can separate connectors sharing a lane even when more space alone doesn't.
            alternatives.insert((.init(gridSnap: 4), diagram, source), at: 0)
        } else if let join = best.join, let route = Self.extending(join, in: chart, source: source) {
            alternatives.insert((.init(nodeGap: 10), .flowchart(route.chart), route.source), at: 0)
        } else {
            alternatives.append((.compact, diagram, source))
        }
        for (candidate, model, input) in alternatives {
            let result = evaluate(candidate, model)
            if result.score < best.score {
                spacing = candidate
                drawingSource = input
                best = result
                if best.score == (0, 0, 0) { break }
            }
        }
        findings = best.findings
    }

    /// The PDF API accepts source only. Try one extra dash on a plain arrow
    /// in a private drawing copy. The parse must match the expected graph
    /// exactly, so arrows in comments, labels or chained syntax cannot turn
    /// an ambiguous source offset into a change to the diagram.
    private static func extending(_ index: Int, in chart: Flowchart, source: String) -> (
        chart: Flowchart, source: String
    )? {
        guard chart.subgraphs.isEmpty, chart.edges[index].length == 1,
            !chart.edges.contains(where: { $0.invisible || $0.from == $0.to })
        else { return nil }
        var rest = source[...]
        for _ in 0...index {
            guard let arrow = rest.range(of: "-->") else { return nil }
            rest = rest[arrow.upperBound...]
        }
        var input = source
        input.insert("-", at: source.index(before: rest.startIndex))
        var expected = chart
        expected.edges[index].length += 1
        guard case .flowchart(let parsed) = MermaidParser.parse(input), parsed == expected else { return nil }
        return (parsed, input)
    }

    /// The linter emits one warning above a threshold. Count intersections
    /// individually so improvements below or above that threshold still matter.
    static func crossingCount(in scene: DiagramScene, onIntersection: (Int, Int) -> Void = { _, _ in }) -> Int {
        func side(of segment: (CGPoint, CGPoint), at point: CGPoint) -> CGFloat {
            let (a, b) = segment
            return (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
        }
        let routes = scene.edges.map { Array(zip($0.polyline, $0.polyline.dropFirst())) }
        var count = 0
        for (index, route) in routes.enumerated() {
            for other in routes.indices.dropFirst(index + 1) {
                for segment in route {
                    for crossing in routes[other] {
                        // A shared endpoint or collinear run is not a crossing.
                        if side(of: segment, at: crossing.0) * side(of: segment, at: crossing.1) < 0,
                            side(of: crossing, at: segment.0) * side(of: crossing, at: segment.1) < 0
                        {
                            count += 1
                            onIntersection(index, other)
                        }
                    }
                }
            }
        }
        return count
    }
}
