import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class MarkdownWritingTableTests: XCTestCase {
    func testLiveTableLayoutAndResizing() throws {
        _ = NSApplication.shared
        let source = """
            | Directory | Contents |
            | --- | --- |
            | `Sources/` | AppKit application, shared rendering, review helper and Finder preview |
            | `Tests/` | Rendering and application tests |
            | `Examples/` | Sample Markdown and media |
            | `docs/` | End-user documentation |
            | `specs/` | Product requirements, design and verification |
            | `scripts/` | Build and verification scripts |
            """
        let frame = NSRect(x: 0, y: 0, width: 780, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let editor = MarkdownWritingTextView(frame: frame)
        window.contentView = editor
        editor.isRichText = false
        editor.allowsUndo = true
        editor.string = source
        editor.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
        let style = MarkdownWritingStyle()
        let manager = try XCTUnwrap(editor.layoutManager)
        let container = try XCTUnwrap(editor.textContainer)
        let storage = try XCTUnwrap(editor.textStorage)
        func rect(_ token: String) -> NSRect {
            let position = storage.mutableString.range(of: token)
            let glyph = manager.glyphRange(
                forCharacterRange: NSRange(location: position.location, length: 1), actualCharacterRange: nil)
            return manager.boundingRect(forGlyphRange: glyph, in: container)
        }
        style.apply(to: editor, selection: editor.selectedRange(), live: true, textSize: .standard)
        for width in [780, 300, 180, 780] {
            window.setContentSize(NSSize(width: width, height: 600))
            window.contentView?.layoutSubtreeIfNeeded()
            style.resizeTables(in: editor)
            manager.ensureLayout(for: container)
            if width == 180 {
                XCTAssertNotEqual(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .clear)
                continue
            }
            XCTAssertEqual(rect("AppKit").minX, rect("Contents").minX, accuracy: 1)
            XCTAssertEqual(rect("Sample").minX, rect("Contents").minX, accuracy: 1)
            XCTAssertEqual(rect("Build").minX, rect("Contents").minX, accuracy: 1)
            if width == 300 {
                XCTAssertGreaterThan(rect("preview").minY, rect("AppKit").minY)
                XCTAssertGreaterThanOrEqual(rect("preview").minX, rect("Contents").minX - 1)
            }
        }
        XCTAssertEqual(Array(editor.string.utf8), Array(source.utf8))
    }

    func testLiveTableEditingUndoAndKeyboardNavigation() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let editor = writer.editor
        let source =
            "Before 🧭\n\n| Directory | Contents |\n| --- | --- |\n| `a\\|b` | [Link](a.md) |\n|  | Example |\n\nLast"
        editor.insertLiteral(source, replacing: NSRange())
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        let storage = try XCTUnwrap(editor.textStorage)
        let text = source as NSString
        let pipe = text.range(of: "| Directory")
        let marker = text.range(of: "---")
        let code = text.range(of: "`a\\|b`")
        let link = text.range(of: "[Link](a.md)")
        func color(at location: Int) -> NSColor? {
            storage.attribute(.foregroundColor, at: location, effectiveRange: nil) as? NSColor
        }
        XCTAssertEqual(color(at: pipe.location), .clear)
        XCTAssertEqual(color(at: marker.location), .clear)
        XCTAssertEqual(color(at: code.location), .clear)
        XCTAssertEqual(color(at: code.location + 2), .clear)
        XCTAssertEqual(color(at: link.location + 1), .linkColor)
        editor.setSelectedRange(text.range(of: "Directory"))
        editor.insertBacktab(nil)
        XCTAssertEqual(editor.selectedRange(), text.range(of: "Example"))
        editor.insertTab(nil)
        XCTAssertEqual(editor.selectedRange(), text.range(of: "Directory"))
        editor.setSelectedRange(text.range(of: "Contents"))
        editor.insertTab(nil)
        XCTAssertEqual(editor.selectedRange(), code)
        let input = MarkdownWritingInput(source: source, selection: editor.selectedRange())
        let table = try XCTUnwrap(input.enclosingObject(.table))
        XCTAssertEqual(MarkdownInsertTable.selected(text.substring(with: table))?.cells[1].first, "`a|b`")
        editor.insertTab(nil)
        XCTAssertEqual(editor.selectedRange(), link)
        editor.insertTab(nil)
        XCTAssertEqual(editor.selectedRange().length, 0)
        editor.insertBacktab(nil)
        XCTAssertEqual(editor.selectedRange(), link)
        editor.insertBacktab(nil)
        XCTAssertEqual(editor.selectedRange(), code)
        editor.insertText("A much longer value", replacementRange: editor.selectedRange())
        XCTAssertTrue(editor.string.contains("| A much longer value | [Link](a.md) |"))
        XCTAssertEqual(color(at: pipe.location), .clear)
        let undo = try XCTUnwrap(editor.undoManager)
        undo.undo()
        XCTAssertEqual(Array(editor.string.utf8), Array(source.utf8))
        editor.setSelectedRange(NSRange(location: marker.location + 2, length: 0))
        XCTAssertNotEqual(color(at: marker.location), .clear)
        editor.setSelectedRange(NSRange(location: link.location + 1, length: 0))
        XCTAssertEqual(color(at: marker.location), .clear)
        writer.setLive(false)
        XCTAssertNotEqual(color(at: pipe.location), .clear)
        XCTAssertNotEqual(color(at: marker.location), .clear)
        XCTAssertFalse(MarkdownWritingTable.move(in: editor, backwards: false))
        writer.setLive(true)
        XCTAssertEqual(Array(editor.string.utf8), Array(source.utf8))
    }

    func testGridNeverExpandsASelectionAcrossTables() {
        let source = "|A|B|\n|---|---|\n|C|D|\n\n|X|Y|\n|---|---|\n|1|2|"
        let selection = (source as NSString).range(of: "D|\n\n|X")
        let input = MarkdownWritingInput(source: source, selection: selection)
        XCTAssertNil(input.enclosingObject(.table))
        XCTAssertNil(MarkdownInsertTable.selected(source))
    }

    func testInsertBlankGridFocusNavigationTypingAndUndo() throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a logged-in macOS desktop.")
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let host = try XCTUnwrap(writer.host)
        let editor = writer.editor
        let intro = "Notes 🧭"
        editor.insertLiteral(intro, replacing: NSRange())
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        writer.insert(.table)
        let panel = try XCTUnwrap(host.attachedSheet)
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let buttons = views(try XCTUnwrap(panel.contentView)).compactMap { $0 as? NSButton }
        try XCTUnwrap(buttons.first { $0.title == insertString("Insert") }).performClick(nil)
        for _ in 0..<100 where host.attachedSheet != nil || editor.string == intro {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        // Start a new event for typing after the sheet's insertion undo group.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        let prefix = intro + "\n\n"
        let source = prefix + "|  |  |  |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |\n"
        guard editor.string == source else { return XCTFail("The blank grid was not inserted as expected.") }
        let first = NSRange(location: prefix.utf16.count + 3, length: 0)
        XCTAssertEqual(editor.selectedRange(), first)
        let advance = editor.textStorage?.attribute(.kern, at: first.location, effectiveRange: nil) as? CGFloat
        let width = try XCTUnwrap(editor.textContainer).size.width
        XCTAssertEqual(try XCTUnwrap(advance), width / 3, accuracy: 3)
        for _ in 0..<9 { editor.insertTab(nil) }
        XCTAssertEqual(editor.selectedRange(), first)
        editor.insertBacktab(nil)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: source.utf16.count - 2, length: 0))
        XCTAssertEqual(editor.string, source)
        editor.insertText("Last", replacementRange: editor.selectedRange())
        XCTAssertTrue(editor.string.hasSuffix("|  Last|\n"))
        let undo = try XCTUnwrap(editor.undoManager)
        undo.undo()
        XCTAssertEqual(editor.string, source)
        editor.setSelectedRange(first)
        editor.insertTab(nil)
        XCTAssertEqual(editor.selectedRange().location, first.location + 3)
        writer.setLive(false)
        XCTAssertFalse(MarkdownWritingTable.move(in: editor, backwards: false))
        XCTAssertEqual(editor.string, source)
        undo.undo()
        XCTAssertEqual(editor.string, intro)
    }

    func testInsertedTableStaysSeparateFromAdjacentText() throws {
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a logged-in macOS desktop.")
        _ = NSApplication.shared
        let table = "|  |  |  |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |"
        let existing = "Above\n| A | B |\n| --- | --- |\n| 1 | 2 |"
        for (source, caret, expected) in [
            ("Above\n\nHello", 6, "Above\n\n\(table)\n\nHello"),
            ("\nHello", 0, table + "\n\nHello"), ("Above\n\n\n\nHello", 7, "Above\n\n\(table)\n\nHello"),
            (existing, 8, existing),
        ] {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let editor = MarkdownWritingTextView(frame: window.frame)
            window.contentView = editor
            editor.string = source
            editor.setSelectedRange(NSRange(location: caret, length: 0))
            window.orderFront(nil)
            editor.presentInsert(.table, in: window, replacing: nil) { true }
            let panel = try XCTUnwrap(window.attachedSheet)
            func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
            let buttons = views(try XCTUnwrap(panel.contentView)).compactMap { $0 as? NSButton }
            let titles = [insertString("Insert"), insertString("Apply")]
            try XCTUnwrap(buttons.first { titles.contains($0.title) }).performClick(nil)
            for _ in 0..<100 where window.attachedSheet != nil {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            XCTAssertEqual(editor.string, expected)
        }
    }

    func testCompactEmptyTableHonorsFencesAndCRLF() throws {
        _ = NSApplication.shared
        let editor = MarkdownWritingTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        let grid = "|||\r\n|:---|---:|\r\n|||"
        let source = "~~~\r\n\(grid)\r\n~~~\r\n\r\n\(grid)"
        editor.string = source
        let style = MarkdownWritingStyle()
        style.apply(to: editor, selection: editor.selectedRange(), live: true, textSize: .standard)
        let storage = try XCTUnwrap(editor.textStorage)
        for (options, expected) in [(NSString.CompareOptions(), false), (.backwards, true)] {
            let start = storage.mutableString.range(of: grid, options: options).location
            editor.setSelectedRange(NSRange(location: start + 1, length: 0))
            let ink = storage.attribute(.foregroundColor, at: start, effectiveRange: nil) as? NSColor
            XCTAssertEqual(ink == .clear, expected)
            XCTAssertEqual(MarkdownWritingTable.move(in: editor, backwards: false), expected)
        }
        XCTAssertEqual(Array(editor.string.utf8), Array(source.utf8))
    }

    func testIncompleteRowsAndFencedTablesStayEditable() throws {
        _ = NSApplication.shared
        let editor = MarkdownWritingTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        let source = "A|B\r\n---|---\r\nC|D|Extra\r\n\r\n```\r\n| X | Y |\r\n| --- | --- |\r\n| 1 | 2 |\r\n```"
        editor.string = source
        let style = MarkdownWritingStyle()
        let storage = try XCTUnwrap(editor.textStorage)
        let text = storage.mutableString
        style.apply(to: editor, selection: editor.selectedRange(), live: true, textSize: .standard)
        XCTAssertNotEqual(
            storage.attribute(.foregroundColor, at: text.range(of: "Extra").location, effectiveRange: nil) as? NSColor,
            .clear)
        editor.setSelectedRange(text.range(of: "X"))
        XCTAssertFalse(MarkdownWritingTable.move(in: editor, backwards: false))
        storage.replaceCharacters(in: text.range(of: "|Extra"), with: "")
        style.apply(to: editor, selection: editor.selectedRange(), live: true, textSize: .standard)
        XCTAssertEqual(storage.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor, .clear)
        storage.replaceCharacters(in: text.range(of: "---|---"), with: "bad")
        style.apply(to: editor, selection: editor.selectedRange(), live: true, textSize: .standard)
        XCTAssertNotEqual(storage.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor, .clear)
    }
}
