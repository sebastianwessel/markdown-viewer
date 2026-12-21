import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class MarkdownWritingAlertTests: XCTestCase {
    func testMenuWrapsAndRetypesOnceThenRemovesOnlyTheMarkers() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let writer = WritingSessions().show(owner: owner)
        let editor = writer.editor
        XCTAssertTrue(owner.window?.makeFirstResponder(editor) == true)
        let menu = NSMenu()
        WritingWindow.addCommands(to: menu, insert: false, target: writer)
        let alerts = try XCTUnwrap(menu.item(withTitle: writingString("alert"))?.submenu)
        func command(_ key: String) throws -> NSMenuItem {
            try XCTUnwrap(alerts.item(withTitle: writingString("alert." + key)))
        }
        let body = "Roll out **slowly** 🗺️.\n\nCheck café."
        let source = "# Atlas\n\n" + body + "\n\nLeave alone."
        editor.insertText(source, replacementRange: NSRange())
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        let selection = (source as NSString).range(of: body)
        editor.setSelectedRange(selection)
        let plain = try command("plain")
        XCTAssertFalse(writer.validateMenuItem(plain))
        let note = try command("note")
        XCTAssertTrue(writer.validateMenuItem(note))
        writer.formatMarkdown(note)
        let quoted = "> Roll out **slowly** 🗺️.\n> \n> Check café."
        let result = source.replacingOccurrences(of: body, with: "> [!NOTE]\n" + quoted)
        XCTAssertEqual(editor.string, result)
        let undo = try XCTUnwrap(editor.undoManager)
        undo.undo()
        XCTAssertEqual(editor.string, source)
        undo.redo()
        XCTAssertEqual(editor.string, result)
        editor.setSelectedRange((result as NSString).range(of: "café"))
        XCTAssertTrue(writer.validateMenuItem(note))
        XCTAssertEqual(note.state, .on)
        writer.formatMarkdown(try command("important"))
        XCTAssertEqual(editor.string, result.replacingOccurrences(of: "[!NOTE]", with: "[!IMPORTANT]"))
        XCTAssertEqual((editor.string as NSString).substring(with: editor.selectedRange()), "café")
        writer.formatMarkdown(try command("quote"))
        XCTAssertEqual(editor.string, source.replacingOccurrences(of: body, with: quoted))
        writer.formatMarkdown(try command("tip"))
        XCTAssertTrue(writer.validateMenuItem(plain))
        writer.formatMarkdown(plain)
        XCTAssertEqual(editor.string, source)
        XCTAssertEqual(editor.selectedRange(), (source as NSString).range(of: "café"))
    }

    func testSlashAliasesInsertEveryTypeAndReturnContinuesThenExits() throws {
        _ = NSApplication.shared
        let editor = MarkdownWritingTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        let window = NSWindow(contentRect: editor.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        let enter = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertEqual(MarkdownWritingChooser.commands(matching: "alert", allowInsert: true).count, 5)
        for kind in GitHubAlert.allCases {
            editor.string = ""
            editor.setSelectedRange(NSRange())
            for letter in "/" + kind.rawValue {
                editor.insertText(String(letter), replacementRange: editor.selectedRange())
            }
            editor.keyDown(with: enter)
            let marker = "> [!\(kind.rawValue.uppercased())]\n> "
            XCTAssertEqual(editor.string, marker)
            XCTAssertEqual(editor.selectedRange().location, marker.utf16.count)
            editor.insertText("Test.", replacementRange: editor.selectedRange())
            editor.insertNewline(nil)
            XCTAssertEqual(editor.string, marker + "Test.\n> ")
            editor.insertNewline(nil)
            editor.insertText("Outside", replacementRange: editor.selectedRange())
            XCTAssertEqual(editor.string, marker + "Test.\n\nOutside")
        }
    }

    func testSourceContextsAndLineEndings() throws {
        let neighbors = "> Already quoted\nText\nOutside"
        let middle = MarkdownWritingInput(source: neighbors, selection: (neighbors as NSString).range(of: "Text"))
        let wrapped = try XCTUnwrap(middle.alertEdit(.alert(.note), replacingCommand: false))
        let replacement = (neighbors as NSString).replacingCharacters(in: wrapped.range, with: wrapped.text)
        XCTAssertEqual(replacement, "> Already quoted\n\n> [!NOTE]\n> Text\n\nOutside")
        XCTAssertEqual(wrapped.selection, (replacement as NSString).range(of: "Text"))
        for (text, token) in [
            ("~~~swift\ncode\n~~~", "code"),
            ("> [!NOTE]\n> ~~~swift\n> code\n> ~~~", "code"),
            ("    indented", "indented"),
            ("---\ntitle: Atlas\n---\nBody", "Atlas"),
            ("Start\n> [!TIP]\n> text", "Start\n> [!TIP]"),
            ("> [!TIP]\n> text\n\nEnd", "text\n\nEnd"),
        ] {
            let input = MarkdownWritingInput(source: text, selection: (text as NSString).range(of: token))
            XCTAssertNil(input.alertContext, text)
            XCTAssertNil(input.alertEdit(.alert(.caution), replacingCommand: false), text)
        }
        let text = "First\r\n🚲 Second\r\n"
        let selection = (text as NSString).range(of: "First\r\n🚲 Second")
        let input = MarkdownWritingInput(source: text, selection: selection)
        let edit = try XCTUnwrap(input.alertEdit(.alert(.warning), replacingCommand: false))
        let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.text)
        XCTAssertEqual(result, "> [!WARNING]\r\n> First\r\n> 🚲 Second\r\n")
        XCTAssertEqual((result as NSString).substring(with: edit.selection), "First\r\n> 🚲 Second")
    }
}
