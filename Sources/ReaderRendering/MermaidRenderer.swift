import AppKit
import MermaidLayout
import MermaidRender

func diagramString(_ key: String) -> String {
    NSLocalizedString(
        key, tableName: "Mermaid", bundle: .readerRendering, comment: "Native diagram description or diagnostic")
}

struct MermaidRenderingError: LocalizedError {
    let line: Int?
    let message: String

    var errorDescription: String? { diagnostic }

    var diagnostic: String {
        let prefix = line.map { String(format: diagramString("line"), $0) } ?? "Mermaid"
        return prefix + " · " + message
    }

    init(line: Int? = nil, message: String) {
        self.line = line
        self.message = message
    }
}

@MainActor
struct MermaidRenderer {
    private let source: String
    private let spacing: DiagramSpacing
    let accessibilityDescription: String
    let warnings: [MermaidRenderingError]

    init(_ source: String) throws {
        let diagnostics = MermaidParser.diagnose(source, includeIgnoredStyling: true)
        // A structural omission would change the diagram's meaning. Cosmetic
        // differences can still render alongside a notice and the source.
        if let failure = diagnostics.first(where: { $0.severity != .info }) {
            throw MermaidRenderingError(line: failure.line, message: failure.message)
        }
        guard let (diagram, metadata) = MermaidParser.parseWithMetadata(source) else {
            throw MermaidRenderingError(message: diagramString("parse"))
        }
        var warnings = diagnostics.map { MermaidRenderingError(line: $0.line, message: diagramString("styling")) }
        try Self.checkStatements(source, diagram: diagram, warnings: &warnings)
        let layout = FlowchartLayoutSelection(for: diagram, source: source)
        self.source = layout.drawingSource
        spacing = layout.spacing
        self.warnings = warnings + layout.findings.map { MermaidRenderingError(message: $0.detail) }
        let title = metadata.accessibilityTitle ?? metadata.title ?? diagram.titleText
        if let description = metadata.accessibilityDescription {
            accessibilityDescription = [title, description].compactMap { $0 }.joined(separator: "\n")
        } else if case .flowchart(let chart) = diagram {
            accessibilityDescription = Self.summary(
                title ?? diagramString("flowchart"), labels: chart.nodes.map(\.label))
        } else if case .sequence(let sequence) = diagram {
            accessibilityDescription = Self.summary(
                title ?? diagramString("sequence"), labels: sequence.participants.map(\.label))
        } else {
            accessibilityDescription = title ?? MermaidAltText.describe(diagram)
        }
    }

    private static func summary(_ title: String, labels: [String]) -> String {
        let list = ListFormatter.localizedString(byJoining: Array(labels.prefix(8)))
        return title + "\n" + list + (labels.count > 8 ? "…" : "")
    }

    /// The pinned parser does not report ignored interactions or unclosed
    /// descriptions. A sequence's row events also let us detect skipped input
    /// without implementing a second message parser.
    private static func checkStatements(
        _ source: String, diagram: MermaidDiagram,
        warnings: inout [MermaidRenderingError]
    ) throws {
        guard
            source.contains("sequenceDiagram") || source.contains("click") || source.contains("%%{")
                || source.contains("---") || source.range(of: "accDescr", options: .caseInsensitive) != nil
        else { return }
        var descriptionLine: Int?
        var frontMatter = false
        var rows = 0
        let configuration = #/^(config|layout|theme|look)\s*:/#
        let description = #/(?i)^accDescr\s*\{/#
        let accessibility = #/(?i)^acc(Title|Descr)\s*:/#
        let interaction = #/(?:^|;)\s*click\s+\S+\s+\S+/#
        for (index, raw) in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line == "---", index == 0 || frontMatter {
                frontMatter.toggle()
                continue
            }
            if line.hasPrefix("%%{") || (frontMatter && line.firstMatch(of: configuration) != nil) {
                warnings.append(.init(line: index + 1, message: diagramString("configuration")))
            }
            if frontMatter || line.hasPrefix("%%") { continue }
            if descriptionLine != nil || line.firstMatch(of: description) != nil {
                descriptionLine = line.contains("}") ? nil : (descriptionLine ?? index + 1)
                continue
            }
            if line.firstMatch(of: accessibility) != nil { continue }
            switch diagram {
            case .flowchart:
                if line.firstMatch(of: interaction) != nil {
                    warnings.append(.init(line: index + 1, message: diagramString("interaction")))
                }
            case .sequence:
                let keyword = line.prefix { !$0.isWhitespace }
                if !["sequenceDiagram", "participant", "actor", "autonumber"].contains(keyword) { rows += 1 }
            default: break
            }
        }
        if let descriptionLine {
            throw MermaidRenderingError(line: descriptionLine, message: diagramString("missingBrace"))
        }
        // Participant boxes have a start and end line outside the event stream.
        if case .sequence(let sequence) = diagram, rows > sequence.events.count + 2 * sequence.boxes.count {
            throw MermaidRenderingError(message: diagramString("sequenceStatement"))
        }
    }

    /// The inspector scales the same vector PDF. A second appearance can use
    /// the selected spacing for the lifetime of the open diagram.
    func image(dark: Bool = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua) throws
        -> NSImage
    {
        guard
            let pdf = MermaidRender.MermaidRenderer.pdfData(
                source: source, theme: DiagramTheme(prefersDark: dark), spacing: spacing
            ), let representation = NSPDFImageRep(data: pdf)
        else {
            throw MermaidRenderingError(message: diagramString("draw"))
        }
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        image.accessibilityDescription = accessibilityDescription
        return image
    }
}
