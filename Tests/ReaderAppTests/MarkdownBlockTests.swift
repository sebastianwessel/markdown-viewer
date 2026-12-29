import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class MarkdownBlockTests: XCTestCase {
    func testLiveDiagramAndCodeRemainEditableWithoutReplacingSource() async throws {
        _ = NSApplication.shared
        let source = """
            # Delivery

            ```mermaid
            flowchart LR
              A[Receive] --> B[Inspect]
              B --> C[Deliver]
            ```

            ~~~~swift
            let city = "東京"
            ~~~~

            Finish.
            """
        let editor = MarkdownWritingTextView(frame: NSRect(x: 0, y: 0, width: 610, height: 460))
        let window = NSWindow(contentRect: editor.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = editor
        editor.configureWriting()
        editor.textContainerInset = NSSize(width: 14, height: 14)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.string = source
        editor.setSelectedRange(NSRange())
        var request: (MarkdownInsertController.Kind, NSRange)?
        editor.onInsert = { request = ($0, $1) }
        window.makeKeyAndOrderFront(nil)
        editor.applyWritingStyle(.standard)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(editor.blockPreviews.count, 2)
        let buttons = editor.subviews.compactMap { $0 as? NSButton }
        let diagram = try XCTUnwrap(buttons.first { $0.imagePosition == .imageOnly })
        XCTAssertNotNil(diagram.image)
        XCTAssertGreaterThan(diagram.frame.height, 0)
        let code = try XCTUnwrap(buttons.first { $0.title == "swift" })
        XCTAssertLessThanOrEqual(diagram.frame.maxY, code.frame.minY)
        try await captureExploreWindow(window, named: "live-blocks")
        code.performClick(nil)
        XCTAssertEqual(request?.0, .codeBlock)
        XCTAssertEqual(
            (source as NSString).substring(with: try XCTUnwrap(request?.1)), "~~~~swift\nlet city = \"東京\"\n~~~~")
        diagram.performClick(nil)
        XCTAssertEqual(request?.0, .mermaid)
        let selection = (source as NSString).range(of: "Receive")
        editor.setSelectedRange(selection)
        editor.applyWritingStyle(.standard)
        XCTAssertTrue(diagram.isHidden)
        XCTAssertNotEqual(
            editor.textStorage?.attribute(.foregroundColor, at: selection.location, effectiveRange: nil) as? NSColor,
            .clear)
        editor.setSelectedRange(NSRange())
        editor.applyWritingStyle(.standard)
        XCTAssertFalse(diagram.isHidden)
        XCTAssertTrue(editor.insertLiteral("New ", replacing: NSRange()))
        editor.applyWritingStyle(.standard)
        XCTAssertEqual(editor.blockPreviews.count, 2)
        editor.preferredLive = false
        editor.applyWritingStyle(.standard)
        XCTAssertEqual(editor.blockPreviews.count, 0)
        XCTAssertEqual(editor.string, "New " + source)
        XCTAssertNotEqual(
            editor.textStorage?.attribute(.foregroundColor, at: selection.location + 4, effectiveRange: nil)
                as? NSColor, .clear)
    }

    func testCodeSheetPreservesWhitespaceAndSafelyLengthensFences() async throws {
        _ = NSApplication.shared
        let original = "~~~~swift title=Example\r\n  let greeting = \"Olá\"  \r\n~~~~"
        let sheet = InsertSheet(.codeBlock, url: nil, selection: original)
        sheet.panel.orderFront(nil)
        defer { sheet.panel.orderOut(nil) }
        XCTAssertEqual(sheet.code.string, "  let greeting = \"Olá\"  ")
        XCTAssertEqual(sheet.language.stringValue, "swift title=Example")
        sheet.code.string += "\n~~~~\n// example"
        sheet.textDidChange(Notification(name: NSText.didChangeNotification, object: sheet.code))
        XCTAssertNil(sheet.rendering)
        let storage = try XCTUnwrap(sheet.code.textStorage)
        XCTAssertNotEqual(
            storage.attribute(
                .foregroundColor, at: (sheet.code.string as NSString).range(of: "let").location, effectiveRange: nil)
                as? NSColor, .labelColor)
        try await captureExploreWindow(sheet.panel, named: "code-editor")
        sheet.confirm.performClick(nil)
        XCTAssertEqual(
            sheet.output, "~~~~~swift title=Example\r\n  let greeting = \"Olá\"  \r\n~~~~\r\n// example\r\n~~~~~")
    }
}

extension MarkdownBlockTests {
    func testUnchangedEmptyAndMixedLineEndingsAreLossless() throws {
        for original in ["~~~mermaid\r\n~~~", "```swift\nlet a = 1\r\n  \n```  "] {
            let fence = try XCTUnwrap(EditableFence(original))
            XCTAssertEqual(fence.replacingBody(fence.body, info: fence.info), original)
        }
        let empty = InsertSheet(.mermaid, url: nil, selection: "~~~mermaid\n~~~")
        XCTAssertTrue(empty.code.string.isEmpty)
        empty.rendering?.cancel()
        let fence = try XCTUnwrap(EditableFence("~~~\n~~~"))
        XCTAssertEqual(fence.replacingBody("hi", info: "~sample"), "~~~ ~sample\nhi\n~~~")
    }

    func testClickPreviewEditApplyAndUndoInDocument() async throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        let diagram = "flowchart LR\n    A --> B"
        let swift = "let café = 1"
        let source = "# Report\n\n```mermaid\n" + diagram + "\n```\n\n~~~swift\n" + swift + "\n~~~\n"
        try Data(source.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let owner = try ReaderWindow(url: file)
        defer { owner.close() }
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), owner: owner)
        let host = try XCTUnwrap(writer.host)
        let editor = writer.editor
        writer.setLive(true)
        func fields(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(fields) }
        for (original, replacement, kind) in [
            (diagram, "flowchart LR\n    A --> C", "mermaid"), (swift, "let café = 2", "swift"),
        ] {
            host.makeFirstResponder(editor)
            editor.setSelectedRange(NSRange())
            editor.applyWritingStyle(.standard)
            let button = try XCTUnwrap(editor.subviews.compactMap { $0 as? NSButton }.first { $0.title == kind })
            button.performClick(nil)
            let panel = try XCTUnwrap(host.attachedSheet)
            let controls = fields(try XCTUnwrap(panel.contentView))
            let code = try XCTUnwrap(
                controls.compactMap { $0 as? NSTextView }.first { $0.isEditable && $0.string == original })
            code.insertText(replacement, replacementRange: NSRange(0..<original.utf16.count))
            let apply = try XCTUnwrap(
                controls.compactMap { $0 as? NSButton }.first { $0.title == insertString("Apply") })
            let sheet = try XCTUnwrap(apply.target as? InsertSheet)
            await sheet.rendering?.value
            if kind == "swift" {
                XCTAssertNil(sheet.preview.superview)
                XCTAssertNil(sheet.rendering)
                XCTAssertTrue(code.isEditable)
                XCTAssertFalse(code.visibleRect.isEmpty)
            } else {
                XCTAssertNotNil(sheet.preview.image)
            }
            try await captureExploreWindow(panel, named: "edit-" + kind)
            apply.performClick(nil)
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while (host.attachedSheet != nil || editor.string == source) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(editor.string, source.replacingOccurrences(of: original, with: replacement))
            XCTAssertEqual(try Data(contentsOf: file), Data(source.utf8))
            editor.undoManager?.undo()
            XCTAssertEqual(editor.string, source)
        }
        // An open sheet never owns the underlying draft. Cancellation and
        // applying against a superseded buffer both leave that buffer alone.
        for cancel in [true, false] {
            host.makeFirstResponder(editor)
            editor.setSelectedRange((editor.string as NSString).range(of: "café"))
            editor.applyWritingStyle(.standard)
            writer.insert(.mermaid)
            let panel = try XCTUnwrap(host.attachedSheet)
            let controls = fields(try XCTUnwrap(panel.contentView))
            let code = try XCTUnwrap(
                controls.compactMap { $0 as? NSTextView }.first { $0.isEditable && $0.string == swift })
            code.insertText("let final = true", replacementRange: NSRange(0..<swift.utf16.count))
            if !cancel { editor.string = "Newer draft" }
            let title = insertString(cancel ? "Cancel" : "Apply")
            let button = try XCTUnwrap(controls.compactMap { $0 as? NSButton }.first { $0.title == title })
            button.performClick(nil)
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while host.attachedSheet != nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(host.attachedSheet)
            XCTAssertEqual(editor.string, cancel ? source : "Newer draft")
        }
    }

    func testBrokenDiagramKeepsSourceAndRecoversAfterRepair() async throws {
        _ = NSApplication.shared
        let broken = "flowchart TD\nA --> B\nReview requires two approvals"
        let view = MarkdownWritingTextView(frame: NSRect(x: 0, y: 0, width: 410, height: 320))
        view.string = "Intro\n\n```mermaid\n" + broken + "\n```\n"
        view.setSelectedRange(NSRange())
        view.applyWritingStyle(.standard)
        let button = try XCTUnwrap(view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "mermaid" })
        XCTAssertNotEqual(button.imagePosition, .imageOnly)
        let location = (view.string as NSString).range(of: "Review").location
        XCTAssertNotEqual(
            view.textStorage?.attribute(.foregroundColor, at: location, effectiveRange: nil) as? NSColor, .clear)
        let sheet = InsertSheet(.mermaid, url: nil, selection: broken)
        await sheet.rendering?.value
        XCTAssertNil(sheet.preview.image)
        XCTAssertFalse(sheet.warningIcon.isHidden)
        sheet.code.string = "flowchart TD\nA --> B"
        sheet.textDidChange(Notification(name: NSText.didChangeNotification, object: sheet.code))
        await sheet.rendering?.value
        XCTAssertNotNil(sheet.preview.image)
        XCTAssertTrue(sheet.warningIcon.isHidden)
    }
}
