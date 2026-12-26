import Foundation
import XCTest

@testable import ReaderApp

final class FolderAmendmentTests: XCTestCase {
    private func scan(_ source: String) throws -> KnowledgeIndex {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        try Data(source.utf8).write(to: root.appendingPathComponent("Visitor desk.md"))
        return try KnowledgeIndex.scan(root: root)
    }

    func testAnswerPreservesMarkdownAndOnlyReplacesTheSelectedOccurrence() throws {
        let line = "🚚 Equipment: **TBD**."
        let source = "# Day shift\r\n\r\n" + line + "\r\n\r\n# Night shift\r\n\r\n" + line + "\r\n"
        let index = try scan(source)
        let gaps = index.issues.filter { $0.kind == .gap }
        XCTAssertEqual(gaps.count, 2)
        let item = try XCTUnwrap(gaps.last)
        let action = try XCTUnwrap(FolderAmendment(item, in: index))
        let response = FolderAmendment.Response(answers: [0: "Badge reader"])
        let draft = try XCTUnwrap(action.prepare(response, in: index).first)
        XCTAssertEqual(
            draft.expected, "# Day shift\n\n" + line + "\n\n# Night shift\n\n🚚 Equipment: **Badge reader**.\n")
        XCTAssertEqual(try Data(contentsOf: item.source.url), Data(source.utf8))
        XCTAssertNil(action.replacement(for: .init(answers: [0: "  \t "])))
        XCTAssertNil(action.replacement(for: .init(answers: [0: "Bad\0input"])))
        XCTAssertNil(action.replacement(for: .init(answers: [1: "Different field"])))
        try Data((source + "Changed\n").utf8).write(to: item.source.url)
        XCTAssertThrowsError(try action.prepare(response, in: index))
        let next = try KnowledgeIndex.scan(root: index.root, previous: index)
        XCTAssertThrowsError(try action.prepare(response, in: next))
    }

    func testTableKeepsRequiredCellsDistinctAndRejectsBrokenRows() throws {
        let labels = "| Site | Key (required) | Return by | Notes |"
        let row = "| 北 |   | **TBD** |  |"
        let index = try scan(labels + "\n| --- | --- | --- | --- |\n" + row + "\n")
        let gap = try XCTUnwrap(index.issues.first { $0.kind == .gap })
        let action = try XCTUnwrap(FolderAmendment(gap, in: index))
        let answer = FolderAmendment.Response(answers: [0: "Lobby", 1: "17:00 UTC"])
        let prepared = try XCTUnwrap(action.prepare(answer, in: index).first)
        XCTAssertEqual(prepared.replacement, "| 北 |   Lobby| **17:00 UTC** |  |")
        XCTAssertNil(action.replacement(for: .init(answers: [0: "Desk | Lamp"])))
        XCTAssertNil(action.replacement(for: .init(answers: [1: "17\nUTC"])))
        XCTAssertNil(action.replacement(for: .init(answers: [2: "Optional"])))
        XCTAssertFalse(KnowledgeRule.hasMissingValue("Note:", header: nil))
        XCTAssertFalse(KnowledgeRule.hasMissingValue("Equipment: `TBD`", header: nil))
        XCTAssertFalse(KnowledgeRule.hasMissingValue("| TODO |", header: labels))
    }

    func testTaskUsesOnlyItsLeadingMarkerAndKeepsTheListHierarchy() throws {
        let task = "  * [ ] Ask [reception](#desk) about `[ ]`"
        let source = "# Desk\n\n- [ ] Prepare\n" + task + "\n  * [ ] Return badges\n"
        let index = try scan(source)
        let issue = try XCTUnwrap(index.issues.first { $0.kind == .task && $0.source.quote == task })
        let action = try XCTUnwrap(FolderAmendment(issue, in: index))
        let done = "  * [x] Ask [reception](#desk) about `[ ]`"
        XCTAssertEqual(action.replacement(for: .init(done: true)), done)
        XCTAssertNil(action.replacement(for: .init()))
        let notes = "Use **gate 2**.\r\n\r\n- Verify entry."
        let added = "\n    Use **gate 2**.\n\n    - Verify entry."
        XCTAssertEqual(action.replacement(for: .init(wording: notes)), task + added)
        let prepared = try XCTUnwrap(action.prepare(.init(wording: notes, done: true), in: index).first)
        XCTAssertEqual(prepared.expected, source.replacingOccurrences(of: task, with: done + added))
        XCTAssertEqual(try Data(contentsOf: issue.source.url), Data(source.utf8))
        try Data(prepared.expected.utf8).write(to: issue.source.url)
        let saved = try KnowledgeIndex.scan(root: index.root, previous: index)
        XCTAssertEqual(saved.issues.filter { $0.kind == .task }.count, 2)
        XCTAssertThrowsError(try action.prepare(.init(done: true), in: saved))
    }

    func testNoActionForFencedOrCompletedTasksAndNoPartialLineReplacement() throws {
        let index = try scan(
            """
            - [x] Published
            ```md
            - [ ] Sample only
            Equipment: TBD
            ```
            - [ ] \(String(repeating: "Return badges ", count: 40))
            """)
        let tasks = index.issues.filter { $0.kind == .task }
        XCTAssertEqual(tasks.count, 1)
        XCTAssertNil(FolderAmendment(try XCTUnwrap(tasks.first), in: index))
        XCTAssertFalse(index.issues.contains { $0.kind == .gap })
    }

    @MainActor
    func testPrefillAndResetAreSeparateFromAnUnfinishedAnswer() {
        let instruction = "Wait for 15."
        let field = FolderReviewInput(original: instruction)
        XCTAssertFalse(field.hasDraft)
        field.wording = "Wait for 15 minutes."
        XCTAssertTrue(field.hasDraft)
        field.reset()
        XCTAssertEqual(field.wording, instruction)
        XCTAssertFalse(field.hasDraft)

        let task = FolderReviewInput(original: "")
        task.mode = .details
        XCTAssertFalse(task.hasDraft)
        task.done = true
        XCTAssertTrue(task.hasDraft)
        task.reset()
        XCTAssertFalse(task.hasDraft)
    }

    func testBareInstructionNeedsTheAuthorsOwnWording() throws {
        let instruction = "Set the request timeout to 30."
        let index = try scan("# Portal\n\n" + instruction + "\n")
        let item = try XCTUnwrap(index.issues.first { $0.kind == .gap })
        let action = try XCTUnwrap(FolderAmendment(item, in: index))
        XCTAssertNil(action.replacement(for: .init(wording: instruction)))
        XCTAssertNil(action.replacement(for: .init()))
        let explicit = "Set the request timeout to 30 milliseconds."
        let prepared = try action.prepare(.init(wording: explicit), in: index)
        XCTAssertEqual(prepared.first?.expected, "# Portal\n\n" + explicit + "\n")
        XCTAssertTrue(index.fixes.isEmpty)
    }
}
