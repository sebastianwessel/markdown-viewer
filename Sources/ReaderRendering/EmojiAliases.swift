import Foundation

enum EmojiAliases {
    static let pattern = try! NSRegularExpression(pattern: #":([A-Za-z0-9_+\-]+):"#)
    static let values: [String: String] = {
        let bundle: Bundle
        switch Bundle.main.bundleURL.pathExtension {
        case "app", "appex": bundle = .main
        default: bundle = .module
        }
        guard let url = bundle.url(forResource: "emoji-aliases", withExtension: "tsv"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var values = [String: String]()
        for line in source.split(separator: "\n") {
            let pair = line.split(separator: "\t", maxSplits: 1)
            if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
        }
        return values
    }()
}
