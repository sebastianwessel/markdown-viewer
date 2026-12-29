#if !APP_STORE
    import Foundation
    import ReaderRendering

    /// Keep code examples and document properties out of both the rule checks
    /// and the fallback that looks for similar wording in changed passages.
    struct ParallelProse {
        let header: ReaderDocumentProperties?
        private let text: String
        private var fence: (marker: Character, length: Int)?

        init(_ text: String) {
            self.text = text
            header = ReaderDocumentProperties(markdown: text)
        }

        func quotes(path: String) throws -> [ParallelFinding.Quote] {
            var prose = self
            return try text.components(separatedBy: "\n").enumerated().compactMap { offset, line in
                try Task.checkCancellation()
                guard prose.includes(line, line: offset + 1) else { return nil }
                return ParallelFinding.Quote(path: path, line: offset + 1, text: line)
            }
        }

        private mutating func includes(_ text: String, line: Int) -> Bool {
            guard line > (header?.sourceLineCount ?? 0), !text.hasPrefix("    "), !text.hasPrefix("\t") else {
                return false
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let marker = trimmed.first, marker == "`" || marker == "~" else { return fence == nil }
            let run = trimmed.prefix { $0 == marker }.count
            if let current = fence {
                if marker == current.marker, run >= current.length, run == trimmed.count { fence = nil }
                return false
            }
            guard run >= 3 else { return true }
            fence = (marker, run)
            return false
        }
    }

    struct ParallelFinding: Sendable, Identifiable {
        enum Status: String { case existing, onlyA, onlyB, both, combined, clarify, unknown, fixed }
        enum Test { case absent, unknown, agrees, disagrees, related }
        struct Quote: Sendable {
            let path: String
            let line: Int
            let text: String
        }
        struct Observation: Sendable {
            let test: Test
            var sources: [Quote] = []
            var expected: String? = nil
            var given: String? = nil
        }
        let id: String
        let topic: String
        let subject: String
        let observations: [Observation]
        var confirmation = false
        var incomplete = false

        /// Similar passages can move or disappear when changes are combined.
        /// Show both original passages, each at the revision where we found it.
        var evidenceIndices: [Int] {
            let available = observations.indices.filter { !observations[$0].sources.isEmpty }
            if topic == "related" { return available.filter { $0 != 3 } }
            return Array(available.suffix(1))
        }

        func status(confirmed: Bool = false) -> Status {
            guard observations.count == 4, !incomplete else { return .unknown }
            let tests = observations.map(\.test)
            if tests.contains(.unknown) { return .unknown }
            if confirmation && !confirmed { return .clarify }
            if tests[3] == .agrees && tests.contains(.disagrees) { return .fixed }
            if tests[0] == .disagrees { return .existing }
            if tests[1] == .disagrees { return tests[2] == .disagrees ? .both : .onlyA }
            if tests[2] == .disagrees { return .onlyB }
            return tests[3] == .disagrees ? .combined : .clarify
        }
    }

    struct ParallelEvidence: Sendable {
        typealias Finding = ParallelFinding
        typealias Quote = Finding.Quote
        typealias Observation = Finding.Observation
        let findings: [Finding]
        let partial: Bool

        static func check(_ comparison: ParallelComparison) async throws -> Self { try Self(comparison) }

        init(_ comparison: ParallelComparison) throws {
            let views = comparison.views
            guard views.count == 4, !comparison.orderDependent, !comparison.results.contains(where: \.conflict)
            else {
                findings = []
                partial = true
                return
            }
            let changed = Set(comparison.paths)
            var rows: [Finding] = []
            var truncated = comparison.partial
            var cache: [String: [Link]] = [:]
            var references: [Reference: [Int: Quote]] = [:]
            for (index, view) in views.enumerated() {
                for path in view.texts.keys.sorted() {
                    try Task.checkCancellation()
                    guard let oid = view.blobs[path], let text = view.texts[path],
                        text.contains("["), !path.lowercased().hasSuffix(".mmd"),
                        !path.lowercased().hasSuffix(".mermaid")
                    else { continue }
                    if cache[oid] == nil {
                        if let links = try Self.links(text) {
                            cache[oid] = links
                        } else {
                            truncated = true
                            cache[oid] = []
                        }
                    }
                    for link in cache[oid] ?? [] {
                        guard let destination = Self.resolve(link.relative, from: path),
                            changed.contains(destination) || changed.contains(path)
                        else { continue }
                        let key = Reference(path: path, destination: destination)
                        guard references.count < 4096 || references[key] != nil else {
                            truncated = true
                            break
                        }
                        references[key, default: [:]][index] = Quote(path: path, line: link.line, text: link.text)
                    }
                }
            }
            // A missing file and a file that could not be read are different states.
            // Look up paths only in the Git manifest, never via filesystem URLs.
            for (key, citations) in references {
                let evidence: [Observation] = views.enumerated().map { index, view in
                    guard let source = citations[index] else {
                        return .init(
                            test: view.blobs[key.path] != nil && view.texts[key.path] == nil ? .unknown : .absent)
                    }
                    let exists = view.blobs[key.destination] != nil
                    return .init(test: exists ? .agrees : .disagrees, sources: [source])
                }
                guard evidence.contains(where: { $0.test == .disagrees }) else { continue }
                rows.append(
                    Finding(
                        id: "link:\(key.path)\n\(key.destination)", topic: "link",
                        subject: key.destination, observations: evidence))
            }
            rows.append(contentsOf: try ParallelDrill.findings(views, changed: changed))
            rows.append(
                contentsOf: try ParallelTopics.candidates(
                    views, changed: changed, excluding: rows,
                    partial: &truncated))
            // With incomplete coverage, a missing control cannot establish exclusivity.
            if truncated {
                for index in rows.indices where rows[index].status(confirmed: true) == .combined {
                    rows[index].incomplete = true
                }
            }
            func priority(_ item: Finding) -> Int {
                switch item.status() {
                case .combined: return 0
                case .onlyA, .onlyB, .both: return 1
                case .clarify where item.confirmation: return 2
                case .unknown, .clarify: return 3
                case .existing, .fixed: return 4
                }
            }
            findings = rows.sorted { (priority($0), $0.id) < (priority($1), $1.id) }
            partial = truncated
        }

        private struct Reference: Hashable {
            let path: String
            let destination: String
        }

        private struct Link {
            let relative: String
            let line: Int
            let text: String
        }

        private static func resolve(_ link: String, from path: String) -> String? {
            var components = Array(path.split(separator: "/").dropLast())
            for part in link.split(separator: "/") {
                if part == "." { continue }
                if part == ".." {
                    guard !components.isEmpty else { return nil }
                    components.removeLast()
                } else {
                    guard !part.hasPrefix(".") else { return nil }
                    components.append(part)
                }
            }
            return components.joined(separator: "/")
        }

        private static func links(_ text: String) throws -> [Link]? {
            let lines = text.components(separatedBy: "\n")
            guard
                let parsed = try? AttributedString(
                    markdown: text, options: .init(appliesSourcePositionAttributes: true))
            else { return nil }
            var result: [Link] = []
            for run in parsed.runs {
                try Task.checkCancellation()
                guard let url = run.link, url.scheme == nil, url.host == nil, url.query == nil, run.imageURL == nil,
                    let line = run.markdownSourcePosition?.startLine, (1...lines.count).contains(line),
                    !url.path.isEmpty, !url.path.hasPrefix("/"), !url.path.contains("\\"), !url.path.contains(":"),
                    ["md", "markdown", "mdown", "mkd", "mmd", "mermaid"].contains(url.pathExtension.lowercased())
                else { continue }
                guard result.count < 1024 else { return nil }
                result.append(.init(relative: url.path, line: line, text: lines[line - 1]))
            }
            return result
        }
    }
#endif
