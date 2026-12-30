import Foundation

/// Local clues for a side-by-side check. A difference is never proof of a conflict
/// and never enough to pick an authoritative instruction or write a correction.
struct KnowledgeRule {
    /// Unrecognized headings can still identify different products or policies.
    /// Keep a possible match visible, but do not call it a conflict or copy a
    /// value across two different named subjects, even via an untitled page.
    static func compatibleHeadings(_ passages: [RelatedPassage]) -> Bool {
        let subjects = passages.compactMap { $0.heading?.lowercased() }
        return Set(subjects).count <= 1
    }

    /// Only an explicit placeholder or an explicitly required field is a gap.
    /// Blank optional cells, everyday prose, quoted code and ordinary labels
    /// introducing a list are insufficient evidence.
    static func hasMissingValue(_ text: String, header: String?) -> Bool {
        !missingFields(text, header: header).isEmpty
    }

    struct MissingField: Sendable {
        let label: String
        let range: NSRange
    }

    /// Report and answer the same exact token. Keep punctuation, Markdown
    /// emphasis and the whitespace of a table cell outside the edit.
    static func missingFields(_ text: String, header: String?) -> [MissingField] {
        func required(_ label: String) -> Bool {
            let markers: Set<String> = [
                "required", "mandatory", "erforderlich", "pflichtfeld", "obligatoire", "obligatorio", "obligatoria",
                "obbligatorio", "obbligatoria", "υποχρεωτικό", "必須", "必填", "مطلوب",
            ]
            return label.lowercased().matches(of: #/[\[(]([^\])]+)[\])]/#).contains {
                markers.contains($0.1.trimmingCharacters(in: .whitespaces))
            }
        }
        func field(_ value: Substring, label: String) -> MissingField? {
            let name = label.trimmingCharacters(in: .whitespaces)
            let token = value.trimmingCharacters(in: CharacterSet(charactersIn: " \t*[]()_."))
            if ["TBD", "TODO", "TBA", "FIXME", "???"].contains(token),
                let range = value.range(of: token, options: .literal)
            {
                return MissingField(label: name, range: NSRange(range, in: text))
            }
            guard value.allSatisfy(\.isWhitespace), required(name) else { return nil }
            return MissingField(label: name, range: NSRange(value.endIndex..<value.endIndex, in: text))
        }
        if let header {
            guard !header.contains("\\|"), !text.contains("\\|") else { return [] }
            let labels = header.split(separator: "|", omittingEmptySubsequences: false)
            let cells = text.split(separator: "|", omittingEmptySubsequences: false)
            guard cells.count == labels.count else { return [] }
            return zip(labels, cells).compactMap { field($1, label: String($0)) }
        }
        guard let divider = text.lastIndex(where: { ":：=".contains($0) }) else {
            return [field(text[...], label: "")].compactMap { $0 }
        }
        return [field(text[text.index(after: divider)...], label: String(text[..<divider]))].compactMap { $0 }
    }

    private struct Amount {
        let label: String
        let value: String
        let dimension: String
        let column: String?
        let range: NSRange
        let boundary: Int?

        /// A strict boundary excludes the stated value. Keep the comparison
        /// phrase attached to its number, including when preparing a choice.
        /// The alternatives group equivalent upper and lower bounds.
        private static let comparison = try? NSRegularExpression(
            pattern: #"(?i)(?:(>=|≥|(?<![\p{L}_])(?:at least|mindestens|au moins|al menos|almeno))"#
                + #"|(>|(?<![\p{L}_])(?:above|more than|greater than|über|mehr als|plus de|más de|oltre))"#
                + #"|(<=|≤|(?<![\p{L}_])(?:at most|höchstens|au plus|como máximo|al massimo))"#
                + #"|(<|(?<![\p{L}_])(?:below|less than|under|unter|weniger als|moins de|menos de|meno di)))\h*$"#
        )

        func agrees(with other: Self) -> Bool {
            boundary == other.boundary && dimension == other.dimension && value == other.value
        }

