import Foundation
import XCTest

@testable import ReaderApp

/// Run the production local search, using a fresh folder and exact file/line
/// judgments for each question. No answer key is present inside the search root.
final class KnowledgeEvaluationTests: XCTestCase {
    private struct Case {
        let id: String
        let library: String
        let file: String
        let line: Int
        let required: Set<String>

        init(_ record: Substring) throws {
            let fields = record.split(separator: "\t")
            guard fields.count == 3 else { throw CocoaError(.fileReadCorruptFile) }
            let source = fields[1].split(whereSeparator: { $0 == "/" || $0 == ":" })
            guard source.count == 3, let number = Int(source[2]) else { throw CocoaError(.fileReadCorruptFile) }
            id = String(fields[0])
            library = String(source[0])
            file = String(source[1])
            line = number
            required = fields[2] == "-" ? [] : Set(fields[2].split(separator: ",").map(String.init))
        }

        var location: String { "\(file):\(line)" }
    }

    private struct Results {
        var required = 0
        var recall = 0
        var checked = 0
        var useful = 0
        var allChecked = 0
        var answerable = 0
        var multipleRequired = 0
        var multipleCovered = 0
        var silent = 0
        var negatives = 0
        var correctAbstentions = 0
        var grouped = 0
        var connected = 0
        var durations = [Double]()
        var warm = [Double]()

        mutating func add(
            _ test: Case, first: Set<String>, selected: Set<String>, group: Set<String>, elapsed: Double
        ) {
            required += test.required.count
            recall += first.intersection(test.required).count
            checked += selected.count
            useful += selected.intersection(test.required).count
            grouped += group.count
            connected += group.intersection(test.required).count
            durations.append(elapsed)
            if test.required.isEmpty {
                negatives += 1
                if selected.isEmpty { correctAbstentions += 1 }
            } else {
                answerable += 1
                if selected.isEmpty { silent += 1 }
                let covered = selected.isSuperset(of: test.required)
                if covered { allChecked += 1 }
                if test.required.count > 1 {
                    multipleRequired += 1
                    if covered { multipleCovered += 1 }
                }
            }
        }

        func report(_ label: String) {
            let sorted = durations.sorted()
            guard !sorted.isEmpty else { return }
            let p50 = sorted[(sorted.count - 1) / 2]
            let p95 = sorted[Int(ceil(0.95 * Double(sorted.count))) - 1]
            print(
                "Knowledge \(label) recall@20 \(recall)/\(required), checked precision \(useful)/\(checked), "
                    + "fully covered \(allChecked)/\(answerable), "
                    + "one passage \(allChecked - multipleCovered)/\(answerable - multipleRequired), "
                    + "multiple passages \(multipleCovered)/\(multipleRequired), unanswered positives \(silent), "
                    + "negative abstentions \(correctAbstentions)/\(negatives), task pairs \(connected) of \(grouped) offered, "
                    + "ms p50 \(Int(p50.rounded())) p95 \(Int(p95.rounded()))")
        }
    }

    private func evaluate(
        _ batch: [Case], in folder: URL, useLanguageModels: Bool, total: inout Results, explore: inout Results
    ) throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.copyItem(at: folder, to: root)
        defer { try? fileManager.removeItem(at: root) }
        let files = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
        var original = [String: Data]()
        var lines = [String: String]()
        for file in files {
            let bytes = try Data(contentsOf: file)
            original[file.resolvingSymlinksInPath().path] = bytes
            for (offset, line) in String(decoding: bytes, as: UTF8.self).components(separatedBy: "\n").enumerated() {
                lines["\(file.lastPathComponent):\(offset + 1)"] = line
            }
        }
        func evidenceID(_ row: RelatedPassage) throws -> String {
            let file = try XCTUnwrap(original[row.url.resolvingSymlinksInPath().path], row.url.path)
            XCTAssertEqual(row.bytes, file)
            let source = String(decoding: file, as: UTF8.self)
            let range = try XCTUnwrap(Range(row.range, in: source))
            XCTAssertTrue(source[range].utf8.elementsEqual(row.quote.utf8))
            let line = 1 + source[..<range.lowerBound].filter { $0 == "\n" }.count
            if let claimed = row.sourceLine { XCTAssertEqual(claimed, line) }
            return "\(row.url.lastPathComponent):\(line)"
        }

