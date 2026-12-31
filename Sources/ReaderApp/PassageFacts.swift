import Foundation
import NaturalLanguage

/// Literal anchors for local discovery. Equal values are clues, not evidence
/// that two documents use the same setting, environment or policy.
struct PassageFacts: Sendable {
    private static let durationUnit =
        #"(?:ns|[µμu]s|ms|s|h|(?i:sec(?:ond)?s?|milliseconds?|mins?|minutes?|hours?|days?|Sekunden?|Minuten?|secondes?|segundos?|secondi))"#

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
        let inline = #"`([\p{L}_][\p{L}\p{M}\p{N}_.:/-]{2,}+)`"#
        let identifiers = [
            #"[A-Za-z][A-Za-z0-9]*+(?:_[A-Za-z0-9]++)++"#,  // CONFIG_KEY
            #"[A-Z]{2,}+-[0-9]++"#,  // ADR-002
            #"[A-Z][A-Za-z0-9]*+(?:-[A-Z][A-Za-z0-9]*+)++"#,  // X-Request-ID
            #"[a-z]{2}-[a-z]{3,12}(?:-[0-9]{1,2})?"#,  // eu-west
        ].joined(separator: "|")
        let name = #"\b(?<!-)(?:\#(identifiers))\b(?!-)"#
        let time = #"\b(?<!:)(?:[01]?\d|2[0-3]):[0-5]\d(?::[0-5]\d)?(?:\h?(?:UTC|GMT|Z))?(?![\dA-Za-z]|:\d)"#
        let number = #"(?=[\d+−-])(?<![\dA-Za-z_.+−-])[-+−]?\d++(?:[.,]\d++)?\h*+"#
        let measure = number + #"(?:[%％٪]|毫秒|秒|分間|分钟|\#(durationUnit)(?![\p{L}\p{N}_]))"#
        return try? NSRegularExpression(pattern: [inline, name, time, measure].joined(separator: "|"))
    }()

    static func extract(_ text: String) -> [String] {
        // Most prose has no candidate. Avoid invoking ICU on those lines.
        guard let anchors,
            text.unicodeScalars.contains(where: {
                $0 == "-" || $0 == "_" || $0 == "`" || $0.properties.numericType == .decimal
            })
        else { return [] }
        let source = text as NSString
        let span = NSRange(location: 0, length: source.length)
        var seen = Set<String>()
        var facts = [String]()
        anchors.enumerateMatches(in: text, options: .withTransparentBounds, range: span) { match, _, stop in
            if Task.isCancelled {
                stop.pointee = true
                return
            }
            guard let match else { return }
            let inline = match.range(at: 1)
            let range = inline.location == NSNotFound ? match.range : inline
            let fact = source.substring(with: range)
            if seen.insert(fact).inserted { facts.append(fact) }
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

    // A hyphen can link a number to a spelled-out duration in an
    // adjective. Keep it out of the unit and never treat it as a minus
    // sign, a range, or a separator before a single-letter code.
    private static let durationJoin = #"(?:(?<=\d)[‐‑-](?=(?i:days?|\#(translatedPattern))(?![\p{L}_])))?"#

    // Match value and unit together. A nearby duration, currency or time
    // zone does not establish a unit for every other number on the line.
    static let quantity = try? NSRegularExpression(
        pattern:
            #"(?:([\p{Sc}])\h{0,3})?(\d{4}-\d{2}-\d{2}(?!\d)|[+−-]?\d+(?:[.,:٫]\d+)*)(?:\h{0,3}(?:([%％٪]|(?i:percent|per cent|prozent|pour cent|por ciento|per cento)\b)|\#(durationJoin)(毫秒|秒|分間|分钟|時間|小时|天|(?:\#(durationUnit)|(?i:\#(translatedPattern)))(?![\p{L}_]))|([\p{Sc}]|(?:[KMGT]i?[Bb]|k[Bb]|[pnumµμkMGT]?(?:Wh|W|Hz|V|A|Pa|J|Ω|S|H)|[kmµ]?g|[kcmµ]?m|[mµ]?L|°[CF]|UTC|GMT|Z|EUR|GBP|USD)\b)))?"#
    )

    // The second group holds the value. The other captures cover prefix
    // currency symbols, percentages, durations and suffix units.
    private static func unitRange(in token: NSTextCheckingResult) -> NSRange? {
        for index in [1, 3, 4, 5] where token.range(at: index).location != NSNotFound {
            return token.range(at: index)
        }
        return nil
    }

    // Compare measurements only for a subject independently corroborated
    // by the question. A shared unit alone never admits a new source.
    static func measurementLabels(_ body: String) -> Set<String> {
        guard let regex = quantity, body.contains(where: \.isNumber) else { return [] }
        let text = body as NSString
        return Set(
            regex.matches(in: body, range: NSRange(0..<text.length)).compactMap { match in
                unitRange(in: match).map { text.substring(with: $0) }
            })
    }

    static let durationSeconds: [String: Decimal] = [
        UnitDuration.nanoseconds.symbol: 0.000000001,
        UnitDuration.microseconds.symbol: 0.000001,
        UnitDuration.milliseconds.symbol: 0.001,
        UnitDuration.seconds.symbol: 1, UnitDuration.minutes.symbol: 60, UnitDuration.hours.symbol: 3600,
        "d": 86400,
    ]

    /// A strict boundary excludes the stated value. Keep the comparison
    /// phrase attached to its number, including when preparing a choice.
    /// The alternatives group equivalent upper and lower bounds.
    static let comparison = try? NSRegularExpression(
        pattern: #"(?i)(?:(>=|≥|(?<![\p{L}_])(?:at least|mindestens|au moins|al menos|almeno))"#
            + #"|(>|(?<![\p{L}_])(?:above|more than|greater than|über|mehr als|plus de|más de|oltre))"#
            + #"|(<=|≤|(?<![\p{L}_])(?:at most|höchstens|au plus|como máximo|al massimo))"#
            + #"|(<|(?<![\p{L}_])(?:below|less than|under|unter|weniger als|moins de|menos de|meno di)))\h*$"#
    )

    static func durationSymbol(_ duration: String) -> String? {
        if duration == "天" { return "d" }
        if duration == "時間" || duration == "小时" { return UnitDuration.hours.symbol }
        return translatedUnits[duration.lowercased()] ?? units(in: "1 " + duration).first?.symbol
    }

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

    private static func measurementText(_ text: String) -> String {
        let plain = text.replacingOccurrences(of: #"[\x60*_]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\b(\d{1,2})\h?h\h?(\d{2})\b"#, with: "$1:$2", options: .regularExpression)
        let normalized = normalizeClocks(plain)
        // 分 alone can also mean a score, money or part of a fraction.
        // Expand it only in temporal constructions, after parsing clocks.
        guard normalized.contains("分") else { return normalized }
        return normalized.replacing(
            #/(?:最長|最短|(?:^|[^\d])時間(?:は|：|:)?)\h*\d+分(?=です|まで|以内|[。 、]|$)|\d+分(?=おき|ごと|経過)/#
        ) { String($0.0) + "間" }
    }

    /// A model can ask for a missing unit even when the quoted value carries
    /// one. Only veto that question if every occurrence of the specified
    /// number has a recognized unit. Another value's unit is never sufficient.
    static func hasExplicitUnit(for number: String, in excerpt: String, source: String? = nil) -> Bool {
        guard !number.isEmpty, !excerpt.isEmpty, let quantity else { return false }
        let target = measurementText(number).trimmingCharacters(in: .whitespacesAndNewlines) as NSString
        let span = NSRange(0..<target.length)
        guard let match = quantity.firstMatch(in: target as String, range: span), match.range == span
        else { return false }
        let value = target.substring(with: match.range(at: 2))
        func occurrences(in line: String) -> [NSTextCheckingResult] {
            let text = measurementText(line) as NSString
            return quantity.matches(in: text as String, range: NSRange(0..<text.length)).filter {
                text.substring(with: $0.range(at: 2)) == value
            }
        }
        let quoted = occurrences(in: excerpt)
        guard !quoted.isEmpty else { return false }
        // A verbatim excerpt can stop immediately before a unit or omit a
        // leading currency sign. Check complete matching lines only, and never
        // use an unrelated line to resolve an ambiguous occurrence.
        guard let source else { return quoted.allSatisfy { unitRange(in: $0) != nil } }
        let text = source as NSString
        var offset = 0
        while offset < text.length {
            let match = text.range(of: excerpt, options: .literal, range: NSRange(offset..<text.length))
            guard match.location != NSNotFound else { break }
            let line = text.lineRange(for: match)
            let values = occurrences(in: text.substring(with: line))
            guard !values.isEmpty, values.allSatisfy({ unitRange(in: $0) != nil }) else { return false }
            offset = line.upperBound
        }
        return offset > 0
    }

    /// Keep a range as one piece of evidence. A set of independent numbers
    /// would also support reversed bounds or a range assembled across files.
    struct Amount {
        var number: String
        var unit: String

        init(_ match: NSTextCheckingResult, in text: NSString) {
            func capture(_ group: Int) -> String {
                let range = match.range(at: group)
                return range.location == NSNotFound ? "" : text.substring(with: range)
            }
            number = capture(2).map { character -> String in
                if let digit = character.wholeNumberValue { return String(digit) }
                return character == "−" ? "-" : String(character)
            }.joined()
            let prefix = capture(1)
            let duration = capture(4)
            if !capture(3).isEmpty {
                unit = "%"
            } else if !duration.isEmpty {
                unit = durationSymbol(duration) ?? duration
            } else {
                unit = capture(5)
            }
            // Keep ambiguous grouping intact. A decimal currency amount may
            // translate the decimal separator and move its currency symbol.
            let symbol = prefix.isEmpty ? unit : prefix
            if symbol.count == 1, symbol.unicodeScalars.first?.properties.generalCategory == .currencySymbol,
                prefix.isEmpty || unit.isEmpty
            {
                unit = symbol
                if number.wholeMatch(of: #/[+-]?[0-9]+[.,][0-9]{1,2}/#) != nil {
                    number = number.replacingOccurrences(of: ",", with: ".")
                }
            } else if !prefix.isEmpty {
                number = prefix + number
            }
        }

        var key: String { number + unit }

        func range(through end: Self) -> String {
            let startUnit = unit.isEmpty ? end.unit : unit
            let endUnit = end.unit.isEmpty ? unit : end.unit
            return number + startUnit + "…" + end.number + endUnit
        }
    }

    private static func quantities(_ text: String) -> Set<String> {
        let normalized = measurementText(text)
        let source = normalized as NSString
        let matches = quantity?.matches(in: normalized, range: NSRange(0..<source.length)) ?? []
        var keys = Set<String>()
        var index = 0
        while index < matches.count {
            let first = matches[index]
            let start = Amount(first, in: source)
            index += 1
            // Embedded numbers belong to identifiers (e.g. "set v2 to
            // 30 s"). Don't interpret that instruction as an interval.
            let offset = first.range.location
            let attached =
                offset > 0
                && source.substring(with: NSRange((offset - 1)..<offset))
                    .wholeMatch(of: #/[a-zA-Z_]/#) != nil
            if !attached, index < matches.count {
                let next = matches[index]
                let separator = source.substring(with: NSRange(first.range.upperBound..<next.range.location))
                // ICU consumes the hyphen of 10-20 as the second number's
                // sign. In -5--2 the separator and the negative sign are separate.
                let adjacentHyphen = separator.isEmpty && source.character(at: next.range.location) == 0x2D
                guard
                    adjacentHyphen
                        || separator.wholeMatch(of: #/\h*(?:[-‐‑‒–—…〜～]|(?i:to|bis|à|hasta|até|至|到))\h*/#) != nil
                else {
                    keys.insert(start.key)
                    continue
                }
                var end = Amount(next, in: source)
                if adjacentHyphen { end.number.removeFirst() }
                keys.insert(start.range(through: end))
                index += 1
            } else {
                keys.insert(start.key)
            }
        }
        return keys
    }

    /// Never let a bare count in another passage corroborate an adjective.
    static func durationQualifier(_ term: String) -> String? {
        let span = NSRange(term.startIndex..., in: term)
        guard let match = quantity?.firstMatch(in: term, range: span),
            match.range == span, match.range(at: 4).location != NSNotFound
        else { return nil }
        return quantities(term).first
    }

    static func matchesBareDuration(_ claim: String, value: String) -> Bool {
        let bare = quantities(value)
        guard bare.count == 1, let number = bare.first, let duration = units(in: claim).first,
            !number.isEmpty, number.allSatisfy({ $0.isNumber || ".,+-".contains($0) })
        else { return false }
        return quantities(claim) == [number + duration.symbol]
    }

    /// One assignment plus one explicit definition can support one measurement.
    /// Keep the original value available for a quoted or separately cited restatement.
    struct DefinedDuration {
        private let bare: String
        private let measured: String
        private let subject: Set<String>
        private let definition: String

        init?(value: String, definition: String) {
            // Match prose without folding case-sensitive parameter names. Require
            // complete assertions to avoid joining a negation or a qualified rule.
            guard
                let assignment = value.wholeMatch(
                    of:
                        #/(?i:set (?:the )?|setze (?:die |den |das )?)?([\p{L}_][\p{L}\p{M}_ ’'-]*?)(?: (?i:to|auf) |\h*[:：=]\h*)(\d+(?:[.,]\d+)?)[.。]?/#
                )
            else { return nil }

            let patterns: [Regex<(Substring, Substring, Substring)>] = [
                #/(?i:the )?([\p{L}_][\p{L}\p{M}_ ’'-]*?) (?i:is (?:measured|expressed|specified) in|uses) (\p{L}+)\.?/#,
                #/(?i:der |die |das )?([\p{L}_][\p{L}\p{M}_ ’'-]*?) (?i:wird|ist) in (\p{L}+) (?i:angegeben|gemessen|ausgedrückt)\.?/#,
                #/(?i:le |la |el |il |l['’])?([\p{L}_][\p{L}\p{M}_ ’'-]*?) (?i:se mesure en|est (?:mesuré|exprimé)e? en|se (?:mide|expresa) en|si misura in) (\p{L}+)\.?/#,
                #/([\p{L}_][\p{L}\p{M}_ -]*?)(?:の単位は|的单位是|的单位为)(\p{L}+?)(?:です)?。?/#,
            ]
            guard let declaration = patterns.lazy.compactMap({ definition.wholeMatch(of: $0) }).first,
                assignment.1 == declaration.1
            else { return nil }
            // Explicit declarations can name a canonical symbol like s or ms.
            // Do not turn bare pronouns or country codes like “us” into µs.
            let unit = String(declaration.2)
            guard
                !unit.allSatisfy(\.isASCII) || durationSymbol(unit) == unit
                    || translatedUnits[unit.lowercased()] != nil || !units(in: unit).isEmpty,
                let number = quantities(String(assignment.2)).first,
                let duration = durationQualifier("\(assignment.2) \(unit)")
            else { return nil }
            bare = number
            measured = duration
            subject = Set(assignment.1.lowercased().split { !$0.isLetter }.map(String.init))
            self.definition = definition
        }

        func supports(_ claim: String) -> Bool {
            let values = quantities(claim)
            guard values.contains(measured), values.isSubset(of: [bare, measured]) else { return false }

            // Quantity sets intentionally collapse repeats. For a joined value,
            // inspect each occurrence before allowing another assertion to reuse it.
            let text = measurementText(claim)
            let span = text.startIndex..<text.endIndex
            let mentions = quantity?.matches(in: text, range: NSRange(span, in: text)) ?? []
            let repeated = mentions.filter { $0.range(at: 4).location != NSNotFound }.count > 1

            // A translation need not literally name the original setting. Without
            // a common language never extend a join to another measurement.
            guard let language = NLLanguageRecognizer.dominantLanguage(for: definition),
                NLLanguageRecognizer.dominantLanguage(for: text) == language
            else { return !repeated }

            let tagger =
                NLTagger.availableTagSchemes(for: .word, language: language).contains(.lexicalClass)
                ? NLTagger(tagSchemes: [.lexicalClass]) : nil
            tagger?.string = text
            tagger?.setLanguage(language, range: span)
            var start = text.startIndex
            for mention in mentions {
                guard let range = Range(mention.range, in: text) else { return false }
                let clause = start..<range.lowerBound
                start = range.upperBound
                // A new clause cannot inherit the name attached to an earlier
                // quantity. Keep subjectless restatements such as “that is …”.
                var name = Set<String>()
                if let tagger {
                    // Preserve modifiers of the last noun. Two distinct settings
                    // may have the same head noun but different qualifiers.
                    var phrase = Set<String>()
                    tagger.enumerateTags(
                        in: clause, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace]
                    ) { tag, span in
                        if tag == .conjunction || tag == .sentenceTerminator {
                            name.removeAll()
                        }
                        if tag == .noun || tag == .adjective {
                            phrase.insert(text[span].lowercased())
                            if tag == .noun { name = phrase }
                        } else {
                            phrase.removeAll()
                        }
                        return true
                    }
                } else {
                    let words = text[clause].lowercased().split { !$0.isLetter }.map(String.init)
                    if let word = words.last(where: subject.contains) ?? words.last { name.insert(word) }
                }
                if !name.isEmpty {
                    guard name.isSubset(of: subject) else { return false }
                } else if repeated && mention.range(at: 4).location != NSNotFound {
                    return false
                }
            }
            return true
        }
    }

    static func supportsDefinedDuration(_ claim: String, value: String, definition: String) -> Bool {
        DefinedDuration(value: value, definition: definition)?.supports(claim) == true
    }

    /// Distinct quantities in separate passages need individual attribution.
    /// A shared number alone does not establish semantic agreement.
    static func competingValues(_ excerpts: [String]) -> [Set<String>] {
        let values = excerpts.map(quantities)
        let numeric = values.filter { !$0.isEmpty }
        guard let first = numeric.first, numeric.count > 1 else { return [] }
        let shared = numeric.dropFirst().reduce(first) { $0.intersection($1) }
        let differences = values.map { $0.subtracting(shared) }
        return differences.filter { !$0.isEmpty }.count > 1 ? differences : []
    }

    static func mentionsAny(_ values: Set<String>, in text: String) -> Bool {
        !values.isDisjoint(with: quantities(text))
    }

    /// Reject ungrounded precision, without guessing a conversion or turning
    /// an unsupported assertion into a new synthetic question.
    static func supportsQuantities(in claim: String, excerpts: [String]) -> Bool {
        guard claim.contains(where: \.isNumber) else { return true }
        guard quantity != nil else { return false }
        let required = quantities(claim)
        let available = Set(excerpts.flatMap(quantities))
        if required.isSubset(of: available) { return true }
        // A short Japanese reply can inherit the duration context from its
        // evidence. Never infer minutes from an unqualified source number.
        guard let answer = claim.wholeMatch(of: #/\s*(\d+)分(?:です)?[。.]?\s*/#) else { return false }
        let minutes = quantities("\(answer.1)分間")
        return !minutes.isEmpty && minutes.isSubset(of: available)
    }
}
