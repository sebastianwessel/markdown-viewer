#if !APP_STORE
    import Foundation
    import ReaderRendering

    /// Narrow, verifiable rule for the counter exercise. Do not interpret arbitrary
    /// equations or execute content. The first action is derived from integer counts,
    /// never from a displayed rounded percentage or from a memorized exercise result.
    enum ParallelDrill {
        typealias Finding = ParallelFinding
        typealias Observation = Finding.Observation
        typealias Quote = Finding.Quote

        struct Bucket {
            let start: Int
            let failed: Int
            let eligible: Int
            let streak: Int?
            let source: Quote
        }

        struct Drill {
            let release: String
            let environment: String
            let project: String?
            let threshold: Int
            let duration: Int
            let inclusive: Bool
            let rule: Quote
            let formula: Quote?
            let action: Quote
            let stated: Int
            let header: Quote
            let buckets: [Bucket]

            var computed: (minute: Int?, valid: Bool) {
                var streak = 0
                var correct = true
                var first: Int?
                for bucket in buckets {
                    let left = bucket.failed * 100
                    let right = bucket.eligible * threshold
                    streak = (inclusive ? left >= right : left > right) ? streak + 1 : 0
                    if let stated = bucket.streak { correct = correct && stated == streak }
                    if streak == duration && first == nil { first = bucket.start + 1 }
                }
                return (first, correct)
            }

            var formulaCheck: Observation {
                guard let formula else { return .init(test: .unknown, sources: [rule]) }
                let value = formula.text.replacingOccurrences(of: " ", with: "")
                guard
                    let ratio = value.firstMatch(
                        of:
                            #/^\\min_\{([a-z])=([a-z])-([0-9]+)\}\^\{([a-z])\}\\frac\{([a-z])_([a-z])\}\{([a-z])_([a-z])\}/#
                    ),
                    ratio.1 == ratio.6, ratio.1 == ratio.8, ratio.2 == ratio.4, ratio.1 != ratio.2,
                    ratio.5 != ratio.7, Int(ratio.3) == duration - 1
                else { return .init(test: .unknown, sources: [rule, formula]) }
                let lhs = String(ratio.0)
                let fraction = String(format: "0.%02d", threshold)
                let inclusiveSyntax = [#"\ge"#, #"\geq"#, "≥", ">="].contains { value == lhs + $0 + fraction }
                let strict = value == lhs + ">" + fraction
                guard strict || inclusiveSyntax else { return .init(test: .unknown, sources: [rule, formula]) }
                return .init(test: inclusiveSyntax == inclusive ? .agrees : .disagrees, sources: [rule, formula])
            }

            var actionCheck: Observation {
                let quotes = [rule, action, header] + buckets.map(\.source)
                guard let minute = computed.minute else { return .init(test: .unknown, sources: quotes) }
                return .init(
                    test: minute == stated && computed.valid ? .agrees : .disagrees,
                    sources: quotes, expected: display(minute), given: display(stated))
            }
        }

        private static func display(_ minute: Int) -> String {
            String(format: "%02d:%02d UTC", minute / 60, minute % 60)
        }

        private static func minute(_ stamp: String) -> Int? {
            guard stamp.wholeMatch(of: #/[0-9]{2}:[0-9]{2}/#) != nil else { return nil }
            let parts = stamp.split(separator: ":")
            guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]),
                (0..<24).contains(h), (0..<60).contains(m)
            else { return nil }
            return h * 60 + m
        }

        private static func single(_ lines: [Quote], _ match: (String) -> Bool) -> Quote? {
            let hits = lines.filter { match($0.text) }
            return hits.count == 1 ? hits[0] : nil
        }

        // Accept positive, bounded minute counts in digits or written out.
        private static let counts: [String: Int] = {
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_US")
            formatter.numberStyle = .spellOut
            var values: [String: Int] = [:]
            for i in 1...60 {
                values[String(i)] = i
                if let name = formatter.string(from: NSNumber(value: i)) { values[name] = i }
            }
            return values
        }()

        private struct Columns {
            let minute: Int
            let errors: Int
            let total: Int
            let streak: Int?
            let width: Int

            static func cells(_ line: String) -> [String] {
                var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.hasPrefix("|") { text.removeFirst() }
                if text.hasSuffix("|") { text.removeLast() }
                return text.split(separator: "|", omittingEmptySubsequences: false).map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
            }

            static func isSeparator(_ text: String, width: Int) -> Bool {
                let row = cells(text)
                return row.count == width && row.allSatisfy { $0.wholeMatch(of: #/:?-+:?/#) != nil }
            }

            init?(_ line: String) {
                guard line.contains("|"), line.contains("UTC") else { return nil }
                let cells = Self.cells(line).map { $0.lowercased() }
                func column(_ names: Set<String>) -> Int? {
                    let hits = cells.indices.filter { names.contains(cells[$0]) }
                    return hits.count == 1 ? hits[0] : nil
                }
                guard let time = column(["minute (utc)", "minute utc", "start (utc)", "minute start (utc)"]),
                    let failures = column(["failed", "failures", "errors", "failed requests"]),
                    let count = column(["eligible", "total", "requests", "total requests"])
                else { return nil }
                let run = column(["current streak", "streak", "consecutive minutes"])
                let rate = column(["rate", "rate (%)", "error rate", "failure rate"])
                guard cells.count == [time, failures, count, run, rate].compactMap({ $0 }).count else { return nil }
                minute = time
                errors = failures
                total = count
                streak = run
                width = cells.count
            }
        }

        // Read the same header the reader displays. Snippets and examples in
        // the body cannot establish which project an instruction belongs to.
        private struct Scope {
            let release: String
            let project: String?
            let overview: String?

            init?(_ source: String, header: ReaderDocumentProperties?) {
                guard let header, let items = header.items else { return nil }
                func scalar(_ name: String) -> String? {
                    let fields = items.filter { $0.key == name }
                    guard fields.count == 1, let field = fields.first,
                        field.kind == .string || field.kind == .number,
                        let value = field.value, !value.isEmpty, value != "\"\""
                    else { return nil }
                    return value
                }
                guard let version = scalar("release"),
                    version.wholeMatch(of: #/[0-9]+(?:\.[0-9]+)*/#) != nil
                else { return nil }
                release = version
                project = scalar("project")
                guard project != nil || !items.contains(where: { $0.key == "project" }) else { return nil }
                if let title = scalar("title"), project == nil || project == title,
                    let heading = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                        .dropFirst(header.sourceLineCount).first(where: { !$0.isEmpty }), heading == "# " + title
                {
                    overview = title
                } else {
                    overview = nil
                }
            }
        }

        private static func parse(_ lines: [Quote], scope: Scope) -> Drill? {
            guard let header = single(lines, { Columns($0) != nil }), let columns = Columns(header.text),
                let index = lines.firstIndex(where: { $0.line == header.line }), index + 1 < lines.count,
                lines[index + 1].line == header.line + 1
            else { return nil }
            guard Columns.isSeparator(lines[index + 1].text, width: columns.width) else { return nil }

            // Require a single explicitly scoped, consecutive rate rule. Other
            // aggregations (averages, N of M, missing minutes) are not equivalent.
            let pattern =
                #/\b([a-z0-9-]+) consecutive (?:complete |full )?minutes? (above|at least|at or above|over|>=|≥|>)\s*([0-9]{1,2})\s*%\** (?:in|for) ([A-Za-z0-9_-]+)(?:\.|$)/#
            let rules = lines.flatMap { line in line.text.matches(of: pattern).map { (line, $0) } }
            guard rules.count == 1, let (rule, op) = rules.first, rule.line < header.line,
                rule.text.lowercased().firstMatch(
                    of: #/\b(?:not|never|historical|previously|obsolete|formerly|prior)\b/#) == nil,
                !lines.contains(where: { $0.line > rule.line && $0.line < header.line && $0.text.hasPrefix("#") }),
                let duration = counts[String(op.1)], let threshold = Int(op.3), threshold > 0
            else { return nil }
            var buckets: [Bucket] = []
            for quote in lines.dropFirst(index + 2).prefix(while: { $0.text.contains("|") }) {
                let cells = Columns.cells(quote.text)
                guard cells.count == columns.width, quote.line == header.line + 2 + buckets.count,
                    let start = minute(cells[columns.minute]), start < 1439,
                    let failed = Int(cells[columns.errors]), let eligible = Int(cells[columns.total]),
                    (1...Int.max / 100).contains(eligible), (0...eligible).contains(failed),
                    buckets.last.map({ $0.start + 1 == start }) ?? true
                else { return nil }
                let streak = columns.streak.flatMap { Int(cells[$0]) }
                if columns.streak != nil && streak == nil { return nil }
                buckets.append(.init(start: start, failed: failed, eligible: eligible, streak: streak, source: quote))
            }
            guard buckets.count >= duration, let last = buckets.last else { return nil }
            let after = lines.drop(while: { $0.line <= last.source.line }).prefix(while: {
                !$0.text.trimmingCharacters(in: .whitespaces).hasPrefix("#")
            })
            let actionPattern =
                #/^(?:(?:In this [a-z]+|For this [a-z]+), )?(?:[Ss]end [a-z ]{1,40}|[Rr]oll back|[Ss]witch back|[Rr]evert|[Tt]rigger|[Aa]ct|[Ff]ail over) at \**([0-9]{2}:[0-9]{2}) UTC\**(?:[.,]|$)/#
            let actions = after.compactMap { line in line.text.firstMatch(of: actionPattern).map { (line, $0) } }
            guard actions.count == 1, let (action, stamp) = actions.first, let stated = minute(String(stamp.1))
            else { return nil }
            return Drill(
                release: scope.release, environment: String(op.4), project: scope.project, threshold: threshold,
                duration: duration, inclusive: ["at least", "at or above", "≥", ">="].contains(String(op.2)),
                rule: rule,
                formula: single(lines) { $0.contains(#"\min_"#) && $0.contains(#"\frac"#) },
                action: action, stated: stated, header: header, buckets: buckets)
        }

        /// Reuse the same evidence requirements for a single projected revision.
        static func drill(_ bytes: Data?, path: String) throws -> Drill? {
            guard let bytes, let text = String(data: bytes, encoding: .utf8), text.contains("UTC") else { return nil }
            let body = ParallelProse(text)
            guard let scope = Scope(text, header: body.header) else { return nil }
            return try parse(body.quotes(path: path).filter { $0.text.utf8.count <= 2048 }, scope: scope)
        }

        private struct Exercise {
            let sources: [Quote]
            let project: String
            let release: String
            let environment: String
            let duration: Int
            let start: Int
            let stated: Int

            init?(_ line: Quote) {
                guard line.text.contains("UTC"), !line.text.localizedCaseInsensitiveContains("historical"),
                    let match = line.text.wholeMatch(
                        of:
                            #/For (?:the )?([\p{L}0-9 _-]{1,80}) ([0-9]+(?:\.[0-9]+)*) ([A-Za-z0-9_-]+) (?:exercise|scenario|simulation|drill) (?:starting at|from) ([0-9]{2}:[0-9]{2}) UTC, (?:switch back|roll back|revert|act|fail over) at ([0-9]{2}:[0-9]{2}) UTC after ([a-z0-9-]+) (?:consecutive )?(?:complete |full )?minutes?\.?/#
                    ),
                    let start = minute(String(match.4)), let stated = minute(String(match.5)),
                    let duration = counts[String(match.6)]
                else { return nil }
                sources = [line]
                project = String(match.1)
                release = String(match.2)
                environment = String(match.3)
                self.duration = duration
                self.start = start
                self.stated = stated
            }

            // A schedule also works without narrative text. Require explicit
            // units and all six scope fields; never infer a column by position.
            init?(header: Quote, labels: [String], row: Quote) {
                let values = Columns.cells(row.text)
                guard values.count == labels.count else { return nil }
                let fields = Dictionary(uniqueKeysWithValues: zip(labels, values))
                guard let name = fields["project"], !name.isEmpty,
                    let version = fields["release"], let region = fields["environment"],
                    let count = fields["window (minutes)"].flatMap({ counts[$0] }),
                    let origin = fields["start (utc)"].flatMap(minute),
                    let action = fields["action (utc)"].flatMap(minute)
                else { return nil }
                sources = [row, header]
                project = name
                release = version
                environment = region
                duration = count
                start = origin
                stated = action
            }

            static func extract(_ lines: [Quote]) -> [Exercise] {
                var result = lines.compactMap { Exercise($0) }
                for (offset, line) in lines.enumerated() where line.text.contains("UTC") && line.text.contains("|") {
                    let labels = Columns.cells(line.text).map { $0.lowercased() }
                    guard labels.count == 6, Set(labels).count == 6, labels.contains("action (utc)"),
                        lines.indices.contains(offset + 1), lines[offset + 1].line == line.line + 1,
                        Columns.isSeparator(lines[offset + 1].text, width: labels.count)
                    else { continue }
                    var entries: [Exercise] = []
                    for row in lines.dropFirst(offset + 2).prefix(while: { $0.text.contains("|") }) {
                        guard row.line == line.line + 2 + entries.count,
                            let exercise = Exercise(header: line, labels: labels, row: row)
                        else {
                            entries.removeAll()
                            break
                        }
                        entries.append(exercise)
                    }
                    result += entries
                }
                return result
            }

            func matches(_ drill: Drill) -> Bool {
                (drill.project == nil || project == drill.project)
                    && release == drill.release && environment == drill.environment
                    && start == drill.buckets.first?.start && duration == drill.duration
            }
        }

        private struct Overview {
            let project: String
            let release: String
            let folder: String

            func covers(_ drill: Drill, lesson: String, project: String) -> Bool {
                self.project == project && release == drill.release
                    && (folder.isEmpty || drill.rule.path.hasPrefix(folder + "/") && lesson.hasPrefix(folder + "/"))
            }
        }

        private static func training(
            _ view: ParallelView, path: String, lessons: [Exercise], drill: Drill?, overviews: [Overview]
        )
            -> Observation
        {
            guard view.blobs[path] != nil else { return .init(test: .absent) }
            guard view.texts[path] != nil, let drill else { return .init(test: .unknown) }
            let matches = lessons.filter { $0.matches(drill) }
            guard let match = matches.first else { return .init(test: .absent) }
            let evidence =
                [drill.action] + matches.flatMap(\.sources) + [drill.rule, drill.header] + drill.buckets.map(\.source)
            guard matches.count == 1 else { return .init(test: .unknown, sources: evidence) }
            let scoped =
                drill.project != nil || overviews.contains { $0.covers(drill, lesson: path, project: match.project) }

            guard scoped, drill.formulaCheck.test == .agrees,
                drill.actionCheck.test == .agrees, let computed = drill.computed.minute
            else { return .init(test: .unknown, sources: evidence) }
            return .init(
                test: computed == match.stated ? .agrees : .disagrees, sources: evidence,
                expected: display(computed), given: display(match.stated))
        }

        static func findings(_ views: [ParallelView], changed: Set<String>) throws -> [Finding] {
            guard views.count == 4 else { return [] }
            // Parse each bounded snapshot once. A narrative mention of a window
            // or clock time alone is insufficient to identify a counter exercise.
            var manuals = [String: [Drill?]]()
            var exercises = [String: [[Exercise]]]()
            var overviews = views.map { _ in [Overview]() }
            for path in Set(views.flatMap { $0.texts.keys }).sorted() {
                try Task.checkCancellation()
                var drills = views.map { _ in Optional<Drill>.none }
                var lessons = views.map { _ in [Exercise]() }
                var parsed = [String: (Scope?, Drill?, [Exercise])]()
                for index in views.indices {
                    guard let text = views[index].texts[path] else { continue }
                    if parsed[text] == nil {
                        let body = ParallelProse(text)
                        let scope = Scope(text, header: body.header)
                        let lines: [Quote] =
                            if text.contains("UTC") {
                                try body.quotes(path: path).filter { $0.text.utf8.count <= 2048 }
                            } else {
                                []
                            }
                        parsed[text] = (scope, scope.flatMap { parse(lines, scope: $0) }, Exercise.extract(lines))
                    }
                    guard let (scope, drill, exercises) = parsed[text] else { continue }
                    drills[index] = drill
                    lessons[index] = exercises
                    if let scope, let project = scope.overview {
                        overviews[index].append(
                            Overview(
                                project: project, release: scope.release,
                                folder: (path as NSString).deletingLastPathComponent))
                    }
                }
                if drills.contains(where: { $0 != nil }) { manuals[path] = drills }
                if lessons.contains(where: { !$0.isEmpty }) { exercises[path] = lessons }
            }
            guard manuals.count * exercises.count <= 512 else { throw ParallelComparison.Failure.budget }
            var findings: [Finding] = []
            for (path, drills) in manuals {
                try Task.checkCancellation()
                if changed.contains(path) {
                    for (topic, field) in [("formula", \Drill.formulaCheck), ("timing", \Drill.actionCheck)] {
                        let states: [Observation] = views.indices.map { index in
                            drills[index]?[keyPath: field]
                                ?? .init(test: views[index].blobs[path] == nil ? .absent : .unknown)
                        }
                        if states.contains(where: { $0.test == .disagrees || $0.test == .unknown }) {
                            findings.append(
                                Finding(id: topic + path, topic: topic, subject: path, observations: states))
                        }
                    }
                }
                for (peer, lessons) in exercises
                where peer != path
                    && (changed.contains(path) || changed.contains(peer))
                {
                    try Task.checkCancellation()
                    let observations = views.indices.map {
                        training(
                            views[$0], path: peer, lessons: lessons[$0], drill: drills[$0], overviews: overviews[$0])
                    }
                    guard
                        observations.contains(where: {
                            $0.test == .disagrees || !$0.sources.isEmpty && $0.test == .unknown
                        })
                    else { continue }
                    let ambiguous = views.indices.contains { i in
                        guard let drill = drills[i] else { return false }
                        return lessons[i].contains { lesson in
                            lesson.matches(drill)
                                && manuals.contains { other, versions in
                                    guard other != path, let candidate = versions[i] else { return false }
                                    return lesson.matches(candidate)
                                }
                        }
                    }
                    findings.append(
                        Finding(
                            id: "training:" + path + "\n" + peer, topic: "training",
                            subject: peer, observations: observations, confirmation: true, incomplete: ambiguous))
                }
            }
            return findings
        }
    }
#endif
