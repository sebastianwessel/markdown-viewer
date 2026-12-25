import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ExploreAnchorTests: XCTestCase {
    func testSentenceContextKeepsBoundariesAndOriginalUnicodeOffsets() {
        func excerpt(_ text: String, _ focus: String) -> String {
            let source = text as NSString
            let selection = source.range(of: focus)
            return source.substring(with: ExploreAnchor.context(for: selection, in: text))
        }
        XCTAssertEqual(
            excerpt("🌿 Erst prüfen. Die Frist endet um 17 Uhr. Intern bleiben.", "endet um"),
            "Die Frist endet um 17 Uhr.")
        XCTAssertEqual(excerpt("開店は朝です。閉店は午後です。次の文。", "閉店"), "閉店は午後です。")
        XCTAssertEqual(
            excerpt("Private. Set the request timeout to 30. Next.", "timeout to 30"),
            "Set the request timeout to 30.")
        XCTAssertEqual(excerpt("See [private](hidden) first.", "private"), "private")
        XCTAssertEqual(excerpt("| Secret | Open |", "Open"), "Open")
        XCTAssertEqual(excerpt("First. Second. Third.", "First. Second."), "First. Second.")
        XCTAssertEqual(excerpt("Left\nRight", "ft\nRi"), "ft\nRi")
    }

    private func project(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        for (file, source) in files {
            try Data(source.utf8).write(to: root.appendingPathComponent(file))
        }
        return root
    }

    func testSupplementaryEvidenceDoesNotDisplacePrimaryResultsOrRepeatQuotes() throws {
        let subject = "harvest_window"
        let source = "Choose the harvest_window setting."
        let details = """
            🍇 harvest_window = Thursday
            harvest_window = Friday
            harvest_window = Friday
            harvest_window = Saturday
            harvest_window = Sunday
            unrelated settings
            """
        let root = try project(["decision.md": source, "orchard.md": details, "fallow.md": "harvest_window = unset"])
        let url = root.appendingPathComponent("decision.md")
        let first = try RelatedPassageIndex.scan(root: root, document: url, source: source, focus: subject)
        let expanded = try RelatedPassageIndex.scan(
            root: root, document: url, source: source, focus: subject, previous: first.library, includeAdditional: true)
        XCTAssertEqual(first.matches.count, 2)
        XCTAssertEqual(expanded.matches.prefix(2).map(\.url), first.matches.map(\.url))
        let quotes = expanded.matches.filter { $0.url.lastPathComponent == "orchard.md" }
        XCTAssertEqual(quotes.count, 3)
        XCTAssertEqual(Set(quotes.map(\.quote)).count, 3)
        for passage in quotes {
            XCTAssertTrue(passage.quote.contains(subject))
            XCTAssertEqual((details as NSString).substring(with: passage.range), passage.quote)
        }
    }

    func testDraftReadAndCompareExploreOnlyVisibleCurrentSelections() throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit requires a desktop session.")
        _ = NSApplication.shared
        let saved = "# Staffing\n\nLast Monday.\n"
        let root = try project(["shift.md": saved])
        let url = root.appendingPathComponent("shift.md")
        let owner = try ReaderWindow(root: root, document: url)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setContentSize(NSSize(width: 1280, height: 720))
        owner.showWindow(nil)
        let sessions = WritingSessions()
        let writer = try sessions.show(MarkdownDraft(contentsOf: url), owner: owner)
        let phrase = "Next Friday"
        XCTAssertTrue(
            writer.editor.insertLiteral("**Next Friday**.", replacing: (saved as NSString).range(of: "Last Monday.")))
        writer.editor.setSelectedRange(NSRange(location: 2, length: 8))
        var oldAction: (() -> Void)?
        for mode in [ReaderDocumentMode.read, .compare] {
            owner.showDraftMode(mode)
            XCTAssertEqual(writer.mode, mode)
            window.contentView?.layoutSubtreeIfNeeded()
            let visible = writer.visibleText
            XCTAssertTrue(window.makeFirstResponder(visible))
            let occurrence = (visible.string as NSString).range(of: phrase)
            guard occurrence.location != NSNotFound else { return XCTFail("Missing rendered draft") }
            visible.setSelectedRange(occurrence)
            oldAction?()
            XCTAssertFalse(owner.exploreActive)
            oldAction = try XCTUnwrap(owner.relatedPassages.selectionAction()).perform
            let pin = try XCTUnwrap(owner.captureExploreAnchor())
            XCTAssertTrue(pin.isDraft)
            XCTAssertEqual(pin.source, writer.editor.string)
            XCTAssertEqual(pin.saved, saved)
            XCTAssertEqual((pin.source as NSString).substring(with: pin.range), phrase)
            visible.setSelectedRange(NSRange())
            XCTAssertNil(owner.captureExploreAnchor())
            XCTAssertTrue(owner.restoreExploreAnchor(pin))
            XCTAssertEqual(writer.mode, mode)
            XCTAssertEqual(visible.selectedRange(), occurrence)
            if mode == .compare {
                func readers(_ view: NSView) -> [ReaderView] {
                    if let reader = view as? ReaderView { return [reader] }
                    return view.subviews.flatMap(readers)
                }
                let comparison = try XCTUnwrap(writer.presentation?.view)
                let previous = try XCTUnwrap(
                    readers(comparison).first {
                        $0 !== writer.draftSurface && !$0.isHiddenOrHasHiddenAncestor
                            && $0.textView.string.contains("Last Monday.")
                    })
                XCTAssertTrue(window.makeFirstResponder(previous.textView))
                XCTAssertTrue(writer.isViewingBaseline)
                XCTAssertNil(owner.captureExploreAnchor())
                XCTAssertNil(owner.relatedPassages.selectionAction())
            }
        }
        writer.showEditor()
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(try Data(contentsOf: url), Data(saved.utf8))
        XCTAssertNil(window.attachedSheet)
    }

    func testReadAndEditorPinExactOccurrenceAcrossFocusModeAndRevisionChanges() async throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "AppKit requires a desktop session.")
        _ = NSApplication.shared
        let phrase = "équipe 🛰"
        let source = "\u{feff}# Réunion\r\n\r\nUne **\(phrase)**.\r\n\r\nUne autre **\(phrase)**.\r\n"
        let root = try project(["agenda.md": source])
        let url = root.appendingPathComponent("agenda.md")
        let owner = try ReaderWindow(root: root, document: url)
        defer { owner.close() }
        let sessions = WritingSessions()
        owner.onEditMarkdown = { [weak owner] url, range, source in
            if let owner { sessions.edit(url, selection: range, source: source, owner: owner) }
        }
        let window = try XCTUnwrap(owner.window)
        window.setContentSize(NSSize(width: 1024, height: 640))
        owner.showWindow(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let text = owner.reader.textView
        let second = (text.string as NSString).range(of: phrase, options: .backwards)
        text.setSelectedRange(second)
        let read = try XCTUnwrap(owner.captureExploreAnchor())
        XCTAssertEqual(read.range, (read.source as NSString).range(of: phrase, options: .backwards))
        text.setSelectedRange(NSRange())
        XCTAssertNil(owner.captureExploreAnchor())
        XCTAssertTrue(owner.restoreExploreAnchor(read))
        XCTAssertEqual(text.selectedRange(), second)
        owner.editMarkdown(nil)
        for _ in 0..<200 where owner.writer == nil { try await Task.sleep(for: .milliseconds(20)) }
        let editor = try XCTUnwrap(owner.writer?.editor)
        XCTAssertTrue(owner.exploreAnchorIsCurrent(read))
        XCTAssertTrue(window.makeFirstResponder(editor))
        let draftRange = (editor.string as NSString).range(of: phrase, options: .backwards)
        editor.setSelectedRange(draftRange)
        let clean = try XCTUnwrap(owner.captureExploreAnchor())
        XCTAssertEqual(clean.range, draftRange)
        XCTAssertNotEqual(clean.range, read.range)
        XCTAssertEqual(clean.saved, editor.string)
        editor.showExploreAction()
        try await captureExploreWindow(window, named: "editor-selection")
        XCTAssertNotNil(editor.exploreAction)
        editor.setSelectedRange(NSRange())
        XCTAssertNil(editor.exploreAction)
        editor.insertText("!", replacementRange: NSRange())
        XCTAssertFalse(owner.exploreAnchorIsCurrent(clean))
        XCTAssertFalse(owner.restoreExploreAnchor(read))
        editor.setSelectedRange((editor.string as NSString).range(of: phrase, options: .backwards))
        let modified = try XCTUnwrap(owner.captureExploreAnchor())
        XCTAssertNotEqual(modified.source, modified.saved)
        editor.setSelectedRange(NSRange())
        XCTAssertTrue(owner.restoreExploreAnchor(modified))
        XCTAssertEqual(editor.selectedRange(), modified.range)
        editor.insertText("", replacementRange: NSRange(location: 0, length: 1))
        XCTAssertFalse(owner.exploreAnchorIsCurrent(modified))
        XCTAssertTrue(owner.restoreExploreAnchor(read))
        XCTAssertNil(owner.writer)
        XCTAssertTrue(owner.exploreAnchorIsCurrent(clean))
        XCTAssertTrue(owner.restoreExploreAnchor(clean))
        for _ in 0..<200 where owner.writer == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(owner.writer?.editor.selectedRange(), draftRange)
    }
}
