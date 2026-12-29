import Foundation

struct DocumentFrontMatter {
    typealias Kind = ReaderDocumentProperties.Kind

    struct Row {
        let depth: Int
        let key: String?
        var value: String?
        let kind: Kind
        let keyRange: NSRange?
        var valueRange: NSRange?
    }

    let rows: [Row]?
    let lines: [NSRange]
    let headerRange: NSRange
    let rawYAML: String

    /// Fold the blank lines separating the properties and first paragraph together.
    func bodyStart(in source: NSString) -> Int {
        var offset = headerRange.upperBound
        while offset < source.length, [10, 13].contains(source.character(at: offset)) { offset += 1 }
        return offset
    }

    /// Keep Markdown source positions intact without retaining a second copy
    /// of the document in the detached properties used for printing.
    func maskingHeader(in source: String) -> String {
        let body = String.Index(utf16Offset: headerRange.upperBound, in: source)
        let masked = source[..<body].utf8.map { $0 == 10 || $0 == 13 ? $0 : 32 }
        return String(decoding: masked, as: UTF8.self) + source[body...]
    }

    init?(_ source: String) {
        guard source.hasPrefix("---") || source.hasPrefix("\u{feff}---") else { return nil }
        let raw = source as NSString
        var cursor = 0
        var payloadStart = 0
        var entries = [NSRange]()
        while cursor < raw.length {
            var end = 0
            var contentEnd = 0
            raw.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: cursor, length: 0))
            let range = NSRange(location: cursor, length: contentEnd - cursor)
            // Only marker candidates can have trailing padding. A global
            // whitespace search backtracks through long runs of indentation.
            func matches(_ marker: String) -> Bool {
                let prefix = raw.range(of: marker, options: [.anchored, .literal], range: range)
                guard prefix.location != NSNotFound else { return false }
                return (prefix.upperBound..<range.upperBound).allSatisfy {
                    let unit = raw.character(at: $0)
                    return unit == 32 || unit == 9
                }
            }
            if cursor == 0 {
                guard matches("---") || matches("\u{feff}---") else { return nil }
                payloadStart = end
            } else if matches("---") || matches("...") {
                let yaml = raw.substring(with: NSRange(location: payloadStart, length: cursor - payloadStart))
                switch FrontMatterYAML.parse(yaml, sourceOffset: payloadStart) {
                case .ordinary: return nil
                case .raw: rows = nil
                case let .properties(parsed): rows = parsed
                }
                headerRange = NSRange(0..<end)
                rawYAML = yaml
                lines = entries
                return
            } else {
                entries.append(range)
            }
            cursor = end
        }
        return nil
    }
}
