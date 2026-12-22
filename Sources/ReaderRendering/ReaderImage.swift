import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Check the image metadata before AppKit expands compressed pixels. A small
/// transfer can still describe a bitmap much larger than the reader can show.
enum ReaderImage {
    private static let maximumSVGBytes = 2 * 1024 * 1024
    private static let maximumPixels = 64_000_000

    static func local(_ path: String, below directory: URL) -> NSImage? {
        guard let file = ReaderFiles.image(path, below: directory) else { return nil }
        let limit = file.pathExtension.lowercased() == "svg" ? maximumSVGBytes : 64 * 1024 * 1024
        guard let data = try? ReaderFileData.read(file, maximumBytes: limit) else { return nil }
        return decode(data)
    }

    static func decode(_ data: Data) -> NSImage? {
        guard !Task.isCancelled else { return nil }
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
            let type = CGImageSourceGetType(source), type as String != UTType.svg.identifier
        {
            let count = CGImageSourceGetCount(source)
            guard count <= 1_024 else { return nil }
            var remainingPixels = maximumPixels
            for frame in 0..<count {
                guard !Task.isCancelled else { return nil }
                let info = CGImageSourceCopyPropertiesAtIndex(source, frame, nil) as? [CFString: Any]
                if let width = info?[kCGImagePropertyPixelWidth] as? Int,
                    let height = info?[kCGImagePropertyPixelHeight] as? Int
                {
                    guard accepts(width: width, height: height, budget: remainingPixels) else { return nil }
                    remainingPixels -= width * height
                } else if count > 1 {
                    return nil
                }
            }
        } else if !acceptsSVG(data) {
            return nil
        }
        guard !Task.isCancelled, let image = NSImage(data: data),
            let width = Int(exactly: image.size.width.rounded(.up)),
            let height = Int(exactly: image.size.height.rounded(.up)),
            accepts(width: width, height: height)
        else { return nil }
        return image
    }

    // SVG bypasses ImageIO on macOS. Permit static, self-contained artwork only,
    // so the native decoder cannot follow a second file or network reference.
    static func acceptsSVG(_ data: Data) -> Bool {
        guard data.count <= maximumSVGBytes, !Task.isCancelled,
            data.range(of: Data("<svg".utf8)) != nil, !data.contains(0),
            data.range(of: Data("<!DOCTYPE".utf8)) == nil
        else { return false }
        return SVGInspector().accepts(data)
    }

    static func accepts(width: Int, height: Int, budget: Int = maximumPixels) -> Bool {
        (1...32768).contains(width) && (1...32768).contains(height) && width * height <= budget
    }
}

// Parse in a single pass so untrusted input never builds a DOM or a node list.
// Text and CDATA can split one CSS token across any number of delegate calls.
private final class SVGInspector: NSObject, XMLParserDelegate {
    private var elements = 0
    private var depth = 0
    private var style: String?

    func accepts(_ data: Data) -> Bool {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.externalEntityResolvingPolicy = .never
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        return parser.parse() && parser.parserError == nil && elements > 0 && depth == 0
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes: [String: String]
    ) {
        let name = elementName.lowercased()
        guard !Task.isCancelled, elements < 10_000, depth < 64, style == nil,
            elements > 0 || elementName == "svg",
            !["script", "foreignobject", "set", "include"].contains(name), !name.hasPrefix("animate")
        else { return parser.abortParsing() }
        elements += 1
        depth += 1
        if name == "style" { style = "" }
        for (attribute, value) in attributes {
            guard let key = attribute.split(separator: ":").last?.lowercased(),
                !key.hasPrefix("on"), key != "base", key != "src",
                key != "href" || value.hasPrefix("#"), Self.allowsPaint(value)
            else { return parser.abortParsing() }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { style?.append(string) }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        guard style != nil else { return }
        guard let string = String(data: block, encoding: .utf8) else { return parser.abortParsing() }
        style?.append(string)
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?
    ) {
        depth -= 1
        if let style, !Self.allowsPaint(style) { parser.abortParsing() }
        style = nil
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        parser.abortParsing()
    }

    private static func allowsPaint(_ value: String) -> Bool {
        guard !value.contains("\\"), !value.contains("/*") else { return false }
        if value.contains("@"), value.range(of: #"(?i)@(import|font-face)"#, options: .regularExpression) != nil {
            return false
        }
        guard value.contains("(") else { return true }
        // Local gradients, clip paths and masks can reference another element.
        return value.range(
            of: #"(?i)(?:image(?:-set)?|src|cross-fade)\s*\(|url\s*\((?!\s*['"]?#[\w.:-]+['"]?\s*\))"#,
            options: .regularExpression) == nil
    }
}
