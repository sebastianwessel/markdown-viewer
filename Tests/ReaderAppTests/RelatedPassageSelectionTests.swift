import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class RelatedPassageSelectionTests: XCTestCase {
    func testLookupKeepsExactOccurrenceWhenSelectionMovesBeforeAdding() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit popovers require a desktop session.")
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let doc = root.appendingPathComponent("main.md")
        let source = "🔋 Charge **above 2%**.\n\nRollback **above 2%**.\n\n[Rule](rule.md)"
        try Data(source.utf8).write(to: doc)
        try Data("Rollback above 2%.".utf8).write(to: root.appendingPathComponent("rule.md"))
        let owner = try ReaderWindow(root: root, document: doc)
        defer { owner.close() }
        #if !APP_STORE
            try prepareExploreProvider(owner)
            owner.relatedPassages.chatServices.confirm = { _, _ in .cancel }
        #endif
        owner.showWindow(nil)
        owner.window?.contentView?.layoutSubtreeIfNeeded()
        let text = owner.reader.textView
        let phrase = "above 2%"
        let original = (text.string as NSString).range(of: phrase, options: .backwards)
        text.setSelectedRange(original)
        try XCTUnwrap(owner.relatedPassages.selectionAction()).perform()
        let list = try XCTUnwrap(owner.relatedPassages.list)
        for _ in 0..<300 where list.rows.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let selected = try XCTUnwrap(list.rows.first)
        XCTAssertEqual(selected.reason, .selection)
        let sentence = "Rollback **above 2%**."
        XCTAssertEqual(selected.range, (source as NSString).range(of: sentence))
        XCTAssertEqual(selected.quote, sentence)
        XCTAssertEqual(owner.captureExploreAnchor()?.range, (source as NSString).range(of: phrase, options: .backwards))

        #if !APP_STORE
            // The text is identical at both positions, but the topic changed during validation.
            let scope = list.selected
            text.setSelectedRange((text.string as NSString).range(of: phrase))
            for _ in 0..<300 where owner.relatedPassages.chat == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(owner.relatedPassages.list === list)
            let project = try XCTUnwrap(owner.relatedPassages.chat?.assistant.project)
            XCTAssertEqual(project.files.count, 1 + scope.count)
            XCTAssertEqual(project.files.first?.excerpt, selected.range)
            XCTAssertEqual(project.highlight, phrase)
            XCTAssertEqual(project.firstPassage, sentence)
            XCTAssertFalse(project.source.contains("Charge"))
            XCTAssertNil(owner.activeAssistant)
        #endif
        text.setSelectedRange((text.string as NSString).range(of: phrase))
        XCTAssertNotEqual(text.selectedRange(), original)
        try XCTUnwrap(list.returnToPin)()
        XCTAssertEqual(text.selectedRange(), original)
    }
}
