import Foundation

extension Bundle {
    static var readerRendering: Bundle {
        switch Bundle.main.bundleURL.pathExtension {
        case "app", "appex": return .main
        default: return .module
        }
    }
}

enum EmojiAliases {
    static let pattern = try! NSRegularExpression(pattern: #":([A-Za-z0-9_+\-]+):"#)
    static let values: [String: String] = {
        guard let url = Bundle.readerRendering.url(forResource: "emoji-aliases", withExtension: "tsv"),
            let source = try? String(contentsOf: url, encoding: .utf8)
        else { return [:] }
        var values = [String: String]()
        for line in source.split(separator: "\n") {
            let pair = line.split(separator: "\t", maxSplits: 1)
            if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
        }
        return values
    }()

    static func expand(
        _ content: String, in source: String, range rawRange: NSRange, write output: (String, NSRange) -> Void
    ) -> Bool {
        guard content.contains(":") else { return false }
        let visible = content as NSString
        let raw = source as NSString
        let origin = raw.range(of: content, options: .literal, range: rawRange)
        guard origin.location != NSNotFound else { return false }
        let matches = EmojiAliases.pattern.matches(in: content, range: NSRange(location: 0, length: visible.length))
        var previous = 0
        func write(_ value: String, for range: NSRange) {
            guard !value.isEmpty else { return }
            output(value, NSRange(location: origin.location + range.location, length: range.length))
        }
        for match in matches {
            guard let emoji = EmojiAliases.values[visible.substring(with: match.range(at: 1))] else { continue }
            let start = origin.location + match.range.location
            var escape = start
            while escape > 0, raw.character(at: escape - 1) == 92 { escape -= 1 }
            guard (start - escape).isMultiple(of: 2) else { continue }
            let prefix = NSRange(location: previous, length: match.range.location - previous)
            write(visible.substring(with: prefix), for: prefix)
            write(emoji, for: match.range)
            previous = NSMaxRange(match.range)
        }
        guard previous > 0 else { return false }
        let tail = NSRange(location: previous, length: visible.length - previous)
        write(visible.substring(with: tail), for: tail)
        return true
    }
}
