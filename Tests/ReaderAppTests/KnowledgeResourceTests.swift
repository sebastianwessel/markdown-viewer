import Darwin
import Foundation
import XCTest

@testable import ReaderApp

/// Run in an isolated XCTest process with MD_KNOWLEDGE_RESOURCES=1.
/// "Cold" means no previous Reader index. Filesystem and language caches may
/// be warm. Keep performance observations separate from correctness gates.
final class KnowledgeResourceTests: XCTestCase {
    private enum Library: String {
        case theatre, jardin

        var questions: [String] {
            switch self {
            case .theatre:
                return [
                    "Where should the cast return borrowed costumes after the final curtain?",
                    "When does the box office stop accepting changes to group reservations?",
                ]
            case .jardin:
                return [
                    "Où déposer les graines récoltées pendant la promenade botanique ?",
                    "Quelle entrée ouvre avant la visite matinale des serres tropicales ?",
                ]
            }
        }

        private var places: [String] {
            ["Marais", "Cascade", "Belmont", "Orangerie", "Roseraie", "Jasmin", "Prairie"]
        }

        var newQuestions: [String] {
            places.flatMap { place in
                switch self {
                case .theatre:
                    return [
                        "Who collects the rehearsal scores at \(place)?",
                        "Where can students borrow a printed programme at \(place)?",
                        "Where should the company meet for photographs after the matinee at \(place)?",
                    ]
                case .jardin:
                    return [
                        "Qui présente les espèces locales aux écoles de \(place) ?",
                        "Où le guide de \(place) distribue-t-il les carnets de croquis ?",
                        "Quand préparer les étiquettes des arbustes pour la visite de \(place) ?",
                    ]
                }
            }
        }

        func page(_ i: Int) -> String {
            let place = places[i % places.count]
            let month = 1 + (i / places.count) % 12
            let year = 2027 + (i / (places.count * 12)) % 5
            let day = 1 + i / (places.count * 12 * 5)
            let date = String(format: "%04d-%02d-%02d", year, month, day)
            let lines: [String]
            switch self {
            case .theatre:
                if i == 0 { return "# Wardrobe\n\nReturn borrowed costumes to the tailor after the final curtain." }
                if i == 1 { return "# Tickets\n\nThe box office accepts changes to group reservations until noon." }
                lines = [
                    "The stage manager at \(place) will collect the rehearsal scores on \(date).",
                    "After the matinee on \(date), the company will meet in the \(place) foyer for photographs.",
                    "Students visiting \(place) on \(date) can borrow a printed programme at reception.",
                    "Reserve two rows for the touring orchestra before opening the balcony at \(place).",
                    "Send requests for additional caption displays to the production office by \(date).",
                    "For the \(date) performance, use the smaller entrance beside the costume workshop.",
                ]
            case .jardin:
                if i == 0 {
                    return "# Semences\n\nAprès la promenade botanique, déposer les graines récoltées au séchoir."
                }
                if i == 1 { return "# Accès\n\nLa porte sud ouvre avant la visite matinale des serres tropicales." }
                lines = [
                    "La pépinière de \(place) reçoit les boutures de l'atelier du \(date).",
                    "Préparer les étiquettes des arbustes avant la visite de \(place) prévue le \(date).",
                    "Le \(date), les bénévoles de \(place) présentent les espèces locales aux écoles.",
                    "Le guide de \(place) distribue les carnets de croquis près du bassin aux nénuphars.",
                    "Inscrire les observations sur les orchidées dans le registre du \(date).",
                    "En cas de pluie le \(date), la rencontre aura lieu dans la grande serre de \(place).",
                ]
            }
            return "# \(place) · \(date)\n\n\(lines[i % lines.count])\n\n\(lines[(i + 1 + month % 4) % lines.count])"
        }
    }

    private func milliseconds(since start: TimeInterval) -> Double {
        (ProcessInfo.processInfo.systemUptime - start) * 1_000
    }

    private func summary(_ samples: [Double]) -> String {
        let warm = samples.dropFirst().sorted()
        let p50 = warm[(warm.count - 1) / 2]
        let p95 = warm[Int(ceil(0.95 * Double(warm.count))) - 1]
        return String(format: "cold %.1f ms, warm n=%d p50 %.1f ms p95 %.1f ms", samples[0], warm.count, p50, p95)
    }

