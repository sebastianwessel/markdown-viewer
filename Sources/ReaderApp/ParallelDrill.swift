#if !APP_STORE
    import Foundation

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
            let streak: Int
            let source: Quote
        }

        struct Drill {
            let release: String
            let environment: String
            let project: String?
            let threshold: Int
            let inclusive: Bool
            let rule: Quote
            let formula: Quote?
            let action: Quote
            let stated: Int
            let buckets: [Bucket]

            var computed: (minute: Int?, valid: Bool) {
                var streak = 0
                var correct = true
                var first: Int?
                for bucket in buckets {
                    let left = bucket.failed * 100
                    let right = bucket.eligible * threshold
                    streak = (inclusive ? left >= right : left > right) ? streak + 1 : 0
                    correct = correct && bucket.streak == streak
                    if streak == 5 && first == nil { first = bucket.start + 1 }
                }
                return (first, correct)
            }

            var formulaCheck: Observation {
                guard let formula else { return .init(test: .unknown, sources: [rule]) }
                let value = formula.text.replacingOccurrences(of: " ", with: "")
                let lhs = #"\min_{i=t-4}^{t}\frac{e_i}{n_i}"#
                let fraction = String(format: "0.%02d", threshold)
                let inclusiveSyntax = [#"\ge"#, #"\geq"#, "≥", ">="].contains { value == lhs + $0 + fraction }
                let strict = value == lhs + ">" + fraction
                guard strict || inclusiveSyntax else { return .init(test: .unknown, sources: [rule, formula]) }
                return .init(test: inclusiveSyntax == inclusive ? .agrees : .disagrees, sources: [rule, formula])
            }

            var actionCheck: Observation {
                let quotes = [rule, action] + buckets.map(\.source)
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

        private static func quotes(_ source: String, path: String) -> [Quote] {
            source.components(separatedBy: "\n").enumerated().map {
                Quote(path: path, line: $0.offset + 1, text: $0.element)
            }
        }

        private static func parse(_ view: ParallelView, path: String) -> Drill? {
            guard let source = view.texts[path] else { return nil }
            let lines = quotes(source, path: path)
            guard
                let release = single(lines, { $0.hasPrefix("release:") })?.text.firstMatch(
                    of: #/^release:\s*"?([0-9]+(?:\.[0-9]+)*)"?\s*$/#),
                let rule = single(lines, { $0.contains("five consecutive complete minutes") }),
                rule.text.contains("eligible"), rule.text.contains("Count "),
                let op = rule.text.firstMatch(
                    of: #/five consecutive complete minutes (above|at least) ([0-9]{1,2})%\** in ([a-zA-Z0-9_-]+)\./#),
                let threshold = Int(op.2), threshold > 0,
                let header = single(
                    lines, { $0.contains("| Minute (UTC) | Failed | Eligible | Rate | Current streak |") }),
                let action = single(lines, { $0.contains("In this drill, send the route change at") }),
                let stamp = action.text.firstMatch(of: #/(\d\d:\d\d) UTC/#), let stated = minute(String(stamp.1)),
                header.line + 1 < lines.count, header.line < action.line
            else { return nil }
            let project = single(lines, { $0.hasPrefix("project:") })?.text.dropFirst(8)
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
            var buckets: [Bucket] = []
            for quote in lines.dropFirst(header.line + 1).prefix(while: { $0.text.hasPrefix("|") }) {
                let cells = quote.text.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                guard cells.count == 5, let start = minute(cells[0]), let failed = Int(cells[1]),
                    let eligible = Int(cells[2]), let streak = Int(cells[4]), (1...Int.max / 100).contains(eligible),
                    (0...eligible).contains(failed), buckets.last.map({ $0.start + 1 == start }) ?? true
                else { return nil }
                buckets.append(.init(start: start, failed: failed, eligible: eligible, streak: streak, source: quote))
            }
            guard buckets.count >= 5 else { return nil }
            return Drill(
                release: String(release.1), environment: String(op.3), project: project, threshold: threshold,
                inclusive: op.1 == "at least", rule: rule,
                formula: single(lines) { $0.contains(#"\frac{e_i}{n_i}"#) },
                action: action, stated: stated, buckets: buckets)
        }

        private static func training(_ view: ParallelView, path: String, drill: Drill?) -> Observation {
            guard view.blobs[path] != nil else { return .init(test: .absent) }
            guard let source = view.texts[path], let drill, let start = drill.buckets.first?.start else {
                return .init(test: .unknown)
            }
            let lines = quotes(source, path: path)
            let matches = lines.filter {
                $0.text.contains(" \(drill.release) \(drill.environment) exercise starting at \(display(start))")
                    && $0.text.hasPrefix("For the ")
                    && $0.text.contains("after five complete minutes")
                    && $0.text.contains("switch back at") && !$0.text.lowercased().contains("historical")
            }
            guard !matches.isEmpty else { return .init(test: .absent) }
            let evidence = [drill.action] + matches + [drill.rule] + drill.buckets.map(\.source)
            guard matches.count == 1, let text = matches.first?.text,
                let release = text.range(of: " \(drill.release) \(drill.environment) exercise starting at"),
                release.lowerBound > text.index(text.startIndex, offsetBy: 8)
            else {
                return .init(test: .unknown, sources: evidence)
            }
            let project = String(text[..<release.lowerBound].dropFirst(8))
            // Require independent scope evidence. A project may identify itself in
            // runbook front matter or via a project overview in an ancestor directory.
            let scoped =
                drill.project.map { $0 == project }
                ?? view.texts.contains { page, body in
                    let folder = (page as NSString).deletingLastPathComponent
                    guard folder.isEmpty || drill.rule.path.hasPrefix(folder + "/") && path.hasPrefix(folder + "/")
                    else { return false }
                    let header = body.prefix(1024).components(separatedBy: "\n")
                    return header.contains("title: " + project) && header.contains("# " + project)
                        && header.contains("release: \"\(drill.release)\"")
                }
            guard scoped,
                let match = text.firstMatch(of: #/switch back at (\d\d:\d\d) UTC/#),
                let stated = minute(String(match.1)), drill.formulaCheck.test == .agrees,
                drill.actionCheck.test == .agrees, let computed = drill.computed.minute
            else { return .init(test: .unknown, sources: evidence) }
            return .init(
                test: computed == stated ? .agrees : .disagrees, sources: evidence,
                expected: display(computed), given: display(stated))
        }

        static func findings(_ views: [ParallelView], changed: Set<String>) throws -> [Finding] {
            let documents = Set(views.flatMap { $0.texts.keys })
            let manuals = documents.filter { path in
                views.contains { $0.texts[path]?.contains("five consecutive complete minutes") == true }
            }
            let exercises = documents.filter { path in
                views.contains { $0.texts[path]?.contains("exercise starting at") == true }
            }
            guard manuals.count * exercises.count <= 512 else { throw ParallelComparison.Failure.budget }
            var findings: [Finding] = []
            for path in manuals {
                try Task.checkCancellation()
                let drills = views.map { parse($0, path: path) }
                guard drills.contains(where: { $0 != nil }) else { continue }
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
                for peer in exercises
                where peer != path
                    && (changed.contains(path) || changed.contains(peer))
                {
                    try Task.checkCancellation()
                    let observations = views.indices.map { training(views[$0], path: peer, drill: drills[$0]) }
                    guard
                        observations.contains(where: {
                            $0.test == .disagrees || !$0.sources.isEmpty && $0.test == .unknown
                        })
                    else { continue }
                    let ambiguous =
                        manuals.filter { manual in
                            guard let drill = parse(views[3], path: manual), let stamp = drill.buckets.first?.start
                            else { return false }
                            let signature =
                                " \(drill.release) \(drill.environment) exercise starting at \(display(stamp))"
                            return views[3].texts[peer]?.contains(signature) == true
                        }.count > 1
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
