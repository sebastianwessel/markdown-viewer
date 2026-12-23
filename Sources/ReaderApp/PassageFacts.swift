import Foundation

/// Literal anchors for local discovery. Equal values are clues, not evidence
/// that two documents use the same setting, environment or policy.
struct PassageFacts: Sendable {
    private static let durationUnit =
        #"(?i:ns|[µμu]s|ms|s|sec(?:ond)?s?|milliseconds?|mins?|minutes?|h|hours?|days?|Sekunden?|Minuten?|secondes?|segundos?|secondi)"#

    // Compare common duration units across language and abbreviation differences.
    // Unknown units remain outside numeric verification.
    private static let unitPattern = try? NSRegularExpression(
        pattern: #"(?<![\p{L}_'’])(?:\#(durationUnit))(?![\p{L}_])|毫秒|秒|分間|分钟"#)

    static func units(in text: String) -> Set<UnitDuration> {
        let span = NSRange(text.startIndex..., in: text)
        let matches = unitPattern?.matches(in: text, range: span) ?? []
        return Set(
            matches.compactMap { match -> UnitDuration? in
                let raw = (text as NSString).substring(with: match.range)
                // Standalone short forms collide with pronouns, country names and initials.
                if raw.count <= 2, raw.allSatisfy(\.isASCII) {
                    guard let start = Range(match.range, in: text)?.lowerBound,
                        text[..<start].last(where: { !$0.isWhitespace })?.isNumber == true
                    else { return nil }
                }
                switch raw.lowercased() {
                case "ns": return .nanoseconds
                case "µs", "μs", "us": return .microseconds
                case "ms", "millisecond", "milliseconds", "毫秒": return .milliseconds
                case "min", "mins", "minute", "minutes", "minuten", "分間", "分钟": return .minutes
                case "h", "hour", "hours": return .hours
                case "day", "days": return UnitDuration(symbol: "d", converter: UnitConverterLinear(coefficient: 86400))
                default: return .seconds
                }
            })
    }

    private static let anchors: NSRegularExpression? = {
        let inline = #"`([\p{L}_][\p{L}\p{M}\p{N}_.:/-]{2,95})`"#
        let identifiers = [
            #"[A-Za-z][A-Za-z0-9]{0,39}(?:_[A-Za-z0-9]{1,40}){1,8}"#,  // CONFIG_KEY
            #"[A-Z]{2,16}-[0-9]{1,16}"#,  // ADR-002
            #"[A-Z][A-Za-z0-9]{0,29}(?:-[A-Z][A-Za-z0-9]{0,29}){1,6}"#,  // X-Request-ID
            #"[a-z]{2}-[a-z]{3,12}(?:-[0-9]{1,2})?"#,  // eu-west
        ].joined(separator: "|")
        let name = #"\b(?<!-)(?:\#(identifiers))\b(?!-)"#
        let time = #"\b(?<!:)(?:[01]?\d|2[0-3]):[0-5]\d(?::[0-5]\d)?(?:\h?(?:UTC|GMT|Z))?(?![\dA-Za-z]|:\d)"#
        let number = #"(?=[\d+−-])(?<![\dA-Za-z_.+−-])[-+−]?\d{1,12}(?:[.,]\d{1,8})?\h{0,3}"#
        let measure = number + #"(?:[%％٪]|毫秒|秒|分間|分钟|\#(durationUnit)(?![\p{L}\p{N}_]))"#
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

extension PassageFacts {
    /// Localized, unabbreviated duration names for cited numbers. Build once
    /// from system plural forms. Do not treat free-standing words as units or
    /// add them to the retrieval vocabulary.
    private static let translatedUnits: [String: String] = {
        let formatter = MeasurementFormatter()
        formatter.unitStyle = .long
        formatter.unitOptions = .providedUnit
        var labels = [String: Set<String>]()
        let languages = Set(appStringsBundle.localizations).union(["nl", "pl", "pt", "ko", "sv", "tr", "ru", "uk"])
        for language in languages {
            formatter.locale = Locale(identifier: language)
            for unit in [UnitDuration.milliseconds, .seconds, .minutes, .hours] {
                for count in [1.0, 2.0, 5.0, 11.0] {
                    let rendered = formatter.string(from: Measurement(value: count, unit: unit))
                    let word = rendered.filter { !$0.isNumber && !$0.isWhitespace }.lowercased()
                    guard word.count >= 3, word.allSatisfy(\.isLetter), rendered.lowercased().contains(word) else {
                        continue
                    }
                    labels[word, default: []].insert(unit.symbol)
                }
            }
        }
        return labels.compactMapValues { $0.count == 1 ? $0.first : nil }
    }()

    private static let translatedPattern = translatedUnits.keys.sorted()
        .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")

    // Match value and unit together. A nearby duration, currency or time
    // zone does not establish a unit for every other number on the line.
    private static let quantity = try? NSRegularExpression(
        pattern:
            #"(?:([\p{Sc}])\h{0,3})?([+−-]?\d+(?:[.,:٫]\d+)*)(?:\h{0,3}(?:([%％٪]|(?i:percent|per cent|prozent|pour cent|por ciento|per cento)\b)|(毫秒|秒|分間|分钟|時間|小时|(?:\#(durationUnit)|(?i:\#(translatedPattern)))(?![\p{L}_]))|([\p{Sc}]|(?:[KMGT]i?[Bb]|kB|[kmµ]?g|[kcmµ]?m|[mµ]?L|°[CF]|UTC|GMT|Z|EUR|GBP|USD)\b)))?"#
    )

    /// Clock punctuation varies by locale. Do not equate elapsed times
    /// with clock readings or discard a day period when translating.
    private static func normalizeClocks(_ text: String) -> String {
        guard text.contains(where: { ":：時点點시".contains($0) }) else { return text }
        return text.replacing(
            #/(?:(午前|午後|上午|下午|오전|오후)\h*)?([01]?[0-9]|2[0-3])(?:[:：]([0-5][0-9])|(?:時|点|點|시)\h*([0-5]?[0-9])(?:分|분)(?!間))(?![0-9:：])/#
        ) { match in
            if match.range.lowerBound > text.startIndex {
                let previous = text[text.index(before: match.range.lowerBound)]
                if previous.isNumber || ":：".contains(previous) { return String(match.0) }
            }
            guard var hour = Int(match.2), let minutes = match.3 ?? match.4, let minute = Int(minutes)
            else { return String(match.0) }
            if let period = match.1 {
                guard (1...12).contains(hour) else { return String(match.0) }
                hour = hour % 12 + (["午後", "下午", "오후"].contains(String(period)) ? 12 : 0)
            }
            return String(format: "%02d:%02d", hour, minute)
        }
    }

    private static func quantities(_ text: String) -> Set<String> {
        let plain = text.replacingOccurrences(of: #"[\x60*_]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\b(\d{1,2})\h?h\h?(\d{2})\b"#, with: "$1:$2", options: .regularExpression)
        let normalized = normalizeClocks(plain)
        let source = normalized as NSString
        let matches = quantity?.matches(in: normalized, range: NSRange(0..<source.length)) ?? []
        return Set(
            matches.map { match in
                func value(_ index: Int) -> String {
                    let range = match.range(at: index)
                    return range.location == NSNotFound ? "" : source.substring(with: range)
                }
                let number = value(2).map { character -> String in
                    if let digit = character.wholeNumberValue { return String(digit) }
                    if character == "−" { return "-" }
                    return String(character)
                }.joined()
                let duration = value(4)
                let unit: String
                if !value(3).isEmpty {
                    unit = "%"
                } else if !duration.isEmpty {
                    if duration == "時間" || duration == "小时" {
                        unit = UnitDuration.hours.symbol
                    } else {
                        unit =
                            translatedUnits[duration.lowercased()] ?? units(in: "1 " + duration).first?.symbol
                            ?? duration
                    }
                } else {
                    unit = value(5)
                }
                return value(1) + number + unit
            })
    }

    static func matchesBareDuration(_ claim: String, value: String) -> Bool {
        let bare = quantities(value)
        guard bare.count == 1, let number = bare.first, let duration = units(in: claim).first,
            !number.isEmpty, number.allSatisfy({ $0.isNumber || ".,+-".contains($0) })
        else { return false }
        return quantities(claim) == [number + duration.symbol]
    }

    /// Only join explicit assignments and definitions with identical names.
    /// No semantic similarity, inferred conversions or matches on a shared noun.
    static func supportsDefinedDuration(_ claim: String, value: String, definition: String) -> Bool {
        // Match prose keywords without folding case-sensitive parameter names.
        let assignment = value.wholeMatch(
            of: #/(?i:set (?:the )?)?([\p{L}_][\p{L}_ -]*?)(?: (?i:to) |\h*[:=]\h*)(\d+(?:[.,]\d+)?)\.?/#)
        let declaration = definition.wholeMatch(
            of: #/(?i:the )?([\p{L}_][\p{L}_ -]*?) (?i:is (?:measured|expressed|specified) in|uses) (\p{L}+)\.?/#)
        guard let assignment, let declaration, assignment.1 == declaration.1,
            !units(in: String(declaration.2)).isEmpty
        else { return false }
        // An explanation can also repeat the original number without the unit.
        let combined = quantities("\(assignment.2) \(declaration.2)")
        return quantities(claim).subtracting(quantities(value)) == combined
    }

    /// Reject ungrounded precision, without guessing a conversion or turning
    /// an unsupported assertion into a new synthetic question.
    static func supportsQuantities(in claim: String, excerpts: [String]) -> Bool {
        guard claim.contains(where: \.isNumber) else { return true }
        guard quantity != nil else { return false }
        let required = quantities(claim)
        return required.isSubset(of: Set(excerpts.flatMap(quantities)))
    }
}
