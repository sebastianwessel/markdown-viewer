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
    let body: String
    let rawYAML: String

    init?(_ source: String) {
        let raw = source as NSString
        var cursor = 0
        var payloadStart = 0
        var entries = [NSRange]()
        while cursor < raw.length {
            var end = 0
            var contentEnd = 0
            raw.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: cursor, length: 0))
            let range = NSRange(location: cursor, length: contentEnd - cursor)
            let line = raw.substring(with: range)
            let marker = line.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
            if cursor == 0 {
                guard marker == "---" || marker == "\u{feff}---" else { return nil }
                payloadStart = end
            } else if marker == "---" || marker == "..." {
                let yaml = raw.substring(with: NSRange(location: payloadStart, length: cursor - payloadStart))
                switch FrontMatterYAML.parse(yaml, sourceOffset: payloadStart) {
                case .ordinary: return nil
                case .raw: rows = nil
                case let .properties(parsed): rows = parsed
                }
                // Keep the remaining Markdown's line numbers and UTF-8 byte columns.
                let masked = raw.substring(to: end).utf8.map { $0 == 10 || $0 == 13 ? $0 : 32 }
                body = String(decoding: masked, as: UTF8.self) + raw.substring(from: end)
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
