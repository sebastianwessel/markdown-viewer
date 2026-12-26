#if !APP_STORE
    import AppKit
    import XCTest

    @testable import ReaderApp

    @MainActor
    final class AssistantModelPickerTests: XCTestCase {
        private func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }

        func testMountedCustomModelCorrectsInvalidInputAndOnlySavesOnConfirmation() async throws {
            try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires an AppKit desktop.")
            _ = NSApplication.shared
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let original = AssistantModelOptions(effort: "low")
            XCTAssertTrue(original.save(for: .codex, defaults: defaults))
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer {
                if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
                window.close()
            }
            let picker = AssistantModelPicker(frame: NSRect(x: 20, y: 20, width: 185, height: 30))
            picker.configure(provider: .codex, defaults: defaults)
            var changes = 0
            picker.onChange = { changes += 1 }
            window.contentView?.addSubview(picker)
            window.makeKeyAndOrderFront(nil)

            enum Exit { case escape, cancel, switchProvider, confirm }
            for exit in [Exit.escape, .cancel, .switchProvider, .confirm] {
                picker.configure(provider: .codex, defaults: defaults)
                let menu = try XCTUnwrap(picker.menu)
                let index = try XCTUnwrap(menu.items.firstIndex { $0.title == assistantString("model.custom") })
                menu.performActionForItem(at: index)
                let sheet = try XCTUnwrap(window.attachedSheet)
                let content = try XCTUnwrap(sheet.contentView)
                let views = descendants(content)
                let buttons = views.compactMap { $0 as? NSButton }
                let use = try XCTUnwrap(buttons.first { $0.title == assistantString("model.use") })
                let cancel = try XCTUnwrap(buttons.first { $0.title == assistantString("Cancel") })
                let fields = views.compactMap { $0 as? NSTextField }
                let field = try XCTUnwrap(fields.first { $0.isEditable })
                XCTAssertEqual(field.stringValue, "")
                XCTAssertFalse(use.isEnabled)
                XCTAssertTrue(sheet.makeFirstResponder(field))
                let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
                func enter(_ value: String) {
                    editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                    content.layoutSubtreeIfNeeded()
                }
                enter("--invalid-option")
                XCTAssertFalse(use.isEnabled)
                let hint = try XCTUnwrap(fields.first { $0.stringValue == field.accessibilityHelp() })
                XCTAssertFalse(hint.isHiddenOrHasHiddenAncestor)
                let errorFrame = hint.convert(hint.bounds, to: content)
                XCTAssertFalse(errorFrame.intersects(field.convert(field.bounds, to: content)))
                XCTAssertFalse(errorFrame.intersects(use.convert(use.bounds, to: content)))
                if exit == .escape { try await captureExploreWindow(sheet, named: "assistant-model-invalid") }
                enter("  gpt-6.1-terra  ")
                XCTAssertTrue(hint.isHiddenOrHasHiddenAncestor)
                XCTAssertTrue(use.isEnabled)
                XCTAssertEqual(AssistantModelOptions.load(for: .codex, defaults: defaults), original)
                switch exit {
                case .escape:
                    let escape = try XCTUnwrap(
                        NSEvent.keyEvent(
                            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                            windowNumber: sheet.windowNumber, context: nil, characters: "\u{1b}",
                            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
                    XCTAssertTrue(sheet.performKeyEquivalent(with: escape))
                case .cancel: cancel.performClick(nil)
                case .switchProvider: picker.configure(provider: .claude, defaults: defaults)
                case .confirm:
                    try await captureExploreWindow(sheet, named: "assistant-model-corrected")
                    use.performClick(nil)
                }
                for _ in 0..<200 where window.attachedSheet != nil || (exit == .confirm && changes == 0) {
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertNil(window.attachedSheet)
                XCTAssertEqual(changes, exit == .confirm ? 1 : 0)
                let expected =
                    exit == .confirm ? AssistantModelOptions(model: "gpt-6.1-terra", effort: "low") : original
                XCTAssertEqual(AssistantModelOptions.load(for: .codex, defaults: defaults), expected)
                XCTAssertEqual(AssistantModelOptions.load(for: .claude, defaults: defaults), AssistantModelOptions())
                XCTAssertEqual(AssistantPermission(provider: .codex, defaults: defaults).mode, .ask)
            }
        }
    }
#endif
