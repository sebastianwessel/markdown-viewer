import AppKit
import MermaidLayout
import MermaidRender

enum MermaidRenderingError: Error {
    case unrenderable
}

@MainActor
struct MermaidRenderer {
    private let source: String
    private let spacing: DiagramSpacing

    init(_ source: String) throws {
        // Omitted structural statements would change what the diagram communicates.
        // The default diagnostics omit purely cosmetic styling differences.
        guard MermaidParser.diagnose(source).isEmpty, let diagram = MermaidParser.parse(source) else {
            throw MermaidRenderingError.unrenderable
        }
        self.source = source
        spacing = FlowchartLayoutSelection.spacing(for: diagram)
    }

    /// The inspector scales the same vector PDF. A second appearance can use
    /// the selected spacing for the lifetime of the open diagram.
    func image(dark: Bool = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua) throws -> NSImage {
        guard let pdf = MermaidRender.MermaidRenderer.pdfData(
            source: source, theme: DiagramTheme(prefersDark: dark), spacing: spacing
        ), let representation = NSPDFImageRep(data: pdf) else {
            throw MermaidRenderingError.unrenderable
        }
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }
}
