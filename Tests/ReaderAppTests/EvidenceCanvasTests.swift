import AppKit
import SwiftUI
import XCTest

@testable import ReaderApp

/// A control can enter an AppKit tracking loop inside mouseDown. Make the
/// release available to that loop, or deliver it directly if none ran.
@MainActor
private final class EvidenceGesture: NSObject {
    var pending = [NSEvent]()

    @objc func track(_ timer: Timer) {
        for event in pending.reversed() { NSApp.postEvent(event, atStart: true) }
        pending.removeAll()
    }
}

@MainActor
func sendEvidenceClick(at point: NSPoint, in window: NSWindow, dragBy offset: CGSize? = nil) throws {
    var location = point
    func event(_ type: NSEvent.EventType) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    let press = try event(.leftMouseDown)
    let gesture = EvidenceGesture()
    if let offset {
        location.x += offset.width
        location.y += offset.height
        gesture.pending.append(try event(.leftMouseDragged))
    }
    gesture.pending.append(try event(.leftMouseUp))
    let timer = Timer(
        timeInterval: 0.01, target: gesture, selector: #selector(EvidenceGesture.track(_:)), userInfo: nil,
        repeats: false)
    RunLoop.main.add(timer, forMode: .eventTracking)
    window.sendEvent(press)
    timer.invalidate()
    for next in gesture.pending { window.sendEvent(next) }
}

@MainActor
final class EvidenceCanvasTests: XCTestCase {
    private let atlas = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Atlas")

    private func passage(_ path: String, containing phrase: String) throws -> RelatedPassage {
        let file = atlas.appendingPathComponent(path)
        let text = try String(contentsOf: file, encoding: .utf8)
        let page = try PassageLibrary.Page(file: file, bytes: Data(text.utf8), source: text)
        return try page.excerpt(XCTUnwrap(page.lines.first { $0.text.contains(phrase) }))
    }

    private func click(_ point: NSPoint, in view: NSView, dragBy offset: CGSize? = nil) throws {
        try sendEvidenceClick(at: view.convert(point, to: nil), in: XCTUnwrap(view.window), dragBy: offset)
    }

