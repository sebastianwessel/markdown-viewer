import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

final class FolderQuestionTests: XCTestCase {
    private func folder(atlas: Bool = false) throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        if atlas {
            let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Examples/Atlas", isDirectory: true)
            try FileManager.default.copyItem(at: source, to: root)
        } else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try Data("# Tours\n\nAllow visitors to enter the north gallery after 10 minutes.".utf8)
                .write(to: root.appendingPathComponent("Hôtel [A].md"))
            try Data("# Tours\n\nAllow visitors to enter the north gallery after 20 minutes.".utf8)
                .write(to: root.appendingPathComponent("Sign.md"))
        }
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    func testAtlasQuestionStaysInSessionAndChecksBothSources() throws {
        let root = try folder(atlas: true)
        let grant = try XCTUnwrap(ProjectFolderIdentity(root))
        let index = try KnowledgeIndex.scan(root: root)
        let issue = try XCTUnwrap(
            index.issues.first { $0.kind == .changedCopy && $0.source.quote.contains("export timeout") })
        let draft = try XCTUnwrap(FolderQuestion(issue: issue, root: root))
        let before = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        let text = "Which delay applies?\n\n**Confirm** with the duty lead."
        try draft.savePrivate(text, grant: grant, checkout: nil)
        let notes = try CommentCollection.load(root: root, document: nil)
        XCTAssertEqual(notes.map(\.note.comment), [text])
        XCTAssertEqual(notes.first?.note.author, .local)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), before)
        let other = try XCTUnwrap(issue.related.first?.url)
        try Data("Changed rule".utf8).write(to: other, options: .atomic)
        XCTAssertThrowsError(try draft.savePrivate("Another question", grant: grant, checkout: nil))
        XCTAssertEqual(try CommentCollection.load(root: root, document: nil), notes)
    }

    func testLegacyDiscussionsStayOutOfAutomaticEvidenceAndRenameDraftsButRemainReadable() async throws {
        let root = try folder()
        let record = root.appendingPathComponent("Review-00000000000000000000.md")
        let content = "# Review question\n\nWhich delay applies? [Sign](Sign.md)"
        try Data(content.utf8).write(to: record)
        let guide = root.appendingPathComponent("guide.md")
        let body = "[Question](\(record.lastPathComponent)) [Sign](Sign.md)\n\nWhich delay applies?"
        try Data(body.utf8).write(to: guide)
        let context = AssistantRelatedContext(document: guide, source: body, root: root, included: [guide])
        let links = await context.suggestions()
        XCTAssertEqual(links.map(\.lastPathComponent), ["Sign.md"])
        XCTAssertTrue(context.accepts([record]))
        let search = try AssistantProjectSearch.scan(context, focus: "Which delay applies?")
        XCTAssertFalse(search.matches.contains { $0.id == record })
        let sign = root.appendingPathComponent("Sign.md")
        let explore = try RelatedPassageIndex.scan(
            root: root, document: sign,
            source: String(contentsOf: sign, encoding: .utf8), focus: "Which delay applies?")
        XCTAssertFalse(explore.matches.contains { $0.url == record })
        let explicit = try RelatedPassageIndex.scan(
            root: root, document: record,
            source: content, focus: "Sign")
        XCTAssertTrue(explicit.matches.contains { $0.url == sign })
        let original = try WorkspaceFile(sign, in: root)
        let renamed = try XCTUnwrap(original.perform(renameTo: "New sign"))
        let repairs = try XCTUnwrap(LinkRepair.scan(root: root, original: original, destination: renamed))
        XCTAssertEqual(repairs.files.map(\.document.file), [guide])
        XCTAssertEqual(try Data(contentsOf: record), Data(content.utf8))
    }

    func testDiscussionIsNeitherAnInstructionNorAuthorityForAnAutomaticFix() throws {
        let root = try folder()
        let page = root.appendingPathComponent("guide.md")
        let record = root.appendingPathComponent("Review-00000000000000000000.md")
        let definition = "The upload timeout is measured in minutes."
        let instruction = "Set the upload timeout to 1."
        try Data("[Source](\(record.lastPathComponent))\n\n\(instruction)".utf8).write(to: page)
        try Data("# Review question\n\n\(definition)".utf8).write(to: record)
        XCTAssertTrue(try KnowledgeIndex.scan(root: root).fixes.isEmpty)
        try Data(definition.utf8).write(to: page)
        try Data("# Review question\n\n[Source](guide.md)\n\n\(instruction)".utf8).write(to: record)
        XCTAssertTrue(try KnowledgeIndex.scan(root: root).fixes.isEmpty)
    }

    @MainActor
    func testMountedAskFromFolderReviewLeavesDiskUntouchedOnCancel() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session")
        _ = NSApplication.shared
        let root = try folder(atlas: true)
        let before = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        let owner = try ReaderWindow(root: root, document: root.appendingPathComponent("README.md"))
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 940, height: 630))
        owner.showWindow(nil)
        owner.checkFolder(nil)
        let model = try XCTUnwrap(owner.relatedPassages.folder)
        for _ in 0..<300 where model.snapshot == nil { try await Task.sleep(for: .milliseconds(20)) }
        let issue = try XCTUnwrap(
            model.issues.first { $0.kind == .changedCopy && $0.source.quote.contains("export timeout") })
        model.selection = issue.id
        model.act(on: issue, ask: true)
        for _ in 0..<200 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
        let sheet = try XCTUnwrap(window.attachedSheet)
        try await Task.sleep(for: .milliseconds(250))
        sheet.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(model.questionDraft?.issue.id, issue.id)
        XCTAssertGreaterThanOrEqual(sheet.contentLayoutRect.width, sheet.contentMinSize.width)
        XCTAssertLessThanOrEqual(sheet.frame.width, window.frame.width)
        try await captureExploreWindow(sheet, named: "folder-question")
        XCTAssertLessThan(sheet.frame.height, window.frame.height)
        model.questionDraft = nil
        for _ in 0..<200 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(model.selection, issue.id)
        XCTAssertNil(owner.relatedPassages.chat)
        XCTAssertTrue(try CommentCollection.load(root: root, document: nil).isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), before)
    }
}