    private func peakResidentBytes() throws -> Int {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw POSIXError(.EIO) }
        return usage.ru_maxrss
    }

    /// Time cancellation to worker exit, excluding UI. Never simulate memory
    /// pressure or start a provider. Fail if a cancelled scan publishes a result.
    private func cancel(_ label: String, work: @escaping @Sendable () throws -> Void) async throws {
        let started = expectation(description: "\(label) started")
        let finished = expectation(description: "\(label) finished")
        let worker = Task.detached {
            defer { finished.fulfill() }
            started.fulfill()
            do {
                try work()
                XCTFail("\(label) completed without observing cancellation")
            } catch is CancellationError {
                // Expected while the scan is in progress.
            } catch {
                XCTFail("Unexpected scan error: \(error)")
            }
        }
        defer { worker.cancel() }
        await fulfillment(of: [started], timeout: 5)
        try await Task.sleep(for: .milliseconds(20))
        let start = ProcessInfo.processInfo.systemUptime
        worker.cancel()
        await fulfillment(of: [finished], timeout: 5)
        print("Knowledge resources \(label) cancel to completion (ms)", milliseconds(since: start))
    }

    /// Simulate separate Explore lookups seeded from the same folder review.
    /// No query result or previous Explore index crosses these requests.
    private func newSelections(_ library: Library, root: URL, document: URL) async throws {
        let questions = library.newQuestions
        let source = questions.map { "- [ ] " + $0 }.joined(separator: "\n")
        try Data(source.utf8).write(to: document, options: .atomic)
        let session = KnowledgeSession()
        let identity = try XCTUnwrap(ProjectFolderIdentity(root))
        _ = try await session.reconcile(root, authorizedBy: identity)
        var timings = [Double]()
        for focus in questions {
            let range = (source as NSString).range(of: focus)
            let start = ProcessInfo.processInfo.systemUptime
            let seed = await session.preparedPages(in: root)
            let result = try RelatedPassageIndex.scan(
                root: root, document: document, source: source, focus: focus, focusRange: range,
                previous: XCTUnwrap(seed), includeAdditional: true, includeOrigin: true)
            let pin = result.selection(in: document, range: range, text: focus, bytes: Data(source.utf8))
            let choices = RelatedPassageIndex.suggestedRows(in: [pin] + result.matches)
            timings.append(milliseconds(since: start))
            XCTAssertFalse(result.partial)
            XCTAssertFalse(result.matches.isEmpty)
            XCTAssertLessThanOrEqual(choices.count, 3)
        }
        print("Knowledge resources \(library.rawValue) 500 unseen Explore after folder review, \(summary(timings))")
    }

    private func measure(_ library: Library, files: Int) async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let source = library.questions.map { "- [ ] " + $0 }.joined(separator: "\n")
        let document = root.appendingPathComponent("questions.md")
        try Data(source.utf8).write(to: document)
        var bytes = source.utf8.count
        for i in 0..<(files - 1) {
            let data = Data(library.page(i).utf8)
            bytes += data.count
            try data.write(to: root.appendingPathComponent("page-\(i).md"))
        }

        var snapshot: KnowledgeIndex?
        var index: RelatedPassageIndex?
        var folder = [Double]()
        var explore = [Double]()
        var checked = [Int: [String]]()
        let initialPeak = try peakResidentBytes()
        for iteration in 0...20 {
            try Task.checkCancellation()
            try autoreleasepool {
                let start = ProcessInfo.processInfo.systemUptime
                let review = try KnowledgeIndex.scan(root: root, previous: snapshot)
                folder.append(milliseconds(since: start))
                XCTAssertEqual(review.coverage.checked, min(files, 512))
                XCTAssertEqual(review.coverage.unavailable, 0)
                if files > 512 { XCTAssertTrue(review.coverage.limited) }
                if let snapshot { XCTAssertEqual(review.generation, snapshot.generation) }
                snapshot = review

                let key = iteration % library.questions.count
                let focus = library.questions[key]
                let range = (source as NSString).range(of: focus)
                let lookup = ProcessInfo.processInfo.systemUptime
                let result = try RelatedPassageIndex.scan(
                    root: root, document: document, source: source, focus: focus, focusRange: range,
                    previous: index?.library, includeAdditional: true, includeOrigin: true)
                let pin = result.selection(in: document, range: range, text: focus, bytes: Data(source.utf8))
                let rows = [pin] + result.matches
                let choices = RelatedPassageIndex.suggestedRows(in: rows)
                explore.append(milliseconds(since: lookup))
                XCTAssertEqual(result.coverage.checked, min(files - 1, 512))
                XCTAssertEqual(result.partial, files - 1 > 512)
                XCTAssertLessThanOrEqual(choices.count, 3)
                let selected = choices.sorted().map { rows[$0].url.lastPathComponent + ":" + rows[$0].quote }
                if let prior = checked[key] { XCTAssertEqual(selected, prior) }
                checked[key] = selected
                if !result.partial {
                    XCTAssertTrue(result.matches.contains { $0.url.lastPathComponent == "page-\(key).md" })
                }
                index = result
            }
        }
        let review = try XCTUnwrap(snapshot)
        let result = try XCTUnwrap(index)
        let label = "\(library.rawValue) \(files) files \(bytes) bytes"
        print("Knowledge resources \(label) folder \(review.coverage), \(summary(folder))")
        print(
            "Knowledge resources \(label) Explore \(result.coverage), \(summary(explore))",
            "semantic", result.semantic, "sampled", result.sampled,
            "process peak RSS bytes before/after", initialPeak, try peakResidentBytes())
        if files == 500 { try await newSelections(library, root: root, document: document) }
        if files == 5000 {
            try await cancel("folder") { _ = try KnowledgeIndex.scan(root: root) }
            try await cancel("Explore") {
                _ = try RelatedPassageIndex.scan(
                    root: root, document: document, source: source, focus: library.questions[0],
                    focusRange: (source as NSString).range(of: library.questions[0]), includeAdditional: true)
            }
        }
    }

    func testVariedProseResources() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MD_KNOWLEDGE_RESOURCES"] == "1")
        try await measure(.theatre, files: 15)
        try await measure(.theatre, files: 500)
        try await measure(.jardin, files: 500)
        try await measure(.jardin, files: 5000)
    }
}
