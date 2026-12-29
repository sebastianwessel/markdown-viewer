import AppKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class WritingInlineTests: XCTestCase {
    private func fields(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(fields)
    }

    private func hit(_ button: NSButton, in editor: MarkdownWritingTextView) -> Bool {
        let center = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
        return editor.hitTest(button.convert(center, to: editor.superview)) === button
    }

    func testTaskEditsKeepAuthoredFormattingAndScopeInBothEditors() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let editor = writer.editor
        let source = "- [X] ~~Archived~~\n  - [x] **発送**\n\nInstructions\n\n- [ ] Open"
        editor.insertLiteral(source, replacing: NSRange())
        let labels = NSUnionRange((source as NSString).range(of: "Archived"), (source as NSString).range(of: "発送"))
        editor.undoManager?.removeAllActions()
        for live in [true, false] {
            writer.setLive(live)
            editor.setSelectedRange(labels)
            XCTAssertEqual(editor.selectedTasks?.title, writingString("reopenTasks"))
            editor.toggleTask()
            XCTAssertEqual(editor.string, "- [ ] ~~Archived~~\n  - [ ] **発送**\n\nInstructions\n\n- [ ] Open")
            XCTAssertEqual(editor.selectedRange(), labels)
            editor.undoManager?.undo()
            XCTAssertEqual(editor.string, source)
            editor.setSelectedRange(NSRange(location: 0, length: source.utf16.count))
            XCTAssertNil(editor.selectedTasks)
            editor.toggleTask()
            XCTAssertEqual(editor.string, source)
        }
    }

    func testFormattingBarAndMixedChecklistUseTheSameUndoPath() async throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 940, height: 600))
        window.makeKeyAndOrderFront(nil)
        let writer = WritingSessions().show(owner: owner)
        let editor = writer.editor
        let source = "# Field notes\n\n- [ ] Pack kit\n  - [X] Dry run\n> 1. [ ] Check again"
        editor.insertLiteral(source, replacing: NSRange())
        writer.setLive(true)
        editor.undoManager?.removeAllActions()
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(editor))
        let selection = NSUnionRange(
            (source as NSString).range(of: "Pack kit"), (source as NSString).range(of: "Dry run"))
        editor.setSelectedRange(selection)
        editor.showSelectionBar()
        window.contentView?.layoutSubtreeIfNeeded()
        let bar = try XCTUnwrap(editor.selectionBar)
        for label in ["Field notes", "Pack kit", "Dry run", "Check again"] {
            let range = (source as NSString).range(of: label)
            let frame = editor.convert(
                window.convertFromScreen(editor.firstRect(forCharacterRange: range, actualRange: nil)), from: nil)
            XCTAssertFalse(bar.frame.intersects(frame), label)
        }
        let actions = fields(bar).compactMap { $0 as? NSButton }
        for key in ["bold", "italic", "strike", "code", "completeTasks"] {
            let button = try XCTUnwrap(actions.first { $0.toolTip == writingString(key) })
            XCTAssertTrue(hit(button, in: editor), key)
        }
        try await captureExploreWindow(window, named: "task-style")
        try XCTUnwrap(actions.first { $0.toolTip == writingString("strike") }).performClick(nil)
        XCTAssertTrue(editor.string.contains("- [ ] ~~Pack kit~~\n  - [X] ~~Dry run~~"))
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, source)
        editor.setSelectedRange(selection)
        editor.showSelectionBar()
        let updatedBar = try XCTUnwrap(editor.selectionBar)
        let complete = fields(updatedBar).compactMap { $0 as? NSButton }.first {
            $0.toolTip == writingString("completeTasks")
        }
        try XCTUnwrap(complete).performClick(nil)
        XCTAssertTrue(editor.string.contains("- [x] Pack kit\n  - [X] Dry run"))
        XCTAssertTrue(editor.string.contains("> 1. [ ] Check again"))
        XCTAssertEqual(editor.selectedTasks?.title, writingString("reopenTasks"))
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, source)
    }

    func testVisibleControlsUseRealSheetAndUndoInDocument() async throws {
        _ = NSApplication.shared
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Rendering/SVG")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["light.svg", "dark.svg"] {
            try FileManager.default.copyItem(
                at: examples.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
        let file = folder.appendingPathComponent("Field.md")
        let source = """
            # Field notes

            Try `sample()` and `` a`b `` with :rocket: &amp; **bold**.[^lab]

            - [ ] Pack kit
              - [X] Dry run
            > 1. [ ] Check again

            ![First pass](light.svg "Day")

            <picture>
            <source media="(prefers-color-scheme: dark)" srcset="dark.svg">
            <img src="light.svg" alt="Night" width="120">
            </picture>

            End of report.

            [^lab]: Field log
            """
        try Data(source.utf8).write(to: file)
        let owner = try ReaderWindow(url: file)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 940, height: 900))
        window.makeKeyAndOrderFront(nil)
        owner.showDocumentTabs()
        let draft = try MarkdownDraft(contentsOf: file)
        let sessions = WritingSessions()
        owner.onEditMarkdown = { [weak owner] _, selection, source in
            guard let owner else { return }
            sessions.show(draft, selection: draft.selection(selection, in: source), owner: owner)
        }
        let phrases = ["Field notes", "sample()", "Pack kit", "Dry run", "Check again", "End of report."]
        func locations(in view: NSTextView) -> [NSRect] {
            window.contentView?.layoutSubtreeIfNeeded()
            return phrases.map { token in
                view.firstRect(forCharacterRange: (view.string as NSString).range(of: token), actualRange: nil)
            }
        }
        try await captureExploreWindow(window, named: "elements-read")
        let read = locations(in: owner.reader.textView)
        owner.editMarkdown(nil)
        let writer = try XCTUnwrap(owner.writer)
        let editor = writer.editor
        writer.setLive(true)
        func controls() -> [NSButton] {
            editor.applyWritingStyle(.standard)
            window.contentView?.layoutSubtreeIfNeeded()
            editor.displayIfNeeded()
            return editor.subviews.compactMap { $0 as? NSButton }
        }
        let initial = controls()
        try await captureExploreWindow(window, named: "elements-live")
        XCTAssertEqual(editor.string, source)
        XCTAssertFalse(writer.hasChanges)
        let live = locations(in: editor)
        for index in phrases.indices {
            let pixel = 1 / window.backingScaleFactor
            XCTAssertEqual(read[index].minX, live[index].minX, accuracy: pixel, phrases[index])
            XCTAssertEqual(read[index].minY, live[index].minY, accuracy: pixel, phrases[index])
        }
        let day = try XCTUnwrap(initial.first { $0.toolTip == "First pass" })
        let night = try XCTUnwrap(initial.first { $0.toolTip == "Night" })
        XCTAssertNotNil(day.image)
        XCTAssertLessThanOrEqual(day.frame.maxY, night.frame.minY)
        XCTAssertEqual(night.frame.width, 120, accuracy: 1)
        XCTAssertTrue(hit(day, in: editor))
        XCTAssertTrue(hit(night, in: editor))
        night.performClick(nil)
        XCTAssertTrue((editor.string as NSString).substring(with: editor.selectedRange()).hasPrefix("<picture>"))
        editor.setSelectedRange(NSRange())
        for (name, old, new) in [
            ("Pack kit", "[ ] Pack", "[x] Pack"), ("Dry run", "[X] Dry", "[ ] Dry"),
            ("Check again", "[ ] Check", "[x] Check"),
        ] {
            let task = try XCTUnwrap(controls().first { $0.accessibilityLabel() == name }, name)
            XCTAssertTrue(hit(task, in: editor))
            task.performClick(nil)
            XCTAssertEqual(editor.string, source.replacingOccurrences(of: old, with: new))
            editor.undoManager?.undo()
            XCTAssertEqual(editor.string, source)
        }
        let preview = try XCTUnwrap(controls().first { $0.toolTip == "First pass" })
        preview.performClick(nil)
        let panel = try XCTUnwrap(window.attachedSheet)
        let buttons = fields(try XCTUnwrap(panel.contentView)).compactMap { $0 as? NSButton }
        let sheet = try XCTUnwrap(buttons.compactMap { $0.target as? InsertSheet }.first)
        XCTAssertEqual(sheet.label.stringValue, "First pass")
        XCTAssertEqual(sheet.address.stringValue, "light.svg")
        XCTAssertEqual(sheet.linkTitle.stringValue, "Day")
        sheet.label.stringValue = "Updated"
        sheet.confirm.performClick(nil)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while (window.attachedSheet != nil || editor.string == source) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(editor.string, source.replacingOccurrences(of: "First pass", with: "Updated"))
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, source)
        writer.setLive(false)
        XCTAssertFalse(controls().contains { $0.toolTip == "First pass" || $0.accessibilityLabel() == "Pack kit" })
        XCTAssertEqual(try Data(contentsOf: file), Data(source.utf8))
    }
}

