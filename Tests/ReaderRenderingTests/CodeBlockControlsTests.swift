import AppKit
import XCTest

@testable import ReaderRendering

final class CodeBlockControlsTests: XCTestCase {
    @MainActor
    func testCopyContentPreservesWhitespaceAndExcludesMarkdownContainers() throws {
        for newline in ["\n", "\r\n"] {
            let code = "\tlet animal = \"🦊\"  " + newline + newline + "print(animal)" + newline
            let source = [
                "> ~~~Swift title=example", "> \tlet animal = \"🦊\"  ", ">", "> print(animal)", "> ~~~",
                "", "~~~", "unclosed",
            ].joined(separator: newline)
            let doc = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
            let blocks = doc.codeBlocks.sorted { $0.key < $1.key }.map(\.value)
            XCTAssertEqual(blocks.count, 2)
            XCTAssertEqual(blocks.first?.label, "Swift")
            XCTAssertEqual(blocks.first?.contents, code)
            XCTAssertNil(blocks.last?.label)
            XCTAssertEqual(blocks.last?.contents, "unclosed")
        }
    }

    @MainActor
    func testFirstBlockHeaderFitsTheVisiblePageAtEveryTextSize() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 310),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = reader
        let text = try XCTUnwrap(reader.textView as? MediaTextView)
        let url = URL(fileURLWithPath: "/Code.md")
        try reader.showDocument("~~~swift\nlet value = 2\n~~~", at: url)
        for size in ReaderTextSize.allCases {
            reader.textSize = size
            reader.layoutSubtreeIfNeeded()
            reader.restoreScrollPosition(.zero)
            let panel = try XCTUnwrap(text.codePanels(in: text.visibleRect).first)
            XCTAssertTrue(text.visibleRect.contains(try XCTUnwrap(panel.header)))
        }
        try reader.showDocument("Ordinary text", at: url)
        let expected = reader.textSize.columnInsets(for: reader.contentSize.width)
        XCTAssertEqual(text.textContainerInset.height, expected.height)
    }

    @MainActor
    func testControlsAlignWithTextAndRemainOutsideTheSelection() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        let code = "let wide = \"🦊\"\n" + String(repeating: "wide ", count: 40) + "\n"
        try ("Before\n\n```swift\n" + code + "```\n\nAfter\n\n```\nsecond\n```")
            .write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let reader = ReaderView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 480),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = reader
        let text = try XCTUnwrap(reader.textView as? MediaTextView)
        for allowsCopy in [true, false] {
            reader.allowsCodeCopy = allowsCopy
            try reader.openDocument(at: url)
            for size in [ReaderTextSize.compact, .extraLarge] {
                reader.textSize = size
                reader.layoutSubtreeIfNeeded()
                let layout = try XCTUnwrap(text.textLayoutManager)
                layout.ensureLayout(for: layout.documentRange)
                text.mountCodeControls()
                let panel = try XCTUnwrap(text.codePanels(in: text.visibleRect).first)
                let header = try XCTUnwrap(panel.header)
                XCTAssertFalse(header.isEmpty)
                XCTAssertTrue(panel.frame.contains(header))
                let range = (text.string as NSString).range(of: code)
                XCTAssertNotEqual(range.location, NSNotFound)
                let content = try XCTUnwrap(layout.textContentManager)
                let location = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: range.location))
                let fragment = try XCTUnwrap(layout.textLayoutFragment(for: location))
                let first = try XCTUnwrap(fragment.textLineFragments.first)
                let glyphTop =
                    fragment.layoutFragmentFrame.minY + first.typographicBounds.minY + text.textContainerOrigin.y
                XCTAssertLessThan(header.maxY, glyphTop)
                if allowsCopy {
                    let button = try XCTUnwrap(text.codeButtons[panel.id])
                    XCTAssertTrue(header.contains(button.frame))
                    XCTAssertEqual(button.accessibilityLabel(), "Copy Swift Code Block")
                    XCTAssertTrue(
                        (reader.accessibilityChildren() ?? []).contains(where: { ($0 as? CodeCopyButton) === button }))
                } else {
                    XCTAssertTrue(text.codeButtons.isEmpty)
                }
                text.setSelectedRange(range)
                XCTAssertEqual(
                    reader.sourceRange(for: range),
                    (try String(contentsOf: url, encoding: .utf8) as NSString).range(of: code))
                let editItem = NSMenuItem(
                    title: "Copy Code Block", action: ReaderView.copyCodeBlockAction,
                    keyEquivalent: "c")
                XCTAssertEqual(text.validateMenuItem(editItem), allowsCopy)
                let point = text.convert(CGPoint(x: panel.frame.midX, y: glyphTop + 1), to: nil)
                let click = try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: .rightMouseDown, location: point, modifierFlags: [],
                        timestamp: 0, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                let item = text.menu(for: click)?.items.first { $0.action == ReaderView.copyCodeBlockAction }
                XCTAssertEqual(item?.representedObject as? Int, allowsCopy ? panel.id : nil)
                XCTAssertEqual(text.codeBlockID(at: range.location) != nil, allowsCopy)
                XCTAssertFalse(text.string.contains("Copy"))
            }
        }
    }
    @MainActor
    func testScrollAndReopenMountOnlyTheCurrentBlockControls() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        let middle = (1...40).map { "Paragraph \($0)" }.joined(separator: "\n\n")
        let source = "```swift\nfirst\n```\n\n" + middle + "\n\n```json\nlast\n```"
        try source.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = ReaderView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 190),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = reader
        let text = try XCTUnwrap(reader.textView as? MediaTextView)
        try reader.openDocument(at: url)
        let layout = try XCTUnwrap(text.textLayoutManager)
        layout.ensureLayout(for: layout.documentRange)
        func displayedButton(for word: String) throws -> CodeCopyButton {
            let wordRange = (text.string as NSString).range(of: word)
            text.scrollRangeToVisible(wordRange)
            reader.layoutSubtreeIfNeeded()
            text.needsLayout = true
            text.layoutSubtreeIfNeeded()
            let id = try XCTUnwrap(text.codeBlockID(at: wordRange.location))
            XCTAssertEqual(Set(text.codeButtons.keys), [id])
            return try XCTUnwrap(text.codeButtons[id])
        }
        let first = try displayedButton(for: "first")
        window.setContentSize(NSSize(width: 350, height: 190))
        let last = try displayedButton(for: "last")
        XCTAssertNil(first.superview)
        last.confirmCopy()
        XCTAssertEqual(last.title, "Copied")
        XCTAssertFalse((try displayedButton(for: "first")) === first)
        try "Plain document".write(to: url, atomically: true, encoding: .utf8)
        try reader.openDocument(at: url)
        XCTAssertTrue(text.codeButtons.isEmpty)
        XCTAssertTrue(text.codeBlocks.isEmpty)
    }

}
