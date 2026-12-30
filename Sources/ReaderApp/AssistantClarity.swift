import Foundation
import ReaderRendering

/// Local checks use only the immutable snapshot supplied by the inspector.
/// Never follow document links or infer a unit from the size of a number.
enum AssistantClarity {
    enum Kind: String, Sendable {
        case unit, conflict, vague, prerequisite, step, timezone, threshold, outcome, rollback, definition
    }

    struct Issue: Sendable {
        let kind: Kind
        let message: String
        let explanation: String
        let question: String
        let evidence: [AssistantEvidence]
        let replacement: String?
    }

    struct Report: Sendable {
        let issues: [Issue]
        let partial: Bool
    }

    static func scan(_ source: String, project: AssistantProject? = nil) -> Report {
        review(source, project: project).report()
    }

    private static func review(_ source: String, project: AssistantProject?) -> Review {
        var review = Review()
        if let project {
            guard project.source.utf8.elementsEqual(source.utf8) else { return Review(partial: true) }
            for file in project.files {
                guard let span = Range(file.range, in: source) else { return Review(partial: true) }
                review.read(String(source[span]), base: file.range.location)
            }
        } else {
            review.read(source, base: 0)
        }
        review.compare()
        return review
    }

}

extension AssistantClarity {
    /// Compile the finite set of rules once. Rebuilding the expressions for each
    /// line makes opening a large checklist block the main thread.
    private struct Pattern {
        private let regex: NSRegularExpression?
        init(_ text: String) { regex = try? NSRegularExpression(pattern: text) }

        func matches(_ text: String) -> Bool {
            regex?.firstMatch(in: text, range: NSRange(0..<text.utf16.count)) != nil
        }

        func capture(_ text: String) -> (value: String, range: NSRange)? {
            guard let match = regex?.firstMatch(in: text, range: NSRange(0..<text.utf16.count)) else { return nil }
            return ((text as NSString).substring(with: match.range(at: 1)), match.range)
        }
    }

    private struct Passage {
        let text: String
        let start: Int

        func evidence(_ number: Int) -> AssistantEvidence {
            AssistantEvidence(
                number: number, quote: text, sourceRange: NSRange(location: start, length: text.utf16.count),
                markerRange: NSRange(location: NSNotFound, length: 0))
        }

        /// Preserve the original wording, punctuation and Unicode offsets for
        /// a sentence inside a longer paragraph. Never rewrite its neighbors.
        func sentences() -> [Passage] {
            guard text.contains(". ") || text.contains("! ") || text.contains("? ") else { return [self] }
            var parts: [Passage] = []
            text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { part, range, _, _ in
                guard let part else { return }
                let phrase = part.trimmingCharacters(in: .whitespaces)
                guard !phrase.isEmpty else { return }
                let leading = (part as NSString).range(of: phrase, options: .literal).location
                parts.append(Passage(text: phrase, start: start + NSRange(range, in: text).location + leading))
            }
            return parts.isEmpty ? [self] : parts
        }
    }

    /// Keep a separate key for each audience, environment and version. Avoid
    /// drawing conclusions from historical snapshots or illustrative examples.
    private struct Scope: Hashable {
        var environment = ""
        var version = ""
        var audience = ""
        var historical = false

