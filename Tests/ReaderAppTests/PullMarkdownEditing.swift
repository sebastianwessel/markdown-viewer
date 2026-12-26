import AppKit
import XCTest

@testable import ReaderApp

extension MarkdownComposerView {
    func selectPullSource(_ source: Bool, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(modePicker.isEnabled, file: file, line: line)
        modePicker.selectedSegment = source ? 1 : 0
        XCTAssertTrue(modePicker.sendAction(modePicker.action, to: modePicker.target), file: file, line: line)
        XCTAssertEqual(textView.live, !source, file: file, line: line)
    }

    /// Use the actual editor delegate, since restoring a draft via .string
    /// deliberately does not fire the form's change callback.
    func editPullMarkdown(_ source: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(textView.isEditable, file: file, line: line)
        textView.insertText(source, replacementRange: NSRange(location: 0, length: (string as NSString).length))
        XCTAssertTrue(string.utf8.elementsEqual(source.utf8), file: file, line: line)
    }
}