        init(_ text: NSString, match: NSTextCheckingResult, header: String?) {
            func capture(_ i: Int) -> String {
                let range = match.range(at: i)
                return range.location == NSNotFound ? "" : text.substring(with: range)
            }
            if let sign = Self.comparison?.firstMatch(
                in: text as String, range: NSRange(0..<match.range.location))
            {
                boundary = (1..<sign.numberOfRanges).first { sign.range(at: $0).location != NSNotFound }
                range = NSUnionRange(sign.range, match.range)
            } else {
                boundary = nil
                range = match.range
            }
            label = text.substring(with: range)
            let number = capture(2)
            var duration = capture(4).isEmpty ? nil : PassageFacts.durationSymbol(capture(4))
            var field: String?
            if let header {
                // Inherit only the matching column's unit. Escaped pipes and
                // multi-unit headers are ambiguous and cannot support this.
                let columns = header.split(separator: "|", omittingEmptySubsequences: false)
                let cells = (text as String).split(separator: "|", omittingEmptySubsequences: false)
                let column = text.substring(to: match.range.location).filter { $0 == "|" }.count
                if cells.count == columns.count, columns.indices.contains(column),
                    !text.contains("\\|"), !header.contains("\\|"),
                    cells[column].trimmingCharacters(in: .whitespaces) == label
                {
                    field = String(columns[column])
                    let units = PassageFacts.units(in: String(columns[column]))
                    if label == number, units.count == 1 { duration = units.first?.symbol }
                }
            }
            column = field
            if let duration, let factor = Self.seconds[duration],
                number.wholeMatch(of: #/[+-]?[0-9]+(?:\.[0-9]+)?/#) != nil,
                let count = Decimal(string: number, locale: Locale(identifier: "en_US_POSIX"))
            {
                value = (count * factor).description
                dimension = "duration"
            } else {
                value = number
                dimension = capture(1) + (capture(3).isEmpty ? capture(4) + capture(5) : "%")
            }
        }

        private static let seconds: [String: Decimal] = [
            UnitDuration.nanoseconds.symbol: 0.000000001,
            UnitDuration.microseconds.symbol: 0.000001,
            UnitDuration.milliseconds.symbol: 0.001,
            UnitDuration.seconds.symbol: 1, UnitDuration.minutes.symbol: 60, UnitDuration.hours.symbol: 3600,
            "d": 86400,
        ]
    }

    /// An exact wording pattern is stronger evidence than a common keyword.
    /// Keep differently scoped statements separate, even when a term is popular.
    struct NumericContext: Hashable {
        let frame: String
        let scope: [String: String]
    }

    var numericContext: NumericContext? {
        guard !amounts.isEmpty, tableHeader == nil else { return nil }
        return NumericContext(frame: frame, scope: scope)
    }

    private let frame: String
    private let amounts: [Amount]
    private let subject: Set<String>
    private let tableHeader: String?
    private let obligation: Bool
    private let exception: Bool
    private let exclusive: Bool
    private let broad: Bool
    private let scope: [String: String]

    private static let mandates: Set<String> = [
        "must", "require", "required", "mandatory", "requires", "muss", "müssen", "erforderlich", "verpflichtend",
        "obligatoire", "doit", "debe", "obligatorio", "obbligatorio", "deve", "πρέπει", "يجب",
    ]
    private static let exceptions: Set<String> = [
        "without", "optional", "never", "not", "ohne", "nicht", "keine", "kein", "sans", "pas", "sin", "no", "non",
        "senza", "χωρίς", "δεν", "بدون", "لا",
    ]
    private static let restricted: Set<String> = ["only", "nur", "seul", "seule", "únicamente", "solo", "μόνο", "فقط"]
    private static let unrestricted: Set<String> = [
        "any", "anyone", "everyone", "alle", "jeder", "jede", "tout", "toute", "cualquier", "qualsiasi", "όλοι",
        "الجميع",
    ]
    private static let modifiers = mandates.union(exceptions).union(restricted).union(unrestricted).union([
        "within", "before", "after", "this", "that", "shall", "days", "hours", "minutes", "seconds", "from",
        "werden", "eine", "einer", "einen", "darf", "sind", "für", "erfolgen", "dans", "pour", "avec", "para",
    ])

