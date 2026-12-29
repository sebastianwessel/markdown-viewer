import AppKit
import XCTest

@testable import ReaderApp

final class DocumentChangesViewTests: XCTestCase {
    @MainActor
    func testIconChoicesAreIndependentAndHaveAccessibleDescriptiveTitles() throws {
        _ = NSApplication.shared
        let accessory = DocumentChangesView()
        let window = NSWindow(contentViewController: accessory)
        window.setContentSize(NSSize(width: 720, height: 32))
        defer { window.close() }

        accessory.update(renderMode: .rendered, displayMode: .inline, current: 0, changes: ["First", "Second"])
        accessory.view.layoutSubtreeIfNeeded()
        let (rendering, display) = try selectors(in: accessory.view)
        XCTAssertEqual(rendering.segmentCount, DocumentChangesView.RenderMode.allCases.count)
        XCTAssertEqual(display.segmentCount, DocumentChangesView.DisplayMode.allCases.count)
        for mode in DocumentChangesView.RenderMode.allCases {
            XCTAssertEqual(rendering.toolTip(forSegment: mode.rawValue), mode.title)
            XCTAssertEqual(rendering.image(forSegment: mode.rawValue)?.accessibilityDescription, mode.title)
            XCTAssertNotNil(NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil))
        }
        for mode in DocumentChangesView.DisplayMode.allCases {
            XCTAssertEqual(display.toolTip(forSegment: mode.rawValue), mode.title)
            XCTAssertEqual(display.image(forSegment: mode.rawValue)?.accessibilityDescription, mode.title)
            XCTAssertNotNil(NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil))
        }

        var renderMode: DocumentChangesView.RenderMode?
        var displayMode: DocumentChangesView.DisplayMode?
        accessory.onRenderModeChange = { renderMode = $0 }
        accessory.onDisplayModeChange = { displayMode = $0 }
        rendering.selectedSegment = DocumentChangesView.RenderMode.raw.rawValue
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(rendering.action), to: rendering.target, from: rendering))
        XCTAssertEqual(renderMode, .raw)
        XCTAssertNil(displayMode)
        XCTAssertEqual(display.selectedSegment, DocumentChangesView.DisplayMode.inline.rawValue)

        display.selectedSegment = DocumentChangesView.DisplayMode.sideBySide.rawValue
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(display.action), to: display.target, from: display))
        XCTAssertEqual(displayMode, .sideBySide)
        XCTAssertEqual(rendering.selectedSegment, DocumentChangesView.RenderMode.raw.rawValue)

        accessory.update(renderMode: .rendered, displayMode: .sideBySide, current: 1, changes: ["First", "Second"])
        XCTAssertTrue(rendering.isHidden)
        XCTAssertEqual(rendering.selectedSegment, DocumentChangesView.RenderMode.rendered.rawValue)
        XCTAssertEqual(display.selectedSegment, DocumentChangesView.DisplayMode.sideBySide.rawValue)
        accessory.update(
            renderMode: .raw, displayMode: .inline, current: 1, changes: ["First", "Second"])
        XCTAssertTrue(try selectors(in: accessory.view).0 === rendering)
        XCTAssertEqual(rendering.selectedSegment, DocumentChangesView.RenderMode.raw.rawValue)
    }

    @MainActor
    func testOneRowControlsFitAtCompactAndCombinedHeaderWidths() throws {
        _ = NSApplication.shared
        let accessory = DocumentChangesView()
        let window = NSWindow(contentViewController: accessory)
        defer { window.close() }
        accessory.update(
            renderMode: .raw, displayMode: .inline, current: 1, changes: ["First", "Second", "Third"])

        for width in [720, 310, 288, 720] {
            window.setContentSize(NSSize(width: width, height: 32))
            accessory.view.layoutSubtreeIfNeeded()
            let (rendering, display) = try selectors(in: accessory.view)
            let buttons = visibleSubviews(of: accessory.view).compactMap { $0 as? NSButton }
            let navigation = try ["changes.previous", "changes.next", "changes.list"].map { key in
                try XCTUnwrap(buttons.first(where: { $0.toolTip == localized(key) }))
            }
            let controls = [rendering, display] as [NSView] + navigation
            var previous: NSRect?
            for control in controls {
                let frame = accessory.view.convert(control.bounds, from: control)
                XCTAssertFalse(frame.isEmpty)
                if let button = control as? NSButton, let image = button.image {
                    XCTAssertGreaterThanOrEqual(frame.width, image.size.width)
                    XCTAssertGreaterThanOrEqual(frame.height, image.size.height)
                }
                XCTAssertGreaterThanOrEqual(frame.minX, 0)
                XCTAssertLessThanOrEqual(frame.maxX, accessory.view.bounds.width)
                XCTAssertGreaterThanOrEqual(frame.minY, 0)
                XCTAssertLessThanOrEqual(frame.maxY, accessory.view.bounds.height)
                if let previous {
                    if accessory.view.userInterfaceLayoutDirection == .rightToLeft {
                        XCTAssertLessThanOrEqual(frame.maxX, previous.minX)
                    } else {
                        XCTAssertGreaterThanOrEqual(frame.minX, previous.maxX)
                    }
                    XCTAssertEqual(frame.midY, previous.midY, accuracy: 3)
                }
                previous = frame
            }
            XCTAssertTrue(navigation.allSatisfy(\.isEnabled))
            let status = try XCTUnwrap(
                visibleSubviews(of: accessory.view).compactMap { $0 as? NSTextField }
                    .first { $0.stringValue == String(format: localized("changes.position"), 2, 3) })
            XCTAssertGreaterThanOrEqual(status.frame.width + 2, status.intrinsicContentSize.width)
            XCTAssertEqual(status.accessibilityLabel(), String(format: localized("comparison.position"), 2, 3))
            XCTAssertEqual(status.accessibilityHelp(), "Second")
            XCTAssertEqual(navigation[0].accessibilityHelp(), "First")
            XCTAssertEqual(navigation[1].accessibilityHelp(), "Third")
        }
    }

    @MainActor
    func testChangeListOpensTheHighlightedPassageAndRetiresOldChoicesOnRefresh() async throws {
        _ = NSApplication.shared
        let accessory = DocumentChangesView()
        let window = NSWindow(contentViewController: accessory)
        window.setContentSize(NSSize(width: 420, height: 45))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        var visits = [Int]()
        accessory.onSelectChange = { visits.append($0) }
        #if !APP_STORE
            accessory.onCheckTogether = {}
        #endif
        let entries = [
            "1 · Confirm the arrival date", "2 · Check the route and notify the coordinator",
            "3 · Return the keys",
        ]
        accessory.update(renderMode: .rendered, displayMode: .inline, current: 1, changes: entries)
        let button = try XCTUnwrap(
            visibleSubviews(of: accessory.view).compactMap { $0 as? NSButton }.first {
                $0.toolTip == localized("changes.list")
            })
        button.performClick(nil)
        let root = try XCTUnwrap(accessory.list.contentViewController?.view)
        let table = try XCTUnwrap(visibleSubviews(of: root).compactMap { $0 as? NSTableView }.first)
        XCTAssertEqual(table.selectedRow, 1)
        if let panel = root.window { try await captureExploreWindow(panel, named: "compare-change-list") }
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(table.visibleRect.contains(table.rect(ofRow: table.selectedRow)), "Show the selected change.")
        let enter = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
        table.selectRowIndexes([2], byExtendingSelection: false)
        button.performClick(nil)
        XCTAssertFalse(accessory.list.isShown)
        XCTAssertTrue(visits.isEmpty)
        button.performClick(nil)
        XCTAssertEqual(table.selectedRow, 1)
        table.selectRowIndexes([2], byExtendingSelection: false)
        table.keyDown(with: enter)
        XCTAssertEqual(visits, [2])
        XCTAssertFalse(accessory.list.isShown)
        button.performClick(nil)
        accessory.showLoading()
        XCTAssertFalse(accessory.list.isShown)
        XCTAssertEqual(table.numberOfRows, 0)
        table.keyDown(with: enter)
        XCTAssertEqual(visits, [2])
    }

    @MainActor
    func testLoadingAndErrorKeepTheirMessageAndDisableStaleNavigation() throws {
        _ = NSApplication.shared
        let accessory = DocumentChangesView()
        let window = NSWindow(contentViewController: accessory)
        window.setContentSize(NSSize(width: 310, height: 90))
        defer { window.close() }
        accessory.update(renderMode: .raw, displayMode: .inline, current: 1, changes: ["First", "Second", "Third"])
        let (rendering, display) = try selectors(in: accessory.view)
        let buttons = visibleSubviews(of: accessory.view).compactMap { $0 as? NSButton }
        accessory.showLoading()
        XCTAssertFalse(rendering.isEnabled)
        XCTAssertFalse(display.isEnabled)
        for key in ["changes.previous", "changes.next", "changes.list"] {
            let button = try XCTUnwrap(buttons.first { $0.toolTip == localized(key) })
            XCTAssertFalse(button.isEnabled)
            XCTAssertTrue(button.isHiddenOrHasHiddenAncestor)
        }

        accessory.setStatus(localized("comparison.branchUnavailable"))
        accessory.view.layoutSubtreeIfNeeded()
        let message = try XCTUnwrap(
            visibleSubviews(of: accessory.view).compactMap { $0 as? NSTextField }
                .first { $0.stringValue == localized("comparison.branchUnavailable") })
        XCTAssertEqual(message.maximumNumberOfLines, 1)
        XCTAssertEqual(message.lineBreakMode, .byTruncatingTail)
        XCTAssertEqual(message.toolTip, localized("comparison.branchUnavailable"))
        XCTAssertEqual(message.accessibilityLabel(), message.toolTip)
        XCTAssertNotEqual(message.accessibilityHelp(), "Second")
        XCTAssertFalse(buttons.contains { ["First", "Third"].contains($0.accessibilityHelp() ?? "") })
        XCTAssertFalse(rendering.isEnabled)

        accessory.update(renderMode: .raw, displayMode: .sideBySide, current: 0, changes: ["First", "Second"])
        XCTAssertTrue(rendering.isEnabled)
        XCTAssertTrue(display.isEnabled)
        XCTAssertEqual(message.stringValue, String(format: localized("changes.position"), 1, 2))
        XCTAssertEqual(message.toolTip, String(format: localized("comparison.position"), 1, 2))
        XCTAssertEqual(rendering.selectedSegment, DocumentChangesView.RenderMode.raw.rawValue)
        XCTAssertEqual(display.selectedSegment, DocumentChangesView.DisplayMode.sideBySide.rawValue)

        accessory.select(1)
        XCTAssertEqual(message.accessibilityLabel(), String(format: localized("comparison.position"), 2, 2))
        XCTAssertEqual(message.accessibilityHelp(), "Second")
        XCTAssertFalse(buttons.contains { $0.accessibilityHelp() == "Second" })
        XCTAssertEqual(rendering.selectedSegment, DocumentChangesView.RenderMode.raw.rawValue)
        XCTAssertTrue(rendering.isHidden)
        XCTAssertFalse(try XCTUnwrap(buttons.first { $0.toolTip == localized("changes.next") }).isEnabled)
        XCTAssertTrue(try XCTUnwrap(buttons.first { $0.toolTip == localized("changes.previous") }).isEnabled)
        accessory.showLoading()
        let spinner = try XCTUnwrap(visibleSubviews(of: accessory.view).compactMap { $0 as? NSProgressIndicator }.first)
        accessory.clear()
        XCTAssertTrue(spinner.isHidden)
        XCTAssertTrue(message.stringValue.isEmpty)
        XCTAssertFalse(display.isEnabled)
    }

    @MainActor
    private func selectors(in view: NSView) throws -> (NSSegmentedControl, NSSegmentedControl) {
        let selectors = visibleSubviews(of: view).compactMap { $0 as? NSSegmentedControl }
        return try (
            XCTUnwrap(selectors.first { $0.accessibilityLabel() == reviewControlsString("reviewControls.rendering") }),
            XCTUnwrap(selectors.first { $0.accessibilityLabel() == reviewControlsString("reviewControls.layout") })
        )
    }

    @MainActor
    private func visibleSubviews(of view: NSView) -> [NSView] {
        view.subviews.filter { !$0.isHidden }.flatMap { [$0] + visibleSubviews(of: $0) }
    }
}
