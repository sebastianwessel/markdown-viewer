import Foundation
import XCTest

@testable import ReaderApp

final class RelatedPassagePreparationTests: XCTestCase {
    private func folder() throws -> URL {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try manager.removeItem(at: root) }
        return root
    }

    func testFolderAndExploreShareExactSourcesButNeverTheDraft() async throws {
        let root = try folder()
        let entry = root.appendingPathComponent("entry.md")
        let manual = root.appendingPathComponent("manual.md")
        let saved = "# Start\n- [ ] Read [instructions](manual.md#settings)"
        let draft = "# Draft\n- [ ] Read [instructions](manual.md#limits)"
        let text = "---\r\nstatus: approved\r\n---\r\n# 🌲 Guide\r\n## Settings\r\nFirst step\r\n## Limits\r\nNext step"
        try Data(saved.utf8).write(to: entry)
        try Data(text.utf8).write(to: manual)
        let session = KnowledgeSession()
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        let folder = try await session.reconcile(root, authorizedBy: grant)
        let task = try XCTUnwrap(folder.issues.first { $0.kind == .task })
        let reference = try XCTUnwrap(task.related.first { $0.url == manual })
        XCTAssertEqual(reference.quote, "## Settings")
        XCTAssertEqual(reference.metadata, "approved")

        let seed = await session.preparedPages(in: root)
        let unsaved = try RelatedPassageIndex.scan(
            root: root, document: entry, source: draft, focus: "", previous: XCTUnwrap(seed))
        XCTAssertEqual(unsaved.matches.first?.quote, "## Limits")
        let restored = try RelatedPassageIndex.scan(
            root: root, document: entry, source: saved, focus: "", previous: unsaved.library)
        let row = try XCTUnwrap(restored.matches.first)
        XCTAssertTrue(row.sameSource(as: reference))
        XCTAssertEqual(row.heading, reference.heading)
        XCTAssertEqual(row.metadata, reference.metadata)
        XCTAssertEqual(row.sourceLine, 5)
        XCTAssertEqual((text as NSString).substring(with: row.range), reference.quote)
        let again = try await session.reconcile(root, authorizedBy: grant)
        XCTAssertEqual(again.generation, folder.generation)
        XCTAssertEqual(try Data(contentsOf: entry), Data(saved.utf8))
    }

    func testParseCoverageCountsOnlyCurrentFilesAndOneOrigin() async throws {
        let root = try folder()
        let entry = root.appendingPathComponent("entry.md")
        let detail = root.appendingPathComponent("detail.md")
        let long = String(repeating: "m\n", count: 4097)
        try Data(long.utf8).write(to: entry)
        try Data(long.utf8).write(to: detail)
        let session = KnowledgeSession()
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        let folder = try await session.reconcile(root, authorizedBy: grant)
        XCTAssertEqual(folder.coverage.checked, 2)
        XCTAssertEqual(folder.coverage.truncated, 2)
        let seed = await session.preparedPages(in: root)
        let shortened = try RelatedPassageIndex.scan(
            root: root, document: entry, source: "New draft", focus: "", previous: XCTUnwrap(seed))
        XCTAssertEqual(shortened.coverage.checked, 1)
        XCTAssertEqual(shortened.coverage.truncated, 1)
        try FileManager.default.removeItem(at: detail)
        let refreshed = try RelatedPassageIndex.scan(
            root: root, document: entry, source: long, focus: "", previous: shortened.library)
        XCTAssertEqual(refreshed.coverage.checked, 0)
        XCTAssertEqual(refreshed.coverage.truncated, 1)
        XCTAssertTrue(refreshed.partial)
        let clean = try RelatedPassageIndex.scan(
            root: root, document: entry, source: "New draft", focus: "", previous: refreshed.library)
        XCTAssertFalse(clean.partial)
        XCTAssertEqual(clean.coverage.truncated, 0)
    }

    func testSharedPagesRefreshOnEditAndRefuseReplacementLink() async throws {
        let root = try folder()
        let manager = FileManager.default
        let document = root.appendingPathComponent("requests.md")
        let answer = root.appendingPathComponent("schedule.md")
        let first = "Where are winter maintenance reports filed?"
        let second = "Where are summer maintenance reports filed?"
        let source = "- [ ] " + first + "\n- [ ] " + second
        try Data(source.utf8).write(to: document)
        let winter = "Winter maintenance reports are filed at the district office."
        let summer = "Summer maintenance reports are filed at the district office."
        try Data(winter.utf8).write(to: answer)

        let session = KnowledgeSession()
        let identity = try XCTUnwrap(ProjectFolderIdentity(root))
        _ = try await session.reconcile(root, authorizedBy: identity)
        func search(_ question: String) async throws -> RelatedPassageIndex {
            let seed = await session.preparedPages(in: root)
            return try RelatedPassageIndex.scan(
                root: root, document: document, source: source, focus: question,
                focusRange: (source as NSString).range(of: question), previous: XCTUnwrap(seed),
                includeAdditional: true)
        }
        let initial = try await search(first)
        XCTAssertEqual(initial.matches.first?.quote, winter)
        // Keep the length and timestamp, change both the content and inode.
        let attributes = try manager.attributesOfItem(atPath: answer.path)
        let modified = try XCTUnwrap(attributes[.modificationDate] as? Date)
        try Data(summer.utf8).write(to: answer, options: .atomic)
        try manager.setAttributes([.modificationDate: modified], ofItemAtPath: answer.path)
        let changed = try await search(second)
        XCTAssertEqual(changed.matches.first?.quote, summer)
        XCTAssertFalse(try XCTUnwrap(initial.matches.first).current)
        try manager.removeItem(at: answer)
        try manager.createSymbolicLink(at: answer, withDestinationURL: document)
        let excluded = try await search(second)
        XCTAssertTrue(excluded.matches.isEmpty)
        XCTAssertEqual(excluded.coverage.checked, 0)
    }

    func testPreparationIsBoundedAndDoesNotChangeRank() throws {
        let line = "手順の確認後に保存する。 Emphasize the summer maintenance report."
        let source = Array(repeating: line, count: 25).joined(separator: "\n")
        let page = try PassageLibrary.Page(
            file: URL(fileURLWithPath: "/sample.md"), bytes: Data(source.utf8), source: source)
        XCTAssertEqual(page.lines.compactMap(\.prepared).count, 8)
        let prepared = try XCTUnwrap(page.lines.first?.prepared)
        for subject in ["summer maintenance", "手順の確認", "何も見つからない"] {
            let query = PassageQuery(source: source, subject: subject, range: nil, outline: page.outline, evidence: [])
            let plain = query.rank(line, linked: false, edge: nil, heading: nil)
            let reused = query.rank(line, linked: false, edge: nil, heading: nil, prepared: prepared)
            XCTAssertEqual(plain.score, reused.score)
            XCTAssertEqual(plain.supportsTopic, reused.supportsTopic)
            XCTAssertEqual(plain.incidental, reused.incidental)
            XCTAssertEqual(plain.matchesFocus, reused.matchesFocus)
            XCTAssertEqual(plain.secondary, reused.secondary)
        }
    }
}
