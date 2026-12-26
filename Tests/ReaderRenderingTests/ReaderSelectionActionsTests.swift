import AppKit
import XCTest

@testable import ReaderRendering

@MainActor
final class ReaderSelectionActionsTests: XCTestCase {
    let source =
        "# First edition\n\nRead **the trail 🦊** carefully before you go.\n\n"
        + (0..<40).map { "Section \($0) starts here." }.joined(separator: "\n\n")
    private func reader(width: CGFloat = 490, text: String? = nil) throws -> (NSWindow, ReaderView) {
        _ = NSApplication.shared
        let view = ReaderView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 330),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sample.md")
        try view.showDocument(text ?? source, at: url)
        view.layoutSubtreeIfNeeded()
        view.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        XCTAssertTrue(window.makeFirstResponder(view.textView))
        view.selectionActions = {
            ReaderSelectionActions(
                commentTitle: "Kommentar", comment: {})
        }
        return (window, view)
    }

    func testOptionalActionsFitOneRowAndRevalidateBeforeActing() throws {
        for width: CGFloat in [1060, 320, 132] {
            let (window, view) = try reader(width: width, text: "One line.")
            defer { withExtendedLifetime(window) {} }
            var related = true
            var calls: [String] = []
            view.selectionRelated = {
                guard related else { return nil }
                return ("Verwandte Textstellen", { calls.append("related") })
            }
            view.selectionActions = {
                ReaderSelectionActions(
                    commentTitle: "Kommentar",
                    askAssistant: ("Assistenten fragen", { calls.append("ask") }),
                    comment: { calls.append("comment") })
            }
            let range = NSRange(location: 0, length: 3)
            view.textView.setSelectedRange(range)
            view.finishSelection()
            let bar = try XCTUnwrap(view.selectionToolbar, "Width \(width)")
            let labels = ["Verwandte Textstellen", "Kommentar", "Assistenten fragen"]
            XCTAssertEqual(bar.buttons.map { $0.accessibilityLabel() }, labels)
            let anchor = try XCTUnwrap(view.selectionAnchorRect(for: range))
            XCTAssertFalse(anchor.intersects(bar.frame))
            XCTAssertTrue(view.textView.visibleRect.contains(bar.frame))
            for button in bar.buttons {
                XCTAssertNotNil(button.image)
                XCTAssertEqual(button.toolTip, button.accessibilityLabel())
                XCTAssertGreaterThanOrEqual(button.frame.width, ReaderChrome.actionSize)
                if width == 1060 { XCTAssertEqual(button.imagePosition, .imageLeading) }
                if width == 132 { XCTAssertEqual(button.imagePosition, .imageOnly) }
                let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: view.superview)
                XCTAssertTrue(view.hitTest(center) === button)
            }
            related = false
            try XCTUnwrap(bar.buttons.first { $0.title == labels[0] }).performClick(nil)
            XCTAssertTrue(calls.isEmpty)
            view.finishSelection()
            let reduced = try XCTUnwrap(view.selectionToolbar)
            XCTAssertEqual(reduced.buttons.map(\.title), [labels[1], labels[2]])
            try XCTUnwrap(reduced.buttons.last).performClick(nil)
            XCTAssertEqual(calls, ["ask"])
            XCTAssertEqual(view.selectedPassageRange, range)
            XCTAssertNil(view.selectionToolbar)
        }
    }

    func testConflictActionLeadsOnlyForAnEligibleSelection() throws {
        let (window, view) = try reader(width: 212, text: "One line.")
        defer { withExtendedLifetime(window) {} }
        var calls = 0
        var valid = true
        view.selectionRelated = { ("Explore", {}) }
        view.selectionConflict = { valid ? ("Review conflict", { calls += 1 }) : nil }
        view.selectionActions = {
            ReaderSelectionActions(commentTitle: "Comment", askAssistant: ("Assistant", {}), comment: {})
        }
        view.textView.setSelectedRange(NSRange(location: 0, length: 3))
        view.finishSelection()
        let toolbar = try XCTUnwrap(view.selectionToolbar)
        XCTAssertEqual(toolbar.buttons.first?.accessibilityLabel(), "Review conflict")
        XCTAssertTrue(view.textView.visibleRect.contains(toolbar.frame))
        valid = false
        toolbar.buttons.first?.performClick(nil)
        XCTAssertEqual(calls, 0)
        view.finishSelection()
        XCTAssertEqual(view.selectionToolbar?.buttons.first?.title, "Explore")
        valid = true
        view.finishSelection()
        view.selectionToolbar?.buttons.first?.performClick(nil)
        XCTAssertEqual(calls, 1)
    }

    func testFloatingActionsUseOneSnapshotAndReturnKeyboardFocusToTheSamePassage() throws {
        let (window, view) = try reader()
        let range = (view.textView.string as NSString).range(of: "the trail 🦊")
        view.textView.setSelectedRange(range)
        var discoveries = 0
        var calls: [String] = []
        view.selectionRelated = {
            discoveries += 1
            return ("Explore", { calls.append("explore") })
        }
        view.selectionActions = {
            ReaderSelectionActions(commentTitle: "Comment", comment: { calls.append("comment") })
        }
        view.finishSelection()
        let bar = try XCTUnwrap(view.selectionToolbar)
        XCTAssertEqual(discoveries, 1)
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], in target: NSWindow? = nil) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: (target ?? window).windowNumber, context: nil, characters: "",
                    charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        }
        let (other, _) = try reader()
        XCTAssertFalse(try bar.handleKey(key(53, in: other)))
        XCTAssertFalse(try bar.handleKey(key(48, .control)))
        XCTAssertTrue(try bar.handleKey(key(48)))
        XCTAssertTrue(window.firstResponder === bar.buttons.first)
        XCTAssertTrue(try bar.handleKey(key(48)))
        XCTAssertTrue(window.firstResponder === bar.buttons.last)
        XCTAssertTrue(try bar.handleKey(key(48, .shift)))
        XCTAssertTrue(window.firstResponder === bar.buttons.first)
        XCTAssertTrue(try bar.handleKey(key(53)))
        XCTAssertNil(view.selectionToolbar)
        XCTAssertTrue(window.firstResponder === view.textView)
        XCTAssertEqual(view.selectedPassageRange, range)
        XCTAssertTrue(calls.isEmpty)

        view.finishSelection()
        let second = try XCTUnwrap(view.selectionToolbar)
        XCTAssertTrue(try second.handleKey(key(48, .shift)))
        XCTAssertTrue(try second.handleKey(key(36)))
        XCTAssertEqual(calls, ["comment"])
        XCTAssertNil(view.selectionToolbar)
        XCTAssertTrue(window.firstResponder === view.textView)
        XCTAssertEqual(view.selectedPassageRange, range)
        XCTAssertFalse(try second.handleKey(key(36)))
    }

    func testActionsPreserveTextSelectionAndDisappearWhenInvalidated() throws {
        let (window, view) = try reader()
        defer { withExtendedLifetime(window) {} }
        let text = view.textView
        let content = text.string
        let selected = (content as NSString).range(of: "the trail 🦊")
        var changes: [String] = []
        view.selectionActions = {
            ReaderSelectionActions(
                commentTitle: "Kommentar",
                comment: { changes.append("comment") })
        }
        text.setSelectedRange(selected)
        XCTAssertNil(view.selectionToolbar)
        XCTAssertNil(view.pendingSelectionComment)
        view.finishSelection()
        XCTAssertNotNil(view.pendingSelectionComment)
        let toolbar = try XCTUnwrap(view.selectionToolbar)
        let anchor = try XCTUnwrap(view.selectionAnchorRect(for: selected))
        XCTAssertFalse(toolbar.frame.intersects(anchor))
        XCTAssertTrue(text.visibleRect.contains(toolbar.frame))
        XCTAssertEqual(toolbar.buttons.map { $0.accessibilityLabel() }, ["Kommentar"])
        for button in toolbar.buttons {
            XCTAssertEqual(button.imagePosition, .imageLeading)
            XCTAssertGreaterThanOrEqual(button.frame.width, button.fittingSize.width)
            let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: view.superview)
            XCTAssertTrue(view.hitTest(center) === button)
            XCTAssertTrue(view.accessibilityChildren()?.contains { ($0 as? NSButton) === button } == true)
        }
        toolbar.buttons[0].performClick(nil)
        XCTAssertNil(view.selectionToolbar)
        XCTAssertNil(toolbar.superview)
        XCTAssertNil(view.pendingSelectionComment)
        view.finishSelection()
        let active = try XCTUnwrap(view.selectionToolbar)
        _ = active.buttons[0].accessibilityPerformPress()
        XCTAssertEqual(changes, ["comment", "comment"])
        XCTAssertTrue(window.firstResponder === text)
        XCTAssertEqual(text.selectedRange(), selected)
        XCTAssertEqual(text.string, content)
        view.finishSelection()
        XCTAssertNotNil(view.selectionToolbar)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertNil(view.selectionToolbar)
        view.finishSelection()
        XCTAssertNil(view.selectionToolbar)
        text.setSelectedRange(selected)
        view.finishSelection()
        view.selectionActions = nil
        XCTAssertNil(view.selectionToolbar)
        view.finishSelection()
        XCTAssertNil(view.selectionToolbar)
        XCTAssertNil(view.selectionAnchorRect(for: NSRange(location: .max, length: 1)))
        XCTAssertNil(view.selectionAnchorRect(for: NSRange(location: 0, length: .max)))
    }

    func testLosingFocusAndReplacingTheDocumentCannotApplyAStaleAction() throws {
        let (window, view) = try reader()
        let selected = (view.textView.string as NSString).range(of: "the trail 🦊")
        view.textView.setSelectedRange(selected)
        for event in [NSWindow.willBeginSheetNotification, NSWindow.didResignKeyNotification] {
            view.finishSelection()
            XCTAssertNotNil(view.selectionToolbar)
            NotificationCenter.default.post(name: event, object: window)
            XCTAssertNil(view.selectionToolbar)
            XCTAssertEqual(view.textView.selectedRange(), selected)
        }
        view.finishSelection()
        let old = try XCTUnwrap(view.selectionToolbar)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("second.md")
        try view.showDocument("Replacement", at: url)
        XCTAssertNil(view.selectionToolbar)
        view.selectionActions = {
            ReaderSelectionActions(
                commentTitle: "Comment",
                comment: { XCTFail("Stale callback") })
        }
        old.buttons[0].performClick(nil)
    }

    func testGuidedModeOnlyComposesAfterChoosingText() throws {
        let (window, view) = try reader()
        defer { withExtendedLifetime(window) {} }
        let text = view.textView
        var opened = 0
        view.selectionActions = {
            ReaderSelectionActions(
                commentTitle: "Comment", autoCompose: true,
                comment: { opened += 1 })
        }
        text.setSelectedRange((text.string as NSString).range(of: " "))
        view.finishSelection()
        XCTAssertEqual(opened, 0)
        text.setSelectedRange((text.string as NSString).range(of: "the trail 🦊"))
        XCTAssertEqual(opened, 0)
        view.finishSelection()
        XCTAssertEqual(opened, 1)
        XCTAssertNil(view.selectionToolbar)
        view.selectionActions = { nil }
        view.finishSelection()
        XCTAssertNil(view.selectionToolbar)
    }

    func testSelectionUsesNearbySpaceWhenAHeadingWouldBeCovered() throws {
        let (window, view) = try reader(width: 336, text: "# Project planning\n\nRead the schedule.")
        defer { withExtendedLifetime(window) {} }
        let text = view.textView.string as NSString
        let heading = try XCTUnwrap(view.selectionAnchorRect(for: text.range(of: "Project planning")))
        let selection = text.range(of: "the schedule")
        view.textView.setSelectedRange(selection)
        view.finishSelection()
        let toolbar = try XCTUnwrap(view.selectionToolbar)
        XCTAssertGreaterThanOrEqual(toolbar.frame.minY, heading.maxY, "A heading must not look actionable")
        XCTAssertFalse(try XCTUnwrap(view.selectionAnchorRect(for: selection)).intersects(toolbar.frame))
    }

    func testActionsStayBelowASingleLineSelectionWhenBothAdjacentRowsHaveText() throws {
        // With both sidebars open, the selection can end at the right margin
        // while the preceding title and following paragraph both leave room.
        let (window, view) = try reader(
            width: 394, text: "# Rehearsal\n\nReport to the stage door by noon.\n\nDoors open at 10.")
        defer { withExtendedLifetime(window) {} }
        let text = view.textView.string as NSString
        let range = text.range(of: "stage door by noon")
        let anchor = try XCTUnwrap(view.selectionAnchorRect(for: range))
        let nextLine = try XCTUnwrap(view.selectionAnchorRect(for: text.range(of: "Doors open at 10.")))
        let size = NSSize(width: 170, height: ReaderChrome.actionSize + 8)
        for edge in [anchor.minX, anchor.maxX] {
            let placement = SelectionPlacement(
                text: view.textView, area: view.textView.visibleRect, anchor: anchor, selection: [anchor],
                pointer: NSPoint(x: edge, y: anchor.midY))
            let frame = try XCTUnwrap(placement.frame(for: size)?.frame)
            XCTAssertGreaterThanOrEqual(frame.minY, anchor.maxY)
            XCTAssertFalse(frame.intersects(nextLine))
        }
    }

    func testFloatingBarStaysClearOfComparisonHeaderAndTimelineWhenScrolled() throws {
        let (window, view) = try reader(width: 320)
        defer { withExtendedLifetime(window) {} }
        view.automaticallyAdjustsContentInsets = false
        view.contentInsets = NSEdgeInsets(top: 72, left: 0, bottom: 56, right: 0)
        let text = view.textView
        let range = (text.string as NSString).range(of: "Section 8 starts here.")
        text.setSelectedRange(range)
        view.revealRange(range)
        view.layoutSubtreeIfNeeded()
        text.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let anchor = try XCTUnwrap(view.selectionAnchorRect(for: range))
        let clip = view.contentView
        let top = view.contentInsets.top
        let bottom = view.contentInsets.bottom
        for y in [anchor.minY - top - 8, anchor.maxY + bottom + 8 - clip.bounds.height] {
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            view.reflectScrolledClipView(clip)
            text.textLayoutManager?.textViewportLayoutController.layoutViewport()
            view.finishSelection()
            let bar = try XCTUnwrap(view.selectionToolbar)
            let frame = text.convert(bar.frame, to: clip)
            XCTAssertGreaterThanOrEqual(frame.minY, clip.bounds.minY + top)
            XCTAssertLessThanOrEqual(frame.maxY, clip.bounds.maxY - bottom)
            XCTAssertFalse(bar.frame.intersects(try XCTUnwrap(view.selectionAnchorRect(for: range))))
        }
    }

    func testSmallDocumentAndNarrowColumn() throws {
        let (window, view) = try reader(width: 132, text: "One line.")
        defer { withExtendedLifetime(window) {} }
        view.textView.setSelectedRange(NSRange(location: 0, length: 3))
        view.finishSelection()
        let toolbar = try XCTUnwrap(view.selectionToolbar, "viewport: \(view.textView.visibleRect)")
        XCTAssertTrue(view.textView.visibleRect.contains(toolbar.frame))
        XCTAssertEqual(toolbar.buttons.last?.accessibilityLabel(), "Kommentar")
        XCTAssertEqual(toolbar.buttons.last?.toolTip, "Kommentar")
    }

    func testImmediateSelectionAfterRevealHasAnAnchorAndActions() throws {
        let phrase = "予約した本を受け取るには何が必要ですか？"
        let source = "# 図書館\n- [ ] 書架を整理する\n- 返却期限を確認する\n\n\(phrase)\n\n- 窓口へ。"
        let (window, view) = try reader(width: 1015, text: source)
        defer { withExtendedLifetime(window) {} }
        // The paragraph crosses the lower viewport edge. Do not give the
        // run loop another layout pass between revealing it and acting on it.
        window.setContentSize(NSSize(width: 1015, height: 164))
        view.layoutSubtreeIfNeeded()
        view.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        view.selectionRelated = { ("Erkunden", {}) }
        let text = view.textView
        let range = (text.string as NSString).range(of: phrase)
        text.setSelectedRange(range)
        view.revealRange(range)
        XCTAssertTrue(window.makeFirstResponder(text))
        view.finishSelection()
        XCTAssertEqual(view.sourceRange(for: range), (source as NSString).range(of: phrase))
        XCTAssertNotNil(view.selectionAnchorRect(for: range))
        XCTAssertEqual(view.selectionToolbar?.buttons.first?.title, "Erkunden")
    }

    func testScrollingDropsToolbarAndRevealedRangeHasFreshAnchor() throws {
        let (window, view) = try reader(width: 320)
        defer { withExtendedLifetime(window) {} }
        let text = view.textView
        let content = text.string as NSString
        let selected = content.range(of: "the trail 🦊 carefully before you go.")
        let distant = content.range(of: "Section 39")
        text.setSelectedRange(selected)
        view.finishSelection()
        XCTAssertNotNil(view.selectionToolbar)
        XCTAssertNotNil(view.selectionAnchorRect(for: selected))
        XCTAssertNil(view.selectionAnchorRect(for: distant))
        view.revealRange(distant)
        view.layoutSubtreeIfNeeded()
        text.textLayoutManager?.textViewportLayoutController.layoutViewport()
        XCTAssertNil(view.selectionToolbar)
        XCTAssertNil(view.selectionAnchorRect(for: selected))
        let visible = try XCTUnwrap(view.selectionAnchorRect(for: distant))
        XCTAssertTrue(text.visibleRect.contains(visible))
        XCTAssertEqual(text.selectedRange(), selected)
    }

    func testContextMenuExtendsStandardCommandsOnlyAtSelectedText() throws {
        let (window, view) = try reader(text: "Intro\n\n```swift\nlet example = 42\n```\n\nAfter.")
        defer { withExtendedLifetime(window) {} }
        let text = view.textView
        let range = (text.string as NSString).range(of: "example")
        var action = ""
        view.selectionConflict = { ("Review conflict", { action = "review conflict" }) }
        view.selectionHistory = { ("History", { action = "history" }) }
        view.selectionRelated = { ("Related", { action = "related" }) }
        view.selectionActions = {
            ReaderSelectionActions(
                commentTitle: "Comment",
                askAssistant: ("Ask Assistant", { action = "ask assistant" }),
                comment: { action = "comment" })
        }
        text.setSelectedRange(range)
        let anchor = try XCTUnwrap(view.selectionAnchorRect(for: range))
        let point = NSPoint(x: anchor.midX, y: anchor.midY)
        let click = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: text.convert(point, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try XCTUnwrap(text.menu(for: click))
        XCTAssertTrue(menu.items.contains { $0.action == ReaderView.copyCodeBlockAction })
        let original = NSMenu()
        original.addItem(withTitle: "Original", action: nil, keyEquivalent: "")
        XCTAssertTrue(view.selectionMenu(addingTo: original, at: .zero) === original)
        XCTAssertEqual(view.selectionMenu(addingTo: original, at: point)?.items.last?.title, "Original")
        XCTAssertEqual(original.numberOfItems, 1)
        for label in ["Review conflict", "Comment", "History", "Related", "Ask Assistant"] {
            let item = try XCTUnwrap(menu.item(withTitle: label))
            let selector = try XCTUnwrap(item.action)
            XCTAssertTrue(NSApp.sendAction(selector, to: item.target, from: item))
            XCTAssertEqual(action, label.lowercased())
            action = ""
            text.setSelectedRange(NSRange(location: 0, length: 3))
            XCTAssertTrue(NSApp.sendAction(selector, to: item.target, from: item))
            XCTAssertEqual(action, "")
            text.setSelectedRange(range)
        }
    }
}