        private static let environmentPattern = Pattern(
            #"\b(production|prod|staging|development|dev|sandbox|test environment|produktion|entwicklung)\b"#)
        private static let versionPattern = Pattern(#"\b(?:v|version|release)\h*:?\h*["']?(\d+(?:\.\d+)*)\b"#)
        private static let audiencePattern = Pattern(
            #"\b(admins?|administrators?|guests?|operators?|customers?|readers?|end users?|internal users?|external users?)\b"#
        )
        private static let historicalPattern = Pattern(
            #"\b(example|sample|historical|previous|previously|formerly|legacy|deprecated|obsolete|beispiel|früher|veraltet|vorher)\b|^(?:#+\h*)?(?:(?:version|revision|change)\h+)?history\b"#
        )
        mutating func update(_ text: String) {
            if let value = Self.environmentPattern.capture(text) {
                switch value.value {
                case "prod", "produktion": environment = "production"
                case "dev", "entwicklung": environment = "development"
                default: environment = String(value.value)
                }
            }
            if let value = Self.versionPattern.capture(text) {
                version = String(value.value)
            }
            if let value = Self.audiencePattern.capture(text) {
                audience = String(value.value)
            }
            if Self.historicalPattern.matches(text) {
                historical = true
            }
        }
    }

    /// Use the same environment and audience names in local analysis and
    /// folder repairs. A nested heading inherits its parent's restrictions.
    struct SectionScope: Equatable, Sendable {
        var values: [String: String]
        var historical = false

        func including(_ title: String) -> Self {
            let lower = title.lowercased()
            var section = Scope()
            section.update(lower)
            var result = self
            result.historical = historical || section.historical
            if !section.environment.isEmpty { result.values["sectionEnvironment"] = section.environment }
            if !section.audience.isEmpty { result.values["sectionAudience"] = section.audience }
            // Keep the entire numbered path. A numbered child can occur
            // under several different versions of the same instructions.
            if lower.contains(where: \.isNumber) {
                result.values["section"] = [values["section"], lower].compactMap { $0 }.joined(separator: "\n")
            }
            return result
        }
    }

    private struct Key: Hashable {
        let name: String
        let scope: Scope
    }

    private enum Unit: String {
        case milliseconds, seconds, minutes, hours

        init?(_ value: String) {
            switch value.lowercased() {
            case "ms", "msec", "millisecond", "milliseconds", "millisekunden", "millisekunde": self = .milliseconds
            case "s", "sec", "secs", "seconds", "second", "sekunden", "sekunde": self = .seconds
            case "min", "mins", "minute", "minutes", "minuten": self = .minutes
            case "h", "hours", "hour", "stunden", "stunde": self = .hours
            default: return nil
            }
        }

        var scale: Decimal {
            switch self {
            case .milliseconds: 1
            case .seconds: 1_000
            case .minutes: 60_000
            case .hours: 3_600_000
            }
        }

        func name(german: Bool, amount: Decimal) -> String {
            let plural =
                switch self {
                case .milliseconds: german ? "Millisekunden" : "milliseconds"
                case .seconds: german ? "Sekunden" : "seconds"
                case .minutes: german ? "Minuten" : "minutes"
                case .hours: german ? "Stunden" : "hours"
                }
            return amount == 1 ? String(plural.dropLast()) : plural
        }
    }

    private struct Value {
        let key: Key
        let passage: Passage
        let number: Decimal
        let unit: Unit?
        let duration: Bool
        let insert: Int?
        let german: Bool

        func replacement(using unit: Unit) -> String? {
            guard let insert else { return nil }
            return (passage.text as NSString).replacingCharacters(
                in: NSRange(location: insert, length: 0), with: " " + unit.name(german: german, amount: number))
        }
    }

    private struct Candidate {
        let kind: Kind
        let label: String
        let passages: [Passage]
        let replacement: String?
    }

    private struct Review {
        var partial = false
        var candidates: [Candidate] = []
        var definitions: [Key: [Unit: Passage]] = [:]
        var proseDeclarations = Set<Int>()
        var values: [Value] = []
        // A long configuration line can participate in many comparisons.
        // Intern it once so grouping neither copies nor hashes it for each value.
        private struct Identity: Hashable {
            let code: String
            let passage: Int
            let support: Int?
        }

        private var seen = Set<Identity>()
        private var idsByText = [String: Int]()
        private var idsByRange = [NSRange: Int]()

        init(partial: Bool = false) { self.partial = partial }

        private mutating func id(for passage: Passage) -> Int {
            let range = NSRange(location: passage.start, length: passage.text.utf16.count)
            if let id = idsByRange[range] { return id }
            let id = idsByText[passage.text] ?? idsByText.count
            idsByText[passage.text] = id
            idsByRange[range] = id
            return id
        }

        mutating func add(
            _ kind: Kind, _ phrase: Passage, support: Passage? = nil, label: String? = nil,
            replacement: String? = nil
        ) {
            let code = label ?? kind.rawValue
            let identity = Identity(code: code, passage: id(for: phrase), support: support.map { id(for: $0) })
            guard seen.insert(identity).inserted else { return }
            candidates.append(
                Candidate(
                    kind: kind, label: code, passages: [phrase] + [support].compactMap { $0 },
                    replacement: replacement))
        }

        func report() -> Report {
            var next = 1
            let sorted = candidates.sorted { lhs, rhs in
                func rank(_ item: Candidate) -> Int {
                    if item.replacement != nil { return 4 }
                    switch item.kind {
                    case .conflict: return 0
                    case .unit, .rollback, .prerequisite, .step: return 1
                    case .timezone, .threshold, .definition: return 2
                    default: return 3
                    }
                }
                return (rank(lhs), lhs.passages[0].start) < (rank(rhs), rhs.passages[0].start)
            }
            let issues = sorted.map { item in
                func copy(_ field: String) -> String { localized(item.label + "." + field, table: "AssistantClarity") }
                let refs = item.passages.map { passage in
                    defer { next += 1 }
                    return passage.evidence(next)
                }
                return Issue(
                    kind: item.kind, message: copy("title"), explanation: copy("detail"),
                    question: copy("question"), evidence: refs, replacement: item.replacement)
            }
            return Report(issues: issues, partial: partial)
        }

        private static let hint = Pattern(
            #"\d|timeout|time-out|delay|deadline|interval|ttl|wartezeit|unit|prerequisite|requirement|voraussetzung|required|necessary|needed|appropriate|soon|falls nötig|bei bedarf|gegebenenfalls|roll back|rollback|route traffic back|zurückrollen|verify|check|validate|prüfe|default|minimum|maximum|range|threshold|error handling|standardwert|grenzwert"#
        )

        mutating func read(_ source: String, base: Int) {
            let text = source as NSString
            var headings: [Int: Scope] = [0: Scope()]
            var step: (Int, Passage)?
            var table: [String] = []
            var fence: String?
            var metadata = false
            var schemaKey: String?
            var schemaIndent = 0
            var inComment = false
            var cursor = 0
            while cursor < text.length {
                guard !Task.isCancelled else {
                    partial = true
                    break
                }
                var end = 0
                var stop = 0
                text.getLineStart(nil, end: &end, contentsEnd: &stop, for: NSRange(location: cursor, length: 0))
                defer { cursor = end }
                let raw = text.substring(with: NSRange(cursor..<stop))
                let line = raw.trimmingCharacters(
                    in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{feff}")))
                if line.isEmpty {
                    table = []
                    step = nil
                    continue
                }
                let passage = Passage(
                    text: line, start: base + cursor + (raw as NSString).range(of: line, options: .literal).location)
                let lower = line.lowercased()
                if cursor == 0, line == "---" {
                    metadata = true
                    continue
                }
                if metadata {
                    if line == "---" || line == "..." { metadata = false }
                    if lower.hasPrefix("version:") || lower.hasPrefix("release:") || lower.hasPrefix("environment:")
                        || lower.hasPrefix("audience:")
                    {
                        headings[0]?.update(lower)
                    }
                    continue
                }
                if inComment || line.contains("<!--") {
                    inComment = !line.contains("-->")
                    continue
                }
                if let delimiter = fence {
                    if line.hasPrefix(delimiter), line.allSatisfy({ $0 == delimiter.first }) {
                        fence = nil
                        schemaKey = nil
                        continue
                    }
                    if line.hasPrefix("#") || line.hasPrefix("//") || line.hasPrefix("%%") { continue }
                    if passage.start - base - cursor <= schemaIndent { schemaKey = nil }
                } else if line.hasPrefix("```") || line.hasPrefix("~~~") {
                    fence = String(line.prefix { $0 == line.first })
                    step = nil
                    continue
                } else if line.hasPrefix("#") {
                    let level = line.prefix { $0 == "#" }.count
                    headings = headings.filter { $0.key < level }
                    var heading = headings[headings.keys.max() ?? 0] ?? Scope()
                    heading.update(lower)
                    headings[level] = heading
                    step = nil
                    table = []
                    continue
                }
                guard line.hasPrefix("|") || Self.hint.matches(lower) else {
                    step = nil
                    table = []
                    continue
                }
                var scope = headings[headings.keys.max() ?? 0] ?? Scope()
                scope.update(lower)
                if scope.historical { continue }
                if fence == nil && line.hasPrefix("|") {
                    let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                    if table.isEmpty {
                        table = cells
                    } else if !line.hasPrefix("|-") && !line.hasPrefix("| :") {
                        readTable(table, cells: cells, passage: passage, scope: scope)
                    }
                    continue
                }
                table = []
                if fence == nil {
                    checkInstructions(passage, lower: lower, step: &step)
                }
                if let key = schemaKey, let unit = schemaUnit(line) {
                    definitions[Key(name: key, scope: scope), default: [:]][unit] = passage
                    schemaKey = nil
                }
                guard
                    lower.contains("timeout") || lower.contains("time-out")
                        || lower.contains("delay") || lower.contains("interval") || lower.contains("ttl")
                        || lower.contains("deadline") || lower.contains("port") || lower.contains("retries")
                        || lower.contains("attempts") || lower.contains("wartezeit")
                else { continue }
                if fence != nil {
                    let previous = schemaKey
                    readSetting(passage, scope: scope, code: true, schemaKey: &schemaKey)
                    if schemaKey != previous { schemaIndent = passage.start - base - cursor }
                } else {
                    for part in passage.sentences() {
                        var sentenceScope = headings[headings.keys.max() ?? 0] ?? Scope()
                        sentenceScope.update(part.text.lowercased())
                        if !sentenceScope.historical {
                            readSetting(part, scope: sentenceScope, code: false, schemaKey: &schemaKey)
                        }
                    }
                }
            }
        }

        // CommonMark ordered list markers have one through nine digits.
        private static let stepPattern = Pattern(#"^([0-9]{1,9})[.)]\h+"#)
        private static let prerequisite = Pattern(
            #"\b(?:prerequisites?|requirements?|voraussetzungen?)\h*:\h*(?:tbd|todo|…|\?+|offen|$)"#)
        private static let vague = Pattern(
            #"\b(?:if necessary|as needed|if appropriate|when required|soon|later if needed|falls nötig|bei bedarf|gegebenenfalls)\b"#
        )
        private static let clock = Pattern(#"\b(?:at|by|um|bis)\h+\d{1,2}:\d{2}\b"#)
        private static let timeZone = Pattern(
            #"\b(?:utc|gmt|cet|cest|est|edt|pst|pdt|cst|cdt|mst|mdt|mez|mesz|local time|ortszeit|[a-z]+\/[a-z_]+)\b|[+−-]\d\d:?\d\d\b"#
        )
        private static let rollback = Pattern(#"\b(?:roll back|rollback|route traffic back|zurückrollen)\b"#)
        // A linked procedure is a reference. A condition on that reference
        // does not establish a second, incomplete rollback instruction.
        private static let procedureLink = Pattern(
            #"\[(?:rollback|roll back) (?:procedure|runbook|guide)\]\([^)]+\)"#)
        private static let condition = Pattern(#"\b(?:if|when|falls|wenn)\b"#)
        private static let trigger = Pattern(#"\d|fails?|failure|unavailable|ausfall"#)
        private static let period = Pattern(
            #"\b(?:seconds?|minutes?|hours?|buckets?|minuten?|sekunden?)\b|\d\h*(?:s|min|h)\b"#)
        private static let outcome = Pattern(
            #"^(?:\d+[.)]\h+)?(?:verify|check|validate|prüfe) (?:the |die |den |das )?(?:deployment|result|output|installation|bereitstellung|ergebnis)[.!]?$"#
        )
        private static let placeholder = Pattern(
            #"\b(?:default|minimum|maximum|range|threshold|error handling|rollback plan|standardwert|grenzwert)\h*:\h*(?:tbd|todo|…|\?+|offen|$)"#
        )
        mutating func checkInstructions(_ passage: Passage, lower: String, step: inout (Int, Passage)?) {
            if let number = Self.stepPattern.capture(lower).flatMap({ Int($0.value) }) {
                if let (prior, previous) = step, number > prior + 1 {
                    add(.step, passage, support: previous)
                }
                step = (number, passage)
            } else {
                step = nil
            }
            if Self.prerequisite.matches(lower)
                || lower.contains("install the required tools")
            {
                add(.prerequisite, passage)
            }
            if Self.vague.matches(lower) {
                add(.vague, passage)
            }
            if Self.clock.matches(lower)
                && !Self.timeZone.matches(lower)
            {
                add(.timezone, passage)
            }
            if Self.rollback.matches(lower)
                && Self.condition.matches(lower) && !Self.procedureLink.matches(lower)
            {
                if !Self.trigger.matches(lower) {
                    add(.rollback, passage)
                } else if lower.contains("%")
                    && !Self.period.matches(lower)
                {
                    add(.threshold, passage)
                }
            }
            if Self.outcome.matches(lower) {
                add(.outcome, passage)
            }
            if Self.placeholder.matches(lower) {
                add(.definition, passage)
            }
        }

        // Match a named parameter, never an arbitrary number elsewhere on the line.
        private static let parameter = try? NSRegularExpression(
            pattern:
                #"(?i)(?<![\w-])((?:[\p{L}][\w-]*?(?:time-?out|delay|deadline|interval|ttl|attempts|retries|_port)|(?:(?!(?:the|a|an|in|to|is|set|configure|of|for|das|der|die|den|mit|auf|production|staging)\b)[\p{L}][\w-]*\h+)?(?:time-?out|delay|deadline|interval|ttl|wartezeit|retries|port))(?:[_-]?(?:ms|seconds|milliseconds|minutes|sec|s))?)\b"#
        )
        private static let assignment = try? NSRegularExpression(
            pattern:
                #"(?i)^\h*(?:is\h+set\h+to|defaults?\h+to|set\h+to|[:=]|to|is|of|auf|beträgt|ist)\h*([0-9]++(?:[.,][0-9]++)?)(?:\h*([a-z]+))?"#
        )

        private static let schema = Pattern(#"(?i)\bunits?["']?\h*[:=]\h*["']?([a-z]+)"#)
        private static let suffix = Pattern(#"(?i)[_-](ms|seconds|milliseconds|minutes|sec|s)$"#)
        private static let camel = Pattern(#"(Ms|Seconds|Milliseconds|Minutes)$"#)
        private static let measure = Pattern(#"(?i)^\h*(?:\(|\[)([a-z]+)\h*[\])]"#)
        private static let declared = Pattern(
            #"(?i)^\h*(?:(?:is\h+)?(?:(?:measured|expressed|specified)\h+)?in|uses?|ist\h+in)\h+([a-z]+)\b"#)
        private static let duration = Pattern(#"(?:timeout|delay|deadline|interval|ttl|wartezeit)$"#)
        private static let thousands = Pattern(#"^\d{1,3},\d{3}$"#)
        private static let instruction = Pattern(#"\b(?:set|configure|use|setze|stellen sie|lege)\b"#)
        private static let german = Pattern(#"\b(?:setze|stellen sie|lege)\b"#)
        private static let sentenceEnd = Pattern(#"^\h*[.!]?\h*$"#)

        private func schemaUnit(_ line: String) -> Unit? {
            Self.schema.capture(line).flatMap { Unit($0.value) }
        }

        private static func significand(_ digits: String) -> String {
            digits.filter(\.isNumber).trimmingCharacters(in: CharacterSet(charactersIn: "0"))
        }

        private func canonical(_ key: String) -> String {
            key.lowercased().filter { $0.isLetter || $0.isNumber }
        }

        mutating func readTable(_ headers: [String], cells: [String], passage: Passage, scope: Scope) {
            guard headers.count == cells.count, cells.count > 1 else { return }
            let unit = cells.compactMap { Unit($0) }.first
            for index in cells.indices {
                guard cells[index].first?.isNumber == true else { continue }
                var header = headers[index]
                if header.lowercased().hasPrefix("value") || header.lowercased().hasPrefix("wert") {
                    header = cells[0] + " " + String(header.drop(while: { $0.isLetter }))
                }
                var schema: String?
                readSetting(
                    passage, scope: scope, code: true, schemaKey: &schema,
                    synthetic: header + " = " + cells[index] + (unit.map { " " + $0.rawValue } ?? ""))
            }
        }

        mutating func readSetting(
            _ passage: Passage, scope: Scope, code: Bool, schemaKey: inout String?,
            synthetic: String? = nil
        ) {
            guard let parameter = Self.parameter, let assignment = Self.assignment else { return }
            let original = synthetic ?? passage.text
            // Mask Markdown delimiters without moving any UTF-16 offsets.
            let masked = original.replacingOccurrences(of: #"[`*"']"#, with: " ", options: .regularExpression)
            let text = masked as NSString
            let matches = parameter.matches(in: masked, range: NSRange(0..<text.length))
            for (index, match) in matches.enumerated() {
                guard !Task.isCancelled else {
                    partial = true
                    return
                }
                var rawKey = text.substring(with: match.range)
                var unit: Unit?
                if let suffix = Self.suffix.capture(rawKey) ?? Self.camel.capture(rawKey) {
                    unit = Unit(suffix.value)
                    rawKey = (rawKey as NSString).substring(to: suffix.range.location)
                }
                let key = Key(name: canonical(rawKey), scope: scope)
                let time = Self.duration.matches(key.name)
                // Read disjoint fields. A schema unit on a later setting must
                // never qualify an earlier one, even on a single JSON line.
                let end = index + 1 < matches.count ? matches[index + 1].range.location : text.length
                var rest = text.substring(with: NSRange(match.range.upperBound..<end))
                if let defined = Self.measure.capture(rest), let declared = Unit(defined.value) {
                    unit = declared
                    rest = (rest as NSString).substring(from: defined.range.upperBound)
                } else if let defined = Self.declared.capture(rest), let declared = Unit(defined.value) {
                    if !code { proseDeclarations.insert(passage.start) }
                    definitions[key, default: [:]][declared] = passage
                    continue
                }
                if let declared = schemaUnit(rest) {
                    definitions[key, default: [:]][declared] = passage
                    continue
                }
                if code, rest.trimmingCharacters(in: .whitespaces) == ":" {
                    schemaKey = key.name
                    continue
                }
                let tail = rest as NSString
                guard let entry = assignment.firstMatch(in: rest, range: NSRange(0..<tail.length)) else {
                    if let unit { definitions[key, default: [:]][unit] = passage }
                    continue
                }
                let literal = tail.substring(with: entry.range(at: 1))
                let digits =
                    Self.thousands.matches(literal)
                    ? literal.replacing(",", with: "")
                    : literal.replacing(",", with: ".")
                // Decimal can silently round a long literal. Verify its
                // significant digits before comparing values or proposing an edit.
                guard let amount = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")),
                    !amount.isNaN, Self.significand(digits) == Self.significand(amount.description)
                else { continue }
                if entry.range(at: 2).location != NSNotFound,
                    let explicit = Unit(tail.substring(with: entry.range(at: 2)))
                {
                    unit = explicit
                }
                let offset = end - tail.length + entry.range(at: 1).upperBound
                let before = !code && matches.count == 1 ? text.substring(to: match.range.location).lowercased() : ""
                let imperative = Self.instruction.matches(before)
                let german = Self.german.matches(before)
                let insert =
                    !code && imperative && matches.count == 1 && unit == nil
                        && Self.sentenceEnd.matches(text.substring(from: offset)) ? offset : nil
                values.append(
                    Value(
                        key: key, passage: passage, number: amount, unit: unit, duration: time,
                        insert: insert, german: german))
            }
        }

        mutating func compare() {
            guard !partial else { return }
            var first: [Key: Value] = [:]
            var conflicting = Set<Key>()
            for value in values {
                guard !Task.isCancelled else {
                    partial = true
                    return
                }
                let key = value.key
                guard let prior = first[key] else {
                    first[key] = value
                    continue
                }
                let declared = definitions[key]?.count == 1 ? definitions[key]?.keys.first : nil
                let left = prior.unit ?? declared
                let right = value.unit ?? declared
                guard (left == nil) == (right == nil),
                    prior.number * (left?.scale ?? 1) != value.number * (right?.scale ?? 1)
                else { continue }
                add(.conflict, value.passage, support: prior.passage)
                conflicting.insert(key)
            }
            for value in values where value.duration && value.unit == nil && !conflicting.contains(value.key) {
                let rules = definitions[value.key] ?? [:]
                if rules.count == 1, let (unit, support) = rules.first {
                    guard let change = value.replacement(using: unit) else { continue }
                    add(
                        .unit, value.passage, support: support, label: "established",
                        replacement: partial ? nil : change)
                } else if rules.count > 1 {
                    let references = rules.values.sorted { $0.start < $1.start }
                    add(.conflict, references[0], support: references[1])
                } else {
                    add(.unit, value.passage, label: value.key.name.hasSuffix("timeout") ? "unit" : "duration")
                }
            }
        }
    }
}

extension AssistantClarity {
    /// Parse each admitted file at most once per scan. Use the same keys,
    /// sentence offsets and unit conversions as the in-document checks.
    struct Durations {
        private let page: PassageLibrary.Page
        private let text: NSString
        private let review: Review

        init(_ page: PassageLibrary.Page) {
            self.page = page
            let source = String(decoding: page.bytes, as: UTF8.self)
            text = source as NSString
            var check = Review()
            check.read(source, base: 0)
            review = check
        }

        private static let imperative = Pattern(
            #"(?i)\b(?:set|configure|use|setze|stellen sie|lege)\h+(?:the |die |den |das )?[\w-]+(?:\h+[\w-]+)?\h+(?:to|auf|=)\h+\d"#
        )
        private static let declaration = Pattern(
            #"(?i)^(?:the |die |der |das )?[\w-]+(?:\h+[\w-]+)?\h+(?:(?:is )?(?:(?:measured|expressed|specified) )?in|uses?|ist in)\h+[\p{L}]+(?: angegeben)?\.?$"#
        )

        static func mayContainInstruction(_ source: String) -> Bool { imperative.matches(source) }

        var needsUnit: Bool {
            guard !review.partial, review.values.contains(where: { $0.duration && $0.insert != nil }) else {
                return false
            }
            // Saving a mixed-ending file would change lines outside this proposal.
            if page.bytes.contains(13) {
                let endings = Set((text as String).filter { $0.isNewline })
                if endings.count > 1 { return false }
            }
            return true
        }

        private func excerpt(_ passage: Passage) -> RelatedPassage? {
            let span = NSRange(location: passage.start, length: passage.text.utf16.count)
            guard text.uniqueRange(of: passage.text) == span,
                let line = page.lines.first(where: { NSIntersectionRange($0.range, span) == span }),
                !line.text.hasPrefix("    "), !line.text.hasPrefix("\t")
            else { return nil }
            return RelatedPassage(
                url: page.url, bytes: page.bytes, range: span, quote: passage.text,
                heading: page.heading(at: span.location), metadata: page.metadata, reason: .linked,
                score: 0, sourceLine: line.number)
        }

        private func instructions() -> [(Value, RelatedPassage)] {
            review.values.compactMap { value in
                guard !Task.isCancelled, value.duration, value.insert != nil, review.definitions[value.key] == nil,
                    value.passage.text.range(
                        of: #"(?i)^(?:set|configure|use|setze|stellen sie|lege)\b"#, options: .regularExpression)
                        != nil,
                    Self.imperative.matches(value.passage.text),
                    let source = excerpt(value.passage)
                else { return nil }
                return (value, source)
            }
        }

        /// A question is appropriate when no definition was found. If there
        /// is a definition we cannot verify, do not claim the unit is absent.
        func unqualified(in linked: [Self]) -> [RelatedPassage] {
            guard !review.partial, linked.allSatisfy({ !$0.review.partial }) else { return [] }
            let defined = Set(linked.flatMap { $0.review.definitions.keys })
            return instructions().compactMap { value, source in
                guard !defined.contains(value.key) else { return nil }
                return source
            }
        }

        func fixes(using linked: [Self]) -> [KnowledgeFix] {
            guard !review.partial, linked.allSatisfy({ !$0.review.partial }) else { return [] }
            // Index once per connected group. Checking every definition and
            // every saved value for each instruction scales quadratically.
            var references = [Key: [Int]]()
            for (index, file) in linked.enumerated() {
                for key in file.review.definitions.keys { references[key, default: []].append(index) }
            }
            var amounts = [Key: Set<Decimal>]()
            for file in [self] + linked {
                for other in file.review.values {
                    guard !Task.isCancelled else { return [] }
                    guard let matches = references[other.key], matches.count == 1,
                        let rules = linked[matches[0]].review.definitions[other.key], rules.count == 1,
                        let unit = rules.keys.first
                    else { continue }
                    amounts[other.key, default: []].insert(other.number * (other.unit ?? unit).scale)
                }
            }
            return instructions().compactMap { value, source in
                guard let matches = references[value.key], matches.count == 1, amounts[value.key]?.count == 1 else {
                    return nil
                }
                let reference = linked[matches[0]]
                guard [nil, "approved", "accepted", "active", "current"].contains(reference.page.status),
                    let rules = reference.review.definitions[value.key], rules.count == 1,
                    let (unit, definition) = rules.first, reference.review.proseDeclarations.contains(definition.start),
                    Self.declaration.matches(definition.text),
                    let evidence = reference.excerpt(definition), let replacement = value.replacement(using: unit)
                else { return nil }
                return KnowledgeFix(source: source, evidence: evidence, replacement: replacement)
            }
        }
    }
}