    private func key(
        _ value: String, _ code: UInt16, in window: NSWindow, flags: NSEvent.ModifierFlags = []
    ) throws {
        window.sendEvent(
            try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: value, charactersIgnoringModifiers: value, isARepeat: false,
                    keyCode: code)))
    }

    func testClickReleasesAnAppKitTrackingLoopBeforeMouseDownReturns() throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session.")
        final class TrackingView: NSView {
            var releases = 0
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func mouseDown(with event: NSEvent) {
                // AppKit's event queue is shared by all test windows. A release
                // from an earlier gesture must not count as this one.
                var unrelated = [NSEvent]()
                defer { for other in unrelated.reversed() { NSApp.postEvent(other, atStart: true) } }
                let deadline = Date(timeIntervalSinceNow: 1)
                while let release = NSApp.nextEvent(
                    matching: .leftMouseUp, until: deadline, inMode: .eventTracking, dequeue: true)
                {
                    if release.windowNumber == event.windowNumber {
                        releases += 1
                        return
                    }
                    unrelated.append(release)
                }
                XCTFail("No matching release while tracking the pressed control")
            }
            override func mouseUp(with event: NSEvent) { releases += 1 }
        }
        _ = NSApplication.shared
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let view = TrackingView()
        panel.contentView = view
        panel.orderBack(nil)
        let other = NSPanel(contentRect: panel.frame, styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        let unrelated = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseUp, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: other.windowNumber,
                context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        NSApp.postEvent(unrelated, atStart: true)
        try click(NSPoint(x: 60, y: 50), in: view)
        XCTAssertEqual(view.releases, 1)
        let remaining = NSApp.nextEvent(
            matching: .leftMouseUp, until: .distantPast, inMode: .eventTracking, dequeue: true)
        XCTAssertEqual(remaining?.windowNumber, other.windowNumber)
        XCTAssertEqual(remaining?.eventNumber, unrelated.eventNumber)
    }

    private func viewport(in view: NSView?) -> EvidenceViewport? {
        guard let view else { return nil }
        if let scroll = view as? EvidenceViewport { return scroll }
        for child in view.subviews { if let scroll = viewport(in: child) { return scroll } }
        return nil
    }

    func testMovingTheDeskOrLeavingTheWindowCannotRetargetAPressedLink() throws {
        _ = NSApplication.shared
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let canvas = EvidenceViewport(frame: try XCTUnwrap(panel.contentView).bounds)
        panel.contentView = canvas
        let board = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: 300))
        canvas.documentView = board
        canvas.layoutSubtreeIfNeeded()
        for id in 0...1 {
            let x = CGFloat(id) * 360
            canvas.pageFrames[id] = NSRect(x: x, y: 0, width: 360, height: 300)
            canvas.linkFrames[id] = NSRect(x: x + 20, y: 120, width: 320, height: 60)
        }
        canvas.focus(0)
        let point = board.convert(NSPoint(x: 180, y: 150), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        var opened = [Int]()
        canvas.open = { opened.append($0) }
        canvas.select = { _ in XCTFail("A cancelled link press must not focus a paper.") }
        canvas.mouseDown(with: try event(.leftMouseDown))
        canvas.focus(1)
        XCTAssertTrue(try XCTUnwrap(canvas.linkFrames[1]).contains(board.convert(point, from: nil)))
        canvas.mouseUp(with: try event(.leftMouseUp))
        XCTAssertTrue(opened.isEmpty)
        canvas.mouseDown(with: try event(.leftMouseDown))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        canvas.mouseUp(with: try event(.leftMouseUp))
        XCTAssertTrue(opened.isEmpty)
        canvas.mouseDown(with: try event(.leftMouseDown))
        canvas.setReading(true)
        XCTAssertNil(canvas.hitTest(point))
        canvas.setReading(false)
        canvas.mouseUp(with: try event(.leftMouseUp))
        XCTAssertTrue(opened.isEmpty)
        canvas.mouseDown(with: try event(.leftMouseDown))
        canvas.mouseUp(with: try event(.leftMouseUp))
        XCTAssertEqual(opened, [1])
    }

    func testDisclosureOpensAndClosesFromTheFarEdgeOfItsRow() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session.")
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        var showing = false
        let host = NSHostingView(
            rootView: VStack(spacing: 0) {
                ReviewDisclosure(title: "Source [1]") {
                    Text("Check this value.")
                        .onAppear { showing = true }
                        .onDisappear { showing = false }
                }
                Spacer()
            }.frame(width: 290, height: 110))
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        panel.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        let point = NSPoint(x: host.bounds.maxX - 6, y: host.isFlipped ? 14 : host.bounds.maxY - 14)
        for expected in [true, false] {
            try click(point, in: host)
            for _ in 0..<100 where showing != expected { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(showing, expected)
        }
    }

    private func mounted(
        source: RelatedPassage, related: [RelatedPassage], definition: Bool, dark: Bool,
        inspect: (NSWindow, EvidenceViewport) async throws -> Void
    ) async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session.")
        _ = NSApplication.shared
        let owner = try ReaderWindow(root: atlas, document: nil)
        defer { owner.close() }
        let panel = try XCTUnwrap(owner.window)
        panel.setFrameAutosaveName("")
        panel.setContentSize(NSSize(width: 1320, height: 760))
        let count = atlas.pathComponents.count
        var visits = [RelatedPassage]()
        var launches = 0
        let pages = EvidencePages(
            source: source, related: related,
            path: { $0.url.pathComponents.dropFirst(count).joined(separator: "/") },
            launcherOnly: true, suppliesDefinition: definition,
            presentCanvas: { [weak owner] pages in
                launches += 1
                return owner?.presentEvidence(pages, returningTo: knowledgeString("check")) != nil
            },
            onOpen: { [weak panel] passage in
                XCTAssertNil(panel?.attachedSheet, "A visit must leave the papers in the workspace.")
                visits.append(passage)
            })
        // Laying out the AppKit host does not guarantee that SwiftUI has
        // installed the launcher's hit target. Measure the button, not its parent.
        let ready = expectation(description: "Explore laid out its launcher")
        var launcherFrame: CGRect?
        let host = NSHostingView(
            rootView:
                pages
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named("host"))
                } action: { frame in
                    guard !frame.isEmpty else { return }
                    if launcherFrame == nil { ready.fulfill() }
                    launcherFrame = frame
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .coordinateSpace(name: "host")
                .environment(\.colorScheme, dark ? .dark : .light))
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.sizingOptions = []
        owner.displayFolderContent(host, title: knowledgeString("check"), root: atlas) {}
        owner.showWindow(nil)
        panel.contentView?.layoutSubtreeIfNeeded()
        host.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        await fulfillment(of: [ready], timeout: 3)
        let launcher = try XCTUnwrap(launcherFrame)
        let point = NSPoint(x: launcher.midX, y: host.isFlipped ? launcher.midY : host.bounds.height - launcher.midY)
        XCTAssertTrue(host.visibleRect.contains(point))
        try click(point, in: host)
        for _ in 0..<120 {
            panel.contentView?.layoutSubtreeIfNeeded()
            if let papers = owner.evidenceContent, let canvas = viewport(in: papers),
                canvas.pageFrames.count == related.count + 1, canvas.linkFrames.count == related.count + 1,
                !canvas.visibleRect.isEmpty
            {
                XCTAssertEqual(launches, 1, "The click must activate the Explore launcher exactly once.")
                XCTAssertNil(panel.attachedSheet)
                XCTAssertTrue(host.isHidden)
                XCTAssertTrue(owner.reviewContent === host)
                XCTAssertEqual(owner.visibleReviewTitle, evidenceString("compare"))
                try await inspect(panel, canvas)
                XCTAssertTrue(visits.isEmpty, "Canvas navigation must not open a file.")
                canvas.fit()
                let link = try XCTUnwrap(canvas.linkFrames[1])
                try click(NSPoint(x: link.maxX - 4, y: link.maxY - 5), in: XCTUnwrap(canvas.documentView))
                for _ in 0..<120 where visits.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
                XCTAssertEqual(visits.count, 1)
                XCTAssertTrue(visits.first?.sameSource(as: related[0]) == true)
                XCTAssertTrue(owner.evidenceContent === papers)
                owner.goBack(nil)
                XCTAssertNil(owner.evidenceContent)
                XCTAssertTrue(owner.reviewContent === host)
                XCTAssertFalse(host.isHidden)
                XCTAssertEqual(owner.visibleReviewTitle, knowledgeString("check"))
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let papers = try XCTUnwrap(
            owner.evidenceContent,
            "Expected papers after one click. Launches \(launches), button \(launcher), dark \(dark).")
        let canvas = try XCTUnwrap(viewport(in: papers))
        XCTFail(
            "Incomplete evidence layout. Canvas \(canvas.visibleRect), "
                + "pages \(canvas.pageFrames.count), links \(canvas.linkFrames.count), expected \(related.count + 1).")
    }

    func testAtlasSourcesFitAndRemainReachableAfterZoomAndPan() async throws {
        let source = try passage("product/clarity.md", containing: "error rate exceeds 2%")
        let related = [
            try passage("operations/rollout.md", containing: "If the error rate exceeds"),
            try passage("decisions/002-alarm.md", containing: "For 2.4, route back"),
            try passage("operations/rollback.md", containing: "The alarm fires after"),
        ]
        for dark in [false, true] {
            try await mounted(source: source, related: related, definition: false, dark: dark) { window, canvas in
                canvas.fit()
                let frames = canvas.pageFrames
                XCTAssertEqual(Set(frames.keys), Set(0...related.count))
                for (id, frame) in frames {
                    XCTAssertFalse(frame.isEmpty)
                    XCTAssertFalse(frames.contains { $0.key != id && $0.value.intersects(frame) })
                    XCTAssertTrue(canvas.documentVisibleRect.intersects(frame))
                }
                let appearance = dark ? "dark" : "light"
                try await captureExploreWindow(window, named: "atlas-canvas-\(appearance)")
                let fit = canvas.magnification
                let board = try XCTUnwrap(canvas.documentView)
                let edge = NSPoint(x: 8, y: canvas.bounds.midY)
                XCTAssertFalse(board.bounds.contains(board.convert(edge, from: canvas)))
                let center = canvas.contentView.bounds.midX
                try click(edge, in: canvas, dragBy: CGSize(width: 40, height: 0))
                XCTAssertEqual((center - canvas.contentView.bounds.midX) * fit, 40, accuracy: 2)
                XCTAssertTrue(
                    window.firstResponder === canvas,
                    "Desk drag left focus on \(String(describing: window.firstResponder))")
                try self.key("0", 29, in: window)
                XCTAssertEqual(canvas.contentView.bounds.midX, center, accuracy: 2)
                canvas.zoom(by: 2)
                XCTAssertGreaterThan(canvas.magnification, fit)
                let start = canvas.documentVisibleRect
                try click(NSPoint(x: start.midX, y: start.midY), in: board, dragBy: CGSize(width: 80, height: -40))
                let moved = canvas.documentVisibleRect
                XCTAssertEqual((start.minX - moved.minX) * canvas.magnification, 80, accuracy: 2)
                XCTAssertEqual((start.minY - moved.minY) * canvas.magnification, 40, accuracy: 2)
                canvas.fit()
                let target = try XCTUnwrap(frames[related.count])
                try click(NSPoint(x: target.midX, y: target.midY), in: board)
                XCTAssertGreaterThan(canvas.magnification, fit)
                XCTAssertTrue(canvas.documentVisibleRect.intersects(target))
                let before = canvas.documentVisibleRect.origin
                canvas.pan(by: CGSize(width: -90, height: -70))
                if canvas.documentVisibleRect.origin == before {
                    canvas.pan(by: CGSize(width: 90, height: 70))
                }
                XCTAssertNotEqual(canvas.documentVisibleRect.origin, before)
                canvas.focus(0)
                XCTAssertTrue(canvas.documentVisibleRect.intersects(try XCTUnwrap(frames[0])))
                canvas.fit()
                XCTAssertEqual(canvas.magnification, fit, accuracy: 0.01)
            }
        }
    }

    private func document(_ view: NSView) -> NSTextView? {
        if view.identifier?.rawValue == "EvidenceDocument" { return view as? NSTextView }
        for child in view.subviews { if let match = document(child) { return match } }
        return nil
    }

    func testNarrowMainCanvasReadsSameFileOfflineAndKeepsSourceNavigationSeparate() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session.")
        _ = NSApplication.shared
        let first = try passage("product/clarity.md", containing: "Set the request timeout to 30.")
        let second = try passage("product/clarity.md", containing: "Set the export timeout to 10 seconds.")
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        var visits = [RelatedPassage]()
        let pages = EvidencePages(source: first, related: [second], onOpen: { _ in XCTFail() })
            .canvas(close: { XCTFail() }, open: { visits.append($0) })
        let host = NSHostingView(rootView: pages.frame(width: 350, height: 480).environment(\.colorScheme, .dark))
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        panel.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        for _ in 0..<100 where viewport(in: host)?.readFrames.count != 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let canvas = try XCTUnwrap(viewport(in: host))
        let read = try XCTUnwrap(canvas.readFrames[0])
        let target = canvas.target(read, on: 0)
        XCTAssertTrue(try XCTUnwrap(canvas.pageFrames[0]).contains(target))
        XCTAssertGreaterThan(target.height, read.height)
        XCTAssertFalse(target.intersects(try XCTUnwrap(canvas.linkFrames[0])))
        try await captureExploreWindow(panel, named: "atlas-narrow-group")
        try click(NSPoint(x: read.minX + 8, y: target.minY + 2), in: XCTUnwrap(canvas.documentView))
        for _ in 0..<100 where document(host) == nil { try await Task.sleep(for: .milliseconds(10)) }
        let text = try XCTUnwrap(document(host))
        XCTAssertEqual(text.selectedRange().location, first.range.location)
        XCTAssertLessThanOrEqual(text.bounds.width, 350)
        XCTAssertTrue(visits.isEmpty)
        XCTAssertNil(panel.attachedSheet)
        try await captureExploreWindow(panel, named: "atlas-narrow-read")
    }

    func testBoardKeyboardAndAccessibilityReachBothPassagesWithoutOpeningFiles() async throws {
        let source = try passage("product/clarity.md", containing: "Set the request timeout to 30.")
        let definition = try passage("product/settings.md", containing: "The request timeout is measured in seconds.")
        try await mounted(source: source, related: [definition], definition: true, dark: false) { window, canvas in
            let content = try XCTUnwrap(window.contentView)
            XCTAssertTrue(window.makeFirstResponder(canvas))
            XCTAssertTrue(
                window.firstResponder === canvas, "Desk focus moved to \(String(describing: window.firstResponder))")
            XCTAssertEqual(canvas.accessibilityHelp(), evidenceString("controls"))
            XCTAssertEqual(canvas.activeID, 0)
            let actions = try XCTUnwrap(canvas.accessibilityCustomActions())
            XCTAssertEqual(actions.map(\.name), [evidenceString("next"), evidenceString("read")])
            XCTAssertTrue(actions[0].handler?() == true)
            for _ in 0..<100 where canvas.activeID != 1 { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(canvas.activeID, 1)
            XCTAssertTrue((canvas.accessibilityValue() as? String)?.contains(definition.quote) == true)
            XCTAssertTrue(canvas.contentView.bounds.contains(try XCTUnwrap(canvas.markFrames[1])))
            try await captureExploreWindow(window, named: "atlas-canvas-focused")
            try self.key("\u{f700}", 126, in: window, flags: [.command, .option, .function, .numericPad])
            for _ in 0..<100 where canvas.activeID != 0 { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(canvas.activeID, 0)
            XCTAssertTrue(canvas.contentView.bounds.contains(try XCTUnwrap(canvas.markFrames[0])))
            XCTAssertTrue(
                window.firstResponder === canvas,
                "Navigation moved focus to \(String(describing: window.firstResponder))"
            )
            let start = canvas.magnification
            try self.key("+", 24, in: window)
            XCTAssertGreaterThan(canvas.magnification, start)
            let before = canvas.contentView.bounds
            try self.key("\u{f703}", 124, in: window, flags: [.function, .numericPad])
            try self.key("\u{f701}", 125, in: window, flags: [.function, .numericPad])
            let after = canvas.contentView.bounds
            let zoom = canvas.magnification
            XCTAssertEqual((after.midX - before.midX) * zoom, 32, accuracy: 2)
            XCTAssertEqual((after.midY - before.midY) * zoom, 32, accuracy: 2)
            try self.key("\r", 36, in: window)
            for _ in 0..<100 where self.document(content) == nil { try await Task.sleep(for: .milliseconds(10)) }
            let text = try XCTUnwrap(self.document(content))
            XCTAssertEqual(text.selectedRange().location, source.range.location)
            XCTAssertFalse(canvas.canBecomeKeyView)
            XCTAssertFalse(actions[0].handler?() ?? true)
            try self.key("\u{1b}", 53, in: window)
            for _ in 0..<100 where self.document(content) != nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNil(self.document(content))
            XCTAssertTrue(window.firstResponder === canvas)
            XCTAssertEqual(canvas.contentView.bounds.midX, after.midX, accuracy: 2)
            XCTAssertEqual(canvas.contentView.bounds.midY, after.midY, accuracy: 2)
            XCTAssertEqual(canvas.magnification, zoom, accuracy: 0.01)
        }
    }

    func testReadAtlasAtSecondMarkAndReturnToSameCanvas() async throws {
        let source = try passage("product/clarity.md", containing: "Set the request timeout to 30.")
        let next = try passage("product/clarity.md", containing: "Set the export timeout to 10 seconds.")
        try await mounted(source: source, related: [next], definition: false, dark: false) { window, canvas in
            let content = try XCTUnwrap(window.contentView)
            canvas.focus(1)
            let zoom = canvas.magnification
            let button = try XCTUnwrap(canvas.readFrames[1])
            try click(NSPoint(x: button.midX, y: button.midY), in: XCTUnwrap(canvas.documentView))
            for _ in 0..<100 where self.document(content) == nil { try await Task.sleep(for: .milliseconds(10)) }
            let view = try XCTUnwrap(self.document(content))
            XCTAssertTrue(try XCTUnwrap(canvas.documentView).isHiddenOrHasHiddenAncestor)
            try self.key("0", 29, in: window, flags: [.command])
            XCTAssertEqual(view.string, String(decoding: next.bytes, as: UTF8.self))
            let storage = try XCTUnwrap(view.textStorage)
            let font = try XCTUnwrap(storage.attribute(.font, at: next.range.location, effectiveRange: nil) as? NSFont)
            XCTAssertFalse(font.isFixedPitch)
            storage.enumerateAttribute(.link, in: NSRange(0..<storage.length)) { link, _, _ in XCTAssertNil(link) }
            XCTAssertFalse(view.isEditable)
            XCTAssertTrue(view.isSelectable)
            XCTAssertEqual(view.selectedRange().location, next.range.location)
            @MainActor func checkPosition(_ index: Int) {
                let position = String.localizedStringWithFormat(evidenceString("position"), index, 2)
                XCTAssertEqual(view.accessibilityLabel(), next.url.lastPathComponent + " · " + position)
            }
            checkPosition(2)
            let layout = try XCTUnwrap(view.layoutManager)
            for mark in [source, next] {
                XCTAssertNotNil(
                    layout.temporaryAttribute(
                        .backgroundColor, atCharacterIndex: mark.range.location,
                        effectiveRange: nil))
            }
            try await captureExploreWindow(window, named: "atlas-read-marks")
            try self.key("\u{f700}", 126, in: window, flags: [.command, .option, .function, .numericPad])
            for _ in 0..<100 where view.selectedRange().location != source.range.location {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(view.selectedRange().location, source.range.location)
            checkPosition(1)
            try self.key("\u{1b}", 53, in: window)
            for _ in 0..<100 where self.document(content) != nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNil(self.document(content))
            XCTAssertFalse(try XCTUnwrap(canvas.documentView).isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(self.viewport(in: content) === canvas)
            XCTAssertEqual(canvas.magnification, zoom, accuracy: 0.01)
        }
    }

    func testAtlasDefinitionUsesTwoDistinctPages() async throws {
        let source = try passage("product/clarity.md", containing: "Set the request timeout to 30.")
        let definition = try passage("product/settings.md", containing: "The request timeout is measured in seconds.")
        for dark in [false, true] {
            try await mounted(source: source, related: [definition], definition: true, dark: dark) { window, canvas in
                let first = try XCTUnwrap(canvas.pageFrames[0])
                let second = try XCTUnwrap(canvas.pageFrames[1])
                XCTAssertFalse(first.intersects(second))
                let board = try XCTUnwrap(canvas.documentView)
                let mirrored = board.userInterfaceLayoutDirection == .rightToLeft
                XCTAssertEqual(first.midX > second.midX, mirrored, "Page targets must follow the displayed order.")
                for (id, frame) in [first, second].enumerated() {
                    XCTAssertTrue(frame.contains(try XCTUnwrap(canvas.linkFrames[id])))
                    XCTAssertTrue(frame.contains(try XCTUnwrap(canvas.readFrames[id])))
                }
                try await captureExploreWindow(
                    window, named: dark ? "atlas-unit-canvas-dark" : "atlas-unit-canvas-light")
            }
        }
    }

    func testAtlasFolderDecisionReturnsFromOriginalToZoomedPapersThenSameIssue() async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session.")
        _ = NSApplication.shared
        let owner = try ReaderWindow(root: atlas, document: nil)
        let sessions = WritingSessions()
        owner.writingSessions = sessions
        defer { withExtendedLifetime(sessions) {} }
        let window = try XCTUnwrap(owner.window)
        var sibling: ReaderWindow?
        defer {
            owner.onOpenSourceTab = nil
            sibling?.close()
            owner.close()
        }
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1320, height: 760))
        owner.showWindow(nil)
        owner.onOpenSourceTab = { [weak owner, atlas] url in
            guard let target = try? ReaderWindow(root: atlas, document: url), let tab = target.window else {
                return nil
            }
            target.localReview.ready = { false }
            owner?.window?.addTabbedWindow(tab, ordered: .above)
            target.showWindow(nil)
            sibling = target
            return target
        }

        owner.checkFolder(nil)
        let review = try XCTUnwrap(owner.relatedPassages.folder)
        for _ in 0..<300 where review.snapshot == nil { try await Task.sleep(for: .milliseconds(20)) }
        let index = try XCTUnwrap(
            review.issues.firstIndex { $0.kind == .clarification && $0.source.quote.contains("request timeout") })
        let issue = review.issues[index]
        review.selection = issue.id
        let report = try XCTUnwrap(owner.reviewContent)
        let reportTitle = owner.visibleReviewTitle
        let pages = FolderReviewDetail(
            model: review, item: issue, index: index, status: review.snapshot?.team.status(for: issue)
        ).sources
        let open = try XCTUnwrap(pages.presentCanvas)
        XCTAssertTrue(open(pages))
        XCTAssertNil(window.attachedSheet)
        let papers = try XCTUnwrap(owner.evidenceContent)
        XCTAssertTrue(report.isHidden)
        XCTAssertTrue(papers.rootView.suppliesDefinition)
        let fix = try XCTUnwrap(papers.rootView.fix)
        XCTAssertTrue(papers.rootView.source.sameSource(as: fix.source))
        XCTAssertTrue(papers.rootView.related.first?.sameSource(as: fix.evidence) == true)
        XCTAssertEqual(fix.source.url.lastPathComponent, "clarity.md")
        XCTAssertEqual(fix.evidence.url.lastPathComponent, "settings.md")
        XCTAssertEqual(fix.replacement, "Set the request timeout to 30 seconds.")
        for _ in 0..<120 where viewport(in: papers)?.linkFrames[0] == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let canvas = try XCTUnwrap(viewport(in: papers))
        let action = try XCTUnwrap(reviewButton(in: papers))
        XCTAssertEqual(action.title, proposalReviewString("draft"))
        XCTAssertTrue(action.isEnabled)
        canvas.focus(0)
        let zoom = canvas.magnification
        let link = try XCTUnwrap(canvas.linkFrames[0])
        try click(NSPoint(x: link.midX, y: link.midY), in: XCTUnwrap(canvas.documentView))
        for _ in 0..<120 where sibling == nil { try await Task.sleep(for: .milliseconds(20)) }
        let original = try XCTUnwrap(sibling)
        XCTAssertEqual(original.documentURL, issue.source.url)
        XCTAssertTrue(window.tabGroup?.selectedWindow === original.window)
        original.goBack(nil)
        XCTAssertTrue(window.tabGroup?.selectedWindow === window)
        XCTAssertTrue(owner.evidenceContent === papers)
        XCTAssertTrue(viewport(in: papers) === canvas)
        XCTAssertEqual(canvas.magnification, zoom)
        try await captureExploreWindow(window, named: "atlas-report-papers-return")
        owner.showWorkspace(.comments)
        XCTAssertTrue(owner.reviewContent === owner.commentsWorkspace)
        owner.showWorkspace(.work)
        XCTAssertTrue(owner.evidenceContent === papers)
        XCTAssertTrue(viewport(in: papers) === canvas)
        XCTAssertEqual(canvas.magnification, zoom)
        canvas.read(0)
        for _ in 0..<120 where document(papers) == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(document(papers))
        owner.goBack(nil)
        for _ in 0..<120 where document(papers) != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(document(papers))
        XCTAssertTrue(owner.evidenceContent === papers)
        owner.goBack(nil)
        XCTAssertNil(owner.evidenceContent)
        XCTAssertTrue(owner.reviewContent === report)
        XCTAssertFalse(report.isHidden)
        XCTAssertEqual(owner.visibleReviewTitle, reportTitle)
        XCTAssertEqual(review.selection, issue.id)
        XCTAssertTrue(owner.relatedPassages.folder === review)
        try await captureExploreWindow(window, named: "atlas-report-decision-return")
    }

    func testWidgetOpensTheProposalAndReviewsOnceAfterClosing() async throws {
        try await reviewWidget(direct: false)
        try await reviewWidget(direct: true)
        try await reviewWidget(direct: true, comment: true)
    }

    private func reviewWidget(direct: Bool, comment: Bool = false) async throws {
        try XCTSkipUnless(CGSessionCopyCurrentDictionary() != nil, "Requires a window session.")
        _ = NSApplication.shared
        let source = try passage("product/clarity.md", containing: "Set the request timeout to 30.")
        let definition = try passage("product/settings.md", containing: "The request timeout is measured in seconds.")
        let fix = KnowledgeFix(
            source: source, evidence: definition, replacement: "Set the request timeout to 30 seconds.")
        let owner = try ReaderWindow(root: atlas, document: nil)
        defer { owner.close() }
        let panel = try XCTUnwrap(owner.window)
        panel.setFrameAutosaveName("")
        panel.setContentSize(NSSize(width: 1320, height: 760))
        var approvals = 0
        let approve = { [weak owner] in
            XCTAssertNil(owner?.window?.attachedSheet)
            XCTAssertNil(owner?.evidenceContent)
            XCTAssertFalse(owner?.reviewContent?.isHidden ?? true)
            approvals += 1
        }
        let pages = EvidencePages(
            source: source, related: [definition], suppliesDefinition: true, fix: fix,
            onReview: {
                XCTAssertFalse(direct)
                approve()
            },
            widget: true,
            openDraft: direct
                ? {
                    XCTAssertFalse(comment)
                    approve()
                } : nil,
            fixAction: comment ? ReviewDestination.reviewer.action(approve) : nil,
            presentCanvas: { [weak owner] pages in
                owner?.presentEvidence(pages, returningTo: assistantString("Findings")) != nil
            },
            onOpen: { _ in XCTFail("Review should not navigate.") })
        let host = NSHostingView(rootView: pages.frame(width: 295, height: 55))
        host.sizingOptions = []
        owner.displayFolderContent(host, title: assistantString("Findings"), root: atlas) {}
        owner.showWindow(nil)
        panel.contentView?.layoutSubtreeIfNeeded()
        host.layoutSubtreeIfNeeded()
        try click(NSPoint(x: host.bounds.midX, y: host.bounds.midY), in: host)
        for _ in 0..<120 {
            if let content = owner.evidenceContent, let canvas = viewport(in: content), canvas.pageFrames.count == 2 {
                content.layoutSubtreeIfNeeded()
                try await captureExploreWindow(
                    panel, named: comment ? "atlas-comment-widget" : (direct ? "atlas-open-widget" : "atlas-fix-widget")
                )
                XCTAssertEqual(approvals, 0)
                let button = try XCTUnwrap(reviewButton(in: content))
                XCTAssertEqual(button.accessibilityLabel(), button.title)
                let canvasBounds = canvas.convert(canvas.bounds, to: content)
                let actionBounds = button.convert(button.bounds, to: content)
                XCTAssertTrue(
                    content.bounds.contains(actionBounds), "The primary action must stay inside the content pane.")
                XCTAssertFalse(canvasBounds.intersects(actionBounds), "Approving must never overlap page navigation.")
                XCTAssertEqual(
                    button.title,
                    comment
                        ? knowledgeFixString("comment")
                        : (direct ? proposalReviewString("draft") : knowledgeString("fix")))
                button.performClick(nil)
                for _ in 0..<120 where approvals == 0 { try await Task.sleep(for: .milliseconds(20)) }
                XCTAssertEqual(approvals, 1)
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("No canvas opened from the narrow widget.")
    }

    private func reviewButton(in element: NSView) -> NSButton? {
        if element.identifier?.rawValue == "EvidenceReviewFix" { return element as? NSButton }
        for child in element.subviews {
            if let match = reviewButton(in: child) { return match }
        }
        return nil
    }
}
