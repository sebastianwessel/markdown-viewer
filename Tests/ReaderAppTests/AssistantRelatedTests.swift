import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class AssistantRelatedTests: XCTestCase {
    private func sample(_ source: String) throws -> AssistantRelatedContext {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let document = root.appendingPathComponent("product/current.md")
        try FileManager.default.createDirectory(
            at: document.deletingLastPathComponent(), withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        try Data(source.utf8).write(to: document)
        return AssistantRelatedContext(document: document, source: source, root: root, included: [document])
    }

    func testAtlasOffersSettingsWithoutAddingItOrSendingADraft() async throws {
        _ = NSApplication.shared
        let atlas = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
        let current = atlas.appendingPathComponent("product/clarity.md")
        let settings = atlas.appendingPathComponent("product/settings.md")
        let source = try String(contentsOf: current, encoding: .utf8)
        let panel = AssistantPanel(document: current)
        defer { panel.close() }
        panel.setContentSize(NSSize(width: 336, height: 465))
        panel.replyBanner.isHidden = false
        panel.replyTitle.stringValue = "What unit should the timeout use?"
        panel.question.string = "30 seconds"
        var included: [URL] = []
        let related = panel.related
        related.onInclude = { urls, _ in
            included = urls
            return true
        }
        related.update(document: current, source: source, root: nil, included: [current], enabled: true)
        for _ in 0..<120 where related.isHidden { try await Task.sleep(for: .milliseconds(10)) }
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(related.isHidden)
        XCTAssertTrue(included.isEmpty)
        let button = try XCTUnwrap(related.arrangedSubviews.first as? NSButton)
        XCTAssertTrue(button.title.contains("settings.md"))
        XCTAssertTrue(button.toolTip?.contains("clarity.md") == true)
        XCTAssertFalse(button.visibleRect.isEmpty)
        XCTAssertGreaterThanOrEqual(panel.question.visibleRect.height, try XCTUnwrap(panel.question.font).pointSize)
        XCTAssertFalse(
            button.convert(button.bounds, to: nil).intersects(
                panel.question.convert(panel.question.visibleRect, to: nil)))
        button.performClick(nil)
        for _ in 0..<300 where included.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(included, [settings])
        XCTAssertEqual(panel.question.string, "30 seconds")
        related.update(document: current, source: source, root: nil, included: [current, settings], enabled: true)
        XCTAssertFalse(related.accepts([settings]))
        related.update(document: current, source: nil, root: nil, included: [current], enabled: true)
        XCTAssertTrue(related.isHidden)
        XCTAssertFalse(related.add([settings]))
    }

    #if !APP_STORE
        func testLinkClickRejectsNewIgnoreRuleOrNestedCheckoutWithoutChangingDropScope() async throws {
            _ = NSApplication.shared
            for ignore in [true, false] {
                let context = try sample("[policy](../ops/rule.md)")
                let file = context.root.appendingPathComponent("ops/rule.md")
                let folder = file.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                try Data("Policy".utf8).write(to: file)
                _ = try GitInspection().run(["init", "--quiet", "--template="], in: context.root)
                let inventory = try AssistantProjectSearch.inventory(context.root, limitingTo: [file])
                XCTAssertEqual(inventory, [file.standardizedFileURL.path])
                let row = AssistantRelatedFiles(frame: .zero)
                row.onInclude = { _, _ in
                    XCTFail("No longer eligible")
                    return false
                }
                row.update(
                    document: context.document, source: context.source, root: context.root, included: context.included,
                    enabled: true)
                for _ in 0..<300 where row.options.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertEqual(row.options, [file])
                if ignore {
                    try Data("ops/\n".utf8).write(to: context.root.appendingPathComponent(".gitignore"))
                } else {
                    _ = try GitInspection().run(["init", "--quiet", "--template="], in: folder)
                }
                try XCTUnwrap(row.arrangedSubviews.first as? NSButton).performClick(nil)
                for _ in 0..<300 where !row.options.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertTrue(row.options.isEmpty)
                XCTAssertTrue(row.accepts([file]))
                let refreshed = await context.suggestions()
                XCTAssertTrue(refreshed.isEmpty)
            }
        }
    #endif

    func testAnalysisDoesNotRestoreLinkedFilesExcludedFromScan() async throws {
        _ = NSApplication.shared
        let context = try sample("Set ATLAS_TIMEOUT on the gateway. [Old](old.md)")
        let invalid = context.root.appendingPathComponent("product/old.md")
        try Data([0xff]).write(to: invalid)
        let policy = context.root.appendingPathComponent("policy.md")
        try Data("Set ATLAS_TIMEOUT on the gateway.".utf8).write(to: policy)
        let links = await context.suggestions()
        XCTAssertEqual(links, [invalid])
        let row = AssistantRelatedFiles(frame: .zero)
        row.update(
            document: context.document, source: context.source, root: context.root, included: context.included,
            enabled: true, analysis: UUID())
        for _ in 0..<300 where !row.options.contains(policy) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(row.options, [policy])
        row.clearRecommendations()
        XCTAssertTrue(row.options.isEmpty)
    }

    func testMarkdownLinksAreBoundedToTheCurrentRootAndNeverFollowSymlinks() async throws {
        let context = try sample(
            """
            [link](../settings.md#limits) [again](../settings.md) [über][2] [self](current.md)
            [sibling](settings.md) [escape](../../settings.md) [encoded](%2e%2e/%2e%2e/settings.md)
            [web](https://example.test/settings.md) [absolute](/settings.md) [bad](//host/settings.md)
            [hidden](.private/secret.md) [loop](redirect/settings.md) [symlink](alias.md) [missing](lost.md)
            `[code](example.md)` ![image](example.md)
            ```
            [sample](example.md)
            ```

            [2]: next%20step.md
            """)
        let directory = context.document.deletingLastPathComponent()
        let settings = context.root.appendingPathComponent("settings.md")
        let sibling = directory.appendingPathComponent("settings.md")
        let next = directory.appendingPathComponent("next step.md")
        let hidden = directory.appendingPathComponent(".private/secret.md")
        try FileManager.default.createDirectory(
            at: hidden.deletingLastPathComponent(), withIntermediateDirectories: true)
        for url in [settings, sibling, next, hidden, directory.appendingPathComponent("example.md")] {
            try Data("test".utf8).write(to: url)
        }
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("redirect"), withDestinationURL: context.root)
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("alias.md"), withDestinationURL: settings)
        let suggestions = await context.suggestions()
        XCTAssertEqual(suggestions, [settings, next, sibling])
        XCTAssertNotEqual(context.label(settings), context.label(sibling))
    }

    func testDropKeepsFilesTogetherRevalidatesAndRejectsUnsupportedScopes() throws {
        _ = NSApplication.shared
        let context = try sample("[related](../other.md)")
        let other = context.root.appendingPathComponent("other.md")
        let extra = context.root.appendingPathComponent("extra.md")
        for file in [other, extra] { try Data("test".utf8).write(to: file) }
        let panel = AssistantPanel(document: context.document)
        defer { panel.close() }
        var accepted = [[URL]]()
        let row = panel.related
        row.onInclude = { urls, _ in
            accepted.append(urls)
            return true
        }
        func allow(_ enabled: Bool) {
            row.update(
                document: context.document, source: context.source, root: context.root, included: context.included,
                enabled: enabled)
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("normal draft text", forType: .string)
        XCTAssertNil(panel.question.files(in: board))
        board.clearContents()
        XCTAssertTrue(board.writeObjects([other as NSURL, extra as NSURL]))
        let dropped = try XCTUnwrap(panel.question.files(in: board))
        XCTAssertEqual(dropped, [other, extra])
        allow(false)
        XCTAssertFalse(row.add(dropped))
        allow(true)
        XCTAssertFalse(row.add([other, other]))
        XCTAssertFalse(row.add([URL(string: "file://host" + other.path)!]))
        XCTAssertFalse(row.add([URL(string: other.absoluteString + "#part")!]))
        let outside = AssistantRelatedContext(
            document: context.document, source: context.source, root: context.document.deletingLastPathComponent(),
            included: context.included)
        XCTAssertFalse(outside.accepts(dropped))
        XCTAssertFalse(row.add([other, other.appendingPathExtension("txt")]))
        XCTAssertTrue(panel.question.registeredDraggedTypes.contains(.fileURL))
        XCTAssertEqual(panel.question.preview(board, actions: .move), [])
        XCTAssertEqual(panel.question.preview(board, actions: .copy), .copy)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([extra as NSURL]))
        XCTAssertFalse(panel.question.acceptDrop(board, actions: .copy))
        board.clearContents()
        XCTAssertTrue(board.writeObjects([other as NSURL, extra as NSURL]))
        XCTAssertEqual(panel.question.preview(board, actions: .copy), .copy)
        XCTAssertTrue(panel.question.acceptDrop(board, actions: .copy))
        try Data(repeating: 65, count: 512 * 1024).write(to: extra)
        XCTAssertFalse(row.add(dropped))
        try FileManager.default.removeItem(at: extra)
        try FileManager.default.createSymbolicLink(at: extra, withDestinationURL: other)
        XCTAssertFalse(row.add(dropped))
        XCTAssertEqual(accepted, [[other, extra]])
    }
}
