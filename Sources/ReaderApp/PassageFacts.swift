import Foundation

/// Literal anchors for local discovery. Equal values are clues, not evidence
/// that two documents use the same setting, environment or policy.
struct PassageFacts: Sendable {
    private static let anchors: NSRegularExpression? = {
        let inline = #"`([\p{L}_][\p{L}\p{M}\p{N}_.:/-]{2,95})`"#
        let identifiers = [
            #"[A-Za-z][A-Za-z0-9]{0,39}(?:_[A-Za-z0-9]{1,40}){1,8}"#,  // ATLAS_TIMEOUT
            #"[A-Z]{2,16}-[0-9]{1,16}"#,  // ADR-002
            #"[A-Z][A-Za-z0-9]{0,29}(?:-[A-Z][A-Za-z0-9]{0,29}){1,6}"#,  // X-Request-ID
            #"[a-z]{2}-[a-z]{3,12}(?:-[0-9]{1,2})?"#,  // eu-west
        ].joined(separator: "|")
        let name = #"\b(?<!-)(?:\#(identifiers))\b(?!-)"#
        let time = #"\b(?<!:)(?:[01]?\d|2[0-3]):[0-5]\d(?::[0-5]\d)?(?:\h?(?:UTC|GMT|Z))?(?![\dA-Za-z]|:\d)"#
        let number = #"(?=[\d+−-])(?<![\dA-Za-z_.+−-])[-+−]?\d{1,12}(?:[.,]\d{1,8})?\h{0,3}"#
        let units =
            #"(?i:ns|[µμu]s|ms|s|sec(?:ond)?s?|milliseconds?|mins?|minutes?|h|hours?|days?|Sekunden?|Minuten?|secondes?|segundos?|secondi)"#
        let measure = number + #"(?:[%％٪]|毫秒|秒|分間|分钟|\#(units)(?![\p{L}\p{N}_]))"#
        return try? NSRegularExpression(pattern: [inline, name, time, measure].joined(separator: "|"))
    }()

    static func extract(_ text: String) -> [String] {
        // Most prose has no candidate. Avoid invoking ICU on those lines.
        guard let anchors,
            text.unicodeScalars.prefix(8192).contains(where: {
                $0 == "-" || $0 == "_" || $0 == "`" || $0.properties.numericType == .decimal
            })
        else { return [] }
        let source = text as NSString
        let span = NSRange(location: 0, length: min(source.length, 8192))
        var seen = Set<String>()
        var facts = [String]()
        anchors.enumerateMatches(in: text, options: .withTransparentBounds, range: span) { match, _, stop in
            guard let match else { return }
            let inline = match.range(at: 1)
            let range = inline.location == NSNotFound ? match.range : inline
            guard range.length <= 96 else { return }
            let fact = source.substring(with: range)
            if seen.insert(fact).inserted { facts.append(fact) }
            if facts.count == 32 { stop.pointee = true }
        }
        return facts
    }
}