        let snapshot = try KnowledgeIndex.scan(root: root)
        XCTAssertEqual(snapshot.coverage.checked, files.count)
        XCTAssertFalse(snapshot.coverage.partial)
        var groups = [String: Set<String>]()
        for issue in snapshot.issues {
            let key = try evidenceID(issue.source)
            let related = try issue.related.map(evidenceID)
            if issue.kind == .task { groups[key, default: []].formUnion(related) }
        }
        var scores = Results()
        for test in batch {
            let document = root.appendingPathComponent(test.file)
            let bytes = try XCTUnwrap(original[document.resolvingSymlinksInPath().path], document.path)
            let source = String(decoding: bytes, as: UTF8.self)
            for key in test.required {
                XCTAssertFalse(try XCTUnwrap(lines[key]).isEmpty)
            }
            let task = try XCTUnwrap(lines[test.location])
            XCTAssertTrue(task.hasPrefix("- [ ] "))
            let focus = String(task.dropFirst(6))
            let range = NSRange(try XCTUnwrap(source.range(of: focus)), in: source)
            let context = AssistantRelatedContext(document: document, source: source, root: root, included: [document])
            func search(previous: PassageLibrary? = nil) throws -> RelatedPassageIndex {
                try RelatedPassageIndex.scan(
                    context, focus: focus, focusRange: range, previous: previous, forAssistant: false,
                    includeAdditional: true, includeOrigin: true, useLanguageModels: useLanguageModels)
            }
            let start = ProcessInfo.processInfo.systemUptime
            let index = try search()
            if !useLanguageModels { XCTAssertFalse(index.semantic) }
            let pin = index.selection(in: document, range: range, text: focus, bytes: bytes)
            let rows = [pin] + index.matches
            let automatic = RelatedPassageIndex.exploreRows(in: rows)
            let selected = RelatedPassageIndex.suggestedRows(in: rows)
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1_000
            let warmStart = ProcessInfo.processInfo.systemUptime
            let repeatIndex = try search(previous: index.library)
            let repeated = [pin] + repeatIndex.matches
            let repeatedChoices = RelatedPassageIndex.suggestedRows(in: repeated)
            total.warm.append((ProcessInfo.processInfo.systemUptime - warmStart) * 1_000)
            XCTAssertEqual(try repeated.map(evidenceID), try rows.map(evidenceID))
            XCTAssertEqual(repeatedChoices, selected)
            XCTAssertEqual(RelatedPassageIndex.exploreRows(in: repeated), automatic)
            XCTAssertTrue(automatic.isSuperset(of: selected))
            XCTAssertLessThan(automatic.count, AssistantProject.maxItems)
            XCTAssertFalse(automatic.contains(0))
            XCTAssertEqual(try evidenceID(pin), test.location)
            XCTAssertLessThanOrEqual(selected.count, 3)
            let identifiers = try rows.map(evidenceID)
            XCTAssertTrue(selected.allSatisfy { rows.indices.contains($0) && $0 != 0 })
            let checked = Set(
                try selected.map { try XCTUnwrap(identifiers.indices.contains($0) ? identifiers[$0] : nil) })
            XCTAssertEqual(selected.count, checked.count)
            RetrievalRegression.check(
                test.id, required: test.required, results: identifiers.dropFirst(), selected: checked,
                semantic: index.semantic)
            let first = Set(identifiers.dropFirst().prefix(20))
            let group = groups[test.location] ?? []
            let scope = Set(automatic.map { identifiers[$0] })
            if scope != test.required {
                print(
                    "Explore \(test.id) unchecked \(test.required.subtracting(scope).sorted()), "
                        + "extras \(scope.subtracting(test.required).sorted())")
            }
            explore.add(test, first: first, selected: scope, group: group, elapsed: elapsed)
            total.add(test, first: first, selected: checked, group: group, elapsed: elapsed)
            scores.add(test, first: first, selected: checked, group: group, elapsed: elapsed)
            if checked != test.required || !first.isSuperset(of: test.required) {
                print(
                    "Knowledge \(test.id) missed@20 \(test.required.subtracting(first).sorted()), "
                        + "unchecked \(test.required.subtracting(checked).sorted()), "
                        + "extras \(checked.subtracting(test.required).sorted())")
            }
        }
        scores.report(folder.lastPathComponent)
        for (file, bytes) in original { XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: file)), bytes) }
    }

    func testFreshLibraries() throws {
        try evaluateLibraries(useLanguageModels: true)
    }

    func testFreshLibrariesWithoutLanguageModels() throws {
        try evaluateLibraries(useLanguageModels: false)
    }

    private func evaluateLibraries(useLanguageModels: Bool) throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("KnowledgeEvaluation", isDirectory: true)
        let labels = try String(contentsOf: directory.appendingPathComponent("labels.tsv"), encoding: .utf8)
        let cases = try labels.split(separator: "\n").dropFirst().map(Case.init)
        // Inventory of the original labelled corpus. Dropping a question must not improve the report.
        XCTAssertEqual(Set(cases.map(\.id)).count, 60)
        let libraries = Dictionary(grouping: cases, by: \.library)
        XCTAssertEqual(libraries.count, 6)
        var total = Results()
        var explore = Results()
        for key in libraries.keys.sorted() {
            try evaluate(
                try XCTUnwrap(libraries[key]), in: directory.appendingPathComponent(key),
                useLanguageModels: useLanguageModels, total: &total, explore: &explore)
        }
        total.report(useLanguageModels ? "TOTAL" : "LEXICAL")
        explore.report(useLanguageModels ? "EXPLORE" : "EXPLORE-LEXICAL")
        XCTAssertEqual(total.answerable, 48)
        XCTAssertEqual(total.required, 66)
        XCTAssertEqual(total.negatives, 12)
        let warm = total.warm.sorted()
        XCTAssertEqual(warm.count, cases.count)
        print("Warm search ms p50", warm[(warm.count - 1) / 2], "p95", warm[Int(ceil(0.95 * Double(warm.count))) - 1])
    }
}
