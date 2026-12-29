import AppKit
import ReaderRendering
import SwiftUI
import XCTest

@testable import ReaderApp

@MainActor
final class MarkdownComposerTests: XCTestCase {
    private func mount(_ view: NSView, width: CGFloat = 420, height: CGFloat = 214) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setContentSize(NSSize(width: width, height: height))
        window.makeKeyAndOrderFront(nil)
        view.layoutSubtreeIfNeeded()
        return window
    }

    private func selectSource(_ enabled: Bool, in composer: MarkdownComposerView) throws {
        let picker = composer.modePicker
        picker.selectedSegment = enabled ? 1 : 0
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(picker.action), to: picker.target, from: picker))
    }

    func testCommentKeepsLeadingYAMLVisibleOutsideTheDocumentEditor() throws {
        _ = NSApplication.shared
        let composer = MarkdownComposerView(label: writingString("document"))
        let window = mount(composer)
        defer { window.close() }
        composer.string = "---\nproject: Café\n---\n\nRead the plan."
        let editor = composer.textView
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        XCTAssertTrue(editor.style.headerVisible)
        XCTAssertNil(editor.propertiesButton)
        XCTAssertNotEqual(
            editor.textStorage?.attribute(.foregroundColor, at: 4, effectiveRange: nil) as? NSColor, .clear)
    }

    func testLiveSourceUsesOneMarkdownBufferWithSelectionAndLocalHistory() async throws {
        _ = NSApplication.shared
        let composer = MarkdownComposerView(label: writingString("document"))
        composer.heading = writingString("draft")
        let window = mount(composer)
        defer { window.close() }
        let source = "## Atlas\n\n- [ ] Verify the **rollback** drill in eu-west.\n- [x] Record the 09:05 UTC result.\n"
        composer.string = source
        let editor = composer.textView
        let storage = try XCTUnwrap(editor.textStorage)
        let undo = try XCTUnwrap(editor.undoManager)
        composer.focus()
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(composer.modePicker.selectedSegment, 0)
        XCTAssertEqual(composer.modePicker.accessibilityLabel(), writingString("mode"))
        XCTAssertEqual(editor.accessibilityLabel(), writingString("document"))
        XCTAssertFalse(editor.importsGraphics)
        XCTAssertFalse(editor.isRichText)
        XCTAssertNil(editor.documentURL)
        let selection = (source as NSString).range(of: "rollback")
        editor.setSelectedRange(selection)
        let task = try XCTUnwrap(composer.commands.menu?.item(withTitle: writingString("completeTask")))
        XCTAssertTrue(composer.validateMenuItem(task))
        XCTAssertEqual(task.keyEquivalent, "")
        var writes = [String]()
        composer.onChange = { writes.append($0) }
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(task.action), to: task.target, from: task))
        let changed = source.replacingOccurrences(of: "[ ]", with: "[x]")
        XCTAssertEqual(writes, [changed])
        try await captureExploreWindow(window, named: "markdown-composer-live")
        try selectSource(true, in: composer)
        XCTAssertTrue(storage === editor.textStorage)
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertEqual(composer.string, changed)
        XCTAssertFalse(editor.live)
        XCTAssertTrue((storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.isFixedPitch == true)
        XCTAssertEqual(writes, [changed])
        try await captureExploreWindow(window, named: "markdown-composer-source")
        undo.undo()
        XCTAssertEqual(composer.string, source)
        XCTAssertEqual(writes.last, source)
        try selectSource(false, in: composer)
        undo.redo()
        XCTAssertEqual(composer.string, changed)
        XCTAssertEqual(writes.last, changed)
        XCTAssertTrue(editor.live)
        XCTAssertTrue(undo.canUndo)
        composer.string = changed
        XCTAssertFalse(undo.canUndo)
        XCTAssertFalse(undo.canRedo)
        XCTAssertEqual(editor.selectedRange(), NSRange())
        XCTAssertEqual(writes, [changed, source, changed])
    }

    func testMarkedTextDisabledActionsAndLargeInputFallback() throws {
        _ = NSApplication.shared
        let composer = MarkdownComposerView(label: writingString("draft"))
        let window = mount(composer, width: 238, height: 128)
        defer { window.close() }
        composer.focus()
        let editor = composer.textView
        let bold = try XCTUnwrap(composer.commands.menu?.item(withTitle: writingString("bold")))
        var writes = [String]()
        composer.onChange = { writes.append($0) }
        editor.setMarkedText("東京", selectedRange: NSRange(0..<2), replacementRange: NSRange())
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertFalse(editor.insertLiteral("Pending", replacing: NSRange()))
        XCTAssertFalse(MarkdownComposerView.readyForAction(in: window))
        XCTAssertFalse(composer.validateMenuItem(bold))
        XCTAssertTrue(writes.isEmpty)
        try selectSource(true, in: composer)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertTrue(editor.live)
        composer.commitComposition()
        XCTAssertTrue(MarkdownComposerView.readyForAction(in: window))
        XCTAssertEqual(writes, ["東京"])
        XCTAssertTrue(composer.validateMenuItem(bold))
        editor.setSelectedRange(NSRange(0..<2))
        composer.formatMarkdown(bold)
        XCTAssertEqual(composer.string, "**東京**")
        composer.isEnabled = false
        XCTAssertFalse(composer.modePicker.isEnabled)
        XCTAssertFalse(composer.commands.isEnabled)
        XCTAssertTrue(editor.isSelectable)
        XCTAssertFalse(editor.isEditable)
        XCTAssertFalse(editor.insertLiteral("Disabled", replacing: NSRange()))
        composer.formatMarkdown(bold)
        XCTAssertEqual(composer.string, "**東京**")
        composer.isEnabled = true
        XCTAssertFalse(editor.insertLiteral("Missing", replacing: NSRange(location: NSNotFound, length: 0)))
        XCTAssertFalse(editor.insertLiteral("Stale", replacing: NSRange(5..<8)))
        XCTAssertEqual(composer.string, "**東京**")
        composer.string = String(repeating: "A", count: MarkdownWritingStyle.liveCharacterLimit + 1)
        XCTAssertFalse(editor.live)
        XCTAssertFalse(composer.modePicker.isEnabled)
        XCTAssertEqual(composer.modePicker.selectedSegment, 1)
        composer.string = "![Diagram](https://example.invalid/never-fetch.svg)"
        XCTAssertTrue(editor.live)
        XCTAssertTrue(composer.modePicker.isEnabled)
        XCTAssertNil(editor.textStorage?.attribute(.attachment, at: 0, effectiveRange: nil))
        XCTAssertEqual(writes, ["東京", "**東京**"])
        XCTAssertTrue(composer.bounds.contains(composer.modePicker.convert(composer.modePicker.bounds, to: composer)))
        XCTAssertTrue(composer.bounds.contains(composer.commands.convert(composer.commands.bounds, to: composer)))
        XCTAssertGreaterThan(editor.enclosingScrollView?.contentSize.height ?? 0, 60)
    }

    func testMenuValidationFollowsEditsSelectionAndDraftReplacement() throws {
        _ = NSApplication.shared
        let composer = MarkdownComposerView(label: writingString("draft"))
        let window = mount(composer)
        defer { window.close() }
        let editor = composer.textView
        composer.string = "~~~\nRun the drill\n~~~\n\nCheck"
        let passage = (composer.string as NSString).range(of: "Run the drill")
        editor.setSelectedRange(passage)
        let item = NSMenuItem()
        XCTAssertFalse(editor.validate(.format(.alert(.note)), for: item))
        let initial = editor.validationInput
        XCTAssertFalse(editor.validate(.format(.divider), for: item))
        XCTAssertTrue(editor.validationInput === initial)
        // Change just the opening fence. The text length and selection stay identical.
        editor.textStorage?.replaceCharacters(in: NSRange(0..<3), with: "Run")
        editor.setSelectedRange(passage)
        XCTAssertTrue(editor.validate(.format(.alert(.note)), for: item))
        XCTAssertFalse(editor.validationInput === initial)
        XCTAssertTrue(editor.validate(.format(.divider), for: item))
        XCTAssertFalse(editor.validate(.format(.footnote), for: item))
        editor.setSelectedRange((composer.string as NSString).range(of: "Check"))
        XCTAssertFalse(editor.validate(.format(.divider), for: item))
        composer.string = "> [!NOTE]\n> Check"
        editor.setSelectedRange((composer.string as NSString).range(of: "Check"))
        XCTAssertTrue(editor.validate(.format(.alert(.note)), for: item))
        XCTAssertEqual(item.state, .on)
        XCTAssertTrue(editor.validate(.format(.alert(.warning)), for: item))
        XCTAssertEqual(item.state, .off)
    }

    func testCompactPickerAndKeyboardActOnlyOnFocusedDraft() throws {
        _ = NSApplication.shared
        let first = MarkdownComposerView(label: writingString("document"))
        let second = MarkdownComposerView(label: writingString("draft"))
        let stack = NSStackView(views: [first, second])
        stack.orientation = .vertical
        stack.alignment = .leading
        for field in [first, second] {
            field.string = "Atlas"
            field.heading = writingString("largeDocument")
            field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        let window = mount(stack, width: 158, height: 324)
        defer { window.close() }
        XCTAssertNotNil(first.modePicker.image(forSegment: 1))
        second.focus()
        second.textView.setSelectedRange(NSRange(0..<5))
        let key = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "b", charactersIgnoringModifiers: "b",
                isARepeat: false, keyCode: 11))
        XCTAssertFalse(first.performKeyEquivalent(with: key))
        XCTAssertTrue(second.performKeyEquivalent(with: key))
        XCTAssertEqual(first.string, "Atlas")
        XCTAssertEqual(second.string, "**Atlas**")
        window.setContentSize(NSSize(width: 448, height: 324))
        stack.layoutSubtreeIfNeeded()
        XCTAssertEqual(first.modePicker.label(forSegment: 1), writingString("source"))
        XCTAssertNil(first.modePicker.image(forSegment: 1))
        first.textView.nextKeyView = second.textView
        first.focus()
        first.textView.setSelectedRange(NSRange(location: 5, length: 0))
        first.textView.insertTab(nil)
        XCTAssertTrue(window.firstResponder === second.textView)
        second.textView.insertBacktab(nil)
        XCTAssertTrue(window.firstResponder === first.textView)
        XCTAssertEqual(first.string, "Atlas")
    }

    private final class Draft: ObservableObject {
        @Published var text = "Atlas"
        @Published var editable = true
        @Published var scope = 1
        @Published var focused = true
        @Published var composing = false
    }

    private struct Form: View {
        @ObservedObject var draft: Draft
        var body: some View {
            MarkdownComposer(
                text: $draft.text, label: writingString("draft"), focused: $draft.focused,
                composing: $draft.composing
            )
            .id(draft.scope)
            .disabled(!draft.editable)
            .frame(height: 154)
            .padding()
        }
    }

    func testSwiftUISubmitWaitsForMarkedTextAndWritingTools() async throws {
        _ = NSApplication.shared
        let draft = Draft()
        let host = NSHostingView(rootView: Form(draft: draft))
        let window = mount(host, width: 300, height: 186)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(80))
        let editor = try XCTUnwrap(window.firstResponder as? MarkdownWritingTextView)
        let field = try XCTUnwrap(editor.delegate as? MarkdownComposerView)
        editor.setMarkedText("東京", selectedRange: NSRange(0..<2), replacementRange: NSRange(0..<5))
        XCTAssertTrue(draft.composing)
        XCTAssertEqual(draft.text, "Atlas")
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(field.string, "東京")
        field.commitComposition()
        XCTAssertFalse(draft.composing)
        XCTAssertEqual(draft.text, "東京")
        field.textViewWritingToolsWillBegin(editor)
        XCTAssertTrue(draft.composing)
        editor.string = "東京駅"
        editor.didChangeText()
        XCTAssertFalse(MarkdownComposerView.readyForAction(in: window))
        XCTAssertEqual(draft.text, "東京")
        field.textViewWritingToolsDidEnd(editor)
        XCTAssertFalse(draft.composing)
        XCTAssertEqual(draft.text, "東京駅")
        XCTAssertTrue(MarkdownComposerView.readyForAction(in: window))
    }

    func testSwiftUIBindingEchoAndScopeSwitchAreIndependent() async throws {
        _ = NSApplication.shared
        let draft = Draft()
        let host = NSHostingView(rootView: Form(draft: draft))
        let window = mount(host, width: 300, height: 186)
        defer { window.close() }
        func editor(_ root: NSView) -> MarkdownComposerView? {
            if let result = root as? MarkdownComposerView { return result }
            for child in root.subviews {
                if let result = editor(child) { return result }
            }
            return nil
        }
        try await Task.sleep(for: .milliseconds(80))
        let first = try XCTUnwrap(editor(host))
        XCTAssertTrue(window.firstResponder === first.textView)
        first.textView.insertLiteral(" 🦊", replacing: NSRange(location: 5, length: 0))
        XCTAssertEqual(draft.text, "Atlas 🦊")
        let selection = NSRange(6..<8)
        first.textView.setSelectedRange(selection)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(first.textView.selectedRange(), selection)
        XCTAssertTrue(first.textView.undoManager?.canUndo == true)
        draft.scope = 2
        draft.editable = false
        try await Task.sleep(for: .milliseconds(80))
        let second = try XCTUnwrap(editor(host))
        XCTAssertFalse(first === second)
        XCTAssertFalse(second.textView.isEditable)
        XCTAssertTrue(second.textView.undoManager?.canUndo == false)
        XCTAssertEqual(second.string, draft.text)
        first.textView.insertLiteral("OLD", replacing: NSRange())
        XCTAssertEqual(draft.text, "Atlas 🦊")
    }
}
