import XCTest

@testable import ReaderApp

@MainActor
final class ExploreConflictScopeTests: XCTestCase {
    func testSiblingSectionsCanDefineDifferentTermsOnOnePage() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("museum.md")
        let text = "# Admission\n\n## Saturday\n\nAdmission: €8\n\nAdmission: €9\n\n## Sunday\n\nAdmission: €12"
        let bytes = Data(text.utf8)
        try bytes.write(to: url)
        let rows = ["Admission: €8", "Admission: €9", "Admission: €12"].map { quote in
            RelatedPassage(
                url: url, bytes: bytes, range: (text as NSString).range(of: quote),
                quote: quote, heading: nil, metadata: "", reason: .possible, score: 0)
        }
        let index = try RelatedPassageIndex.scan(
            root: root, document: url, source: text, focus: rows[0].quote,
            focusRange: rows[0].range, includeAdditional: true, includeOrigin: true)
        let review = ExploreConflicts(rows: rows, library: index.library, includePin: true)
        let result = await review.compare(rows, checked: [1, 2])
        XCTAssertEqual(result, [.init(first: 0, second: 1, kind: .value)])
    }

    func testReviewKeepsRowIdentityAcrossSectionsAndRespectsMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let pages = [
            ("# Production", "6 s"), ("# Staging", "8 s"),
            ("---\nregion: North\n---\n# Production", "10 s"),
            ("# Production\n\n## Historical", "12 s"), ("# Production", "14 s"),
            ("---\nstatus: archived\n---\n# Production", "16 s"),
        ]
        let rows = try pages.enumerated().map { index, item in
            let quote = "Upload time limit: " + item.1
            let url = root.appendingPathComponent("\(index).md")
            let text = item.0 + "\n\n" + quote
            let bytes = Data(text.utf8)
            try bytes.write(to: url)
            return RelatedPassage(
                url: url, bytes: bytes, range: (text as NSString).range(of: quote),
                quote: quote, heading: nil, metadata: "", reason: index == 0 ? .selection : .possible, score: 0)
        }
        let index = try RelatedPassageIndex.scan(
            root: root, document: rows[0].url, source: String(decoding: rows[0].bytes, as: UTF8.self),
            focus: rows[0].quote, focusRange: rows[0].range, includeAdditional: true)
        let checked = Set(rows.indices.dropFirst())
        let review = ExploreConflicts(rows: rows, library: index.library, includePin: true)
        let result = await review.compare(rows, checked: checked)
        XCTAssertEqual(result, [.init(first: 0, second: 4, kind: .value)])
        let narrowed = await review.compare(rows, checked: checked.subtracting([4]))
        XCTAssertTrue(narrowed.isEmpty)
        let historical = ExploreConflicts(rows: rows, library: index.library, includePin: false)
        let withoutPin = await historical.compare(rows, checked: checked)
        XCTAssertTrue(withoutPin.isEmpty)
    }
}
