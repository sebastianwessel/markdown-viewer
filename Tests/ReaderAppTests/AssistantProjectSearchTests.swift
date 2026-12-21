import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantProjectSearchTests: XCTestCase {
    private func sample() throws -> AssistantRelatedContext {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let doc = root.appendingPathComponent("pilot.md")
        let source = "For gateway requests, set ATLAS_TIMEOUT to 30 seconds."
        try Data(source.utf8).write(to: doc)
        for (path, text) in [
            ("ops/budget.md", "Recovery\nCheck ATLAS_TIMEOUT on the gateway before restarting."),
            ("weather.md", "Prepare for rain."),
            ("vendor/doc.md", "vendor"), (".private/x.md", "hidden"), ("nested/plan.md", "foreign"),
            ("nested/.git", "invalid"),
        ] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias.md"), withDestinationURL: doc)
        return AssistantRelatedContext(document: doc, source: source, root: root, included: [doc])
    }

    func testRanksUnlinkedFilesAndBindsSuggestionsToReviewedBytes() throws {
        let context = try sample()
        let search = try AssistantProjectSearch.scan(context, focus: "ATLAS_TIMEOUT")
        XCTAssertEqual(search.matches.map { $0.id.lastPathComponent }, ["budget.md", "weather.md"])
        XCTAssertTrue(try AssistantProjectSearch.scan(context, focus: nil, limit: 1).partial)
        let first = try XCTUnwrap(search.matches.first)
        XCTAssertTrue(first.excerpt.contains("ATLAS_TIMEOUT"))
        let check = try AssistantProjectSearch.Check(search, local: false)
        XCTAssertFalse(check.prompt.contains(context.root.path))
        let selected = try AssistantProjectSearch.Check(search, local: false, selection: [first.id])
        XCTAssertFalse(selected.prompt.contains("Prepare for rain"))
        XCTAssertEqual(selected.candidates.map(\.id), [first.id])
        XCTAssertFalse(check.prompt.contains("30 seconds"))
        let results = try check.suggestions(
            #"[{"id":1,"reason":"Same setting"},{"id":1,"reason":"Repeated"},{"id":9,"reason":"Outside"}]"#)
        XCTAssertEqual(results, [first.id: "Same setting"])
        XCTAssertThrowsError(try check.suggestions(#"[{"id":0,"reason":"No such file"}]"#))
        XCTAssertEqual(try check.suggestions("[]"), [:])
        XCTAssertTrue(first.current)
        try Data("changed".utf8).write(to: first.id)
        XCTAssertFalse(first.current)
    }

    #if !APP_STORE
        func testGitInventoryRechecksIgnoredFilesBeforeSharing() async throws {
            let context = try sample()
            let git = GitInspection()
            _ = try git.run(["init", "--quiet", "--template="], in: context.root)
            try Data("weather.md\n".utf8).write(to: context.root.appendingPathComponent(".gitignore"))
            XCTAssertEqual(
                try AssistantProjectSearch.scan(context, focus: nil).matches.map { $0.id.lastPathComponent },
                ["budget.md"])
            let search = try AssistantProjectSearch.scan(context, focus: nil)
            let request = try AssistantProjectSearch.Check(search, local: false)
            try await request.validate(in: context)
            try Data("ops/\n".utf8).write(to: context.root.appendingPathComponent(".gitignore"))
            do {
                try await request.validate(in: context)
                XCTFail("Sharing stale results after ignore rules changed")
            } catch {}
        }

        func testExternalExcerptCheckRequiresSeparateApprovalAndRevalidatesAfterConfirmation() async throws {
            _ = NSApplication.shared
            let context = try sample()
            let chat = try XCTUnwrap(
                ReviewAssistant(document: context.document, markdown: context.source, diff: nil, selection: nil))
            let window = NSWindow(
                contentRect: .init(x: 0, y: 0, width: 720, height: 540), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            defer {
                chat.close()
                window.close()
            }
            chat.relatedRoot = { context.root }
            let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
            chat.services.defaults = defaults
            let permission = AssistantPermission(provider: .codex, defaults: defaults)
            permission.mode = .always
            chat.services.availability = { .unavailable }
            chat.services.discover = {
                [AssistantInstallation(provider: .codex, executable: URL(fileURLWithPath: "/usr/bin/false"))]
            }
            var prompts = 0
            let file = context.root.appendingPathComponent("ops/budget.md")
            chat.services.confirm = { alert, _ in
                XCTAssertFalse(alert.showsSuppressionButton)
                XCTAssertEqual(alert.buttons.first?.title, assistantString("Send Once"))
                prompts += 1
                if prompts == 1 { return .alertSecondButtonReturn }
                do { try Data("new content".utf8).write(to: file) } catch { XCTFail("Fixture update failed") }
                return .alertFirstButtonReturn
            }
            chat.services.answer = { _, _ in
                XCTFail("Unapproved or stale request")
                return "[]"
            }
            chat.present(in: window)
            for _ in 0..<300 where !chat.panel.ready { try await Task.sleep(for: .milliseconds(10)) }
            chat.findRelated()
            let sheet = try XCTUnwrap(chat.searchSheet)
            for _ in 0..<300 where sheet.search == nil { try await Task.sleep(for: .milliseconds(10)) }
            sheet.selection = [file]
            for i in 1...2 {
                sheet.check()
                for _ in 0..<300 where sheet.checking { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertEqual(prompts, i)
                XCTAssertNil(sheet.reasons)
            }
            XCTAssertNotNil(sheet.error)
            sheet.add()
            XCTAssertNil(chat.project)
            permission.mode = .never
            XCTAssertFalse(sheet.window.isVisible && sheet.window.sheetParent != nil)
        }
    #endif

    func testSearchIsLocalUntilCheckAndInclusionPreservesTheDraft() async throws {
        _ = NSApplication.shared
        let context = try sample()
        let chat = try XCTUnwrap(
            ReviewAssistant(document: context.document, markdown: context.source, diff: nil, selection: nil))
        let window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 720, height: 540), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer {
            chat.close()
            window.close()
        }
        chat.relatedRoot = { context.root }
        chat.services.defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        chat.services.availability = { .available }
        #if !APP_STORE
            chat.services.discover = { [] }
        #endif
        var calls = 0
        chat.services.localAnswer = { prompt in
            calls += 1
            XCTAssertFalse(prompt.contains("private answer"))
            return #"[{"id":1,"reason":"Matching setting"}]"#
        }
        chat.present(in: window)
        let panel = chat.panel
        for _ in 0..<300 where !panel.ready { try await Task.sleep(for: .milliseconds(10)) }
        panel.question.string = "private answer"
        chat.findRelated()
        let sheet = try XCTUnwrap(chat.searchSheet)
        for _ in 0..<300 where sheet.search == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(calls, 0)
        XCTAssertTrue(sheet.selection.isEmpty)
        sheet.check()
        for _ in 0..<300 where sheet.checking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(calls, 1)
        XCTAssertNil(chat.project)
        XCTAssertTrue(sheet.selection.isEmpty)
        let file = try XCTUnwrap(sheet.reasons?.keys.first)
        sheet.selection = [file]
        sheet.add()
        XCTAssertEqual(chat.project?.files.map(\.url), [context.document, file])
        XCTAssertEqual(panel.question.string, "private answer")
        XCTAssertEqual(calls, 1)
    }
}
