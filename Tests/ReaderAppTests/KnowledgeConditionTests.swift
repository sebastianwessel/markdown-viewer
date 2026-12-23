import Foundation
import XCTest

@testable import ReaderApp

/// A separate holdout for competing clauses, order, exceptions and strict boundaries.
/// Label the wrong scope explicitly to distinguish a near miss from unrelated noise.
final class KnowledgeConditionTests: XCTestCase {
    func testConditionAndOrderEvidence() throws {
        let input = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("KnowledgeEvaluation/conditions", isDirectory: true)
        let labels = try String(contentsOf: input.appendingPathComponent("key.tsv"), encoding: .utf8)
        var needed = 0
        var retrieved = 0
        var checked = 0
        var correct = 0
        var wrongScope = 0
        var unsupported = 0
        var abstained = 0
        var complete = 0
        var clean = 0
        var timings = [Double]()
        for record in labels.split(separator: "\n").dropFirst() {
            let fields = record.split(separator: "\t")
            guard fields.count == 3 else { throw CocoaError(.fileReadCorruptFile) }
            let key = fields[0].split(whereSeparator: { $0 == "/" || $0 == ":" })
            guard key.count == 3, let line = Int(key[2]) else { throw CocoaError(.fileReadCorruptFile) }
            let expected = addresses(fields[1])
            let competitors = addresses(fields[2])
            XCTAssertTrue(expected.isDisjoint(with: competitors))
            let manager = FileManager.default
            let root = manager.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try manager.copyItem(at: input.appendingPathComponent(String(key[0])), to: root)
            defer { try? manager.removeItem(at: root) }
            var originals = [String: String]()
            for file in try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where file.pathExtension == "md" {
                originals[file.lastPathComponent] = try String(contentsOf: file, encoding: .utf8)
            }
            var lines = [String: String]()
            for (file, source) in originals {
                for (offset, text) in source.components(separatedBy: "\n").enumerated() {
                    lines["\(file):\(offset + 1)"] = text
                }
            }
            for address in expected.union(competitors) {
                XCTAssertFalse(try XCTUnwrap(lines[address]).isEmpty)
            }
            let url = root.appendingPathComponent(String(key[1]))
            let source = try XCTUnwrap(originals[url.lastPathComponent])
            let text = try XCTUnwrap(lines["\(key[1]):\(line)"])
            let focus = text.hasPrefix("- ") ? String(text.dropFirst(2)) : text
            let range = NSRange(try XCTUnwrap(source.range(of: focus)), in: source)
            let start = ProcessInfo.processInfo.systemUptime
            let index = try RelatedPassageIndex.scan(
                root: root, document: url, source: source, focus: focus, focusRange: range,
                includeAdditional: true, includeOrigin: true)
            let pin = index.selection(in: url, range: range, text: focus, bytes: Data(source.utf8))
            let rows = [pin] + index.matches
            let choices = RelatedPassageIndex.suggestedRows(in: rows)
            timings.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
            let identifiers = try rows.map { passage -> String in
                let name = passage.url.lastPathComponent
                let original = try XCTUnwrap(originals[name])
                XCTAssertEqual(
                    passage.url.deletingLastPathComponent().resolvingSymlinksInPath().path,
                    root.resolvingSymlinksInPath().path)
                XCTAssertEqual(Data(original.utf8), passage.bytes)
                let span = try XCTUnwrap(Range(passage.range, in: original))
                XCTAssertTrue(original[span].utf8.elementsEqual(passage.quote.utf8))
                let number = 1 + original[..<span.lowerBound].filter { $0 == "\n" }.count
                return "\(name):\(number)"
            }
            XCTAssertEqual(identifiers.first, "\(key[1]):\(line)")
            let top = Set(identifiers.dropFirst().prefix(20))
            let selected = Set(
                try choices.map { try XCTUnwrap(identifiers.indices.contains($0) ? identifiers[$0] : nil) })
            XCTAssertFalse(choices.contains(0))
            XCTAssertEqual(choices.count, selected.count)
            RetrievalRegression.check(
                String(fields[0]), required: expected, results: identifiers.dropFirst(), selected: selected,
                semantic: index.semantic)
            needed += expected.count
            retrieved += top.intersection(expected).count
            checked += selected.count
            correct += selected.intersection(expected).count
            wrongScope += selected.intersection(competitors).count
            if expected.isEmpty {
                unsupported += 1
                if selected.isEmpty { abstained += 1 }
            } else if selected.isSuperset(of: expected) {
                complete += 1
                if selected == expected { clean += 1 }
            }
            print(
                "Conditions \(fields[0]) missing@20 \(expected.subtracting(top).sorted()), checked \(selected.sorted()), wrong scope \(selected.intersection(competitors).sorted())"
            )
        }
        XCTAssertEqual(timings.count, 15)
        XCTAssertEqual(needed, 15)
        XCTAssertEqual(unsupported, 3)
        let answerable = timings.count - unsupported
        timings.sort()
        print(
            "Conditions TOTAL recall@20 \(retrieved)/\(needed), checked precision \(correct)/\(checked), wrong scope \(wrongScope), fully covered \(complete)/\(answerable), exact sets \(clean)/\(answerable), negative abstentions \(abstained)/\(unsupported), median ms \(Int(timings[timings.count / 2].rounded()))"
        )
    }

    private func addresses(_ input: Substring) -> Set<String> {
        input == "-" ? [] : Set(input.split(separator: ",").map(String.init))
    }
}