extension WritingInlineTests {
    func testMediaBoundariesRevealingAndRebasing() throws {
        _ = NSApplication.shared
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Rendering/SVG")
        let editor = MarkdownWritingTextView(frame: NSRect(x: 0, y: 0, width: 580, height: 980))
        editor.configureWriting()
        let source = """
            [![Follow](light.svg)](https://example.org)
            ![](dark.svg)
            ![Missing](unknown.png)

            ![Reused][id]

            [id]: light.svg

            - [ ] Follow up

            `![Code](light.svg)`

            ```markdown
            - [x] Example
            ![Example](dark.svg)
            ```

            <script><img src="dark.svg"></script>
            """
        editor.string = source
        editor.setSelectedRange(NSRange())
        editor.applyWritingStyle(.standard)
        let text = try XCTUnwrap(editor.textStorage)
        func span(_ value: String) -> NSRange { text.mutableString.range(of: value) }
        func artwork(_ value: String) -> WritingIllustration? {
            text.attribute(WritingIllustration.key, at: span(value).location, effectiveRange: nil)
                as? WritingIllustration
        }
        XCTAssertNil(artwork("Follow"))
        editor.documentURL = examples.appendingPathComponent("draft.md")
        editor.applyWritingStyle(.standard)
        let linked = try XCTUnwrap(artwork("Follow"))
        XCTAssertEqual(linked.source, "![Follow](light.svg)")
        XCTAssertTrue(linked.editable)
        XCTAssertNotNil(linked.resolvedImage)
        XCTAssertNotNil(artwork("![]")?.resolvedImage)
        XCTAssertNil(artwork("Missing")?.resolvedImage)
        XCTAssertEqual(artwork("Reused")?.editable, false)
        XCTAssertNotNil(artwork("Reused")?.resolvedImage)
        for literal in ["Code", "![Example]", "<img", "[id]:"] {
            XCTAssertNil(artwork(literal), literal)
        }
        XCTAssertNil(text.attribute(MarkdownWritingStyle.taskState, at: span("[x]").location + 1, effectiveRange: nil))
        for token in [linked.source, "- [ ] "] {
            let start = span(token).location
            editor.setSelectedRange(NSRange(location: start + 1, length: 0))
            editor.applyWritingStyle(.standard)
            XCTAssertNil(text.attribute(.kern, at: start, effectiveRange: nil))
            text.enumerateAttribute(.font, in: span(token)) { font, _, _ in
                XCTAssertGreaterThan((font as? NSFont)?.pointSize ?? 0, 1)
            }
        }
        editor.setSelectedRange(NSRange())
        editor.applyWritingStyle(.standard)
        XCTAssertNotNil(text.attribute(.kern, at: span(linked.source).location, effectiveRange: nil))
        editor.documentURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("draft.md")
        editor.applyWritingStyle(.standard)
        XCTAssertNil(artwork("Follow")?.resolvedImage)
        XCTAssertEqual(editor.string, source)
    }
}
