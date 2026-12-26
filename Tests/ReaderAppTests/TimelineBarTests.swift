import AppKit
import XCTest

@testable import ReaderApp

@MainActor
final class TimelineBarTests: XCTestCase {
    private let items = (0..<9).map { index in
        TimelineBar.Item(
            date: Date(timeIntervalSince1970: 1_748_880_000 + Double(index * 86400)),
            title: "Rollout limit \(index)", author: "Mira West", commit: index < 8 ? "1234abcd56" : nil)
    }

    private func controls(_ view: NSView) -> [NSControl] {
        view.subviews.flatMap { child in
            if let control = child as? NSControl { return [control] }
            return controls(child)
        }
    }

    private func button(_ key: String, in bar: TimelineBar) throws -> NSButton {
        let label = localized(key, table: "TimelineBar")
        return try XCTUnwrap(controls(bar).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label })
    }

    func testReadingRulerLeavesRoomForButtonsAndHidesOnlyTheCompactScopePicker() throws {
        _ = NSApplication.shared
        let widths: [CGFloat] = [350, 520, 800]
        for width in widths {
            let bar = TimelineBar(frame: NSRect(x: 0, y: 0, width: width, height: 32))
            bar.reading = true
            bar.update(items: items, selected: 1, scope: "Frage", focused: true, partial: false)
            bar.layoutSubtreeIfNeeded()
            XCTAssertEqual(bar.intrinsicContentSize.height, 32)
            let picker = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSegmentedControl }.first)
            if width == widths.first { XCTAssertTrue(picker.isHidden) }
            if width == widths.last { XCTAssertFalse(picker.isHidden) }
            let slider = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSlider }.first)
            XCTAssertFalse(slider.visibleRect.isEmpty)
            let visible = controls(bar).filter { !$0.isHiddenOrHasHiddenAncestor }
            for (index, control) in visible.enumerated() {
                let frame = control.convert(control.bounds, to: bar)
                XCTAssertTrue(bar.bounds.contains(frame))
                for other in visible.dropFirst(index + 1) {
                    XCTAssertFalse(frame.intersects(other.convert(other.bounds, to: bar)))
                }
            }
            let labels = visible.compactMap { $0 as? NSTextField }
            XCTAssertTrue(
                labels.contains { $0.stringValue == String(format: localized("changes.position"), 2, items.count) })
            bar.update(items: items, selected: 2, scope: "Frage", focused: true, partial: true)
            bar.layoutSubtreeIfNeeded()
            XCTAssertTrue(
                labels.contains { $0.stringValue == String(format: localized("changes.position"), 3, items.count) })
            XCTAssertTrue(labels.contains { $0.stringValue == localized("partialLabel", table: "TimelineBar") })
            try button("latest", in: bar).performClick(nil)
            XCTAssertEqual(slider.integerValue, items.count - 1)
        }
    }

    func testCompactAndExpandedTimelineKeepNavigationAndScopeVisible() throws {
        _ = NSApplication.shared
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 150))
        let controller = NSViewController()
        controller.view = view
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        let bar = TimelineBar()
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
        ])
        let slider = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSlider }.first)
        let picker = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSegmentedControl }.first)
        var focus: [Bool] = []
        bar.onFocus = { focus.append($0) }
        bar.update(items: items, selected: 3, scope: "Absatz", focused: true, partial: true)
        for width: CGFloat in [400, 760] {
            window.setContentSize(NSSize(width: width, height: 150))
            window.appearance = NSAppearance(named: width == 400 ? .darkAqua : .aqua)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(bar.bounds.height, 48)
            XCTAssertTrue(picker.isHidden)
            let ruler = slider.convert(slider.bounds, to: bar)
            XCTAssertTrue(bar.bounds.contains(ruler))
            XCTAssertFalse(ruler.isEmpty)
            try button("expand", in: bar).performClick(nil)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(bar.bounds.height, 96)
            XCTAssertEqual(slider.convert(slider.bounds, to: bar), ruler)
            XCTAssertFalse(picker.isHidden)
            XCTAssertEqual(picker.label(forSegment: 1), "Absatz")
            let visible = controls(bar).filter { !$0.isHiddenOrHasHiddenAncestor }
            XCTAssertTrue(
                visible.compactMap { $0 as? NSTextField }.contains {
                    $0.stringValue == timelineString("partialLabel")
                })
            for (index, control) in visible.enumerated() {
                let frame = control.convert(control.bounds, to: bar)
                XCTAssertTrue(bar.bounds.contains(frame))
                for other in visible.dropFirst(index + 1) {
                    XCTAssertFalse(frame.intersects(other.convert(other.bounds, to: bar)))
                }
            }
            picker.selectedSegment = width == 400 ? 0 : 1
            XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
            try button("collapse", in: bar).performClick(nil)
        }
        XCTAssertEqual(focus, [false, true])
        bar.update(items: items, selected: 1, scope: nil, focused: false, partial: false)
        try button("expand", in: bar).performClick(nil)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(picker.isHidden)
    }

    func testDateRulerMouseWheelKeyboardAndAccessibilityFollowTheSameChanges() throws {
        _ = NSApplication.shared
        let bar = TimelineBar(frame: NSRect(x: 0, y: 0, width: 400, height: 48))
        bar.update(items: items, selected: 8, scope: nil, focused: false, partial: true)
        bar.layoutSubtreeIfNeeded()
        let slider = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSlider }.first)
        let summary = try XCTUnwrap(slider.accessibilityValueDescription())
        XCTAssertTrue(summary.contains(localized("workingCopy", table: "ComparisonFooter")))
        XCTAssertTrue(summary.contains(localized("partial", table: "TimelineBar")))
        var selection: [Int] = []
        bar.onSelect = { selection.append($0) }
        let hover = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .mouseMoved, location: slider.convert(NSPoint(x: slider.bounds.midX, y: 14), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0,
                pressure: 0))
        slider.mouseMoved(with: hover)
        XCTAssertTrue(slider.toolTip?.contains(items[4].title) == true)
        XCTAssertTrue(slider.toolTip?.contains(items[4].author) == true)
        XCTAssertEqual(slider.integerValue, 8)
        XCTAssertEqual(slider.accessibilityValueDescription(), summary)
        XCTAssertTrue(selection.isEmpty)
        let click = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: slider.convert(NSPoint(x: -10, y: 14), to: nil), modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        slider.mouseDown(with: click)
        XCTAssertEqual(slider.toolTip, timelineString("scrub"))
        XCTAssertFalse(slider.accessibilityPerformDecrement())
        XCTAssertFalse(try button("older", in: bar).isEnabled)
        let drag = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDragged, location: slider.convert(NSPoint(x: slider.bounds.midX, y: 14), to: nil),
                modifierFlags: [], timestamp: 1, windowNumber: 0, context: nil, eventNumber: 2, clickCount: 1,
                pressure: 1))
        slider.mouseDragged(with: drag)
        slider.mouseDragged(with: drag)
        XCTAssertEqual(selection, [0, 4])
        let event = try XCTUnwrap(
            CGEvent(
                scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                wheel1: 1, wheel2: 0, wheel3: 0))
        slider.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
        let key = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                keyCode: 123))
        slider.keyDown(with: key)
        XCTAssertTrue(slider.accessibilityPerformIncrement())
        XCTAssertTrue(slider.accessibilityValueDescription()?.contains("1234abcd") == true)
        try button("newer", in: bar).performClick(nil)
        try button("last", in: bar).performClick(nil)
        XCTAssertFalse(slider.accessibilityPerformIncrement())
        XCTAssertFalse(try button("newer", in: bar).isEnabled)
        XCTAssertEqual(selection, [0, 4, 5, 4, 5, 6, 8])
    }

    func testReducedMotionKeepsBothSizesOfRulerTicksStill() {
        for slim in [false, true] {
            for major in [false, true] {
                func height(_ distance: CGFloat?, reduced: Bool = false) -> CGFloat {
                    TimelineBar.tickHeight(slim: slim, major: major, distance: distance, reduceMotion: reduced)
                }
                let resting = height(nil)
                XCTAssertGreaterThan(height(0), height(12))
                XCTAssertGreaterThan(height(12), resting)
                XCTAssertEqual(height(48), resting)
                XCTAssertEqual(height(0, reduced: true), resting)
                XCTAssertEqual(height(12, reduced: true), resting)
            }
        }
    }

    func testPointerPreviewIsTransientAndDoesNotNavigateOrReplaceCoverage() throws {
        _ = NSApplication.shared
        let bar = TimelineBar(frame: NSRect(x: 0, y: 0, width: 440, height: 32))
        bar.reading = true
        bar.update(items: items, selected: 8, scope: nil, focused: false, partial: true)
        bar.layoutSubtreeIfNeeded()
        bar.onSelect = { _ in XCTFail("Pointer inspection must not select a different revision") }
        let ruler = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSlider }.first)
        let value = try XCTUnwrap(ruler.accessibilityValueDescription())
        XCTAssertTrue(value.contains(timelineString("partial")))
        let event = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .mouseMoved, location: ruler.convert(NSPoint(x: ruler.bounds.midX, y: 12), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0,
                pressure: 0))
        func render() throws -> Data {
            let image = try XCTUnwrap(ruler.bitmapImageRepForCachingDisplay(in: ruler.bounds))
            ruler.cacheDisplay(in: ruler.bounds, to: image)
            return try XCTUnwrap(image.representation(using: .png, properties: [:]))
        }
        let resting = try render()
        ruler.mouseEntered(with: event)
        XCTAssertTrue(ruler.toolTip?.contains(items[4].title) == true)
        XCTAssertNotEqual(try render(), resting)
        bar.update(items: items, selected: 8, scope: nil, focused: false, partial: true)
        XCTAssertTrue(
            ruler.toolTip?.contains(items[4].title) == true, "Refreshing the same history must keep the preview.")
        ruler.mouseExited(with: event)
        XCTAssertEqual(ruler.toolTip, timelineString("scrub"))
        XCTAssertEqual(try render(), resting)
        XCTAssertEqual(ruler.accessibilityValueDescription(), value)
        ruler.mouseEntered(with: event)
        bar.update(items: [items[0]], selected: 0, scope: nil, focused: false, partial: false)
        XCTAssertNil(ruler.toolTip)
        XCTAssertFalse(ruler.isEnabled)
    }

    func testScrubEndsAtReleaseAndLosingKeyStatusCancelsTheGestureAndPreview() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 48),
            styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let bar = TimelineBar(frame: try XCTUnwrap(window.contentView).bounds)
        window.contentView = bar
        bar.update(items: items, selected: 0, scope: nil, focused: false, partial: false)
        bar.layoutSubtreeIfNeeded()
        let ruler = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSlider }.first)
        func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            let point = NSPoint(x: x, y: ruler.bounds.midY)
            return try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: ruler.convert(point, to: nil), modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1))
        }
        var visits = [Int]()
        bar.onSelect = { visits.append($0) }
        ruler.mouseDown(with: try event(.leftMouseDown, 1))
        ruler.mouseDragged(with: try event(.leftMouseDragged, ruler.bounds.midX))
        ruler.mouseUp(with: try event(.leftMouseUp, ruler.bounds.maxX - 1))
        XCTAssertEqual(visits, [4, 8])
        XCTAssertTrue(ruler.toolTip?.contains(items[8].title) == true)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertEqual(ruler.toolTip, timelineString("scrub"))
        ruler.mouseDown(with: try event(.leftMouseDown, ruler.bounds.midX))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        ruler.mouseDragged(with: try event(.leftMouseDragged, 1))
        ruler.mouseUp(with: try event(.leftMouseUp, 1))
        XCTAssertEqual(visits, [4, 8, 4])
        XCTAssertTrue(ruler.accessibilityPerformDecrement())
        XCTAssertEqual(visits.last, 3)
    }

    func testScopeChangeRetiresPointerGestureWithoutForgettingTheSelectedStop() async throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 424, height: 128),
            styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        let bar = TimelineBar(frame: host.bounds.insetBy(dx: 12, dy: 16))
        host.addSubview(bar)
        bar.reading = true
        bar.setExpanded(true)
        let scope = timelineString("paragraph")
        bar.update(items: items, selected: 4, scope: scope, focused: false, partial: false)
        host.layoutSubtreeIfNeeded()
        let slider = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSlider }.first)
        func event(_ type: NSEvent.EventType, at x: CGFloat) throws -> NSEvent {
            let point = NSPoint(x: x, y: slider.bounds.midY)
            return try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: slider.convert(point, to: nil), modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1))
        }
        var visits = [Int]()
        bar.onSelect = { visits.append($0) }
        slider.mouseMoved(with: try event(.mouseMoved, at: slider.bounds.midX))
        XCTAssertTrue(slider.toolTip?.contains(items[4].title) == true)
        bar.setFrameSize(NSSize(width: 350, height: 96))
        bar.layoutSubtreeIfNeeded()
        XCTAssertEqual(slider.toolTip, timelineString("scrub"))
        slider.mouseDown(with: try event(.leftMouseDown, at: 0))
        XCTAssertEqual(visits, [0])
        let paragraph = [items[0], items[4], items[8]]
        bar.update(items: paragraph, selected: 1, scope: scope, focused: true, partial: false)
        bar.layoutSubtreeIfNeeded()
        slider.mouseDragged(with: try event(.leftMouseDragged, at: slider.bounds.maxX))
        slider.mouseUp(with: try event(.leftMouseUp, at: slider.bounds.maxX))
        try await captureExploreWindow(window, named: "timeline-scope-reset")
        XCTAssertEqual(visits, [0])
        XCTAssertEqual(slider.integerValue, 1)
        XCTAssertTrue(slider.accessibilityValueDescription()?.contains(items[4].title) == true)
        XCTAssertTrue(slider.accessibilityPerformIncrement())
        XCTAssertEqual(visits, [0, 2])
    }

    func testFocusedHistoryKeyboardAndAccessibilityKeepTheSelectedRevisionInSync() async throws {
        _ = NSApplication.shared
        let host = NSViewController()
        host.view = NSView(frame: NSRect(x: 0, y: 0, width: 580, height: 128))
        let window = NSWindow(contentViewController: host)
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        let bar = TimelineBar(frame: host.view.bounds.insetBy(dx: 12, dy: 16), increasedContrast: { _ in true })
        host.view.addSubview(bar)
        bar.reading = true
        bar.update(items: items, selected: 4, scope: timelineString("paragraph"), focused: true, partial: true)
        bar.setExpanded(true)
        host.view.layoutSubtreeIfNeeded()
        let ruler = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSlider }.first)
        XCTAssertTrue(window.makeFirstResponder(ruler))
        var visited = [Int]()
        bar.onSelect = { visited.append($0) }
        func press(_ code: UInt16) throws {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: code))
            window.firstResponder?.keyDown(with: event)
        }
        try press(115)  // Home
        XCTAssertFalse(ruler.accessibilityPerformDecrement())
        try press(124)  // Right
        try press(119)  // End
        XCTAssertFalse(ruler.accessibilityPerformIncrement())
        XCTAssertTrue(ruler.accessibilityPerformDecrement())
        XCTAssertEqual(visited, [0, 1, items.count - 1, items.count - 2])
        XCTAssertTrue(window.firstResponder === ruler)
        let summary = try XCTUnwrap(ruler.accessibilityValueDescription())
        XCTAssertTrue(summary.contains(items[items.count - 2].title))
        XCTAssertTrue(summary.contains(timelineString("paragraph")))
        XCTAssertTrue(summary.contains(timelineString("partial")))
        try await captureExploreWindow(window, named: "timeline-keyboard-contrast")
    }

    func testParagraphScopeFitsBesideBothSidebarsAndKeepsItsNameWhenCollapsed() throws {
        _ = NSApplication.shared
        let bar = TimelineBar(frame: NSRect(x: 0, y: 0, width: 490, height: 32))
        bar.reading = true
        let paragraph = timelineString("paragraph")
        bar.update(items: items, selected: 1, scope: paragraph, focused: true, partial: false)
        bar.layoutSubtreeIfNeeded()
        let picker = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSegmentedControl }.first)
        let slider = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSlider }.first)
        XCTAssertFalse(picker.isHidden)
        XCTAssertEqual(picker.label(forSegment: picker.selectedSegment), paragraph)
        let track = slider.frame
        XCTAssertTrue(slider.accessibilityPerformIncrement())
        bar.layoutSubtreeIfNeeded()
        XCTAssertEqual(slider.frame, track)
        bar.setFrameSize(NSSize(width: 350, height: 32))
        bar.layoutSubtreeIfNeeded()
        XCTAssertTrue(picker.isHidden)
        let scope = try XCTUnwrap(
            controls(bar).compactMap { $0 as? NSTextField }.first {
                !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == paragraph
            })
        XCTAssertGreaterThanOrEqual(scope.frame.width, scope.intrinsicContentSize.width)
        XCTAssertTrue(slider.accessibilityValueDescription()?.contains(paragraph) == true)
    }

    func testVisitComparisonNeverMovesTheStopsWhilePreviewingAnEarlierChange() throws {
        _ = NSApplication.shared
        let bar = TimelineBar(frame: NSRect(x: 0, y: 0, width: 490, height: 32))
        bar.reading = true
        var opened = 0
        bar.onVisit = { opened += 1 }
        bar.update(items: items, selected: items.count - 1, scope: nil, focused: false, partial: false)
        bar.layoutSubtreeIfNeeded()
        let slider = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSlider }.first)
        let track = slider.frame
        let compare = try button("sinceVisit", in: bar)
        XCTAssertTrue(compare.isEnabled)
        XCTAssertTrue(slider.accessibilityPerformDecrement())
        bar.layoutSubtreeIfNeeded()
        XCTAssertEqual(track, slider.frame)
        XCTAssertFalse(compare.isEnabled)
        compare.performClick(nil)
        XCTAssertEqual(opened, 0)
        XCTAssertTrue(slider.accessibilityPerformIncrement())
        bar.layoutSubtreeIfNeeded()
        compare.performClick(nil)
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(track, slider.frame)
    }

    func testMinimumWidthAllowsDraggingToEveryStopWithoutLosingScopeOrPosition() throws {
        _ = NSApplication.shared
        let history = Array(repeating: items[0], count: 49)
        for reading in [true, false] {
            let bar = TimelineBar(frame: NSRect(x: 0, y: 0, width: 286, height: reading ? 32 : 48))
            bar.reading = reading
            bar.update(items: history, selected: 0, scope: "Absatz", focused: true, partial: true)
            bar.layoutSubtreeIfNeeded()
            let visible = controls(bar).filter { !$0.isHiddenOrHasHiddenAncestor }
            let slider = try XCTUnwrap(visible.compactMap { $0 as? NSSlider }.first)
            let buttons = visible.compactMap { $0 as? NSButton }.compactMap { $0.accessibilityLabel() }
            let commands = ["older", "newer", reading ? "latest" : "last", "expand"]
            XCTAssertEqual(Set(buttons), Set(commands.map(timelineString)))
            XCTAssertTrue(slider.accessibilityValueDescription()?.contains("Absatz") == true)
            XCTAssertTrue(
                visible.compactMap { $0 as? NSTextField }.contains {
                    $0.stringValue == localized("partialLabel", table: "TimelineBar")
                })
            for (index, control) in visible.enumerated() {
                let frame = control.convert(control.bounds, to: bar)
                XCTAssertTrue(bar.bounds.contains(frame))
                for other in visible.dropFirst(index + 1) {
                    XCTAssertFalse(frame.intersects(other.convert(other.bounds, to: bar)))
                }
            }
            var positions = [Int]()
            let rulerFrame = slider.frame
            bar.onSelect = { positions.append($0) }
            for x in 0...Int(slider.bounds.width) {
                let event = try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: x == 0 ? .leftMouseDown : .leftMouseDragged,
                        location: slider.convert(NSPoint(x: x, y: 12), to: nil),
                        modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                        eventNumber: x, clickCount: 1, pressure: 1))
                if x == 0 { slider.mouseDown(with: event) } else { slider.mouseDragged(with: event) }
            }
            XCTAssertEqual(positions, Array(1...48))
            bar.layoutSubtreeIfNeeded()
            XCTAssertEqual(slider.frame, rulerFrame)
            let counter = try XCTUnwrap(
                visible.compactMap { $0 as? NSTextField }.first {
                    $0.stringValue == String(format: localized("changes.position"), history.count, history.count)
                })
            XCTAssertGreaterThanOrEqual(counter.frame.width, counter.intrinsicContentSize.width)
        }
    }

    func testDenseHistoryStaysNavigableAtCompactWidth() throws {
        _ = NSApplication.shared
        let bar = TimelineBar(frame: NSRect(x: 0, y: 0, width: 376, height: 48))
        let slider = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSlider }.first)
        let history = Array(repeating: items[0], count: 48)
        bar.update(items: history, selected: 0, scope: nil, focused: false, partial: true)
        bar.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(slider.bitmapImageRepForCachingDisplay(in: slider.bounds))
        slider.cacheDisplay(in: slider.bounds, to: bitmap)
        XCTAssertEqual(bitmap.size, slider.bounds.size)
        var selections: [Int] = []
        bar.onSelect = { selections.append($0) }
        for _ in 1..<48 { XCTAssertTrue(slider.accessibilityPerformIncrement()) }
        XCTAssertFalse(slider.accessibilityPerformIncrement())
        XCTAssertEqual(selections, Array(1..<48))
        XCTAssertEqual(slider.integerValue, 47)
    }

    func testEmptyAndSingleRevisionNeverSendInvalidSelections() throws {
        _ = NSApplication.shared
        let bar = TimelineBar(frame: NSRect(x: 0, y: 0, width: 400, height: 48))
        let slider = try XCTUnwrap(controls(bar).compactMap { $0 as? NSSlider }.first)
        bar.onSelect = { _ in XCTFail("No other changes") }
        bar.onVisit = { XCTFail("No earlier visit to compare") }
        for revisions in [[], [items[0]]] {
            bar.update(items: revisions, selected: 8, scope: nil, focused: false, partial: false)
            bar.layoutSubtreeIfNeeded()
            let labels = controls(bar).compactMap { $0 as? NSTextField }.filter { !$0.isHiddenOrHasHiddenAncestor }
            let position = String(format: localized("changes.position"), revisions.count, revisions.count)
            XCTAssertTrue(labels.contains { $0.stringValue == position })
            XCTAssertFalse(slider.isEnabled)
            XCTAssertFalse(slider.accessibilityPerformIncrement())
            for key in ["older", "newer", "last", "expand", "sinceVisit"] {
                XCTAssertFalse(try button(key, in: bar).isEnabled)
            }
        }
    }
}
