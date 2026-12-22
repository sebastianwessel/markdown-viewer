import AppKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class MarkdownWritingExtrasTests: XCTestCase {
    private typealias Format = MarkdownWritingTextView.Format

    private func transform(
        _ format: Format, _ source: String, selecting text: String? = nil, slash: Bool = false
    ) throws -> (result: String, selected: String) {
        let raw = source as NSString
        let range = text.map { raw.range(of: $0) } ?? NSRange(location: raw.length, length: 0)
        let input = MarkdownWritingInput(source: source, selection: range)
        let change = try XCTUnwrap(input.extraEdit(format, replacingCommand: slash))
        let result = raw.replacingCharacters(in: change.range, with: change.text)
        let focus = try XCTUnwrap(Range(change.selection, in: result))
        return (result, String(result[focus]))
    }

    func testFootnoteReservesUnresolvedLabelsAndMapsBackToTheOriginalReference() throws {
        let source = "Read 🦊 now. An unresolved note[^1].\r\n\r\n[^3]: Existing.\r\n"
        let edit = try transform(.footnote, source, selecting: "🦊 ")
        let placeholder = writingString("footnoteText")
        let expected = source.replacingOccurrences(of: "🦊", with: "🦊[^2]") + "\r\n[^2]: " + placeholder + "\r\n"
        XCTAssertEqual(edit.result, expected)
        XCTAssertEqual(edit.selected, placeholder)
        let doc = try MarkdownDocument(source: edit.result, directory: FileManager.default.temporaryDirectory)
        let reference = try XCTUnwrap(doc.destinations["footnote:1:ref:1"])
        XCTAssertEqual(doc.sourceRange(for: reference), (expected as NSString).range(of: "[^2]"))
        XCTAssertTrue(doc.text.string.contains(placeholder))
        XCTAssertTrue(doc.text.string.contains("[^1]"))
    }

    func testDetailsPreservesSelectedMarkdownAndSurroundingProse() throws {
        let edit = try transform(.details, "Start\n**Check** 🧭\nFinish", selecting: "**Check** 🧭")
        let title = writingString("detailsSummary")
        XCTAssertEqual(edit.selected, title)
        XCTAssertEqual(
            edit.result, "Start\n\n<details>\n<summary>\(title)</summary>\n\n**Check** 🧭\n\n</details>\n\nFinish")
        let doc = try MarkdownDocument(source: edit.result, directory: FileManager.default.temporaryDirectory)
        let disclosure = try XCTUnwrap(doc.disclosures.first)
        let body = (doc.text.string as NSString).substring(with: disclosure.body)
        XCTAssertTrue(body.contains("Check 🧭"))
        XCTAssertFalse(body.contains("Finish"))
    }

    func testDividerKeepsTheOriginalLineAndUsesItsLineEndings() throws {
        let edit = try transform(.divider, "Release plan\r\nNext", selecting: "Release")
        XCTAssertEqual(edit.result, "Release plan\r\n\r\n***\r\n\r\nNext")
        XCTAssertEqual(edit.selected, "")
        XCTAssertEqual(try transform(.divider, "").result, "***\n\n")
    }

    func testSlashReplacesOnlyTheCommandAndLeavesTheNewFieldSelected() throws {
        let footnote = try transform(.footnote, "See /footnote here.", selecting: "/footnote", slash: true)
        XCTAssertEqual(footnote.result, "See [^1] here.\n\n[^1]: " + writingString("footnoteText"))
        XCTAssertEqual(footnote.selected, writingString("footnoteText"))
        let details = try transform(.details, "/details", selecting: "/details", slash: true)
        XCTAssertTrue(details.result.hasPrefix("<details>\n<summary>"))
        XCTAssertEqual(details.selected, writingString("detailsSummary"))
        let divider = try transform(.divider, "A\n\n/divider\n\nB", selecting: "/divider", slash: true)
        XCTAssertEqual(divider.result, "A\n\n***\n\nB")
    }

    func testCommandsLeaveLiteralContextsAlone() {
        for source in [
            "---\ntitle: sample\n---\nBody", "~~~ts\nsample\n~~~", "    sample", "A `sample` literal",
            "See [sample](notes.md)", "> [!TIP]\n> sample",
        ] {
            let input = MarkdownWritingInput(source: source, selection: (source as NSString).range(of: "sample"))
            for format in [Format.footnote, .details, .divider] {
                XCTAssertFalse(input.canInsertExtra(format, replacingCommand: false), source)
                XCTAssertNil(input.extraEdit(format, replacingCommand: false), source)
            }
        }
        let source = "Note here.\n\n```swift\nlet value = 2"
        let input = MarkdownWritingInput(source: source, selection: NSRange(location: 4, length: 0))
        XCTAssertNil(input.extraEdit(.footnote, replacingCommand: false))
    }

    func testMenuValidationChecksBothEndsAndAcceptsAClosedFenceAtEOF() throws {
        let value = "Read `code` now\n\n~~~swift\nlet value = 2\n~~~"
        let selected = (value as NSString).range(of: "Read `co")
        let partial = MarkdownWritingInput(source: value, selection: selected)
        for format in [Format.footnote, .details] {
            XCTAssertFalse(partial.canInsertExtra(format, replacingCommand: false))
            XCTAssertNil(partial.extraEdit(format, replacingCommand: false))
        }
        let caret = MarkdownWritingInput(source: value, selection: NSRange(location: 4, length: 0))
        for format in [Format.footnote, .details, .divider] {
            XCTAssertTrue(caret.canInsertExtra(format, replacingCommand: false))
            XCTAssertNotNil(caret.extraEdit(format, replacingCommand: false))
        }
        XCTAssertFalse(caret.canInsertExtra(.bold, replacingCommand: false))
        XCTAssertEqual(try transform(.footnote, "").result, "[^1]\n\n[^1]: " + writingString("footnoteText"))
        XCTAssertEqual(try transform(.details, "").selected, writingString("detailsSummary"))
    }

    func testEachCommandIsOneUndoStepIncludingTheDistantFootnoteDefinition() throws {
        _ = NSApplication.shared
        for format in [Format.footnote, .details, .divider] {
            let original = "Text 🦊\n\nNext paragraph"
            let view = MarkdownWritingTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
            view.isRichText = false
            view.allowsUndo = true
            view.string = original
            let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            window.makeFirstResponder(view)
            view.setSelectedRange((original as NSString).range(of: "Text 🦊"))
            view.format(format)
            let changed = view.string
            XCTAssertNotEqual(changed, original)
            let undo = try XCTUnwrap(view.undoManager)
            undo.undo()
            XCTAssertEqual(view.string, original)
            undo.redo()
            XCTAssertEqual(view.string, changed)
        }
    }
}