    private static func terms(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter }.map(String.init))
    }

    /// Keep a common comparison key for regular inflections. Used only when a second
    /// clue (opposite permission or a table heading) corroborates the subject.
    private static func subjects(_ words: Set<String>) -> Set<String> {
        Set(
            words.subtracting(modifiers).filter { $0.count >= 4 }.map { word in
                let singular =
                    word.count > 4 && word.hasSuffix("s") && !word.hasSuffix("ss")
                    ? String(word.dropLast()) : word
                if singular.count > 5, singular.hasSuffix("ed") { return String(singular.dropLast(2)) }
                if singular.count > 5, singular.hasSuffix("e") { return String(singular.dropLast()) }
                return singular
            })
    }

    init?(_ raw: String, header: String?, scope: [String: String]) {
        let body = raw.replacing(#/^\s*(?:\d+[.)]|[*+-])\s+/#, with: "")
        // A modifier and a subject in separate sentences do not establish an
        // obligation. Literal comparisons still work on a multi-sentence line.
        let singleClause = body.firstMatch(of: #/[.?!。！？;；]\s+\S/#) == nil
        let rowKey = header == nil ? nil : body.split(separator: "|").first?.trimmingCharacters(in: .whitespaces)
        let words = rowKey.map(Self.terms) ?? (singleClause ? Self.terms(body) : [])
        let required = !words.isDisjoint(with: Self.mandates)
        let optional = !words.isDisjoint(with: Self.exceptions)
        // A list introduction can name the scope of a procedure without saying
        // who may perform it. Compare permissions in the individual steps.
        let introducesList = body.last == ":" || body.last == "："
        let only = !introducesList && !words.isDisjoint(with: Self.restricted)
        let any = !introducesList && !words.isDisjoint(with: Self.unrestricted)
        guard required || optional || only || any || body.contains(where: \.isNumber) else { return nil }

        var context = scope
        if let rowKey {
            // The first column commonly keys a row by time, region or product.
            context["row"] = rowKey.lowercased()
        }
        self.scope = context
        obligation = required && !optional
        exception = optional
        exclusive = only
        broad = any
        tableHeader = header
        subject = Self.subjects(words)
        let text = body as NSString
        let matches = PassageFacts.quantity?.matches(in: body, range: NSRange(0..<text.length)) ?? []
        // A date is a single context qualifier. Masking the month and day
        // separately would turn two independent schedules into a conflict.
        var dates = body.contains("-") ? body.matches(of: #/\b\d{4}-\d{2}-\d{2}\b/#).map(\.range) : []
        let masked = NSMutableString(string: body)
        var readings = [Amount]()
        for match in matches.reversed() {
            let item = Amount(text, match: match, header: header)
            // Dates, identifiers and version numbers are context, not thresholds.
            guard let span = Range(match.range, in: body) else { continue }
            while let date = dates.last, date.lowerBound >= span.upperBound { dates.removeLast() }
            guard dates.last?.overlaps(span) != true,
                !(item.dimension.isEmpty && item.value.wholeMatch(of: #/[12]\d{3}/#) != nil),
                !(body[..<span.lowerBound].last.map { $0.isASCII && ($0.isLetter || $0 == "_") } ?? false)
            else { continue }
            let prefix = item.boundary == nil ? "" : "comparison "
            masked.replaceCharacters(in: item.range, with: "{\(prefix)\(item.dimension)}")
            readings.append(item)
        }
        amounts = readings.reversed()
        let content = masked.lowercased.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        frame = (header ?? "") + content.trimmingCharacters(in: CharacterSet(charactersIn: " .。"))
    }

    var features: Set<String> {
        var keys = Set<String>()
        if !amounts.isEmpty { keys.insert("value " + frame) }
        if obligation || exception || exclusive || broad || !amounts.isEmpty {
            for word in subject { keys.insert("subject " + word) }
        }
        return keys
    }

    func differs(from other: Self) -> Bool {
        guard !scope.contains(where: { key, value in other.scope[key].map { $0 != value } ?? false }) else {
            return false
        }
        if frame == other.frame, !amounts.isEmpty {
            return !amounts.elementsEqual(other.amounts, by: { $0.agrees(with: $1) })
        }
        let shared = subject.intersection(other.subject)
        if tableHeader != nil || other.tableHeader != nil {
            guard (tableHeader == nil) != (other.tableHeader == nil), amounts.count == 1, other.amounts.count == 1,
                amounts[0].dimension == other.amounts[0].dimension, amounts[0].value != other.amounts[0].value
            else { return false }
            return tableHeader == nil ? other.matchesColumn(in: subject) : matchesColumn(in: other.subject)
        }
        let covered = shared.count * 2 >= min(subject.count, other.subject.count)
        if exclusive && other.broad || broad && other.exclusive { return covered && shared.count >= 2 }
        if obligation && other.exception || exception && other.obligation {
            return covered && (shared.count >= 2 || shared.contains { $0.count >= 8 })
        }
        return false
    }

    /// Only the key and the heading of the cell containing the quantity are
    /// evidence. A row's explanation or a shared unit cannot identify a rule.
    private func matchesColumn(in prose: Set<String>) -> Bool {
        guard let field = amounts.first?.column,
            let axis = tableHeader?.split(separator: "|").first
        else { return false }
        let measure = Self.subjects(Self.terms(field))
        guard !subject.isEmpty, subject.isSubset(of: prose), !measure.isEmpty else { return false }
        if measure.isSubset(of: prose) { return true }
        // A table's noun phrase may be a verb in prose. Require both the
        // category and the leading measure, not just its generic final noun.
        let category = Self.subjects(Self.terms(String(axis)))
        guard !category.isEmpty, category.isSubset(of: prose),
            let leading = field.split(whereSeparator: { !$0.isLetter }).first
        else { return false }
        return !Self.subjects([leading.lowercased()]).isDisjoint(with: prose)
    }

    /// Ask about one differing quantity. A second unchanged condition remains
    /// intact. Never propose changing a bare number to fix a boundary mismatch.
    static func alternatives(in rows: [String], requireSameFrame: Bool = false) -> [String]? {
        guard rows.count == 2, let first = Self(rows[0], header: nil, scope: [:]),
            let second = Self(rows[1], header: nil, scope: [:]),
            first.amounts.count == second.amounts.count
        else { return nil }
        let differences = zip(first.amounts, second.amounts).filter { !$0.agrees(with: $1) }
        guard differences.count == 1, let (a, b) = differences.first, a.dimension == b.dimension,
            first.frame == second.frame
                || (first.amounts.count == 1 && a.boundary == nil && b.boundary == nil)
        else { return nil }
        if requireSameFrame {
            guard first.frame == second.frame,
                let span = rows[0].range(of: a.label, options: .literal),
                rows[0].range(of: a.label, options: [.literal, .backwards]) == span,
                rows[0].replacingCharacters(in: span, with: b.label).utf8.elementsEqual(rows[1].utf8)
            else { return nil }
        }
        return [a.label, b.label]
    }
}
