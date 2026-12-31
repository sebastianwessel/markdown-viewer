import Foundation

/// Candidate disagreements in the authorized Explore excerpts. The indexes always
/// refer to the unmodified passages. Neither source is assumed to take precedence.
struct PassageConflict: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case value, polarity, permission
    }

    let first: Int
    let second: Int
    let kind: Kind

    static func detect(in passages: [String]) -> [Self] {
        guard passages.count > 1 else { return [] }
        var values = [Measure.Frame: Variants<Decimal>]()
        var identifiers = [String: IdentifierSpellings]()
        var permissions = [String: Roles]()
        var polarities = [String: Variants<Bool>]()
        var conflicts = [Self]()

        for (index, passage) in passages.enumerated() {
            if Task.isCancelled { return [] }
            guard let (scope, body) = statement(passage) else { continue }
            let text = normalizeOperators(in: body)
            let reversed = affirmation(of: text)
            let key = scope + (reversed ?? text)
            if let first = polarities[key, default: Variants()].record(reversed != nil, at: index) {
                conflicts.append(Self(first: first, second: index, kind: .polarity))
            }
            guard reversed == nil else { continue }

            if let measure = Measure(text, scope: scope),
                let first = values[measure.frame, default: Variants()].record(measure.value, at: index)
            {
                conflicts.append(Self(first: first, second: index, kind: .value))
            }
            if let value = assignedValue(in: body) {
                let key = scope + String(body[..<value.startIndex]) + value.lowercased()
                if let first = identifiers[key, default: IdentifierSpellings()].record(value, at: index) {
                    conflicts.append(Self(first: first, second: index, kind: .value))
                }
            }
            if let rule = Permission(text) {
                permissions[scope + rule.action, default: Roles()].record(rule, at: index, into: &conflicts)
            }
        }
        return conflicts
    }

    /// Match only the value of an otherwise identical assignment. In the
    /// subject or a condition, differently cased keys may govern distinct rules.
    private static func assignedValue(in text: String) -> Substring? {
        guard let split = text.lastIndex(where: { " :=：".contains($0) }) else { return nil }
        let value = text[text.index(after: split)...]
        guard text[...split].contains(#/(?:[:=：] ?| (?:is|ist|es|est|è|é) )$/#),
            value.wholeMatch(of: #/`[\p{L}_][\p{L}\p{M}\d_.-]*`|[\p{L}_][\p{L}\p{M}\d_]*/#) != nil
        else { return nil }
        return value
    }

    private struct IdentifierSpellings {
        private var spellings = Variants<String>()
        private var hasCodeStyle = false

        mutating func record(_ value: Substring, at index: Int) -> Int? {
            // Either spelling may carry the signal. Ordinary sentence case
            // alone does not make an assignment a case-sensitive identifier.
            hasCodeStyle = hasCodeStyle || value.first == "`" || value.contains("_") || value.contains(#/\p{Ll}\p{Lu}/#)
            let first = spellings.record(String(value), at: index)
            return hasCodeStyle ? first : nil
        }
    }

    /// One comparison to the first occurrence per distinct alternative. Repeated
    /// passages do not multiply warnings or require a pairwise scan.
    private struct Variants<Value: Hashable> {
        private var first: Int?
        private var seen = Set<Value>()

        mutating func record(_ value: Value, at index: Int) -> Int? {
            guard seen.insert(value).inserted else { return nil }
            if let first { return first }
            first = index
            return nil
        }
    }

    private struct Roles {
        private var exclusive: (index: Int, role: String)?
        private var pending = [(Int, String)]()
        private var seen = Set<Permission>()

        mutating func record(_ rule: Permission, at index: Int, into conflicts: inout [PassageConflict]) {
            guard seen.insert(rule).inserted else { return }
            if let exclusive {
                if exclusive.role != rule.role {
                    conflicts.append(PassageConflict(first: exclusive.index, second: index, kind: .permission))
                }
            } else if rule.exclusive {
                exclusive = (index, rule.role)
                for (first, role) in pending where role != rule.role {
                    conflicts.append(PassageConflict(first: first, second: index, kind: .permission))
                }
                pending.removeAll()
            } else {
                pending.append((index, rule.role))
            }
        }
    }

    /// Keep a statement's full context. Extracting a clause on its own can lose
    /// the condition, version or exception that makes two rules compatible.
    private static func statement(_ passage: String) -> (scope: String, text: String)? {
        let text = passage.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(#/^(?:\d+[.)]|[*+-])\h+/#, with: "")
            .replacing(#/(^| )(\*\*?|__?)([^\s*_]+(?: [^\s*_]+)*)\2(?=[.!。 ]|$)/#) { match in
                String(match.1) + match.3
            }
            .replacing(#/[.。!]$/#, with: "")
            .replacing(#/\h+/#, with: " ")
        // A changed condition is not a reversed rule. Factor out the qualifier
        // before looking for negation or measuring values in the consequence.
        let leading = text.prefixMatch(of: #/(?i)^(?:if|when|unless|wenn|falls|si|se) [^,]+, /#)?.0 ?? ""
        let remainder = text.dropFirst(leading.count)
        let trailing = remainder.firstMatch(of: #/(?i) (?:if|when|unless|wenn|falls|si) .+$/#)?.0 ?? ""
        let body = remainder.dropLast(trailing.count)
        guard !body.isEmpty, text.first != "#",
            !text.contains(#/[?？;；。！\n\r|]|[.!] /#),
            !body.contains(#/(?i)^(?:if|when|unless|wenn|falls|si) /#)
        else { return nil }
        let scope = String(leading) + "\u{0}" + String(trailing) + "\u{0}"
        return (scope, String(body))
    }

    private static func normalizeOperators(in body: String) -> String {
        // Normalize grammatical operators only. Folding the entire passage
        // would merge case-sensitive identifiers and unit symbols.
        let normalized = body.replacing(
            #/(?i)\b(?:se|may|can|must|shall|is|are|was|were|will|should|could|would|pueden?|può|possono|deve|devono|deben?|es|son|è|sono|están?|podem?|é|peut|peuvent|doit|doivent|est|sont)\b/#
        ) { $0.0.lowercased() }
        return String(normalized)
    }

    /// Only match a negation when reversing it reproduces the other statement
    /// exactly. In particular, "not only" and negated conditions are not bans.
    private static func affirmation(of text: String) -> String? {
        if let match = text.firstMatch(
            of:
                #/(?i)\b(?:may|can|must|shall|is|are|was|were|will|should|could|would) (not) (?!only |just |necessarily )/#
        ) {
            return text.replacingCharacters(in: match.1.startIndex..<match.range.upperBound, with: "")
        }
        if let match = text.firstMatch(of: #/(?i)\bcannot /#) {
            return text.replacingCharacters(in: match.range, with: "can ")
        }
        if let match = text.firstMatch(
            of: #/(?i)\b(?:no|non) (se|pueden?|può|possono|deve|devono|deben?|es|son|è|sono|están?|podem?|é) /#)
        {
            return text.replacingCharacters(in: match.range, with: match.1 + " ")
        }
        if let match = text.firstMatch(of: #/(?i)\b(?:ne |n['’])(peut|peuvent|doit|doivent|est|sont) pas /#) {
            return text.replacingCharacters(in: match.range, with: match.1 + " ")
        }
        if text.contains(#/(?i)\b(?:darf|dürfen|ist|sind|kann|können|muss|müssen) /#),
            let match = text.firstMatch(of: #/(?i) nicht (?!nur |unbedingt )/#)
        {
            return text.replacingCharacters(in: match.range, with: " ")
        }
        if text.hasSuffix("できません") {
            return String(text.dropLast("できません".count)) + "できます"
        }
        if let match = text.firstMatch(of: #/不(?:可以|允许|能|可)/#) {
            return text.replacingCharacters(in: match.range, with: match.0.dropFirst())
        }
        return nil
    }

    /// An exclusive subject and an explicit extension to another role must
    /// govern the same action, including all of its objects and conditions.
    private struct Permission: Hashable {
        let action: String
        let role: String
        let exclusive: Bool

        init?(_ text: String) {
            guard let modal = text.firstMatch(of: #/ (?:can|may|darf|dürfen|peut|peuvent|pueden?|può|possono|podem?) /#)
            else { return nil }
            let subject = text[..<modal.range.lowerBound].lowercased()
            let predicate = String(text[modal.range.upperBound...])
            let only = subject.firstMatch(of: #/^(?:only|nur|seul(?:e?s)?|solo|sólo|únicamente|soltanto|apenas) /#)
            let addition = #/(?:^| )(?:also|auch|aussi|également|también|anche|também)(?: |$)/#
            guard only != nil || subject.contains(addition) || predicate.prefixMatch(of: addition) != nil
            else { return nil }
            let start = only?.range.upperBound ?? subject.startIndex
            let name = String(subject[start...])
                .replacing(addition, with: " ").trimmingCharacters(in: .whitespaces)
                .replacing(
                    #/^(?:an?|the|der|die|das|ein|eine|les?|la|des|une?|el|los|las|una|il|gli|i|le|o|os|as|um|uma) /#,
                    with: "")
            guard name.wholeMatch(of: #/[\p{L}\p{M}-]+/#) != nil else { return nil }
            role = name.hasSuffix("s") ? String(name.dropLast()) : name
            exclusive = only != nil
            action = String(predicate.dropFirst(predicate.prefixMatch(of: addition)?.0.count ?? 0))
            guard !action.isEmpty else { return nil }
        }
    }

    private struct Measure {
        struct Frame: Hashable {
            let before: String
            let after: String
            let dimension: String
        }

        let frame: Frame
        let value: Decimal

        init?(_ text: String, scope: String) {
            guard text.contains(where: \.isNumber), let quantity = PassageFacts.quantity else { return nil }
            let source = text as NSString
            let matches = quantity.matches(in: text, range: NSRange(0..<source.length))
            // Do not guess which value is the outcome in a conditional rule,
            // interval, date, composite measure or versioned statement.
            guard matches.count == 1, let match = matches.first,
                let range = Range(match.range, in: text)
            else { return nil }
            let before = text[..<range.lowerBound]
            let after = text[range.upperBound...]
            // Same-direction bounds can both hold. Compare explicit assignments
            // only and leave inequalities to the reader.
            guard
                PassageFacts.comparison?.firstMatch(in: text, range: NSRange(0..<match.range.location)) == nil,
                !before.contains(#/(?i)\b(?:over|up to) $/#),
                !after.contains(#/^(?:以上|以下|未満|以内)/#)
            else { return nil }
            // A reference number can identify a different subject even when
            // every other word is the same. Preserve CJK number boundaries.
            guard before.contains(where: \.isLetter),
                !before.contains(#/[a-zA-Z_./]$|[#§\[(]\h*$/#),
                !after.contains(#/^[a-zA-Z_\/)\]]/#),
                !before.contains(
                    #/(?i)\b(?:version|release|chapter|section|step|page|phase|level|tier|class|type|id|no|number|ref|issue|figure|table|schritt|seite|kapitel|étape|paso|passo)\b[.: ]*$/#
                )
            else { return nil }
            let amount = PassageFacts.Amount(match, in: source)
            if amount.unit.isEmpty && !amount.number.contains(":") {
                // A topic marker followed by a count and a copula is a
                // predicate, unlike a number embedded in a name or reference.
                let countPredicate =
                    before.contains(#/[はが]$/#)
                    && after.contains(#/^[\p{Han}]+(?:です|だ|となります)$/#)
                guard amount.number.wholeMatch(of: #/[12]\d{3}/#) == nil,
                    countPredicate
                        || before.contains(
                            #/[:=：]\h*$|(?i)\b(?:is|are|has|have|holds?|allows?|may|can|must|ist|sind|hat|haben|beträgt|darf|dürfen|est|sont|peut|peuvent|es|son|tiene|pueden?|è|sono|può|possono) /#
                        ),
                    !after.contains(#/(?i)^ (?:is|are|can|may|must|ist|sind|est|sont|es|son|è|sono)\b/#)
                else { return nil }
            }
            guard let count = Self.reading(amount.number) else { return nil }
            let (dimension, factor) = Self.scale(amount.number.contains(":") ? "clock " + amount.unit : amount.unit)
            value = count * factor
            guard !value.isNaN else { return nil }
            frame = Frame(
                before: scope + before.trimmingCharacters(in: .whitespaces),
                after: after.trimmingCharacters(in: .whitespaces), dimension: dimension)
        }

        private static func reading(_ number: String) -> Decimal? {
            if let time = number.wholeMatch(of: #/([01]?\d|2[0-3]):([0-5]\d)/#),
                let hour = Int(time.1), let minute = Int(time.2)
            {
                return Decimal(hour * 60 + minute)
            }
            guard number.wholeMatch(of: #/[+-]?\d+(?:[.,]\d+)?/#) != nil,
                !number.contains(#/[.,]\d{3}$/#)
            else { return nil }
            return Decimal(
                string: number.replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX"))
        }

        private static func scale(_ unit: String) -> (String, Decimal) {
            if let factor = PassageFacts.durationSeconds[unit] { return ("s", factor) }
            // SI prefixes are case sensitive. Preserve distinct dimensions
            // and leave binary units, currencies and bare numbers separate.
            if let match = unit.wholeMatch(of: #/([pnumµμckMGT])(Wh|W|Hz|V|A|Pa|J|Ω|S|H|g|m|L)/#),
                let exponent = Self.powers[String(match.1)]
            {
                return (String(match.2), Decimal(sign: .plus, exponent: exponent, significand: 1))
            }
            return (unit, 1)
        }

        private static let powers = [
            "p": -12, "n": -9, "µ": -6, "μ": -6, "u": -6, "m": -3, "c": -2, "k": 3, "M": 6, "G": 9, "T": 12,
        ]
    }
}
