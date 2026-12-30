import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class DocumentReviewSessionTests: XCTestCase {
    func testSplitNavigationKeepsWrappedContextAndBothEndsInView() async throws {
        _ = NSApplication.shared
        let session = DocumentReviewSession(reader: ReaderView())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        window.setContentSize(NSSize(width: 720, height: 390))
        let heading = "When the customer cannot collect the parcel"
        let middle = (1...14).map { "Inspect the label on box \($0)." }.joined(separator: "\n\n")
        let before = "Print the label.\n\n\(middle)\n\n## \(heading)\n\nWait.\n\n\(middle)\n\nClose the counter."
        let first = "Print the label and confirm the address with the sender."
        let second = "Ask the customer to select a new delivery date."
        let after = before.replacingOccurrences(of: "Print the label.", with: first)
            .replacingOccurrences(of: "Wait.", with: second)
            .replacingOccurrences(of: "Close the counter.", with: "Secure the parcels.")
        session.showCheckpoint(
            root: FileManager.default.temporaryDirectory, path: "Service.md", original: before, current: after,
            excerpt: "", rendering: .rendered, layout: .sideBySide)
        let buttons = descendants(session.view).compactMap { $0 as? NSButton }
        let next = try XCTUnwrap(buttons.first { $0.toolTip == localized("changes.next") })
        let previous = try XCTUnwrap(buttons.first { $0.toolTip == localized("changes.previous") })
        let panes = session.reviewContexts.map(\.reader)
        XCTAssertEqual(panes.count, 2)
        func check(_ quotes: [String]) throws {
            for (pane, quote) in zip(panes, quotes) {
                let range = (pane.textView.string as NSString).range(of: quote)
                let span = try XCTUnwrap(pane.verticalSpans(for: [range])[0])
                let viewport = pane.contentView.bounds
                XCTAssertGreaterThanOrEqual(span.lowerBound, viewport.minY + pane.contentInsets.top)
                XCTAssertLessThanOrEqual(span.upperBound, viewport.maxY - pane.contentInsets.bottom)
            }
        }
        try check(["Print the label.", first])
        next.performClick(nil)
        try check([heading, heading])
        try check(["Wait.", second])
        try await captureExploreWindow(window, named: "compare-wrapped-context")
        next.performClick(nil)
        try check(["Close the counter.", "Secure the parcels."])
        XCTAssertFalse(next.isEnabled)
        previous.performClick(nil)
        try check([heading, heading])
    }

    func testAssistantHighlightsFollowEachDiffSideAndRejectReplacedSnapshots() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = DocumentReviewSession(reader: ReaderView())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        session.toggle(for: root.appendingPathComponent("First.md"), root: root)
        try await waitForLoad(session)
        #if APP_STORE
            // The sandboxed reader must never acquire live Git context.
            XCTAssertFalse(session.isReady)
            XCTAssertNil(session.summaryInput)
            XCTAssertNil(session.assistantDiffPassage(NSRange(location: 0, length: 1), revision: UUID()))
        #else
            let input = try XCTUnwrap(session.summaryInput)
            let patch = input.snapshot.diff as NSString
            let ranges = try ["+# Current First", "Previous First"].map {
                try XCTUnwrap(session.assistantDiffPassage(patch.range(of: $0), revision: input.id))
            }
            XCTAssertFalse(ranges[0].previous)
            XCTAssertTrue(ranges[1].previous)
            XCTAssertEqual(ranges[0].range, NSRange(location: 0, length: 15))
            XCTAssertEqual(ranges[1].range, NSRange(location: 2, length: 14))
            let current = try XCTUnwrap(session.reviewContexts.last)
            let selection = (current.reader.textView.string as NSString).range(of: "Updated")
            current.reader.textView.setSelectedRange(selection)
            XCTAssertTrue(session.showAssistantHighlights(ranges, revision: input.id))
            XCTAssertEqual(current.reader.textView.selectedRange(), selection)
            XCTAssertEqual(session.renderMode, .rendered)
            session.setDisplayMode(.inline)
            XCTAssertFalse(session.showAssistantHighlights(ranges, revision: input.id, selected: 1, scroll: false))
            XCTAssertEqual(session.displayMode, .inline)
            session.canLeaveRevision = { false }
            XCTAssertFalse(session.showAssistantHighlights(ranges, revision: input.id, selected: 1))
            XCTAssertEqual(session.displayMode, .inline)
            session.canLeaveRevision = { true }
            XCTAssertTrue(session.showAssistantHighlights(ranges, revision: input.id, selected: 1))
            XCTAssertEqual(session.displayMode, .sideBySide)
            XCTAssertEqual(current.reader.textView.selectedRange(), selection)
            session.clearAssistantHighlights()
            session.refresh(for: root.appendingPathComponent("Second.md"), root: root)
            try await waitForLoad(session)
            XCTAssertNil(session.assistantDiffPassage(patch.range(of: "Previous First"), revision: input.id))
            XCTAssertFalse(session.showAssistantHighlights(ranges, revision: input.id))
        #endif
    }

    func testAssistantDiffPassageVerifiesHunksUnicodeLineEndingsAndRepeatedText() throws {
        let change = GitChange(
            root: FileManager.default.temporaryDirectory, path: "Guide.md", oldPath: nil, status: .modified)
        let before = "Repeat\r\n🦊 Old\r\nContext\r\nRepeat\r\nEnd"
        let after = "Repeat\r\n🦊 New\r\nContext\r\nRewritten\r\nEnd"
        let diff =
            "--- a/Guide.md\n+++ b/Guide.md\n@@ -2,2 +2,2 @@\n-🦊 Old\r\n+🦊 New\r\n Context\r\n"
            + "@@ -4,1 +4,1 @@\n-Repeat\r\n+Rewritten\r\n"
        let snapshot = GitSnapshot(
            change: change, changes: [change], baseCommit: nil, currentCommit: nil,
            old: Data(before.utf8), new: Data(after.utf8), diff: diff)
        let patch = diff as NSString
        func resolve(_ quote: String) -> (range: NSRange, previous: Bool)? {
            snapshot.assistantDiffPassage(patch.range(of: quote))
        }
        XCTAssertEqual(resolve("New")?.range, (after as NSString).range(of: "New"))
        XCTAssertEqual(resolve("Repeat")?.range, (before as NSString).range(of: "Repeat", options: .backwards))
        XCTAssertEqual(resolve("-🦊 Old")?.range, (before as NSString).range(of: "🦊 Old"))
        XCTAssertEqual(resolve("Context")?.previous, false)
        XCTAssertNil(resolve("Guide.md"))
        XCTAssertNil(resolve("@@ -2"))
        XCTAssertNil(resolve("Old\r\n+🦊 New"))
        XCTAssertNil(snapshot.assistantDiffPassage(NSRange(location: 1, length: Int.max)))
        let mismatch = GitSnapshot(
            change: change, changes: [change], baseCommit: nil, currentCommit: nil,
            old: Data(before.utf8), new: Data(before.utf8), diff: diff)
        XCTAssertNil(mismatch.assistantDiffPassage(patch.range(of: "New")))
    }

    func testInlineRemovalKeepsCommentsAndSelectionOnTheIntactPreviousRevision() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let removed = root.appendingPathComponent("Removed.md")
        let session = DocumentReviewSession(reader: ReaderView())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        session.canStartComment = { true }
        session.toggle(for: removed, root: root)
        try await waitForLoad(session)
        let previous = try XCTUnwrap(session.reviewContexts.first)
        let passage = (previous.reader.textView.string as NSString).range(of: "Former text")
        previous.reader.textView.setSelectedRange(passage)
        let note = try XCTUnwrap(previous.capture())
        session.setDisplayMode(.inline)
        XCTAssertEqual(session.reviewContexts.map(\.side), ["previous"])
        let inline = try XCTUnwrap(session.reviewContexts.first)
        XCTAssertTrue(inline.reader === session.focusedReader)
        XCTAssertEqual(session.focusedReader.headings.first?.title, "Removed heading")
        XCTAssertEqual(inline.capture()?.source, note.source)
        XCTAssertEqual(inline.range(for: note, comparing: true), inline.selection)
        XCTAssertEqual(session.commentTitle(at: 0), reviewControlsString("reviewControls.commentPrevious"))
        session.setRenderMode(.raw)
        XCTAssertEqual(session.reviewContexts.first?.capture()?.source, note.source)
        session.setDisplayMode(.sideBySide)
        XCTAssertTrue(session.focusedReader === previous.reader)
        XCTAssertEqual(session.reviewContexts.first?.capture()?.source, note.source)
        session.refresh(for: root.appendingPathComponent("First.md"), root: root)
        try await waitForLoad(session)
        XCTAssertFalse(session.reviewContexts.contains { $0.selection != nil })
    }

    func testCurrentSelectionSurvivesRenderingAndLayoutSwitchesWithoutBorrowingOtherPaneOffsets() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let footer = ComparisonFooter()
        let session = DocumentReviewSession(reader: ReaderView(), footer: footer)
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        session.toggle(for: root.appendingPathComponent("First.md"), root: root)
        try await waitForLoad(session)
        let earlier = try XCTUnwrap(session.reviewContexts.first)
        let current = try XCTUnwrap(session.reviewContexts.last)
        for (context, quote) in [(earlier, "Previous First"), (current, "Current First")] {
            context.reader.textView.setSelectedRange((context.reader.textView.string as NSString).range(of: quote))
        }
        let source = try XCTUnwrap(current.capture()?.source)
        // A dirty comment stays anchored if the user declines to leave it.
        session.canLeaveRevision = { false }
        footer.onBaselineChange?(.branch("refs/heads/another"))
        XCTAssertFalse(session.isLoading)
        XCTAssertEqual(session.baseline, .workingTree)
        session.setDisplayMode(.inline)
        XCTAssertEqual(session.displayMode, .sideBySide)
        session.setRenderMode(.raw)
        XCTAssertEqual(session.renderMode, .rendered)
        let switcher = try revisionChoice("changes.before", in: session.view)
        switcher.selectedSegment = DocumentChangesView.RenderMode.raw.rawValue
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(switcher.action), to: switcher.target, from: switcher))
        XCTAssertEqual(switcher.selectedSegment, DocumentChangesView.RenderMode.rendered.rawValue)
        XCTAssertFalse(session.hasMixedRendering)
        session.canLeaveRevision = { true }
        session.setRenderMode(.raw)
        XCTAssertEqual(session.reviewContexts.first?.capture()?.anchor.quote, "Previous First")
        XCTAssertEqual(session.reviewContexts.last?.capture()?.source, source)
        session.setDisplayMode(.inline)
        XCTAssertEqual(session.reviewContexts.first?.capture()?.source, source)
        session.setDisplayMode(.sideBySide)
        XCTAssertNil(session.reviewContexts.first?.selection)
        XCTAssertEqual(session.reviewContexts.last?.capture()?.source, source)
    }

    func testCleanComparisonKeepsOneFullWidthHeaderAndRestoresNavigation() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("First.md")
        try Data("# Previous First\n\nOriginal text".utf8).write(to: url)
        let navigator = ReaderNavigationToolbar()
        navigator.update(documentURL: url, rootURL: root, canGoBack: false, canGoForward: false)
        let path = navigator.makePathHeader()
        let session = DocumentReviewSession(reader: ReaderView(), headerView: path)
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        window.setContentSize(NSSize(width: 940, height: 490))
        let header = try XCTUnwrap(path.superview)
        XCTAssertFalse(descendants(header).contains { $0 is NSSegmentedControl })
        session.toggle(for: url, root: root)
        try await waitForLoad(session)
        XCTAssertTrue(session.isReady)
        for width in [CGFloat(624), 310, 940] {
            window.setContentSize(NSSize(width: width, height: 490))
            session.view.layoutSubtreeIfNeeded()
            let visible = descendants(header).filter { !$0.isHiddenOrHasHiddenAncestor }
            let message = try XCTUnwrap(
                visible.compactMap { $0 as? NSTextField }.first {
                    $0.stringValue == reviewControlsString("reviewControls.unchanged")
                })
            XCTAssertEqual(message.toolTip, localized("comparison.clean"))
            XCTAssertEqual(message.accessibilityLabel(), message.toolTip)
            XCTAssertGreaterThanOrEqual(message.frame.width + 2, message.intrinsicContentSize.width)
            XCTAssertFalse(visible.contains { $0.toolTip == localized("changes.list") })
            let separators = visible.compactMap { $0 as? NSBox }.filter { $0.boxType == .separator }
            XCTAssertEqual(separators.count, 1)
            XCTAssertEqual(try XCTUnwrap(separators.first).frame.width, width, accuracy: 1)
            let status = header.convert(message.bounds, from: message)
            if width >= 624 {
                XCTAssertEqual(header.frame.height, path.frame.height, accuracy: 1)
                XCTAssertEqual(status.midY, path.frame.midY, accuracy: 2)
            } else {
                XCTAssertLessThan(status.maxY, path.frame.minY)
            }
        }
        session.refresh(for: root.appendingPathComponent("Second.md"), root: root)
        try await waitForLoad(session)
        session.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(header.frame.height, path.frame.height, accuracy: 1)
        XCTAssertTrue(
            descendants(header).contains {
                $0.toolTip == localized("changes.list") && !$0.isHiddenOrHasHiddenAncestor
            })
    }

    func testMountedRevisionTextHeadersAndControlsSurviveFileAndModeSwitches() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("First.md")
        let second = root.appendingPathComponent("Second.md")
        let reader = ReaderView()
        try reader.openDocument(at: first)
        let navigator = ReaderNavigationToolbar()
        let session = DocumentReviewSession(reader: reader, headerView: navigator.makePathHeader())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        window.setContentSize(NSSize(width: 940, height: 490))
        let view = session.view
        view.wantsLayer = true
        for (index, url) in [first, second, first, second].enumerated() {
            navigator.update(documentURL: url, rootURL: root, canGoBack: false, canGoForward: false)
            view.appearance = NSAppearance(named: index % 2 == 0 ? .darkAqua : .aqua)
            view.appearance?.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            if session.isActive { session.refresh(for: url) } else { session.toggle(for: url) }
            XCTAssertTrue(session.isLoading)
            XCTAssertTrue(session.focusedReader === reader)
            XCTAssertFalse(session.canPrint)
            try await waitForLoad(session)
            XCTAssertTrue(session.isReady)
            XCTAssertTrue(reader.isHidden)
            session.setDisplayMode(.inline)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(session.focusedReader.frame.width, view.bounds.width, accuracy: 1)
            session.setRenderMode(index % 2 == 0 ? .raw : .rendered)
            session.setDisplayMode(.sideBySide)
            for width in [CGFloat(940), 310, 640, 705] {
                window.setContentSize(NSSize(width: width, height: 490))
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                let mounted = descendants(view).filter { !$0.isHiddenOrHasHiddenAncestor }
                let panes = mounted.compactMap { $0 as? ReaderView }.sorted { $0.frame.minX < $1.frame.minX }
                XCTAssertEqual(panes.count, 2)
                let left = try XCTUnwrap(panes.first)
                let right = try XCTUnwrap(panes.last)
                let mirrored = view.userInterfaceLayoutDirection == .rightToLeft
                let previous = mirrored ? right : left
                let current = mirrored ? left : right
                let name = url.deletingPathExtension().lastPathComponent
                XCTAssertTrue(previous.textView.string.contains("Previous \(name)"))
                XCTAssertTrue(current.textView.string.contains("Current \(name)"))
                XCTAssertEqual(left.frame.width, right.frame.width, accuracy: 1)
                XCTAssertFalse(previous.documentVisibleRect.isEmpty)
                XCTAssertFalse(current.documentVisibleRect.isEmpty)
                XCTAssertEqual(left.frame.height, right.frame.height, accuracy: 1)
                XCTAssertEqual(left.frame.minY, right.frame.minY, accuracy: 1)
                let gutter = try XCTUnwrap(mounted.compactMap { $0 as? ComparisonGutter }.first)
                XCTAssertEqual(left.frame.maxX, gutter.frame.minX, accuracy: 1)
                XCTAssertEqual(right.frame.minX, gutter.frame.maxX, accuracy: 1)
                let ribbons = gutter.visibleRibbons()
                XCTAssertFalse(ribbons.isEmpty)
                XCTAssertTrue(ribbons.allSatisfy { $0.earlierOnRight == mirrored })
                if let path = ProcessInfo.processInfo.environment["MD_SESSION_PROBE"], width == 705 {
                    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try rep.representation(using: .png, properties: [:])?.write(
                        to: URL(fileURLWithPath: path + "-\(index).png"))
                }
                for (pane, key) in [(previous, "changes.before"), (current, "changes.current")] {
                    XCTAssertTrue(pane.window === window)
                    XCTAssertFalse(pane.visibleRect.isEmpty)
                    let label = try XCTUnwrap(
                        mounted.compactMap { $0 as? NSTextField }.first { $0.stringValue == localized(key) })
                    let labelFrame = view.convert(label.bounds, from: label)
                    let body = view.convert(pane.bounds, from: pane)
                    let rendering = try revisionChoice(key, in: view)
                    let choiceFrame = view.convert(rendering.bounds, from: rendering)
                    let group = labelFrame.union(choiceFrame)
                    XCTAssertGreaterThanOrEqual(group.minX, body.minX)
                    XCTAssertLessThanOrEqual(group.maxX, body.maxX)
                    if mirrored {
                        XCTAssertLessThan(choiceFrame.maxX, labelFrame.minX)
                    } else {
                        XCTAssertLessThan(labelFrame.maxX, choiceFrame.minX)
                    }
                    XCTAssertEqual(choiceFrame.midY, labelFrame.midY, accuracy: 2)
                    XCTAssertEqual(labelFrame.midY, body.maxY + 18, accuracy: 1)
                    XCTAssertLessThanOrEqual(labelFrame.maxY, view.convert(gutter.bounds, from: gutter).maxY)
                    let hit = view.hitTest(view.convert(NSPoint(x: body.midX, y: body.maxY - 38), to: view.superview))
                    XCTAssertTrue(hit === pane || hit?.isDescendant(of: pane) == true)
                    if width == 705 {
                        // Read the composited root, not each subview separately. A
                        // covered or detached reader can still have valid text and frames.
                        try assertInk(in: labelFrame, of: view)
                        try assertInk(
                            in: NSRect(
                                x: body.minX + 10, y: body.maxY - 130,
                                width: body.width - 20, height: 120), of: view)
                    }
                }
                let path = try XCTUnwrap(mounted.compactMap { $0 as? ReaderBreadcrumb }.first)
                let pathFrame = view.convert(path.bounds, from: path)
                let controls = mounted.compactMap { $0 as? NSSegmentedControl }
                XCTAssertEqual(controls.count, 3)
                for control in controls {
                    let frame = view.convert(control.bounds, from: control)
                    XCTAssertTrue(control.isEnabled)
                    XCTAssertTrue(view.bounds.contains(frame))
                    XCTAssertFalse(frame.intersects(pathFrame))
                    if width >= 624,
                        control.accessibilityLabel() == reviewControlsString("reviewControls.layout")
                    {
                        XCTAssertEqual(frame.midY, pathFrame.midY, accuracy: 8)
                    } else {
                        XCTAssertLessThan(frame.maxY, pathFrame.minY)
                    }
                }
            }
            if index == 1 { session.toggle(for: url) }
        }
        session.toggle(for: second)
        XCTAssertFalse(descendants(view).contains { $0 is NSSegmentedControl && !$0.isHiddenOrHasHiddenAncestor })
        XCTAssertFalse(reader.isHidden)
        XCTAssertFalse(session.isReady)
    }

    func testCancelledRequestUnavailableTargetAndMissingVersions() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("First.md")
        let added = root.appendingPathComponent("Added.md")
        let removed = root.appendingPathComponent("Removed.md")
        let reader = ReaderView()
        try reader.openDocument(at: first)
        let session = DocumentReviewSession(reader: reader, headerView: ReaderNavigationToolbar().makePathHeader())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        window.setContentSize(NSSize(width: 310, height: 450))
        var outline = [String]()
        var loadingEvents = 0
        session.onModeChanged = { [weak session] in outline = session?.focusedReader.headings.map(\.title) ?? [] }
        session.onLoadingFiles = { loadingEvents += 1 }
        let unavailable = GitComparisonBaseline.branch("refs/heads/does-not-exist")
        session.toggle(for: first, baseline: unavailable, root: root)
        XCTAssertEqual(loadingEvents, 1)
        try await waitForLoad(session)
        XCTAssertFalse(session.isReady)
        XCTAssertEqual(session.baseline, unavailable)
        session.view.layoutSubtreeIfNeeded()
        let message = try XCTUnwrap(visibleLabel("comparison.branchUnavailable", in: session.view))
        XCTAssertTrue(session.view.bounds.contains(session.view.convert(message.bounds, from: message)))
        XCTAssertGreaterThanOrEqual(message.frame.height, try XCTUnwrap(message.font).pointSize)
        session.refresh(for: first, baseline: .workingTree, root: root)
        session.refresh(for: removed, root: root)
        try await waitForLoad(session)
        XCTAssertTrue(session.showsBefore)
        XCTAssertTrue(session.canPrint)
        XCTAssertEqual(outline, ["Removed heading"])
        XCTAssertTrue(session.focusedReader.textView.string.contains("Removed heading"))
        XCTAssertNotNil(visibleLabel("changes.current", in: session.view))
        let missing = " · " + localized("comparison.fileAbsent")
        XCTAssertTrue(
            descendants(session.view).compactMap { $0 as? ReaderView }.contains {
                $0.accessibilityLabel() == localized("changes.current") + missing
            })
        XCTAssertFalse(try revisionChoice("changes.current", in: session.view).isEnabled)
        XCTAssertTrue(try revisionChoice("changes.before", in: session.view).isEnabled)
        XCTAssertNotNil(visibleLabel("comparison.fileAbsent", in: session.view))
        XCTAssertNil(visibleLabel("comparison.branchUnavailable", in: session.view))
        XCTAssertNotNil(session.printOperation())
        session.refresh(for: added, root: root)
        XCTAssertFalse(session.showsBefore)
        try await waitForLoad(session)
        XCTAssertEqual(outline, ["Added heading"])
        XCTAssertTrue(session.focusedReader.textView.string.contains("Added heading"))
        XCTAssertNotNil(visibleLabel("changes.before", in: session.view))
        XCTAssertTrue(
            descendants(session.view).compactMap { $0 as? ReaderView }.contains {
                $0.accessibilityLabel() == localized("changes.before") + missing
            })
        XCTAssertTrue(try revisionChoice("changes.current", in: session.view).isEnabled)
        XCTAssertFalse(try revisionChoice("changes.before", in: session.view).isEnabled)
        XCTAssertNotNil(visibleLabel("comparison.fileAbsent", in: session.view))
        XCTAssertEqual(session.focusedReader.accessibilityLabel(), localized("changes.current"))
        session.refresh(for: removed)
        session.toggle(for: removed)
        XCTAssertFalse(session.isActive)
        XCTAssertFalse(session.isLoading)
        XCTAssertFalse(session.canPrint)
        XCTAssertTrue(session.focusedReader === reader)
    }

    func testLatestPendingHeadingWinsAndBothSidesFollowAfterReflow() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Long.md")
        let session = DocumentReviewSession(reader: ReaderView())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        window.setContentSize(NSSize(width: 720, height: 410))
        session.toggle(for: url, restore: .init(url: url, viewport: .zero))
        session.updatePendingDestination(.init(url: url, fragment: "finish"))
        try await waitForLoad(session)
        let current = session.focusedReader
        let previous = try XCTUnwrap(
            descendants(session.view).compactMap { $0 as? ReaderView }
                .first { $0 !== current && !$0.isHiddenOrHasHiddenAncestor })
        for pane in [current, previous] {
            let y = try XCTUnwrap(pane.verticalPosition(forHeading: "finish"))
            XCTAssertTrue(pane.documentVisibleRect.minY...pane.documentVisibleRect.maxY ~= y)
        }
        window.setContentSize(NSSize(width: 580, height: 480))
        session.view.layoutSubtreeIfNeeded()
        session.setTextSize(.large)
        current.restoreScrollPosition(.zero)
        XCTAssertEqual(previous.contentView.bounds.minY, 0, accuracy: 1)
        previous.restoreScrollPosition(CGPoint(x: 0, y: try XCTUnwrap(previous.verticalPosition(forHeading: "finish"))))
        XCTAssertEqual(
            current.contentView.bounds.minY,
            try XCTUnwrap(current.verticalPosition(forHeading: "finish")), accuracy: 3)
    }

    func testReadingPassageStaysOnSecondOccurrenceAcrossComparisonReflows() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Long.md")
        let source = try String(contentsOf: url, encoding: .utf8)
        let reader = ReaderView()
        let session = DocumentReviewSession(reader: reader)
        let window = ReaderHostWindow(contentViewController: session)
        defer { window.close() }
        window.setContentSize(NSSize(width: 720, height: 410))
        try reader.showDocument(source, at: url)
        session.view.layoutSubtreeIfNeeded()
        let quote = "Step 11"
        let range = (reader.textView.string as NSString).range(of: quote, options: .backwards)
        reader.textView.setSelectedRange(range)
        let y = try XCTUnwrap(reader.verticalPosition(for: range))
        reader.restoreScrollPosition(CGPoint(x: 0, y: y - 70))
        let position = PassagePosition.capture(reader)
        XCTAssertEqual(position.selection, (source as NSString).range(of: quote, options: .backwards))
        session.restorePassageOnEntry(position, source: source)
        session.toggle(for: url, root: root)
        try await waitForLoad(session)
        let current = session.focusedReader
        func checkPassage(file: StaticString = #filePath, line: UInt = #line) throws {
            let displayed = current.textView.selectedRange()
            XCTAssertEqual(current.sourceRange(for: displayed), position.selection, file: file, line: line)
            let top = current.contentView.bounds.minY + current.contentInsets.top
            XCTAssertEqual(
                try XCTUnwrap(current.verticalPosition(for: displayed)) - top, 70, accuracy: 3,
                file: file, line: line)
        }
        try checkPassage()
        session.setRenderMode(.raw)
        try checkPassage()
        session.setDisplayMode(.inline)
        try checkPassage()
        session.setRenderMode(.rendered)
        session.setDisplayMode(.sideBySide)
        try await Task.sleep(for: .milliseconds(200))
        try checkPassage()
        XCTAssertTrue(window.makeFirstResponder(current.textView))
        XCTAssertEqual(session.capturePassage(source: source)?.selection, position.selection)
        XCTAssertNil(session.capturePassage(source: "External edit\n" + source))
        let previous = try XCTUnwrap(session.reviewContexts.first?.reader)
        let otherOccurrence = (previous.textView.string as NSString).range(of: quote, options: .backwards)
        let previousY = try XCTUnwrap(previous.verticalPosition(for: otherOccurrence))
        XCTAssertTrue(
            previous.documentVisibleRect.minY...previous.documentVisibleRect.maxY ~= previousY,
            "Expected the earlier occurrence at \(previousY) in \(previous.documentVisibleRect), "
                + "linked to \(current.documentVisibleRect)")
        XCTAssertTrue(window.makeFirstResponder(previous.textView))
        let old = previous.textView.string as NSString
        previous.textView.setSelectedRange(old.range(of: "Finish"))
        XCTAssertEqual(session.capturePassage(source: source)?.selection, (source as NSString).range(of: "Finish"))
        // A duplicate in Previous must neither guess an occurrence nor revive
        // Current's stale selection. The linked viewport still carries over.
        previous.textView.setSelectedRange(old.range(of: quote))
        let mapped = try XCTUnwrap(session.capturePassage(source: source))
        XCTAssertNil(mapped.selection)
        XCTAssertNotNil(mapped.anchor)
    }

    func testRefreshKeepsTheComparisonMountedAndMapsThePassageAfterASave() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Long.md")
        let session = DocumentReviewSession(reader: ReaderView(), footer: ComparisonFooter())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        window.setContentSize(NSSize(width: 720, height: 410))
        var delivered = 0
        session.onChangedFiles = { if $0 != nil { delivered += 1 } }
        session.toggle(for: url, root: root)
        try await waitForLoad(session)
        let id = try XCTUnwrap(session.summaryInput?.id)
        let current = session.focusedReader
        let quote = "Additional step 7"
        let selection = (current.textView.string as NSString).range(of: quote)
        current.textView.setSelectedRange(selection)
        current.revealRange(selection)
        XCTAssertTrue(window.makeFirstResponder(current.textView))
        let y = current.contentView.bounds.minY
        XCTAssertGreaterThan(y, 0)

        session.refresh(for: url, restore: .init(url: url, viewport: current.contentView.bounds.origin), root: root)
        XCTAssertTrue(session.isLoading)
        XCTAssertTrue(session.isReady, "The comparison stays visible while checking")
        XCTAssertTrue(session.focusedReader === current)
        try await waitForLoad(session)
        XCTAssertEqual(session.summaryInput?.id, id)
        XCTAssertEqual(current.textView.selectedRange(), selection)
        XCTAssertEqual(current.contentView.bounds.minY, y, accuracy: 1)
        XCTAssertTrue(window.firstResponder === current.textView)
        XCTAssertNil(visibleLabel("comparison.loading", in: session.view))
        XCTAssertEqual(delivered, 2)

        let saved = try String(contentsOf: url, encoding: .utf8)
        try Data(saved.replacingOccurrences(of: "# Start\n", with: "# Start\n\nA new introduction.\n").utf8)
            .write(to: url)
        session.refresh(for: url, restore: .init(url: url, viewport: current.contentView.bounds.origin), root: root)
        XCTAssertTrue(session.isReady)
        try await waitForLoad(session)
        XCTAssertNotEqual(session.summaryInput?.id, id)
        XCTAssertTrue(current.textView.string.contains("A new introduction."))
        let moved = (current.textView.string as NSString).range(of: quote)
        XCTAssertNotEqual(moved, selection)
        XCTAssertEqual(current.textView.selectedRange(), moved)
        let line = try XCTUnwrap(current.verticalPosition(for: moved))
        XCTAssertTrue(current.documentVisibleRect.minY...current.documentVisibleRect.maxY ~= line)

        // An unsaved comment keeps the version it belongs to.
        try Data((saved + "\nLater.\n").utf8).write(to: url)
        session.canLeaveRevision = { false }
        let commented = session.summaryInput?.id
        session.refresh(for: url, root: root)
        try await waitForLoad(session)
        XCTAssertEqual(session.summaryInput?.id, commented)
        session.canLeaveRevision = nil

        try FileManager.default.moveItem(
            at: root.appendingPathComponent(".git"), to: root.appendingPathComponent("moved"))
        session.refresh(for: url, root: root)
        try await waitForLoad(session)
        XCTAssertFalse(session.isReady)
        XCTAssertNotNil(visibleLabel("comparison.unavailable", in: session.view))
    }

    func testReviewRegressionRefreshRespectsBusyStateAfterProbe() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("First.md")
        let session = DocumentReviewSession(reader: ReaderView(), footer: ComparisonFooter())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        var delivered = 0
        session.onChangedFiles = { _ in delivered += 1 }
        session.toggle(for: url, root: root)
        try await waitForLoad(session)
        XCTAssertEqual(delivered, 1)
        let revision = try XCTUnwrap(session.summaryInput?.id)
        try Data("# Current First\n\nSaved elsewhere".utf8).write(to: url)
        var busy = false
        session.refreshIfSourceChanged { !busy }
        for _ in 0..<200 where !session.isLoading { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(session.isLoading)
        XCTAssertEqual(session.summaryInput?.id, revision)
        busy = true
        try await waitForLoad(session)
        XCTAssertEqual(session.summaryInput?.id, revision, "Automatic refresh must respect newly opened conversations")
        XCTAssertEqual(delivered, 1)
        busy = false
        session.resumeDeferredRefresh()
        for _ in 0..<200 where delivered < 2 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(delivered, 2)
        XCTAssertTrue(session.focusedReader.textView.string.contains("Saved elsewhere"))

        // The window can also become key with a composer already open.
        try Data("# Current First\n\nNext external save".utf8).write(to: url)
        busy = true
        session.refreshIfSourceChanged { !busy }
        XCTAssertFalse(session.isLoading)
        busy = false
        session.resumeDeferredRefresh()
        for _ in 0..<200 where delivered < 3 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(delivered, 3)
        XCTAssertTrue(session.focusedReader.textView.string.contains("Next external save"))
    }

    func testPendingTimelineChoiceWinsOverAutomaticRefresh() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("First.md")
        let session = DocumentReviewSession(reader: ReaderView(), footer: ComparisonFooter())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        session.toggle(for: url, root: root)
        try await waitForLoad(session)
        for _ in 0..<200 where !session.timeline.available { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(session.timeline.available)
        try Data("# New external text".utf8).write(to: url)
        session.refresh(for: url, root: root, automatic: { true })
        session.timeline.select(0)
        XCTAssertTrue(session.timeline.selectingRevision)
        try await waitForLoad(session)
        for _ in 0..<200 where session.timeline.selectingRevision { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(session.timeline.selectedIndex, 0)
        XCTAssertTrue(session.isHistorical)
        XCTAssertTrue(session.focusedReader.textView.string.contains("Original text"))

        // Returning to the latest slot must use the external save, not the
        // working bytes cached when Compare was opened.
        session.timeline.select(session.timeline.count - 1)
        for _ in 0..<200 where session.timeline.selectingRevision { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(session.isHistorical)
        XCTAssertTrue(session.focusedReader.textView.string.contains("New external text"))
        XCTAssertEqual(session.summaryInput?.snapshot.new, try Data(contentsOf: url))
    }

    func testReturningFromHistoryReloadsExternalSavesAndRespectsOpenDiscussion() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("First.md")
        let session = DocumentReviewSession(reader: ReaderView(), footer: ComparisonFooter())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        session.toggle(for: url, root: root)
        try await waitForLoad(session)
        for _ in 0..<200 where !session.timeline.available { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(session.timeline.available)
        func select(_ slot: Int, blockAfterRequest: Bool = false) async throws {
            session.timeline.canChange = { true }
            session.timeline.select(slot)
            if blockAfterRequest { session.timeline.canChange = { false } }
            for _ in 0..<200 where session.timeline.selectingRevision { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertFalse(session.timeline.selectingRevision)
        }
        try await select(0)
        XCTAssertTrue(session.isHistorical)
        let saved = Data("# Saved while viewing history".utf8)
        try saved.write(to: url)
        try await select(session.timeline.count - 1, blockAfterRequest: true)
        XCTAssertEqual(session.timeline.selectedIndex, 0)
        XCTAssertTrue(session.isHistorical)
        try await select(session.timeline.count - 1)
        XCTAssertFalse(session.isHistorical)
        XCTAssertEqual(session.summaryInput?.snapshot.new, saved)
        XCTAssertTrue(session.focusedReader.textView.string.contains("Saved while viewing history"))

        // A revert removes the working slot. Returning to the latest version
        // must still succeed, without selecting a vanished index.
        let committed = try XCTUnwrap(session.summaryInput?.snapshot.old)
        try await select(0)
        try committed.write(to: url)
        try await select(session.timeline.count - 1)
        XCTAssertEqual(session.summaryInput?.snapshot.new, committed)
        XCTAssertFalse(session.timeline.available)
        XCTAssertNil(session.timeline.bar.superview)
    }

    func testDiscussionProtectsMountedComparisonWhenGitBecomesUnavailable() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("First.md")
        let session = DocumentReviewSession(reader: ReaderView(), footer: ComparisonFooter())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        session.toggle(for: url, root: root)
        try await waitForLoad(session)
        let revision = try XCTUnwrap(session.summaryInput?.id)
        let text = session.focusedReader.textView.string
        try FileManager.default.moveItem(
            at: root.appendingPathComponent(".git"), to: root.appendingPathComponent("backup"))
        var allowed = true
        session.refresh(for: url, root: root, automatic: { allowed })
        allowed = false
        try await waitForLoad(session)
        XCTAssertTrue(session.isReady)
        XCTAssertEqual(session.summaryInput?.id, revision)
        XCTAssertEqual(session.focusedReader.textView.string, text)
    }

    func testReturningToTheAppReloadsOnlyAfterAnExternalSaveOrCommit() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("First.md")
        let session = DocumentReviewSession(reader: ReaderView(), footer: ComparisonFooter())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        var delivered = 0
        session.onChangedFiles = { _ in delivered += 1 }
        session.toggle(for: url, root: root)
        try await waitForLoad(session)
        XCTAssertEqual(delivered, 1)
        session.refreshIfSourceChanged { true }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(delivered, 1)
        try Data("# Current First\n\nSaved elsewhere".utf8).write(to: url)
        // An open Assistant or comment keeps the revision it was started on.
        var busy = true
        session.refreshIfSourceChanged { !busy }
        var asked = 0
        session.refreshIfSourceChanged {
            asked += 1
            return asked == 1
        }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(delivered, 1)
        XCTAssertEqual(asked, 2)
        busy = false
        session.refreshIfSourceChanged { !busy }
        for _ in 0..<200 where delivered < 2 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(delivered, 2)
        XCTAssertTrue(session.focusedReader.textView.string.contains("Saved elsewhere"))
        let base = session.summaryInput?.snapshot.baseCommit
        let git = GitInspection()
        let identity = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"]
        _ = try git.run(identity + ["commit", "-qam", "external"], in: root)
        session.refreshIfSourceChanged { true }
        for _ in 0..<200 where delivered < 3 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(delivered, 3)
        // A clean file shows the change that was just committed.
        let shown = try XCTUnwrap(session.summaryInput?.snapshot)
        XCTAssertEqual(shown.currentCommit, try GitInspection().timelineSource(url).head)
        XCTAssertEqual(shown.baseCommit, base)
        XCTAssertTrue(session.focusedReader.textView.string.contains("Saved elsewhere"))
        session.refreshIfSourceChanged { true }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(delivered, 3)
    }

    func testStaleAndCancelledComparisonEntriesNeverReplaySelections() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("First.md")
        let source = try String(contentsOf: url, encoding: .utf8)
        let reader = ReaderView()
        let session = DocumentReviewSession(reader: reader)
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        try reader.showDocument(source, at: url)
        reader.textView.setSelectedRange((reader.textView.string as NSString).range(of: "Updated"))
        let position = PassagePosition.capture(reader)
        session.restorePassageOnEntry(position, source: source + " stale")
        session.toggle(for: url, root: root)
        try await waitForLoad(session)
        XCTAssertNil(session.focusedReader.selectedPassageRange)
        session.toggle(for: url)
        session.restorePassageOnEntry(position, source: source)
        session.toggle(for: url, root: root)
        session.refresh(for: url, root: root)
        try await waitForLoad(session)
        XCTAssertNil(session.focusedReader.selectedPassageRange)
    }

    func testMixedRenderingKeepsPartnerInPlaceAndFollowsTheWindowAcrossFiles() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = DocumentReviewSession(reader: ReaderView())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        window.setContentSize(NSSize(width: 720, height: 410))
        let url = root.appendingPathComponent("Long.md")
        session.toggle(for: url, restore: .init(url: url, fragment: "finish"))
        try await waitForLoad(session)
        let current = session.focusedReader
        let previous = try XCTUnwrap(
            descendants(session.view).compactMap { $0 as? ReaderView }
                .first { $0 !== current && !$0.isHiddenOrHasHiddenAncestor })
        let stationary = previous.contentView.bounds.minY
        let finish = try XCTUnwrap(previous.verticalPosition(forHeading: "finish"))
        XCTAssertTrue(previous.documentVisibleRect.minY...previous.documentVisibleRect.maxY ~= finish)
        XCTAssertTrue(window.makeFirstResponder(previous.textView))
        let right = try revisionChoice("changes.current", in: session.view)
        right.selectedSegment = DocumentChangesView.RenderMode.raw.rawValue
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(right.action), to: right.target, from: right))
        XCTAssertTrue(session.hasMixedRendering)
        XCTAssertTrue(window.firstResponder === previous.textView)
        XCTAssertEqual(previous.contentView.bounds.minY, stationary, accuracy: 2)
        XCTAssertEqual(
            current.contentView.bounds.minY,
            try XCTUnwrap(current.verticalPosition(forHeading: "finish")), accuracy: 4)
        current.restoreScrollPosition(.zero)
        XCTAssertEqual(previous.contentView.bounds.minY, 0, accuracy: 1)
        session.setDisplayMode(.inline)
        XCTAssertTrue(window.firstResponder === current.textView)
        session.setDisplayMode(.sideBySide)

        session.refresh(for: root.appendingPathComponent("Removed.md"))
        try await waitForLoad(session)
        XCTAssertFalse(session.hasMixedRendering)
        XCTAssertEqual(session.renderMode, .rendered)
        XCTAssertFalse(right.isEnabled)
        session.refresh(for: root.appendingPathComponent("First.md"))
        try await waitForLoad(session)
        XCTAssertTrue(session.hasMixedRendering)
        XCTAssertTrue(right.isEnabled)
        XCTAssertEqual(right.selectedSegment, DocumentChangesView.RenderMode.raw.rawValue)
        XCTAssertFalse(previous.textView.string.contains("# Previous First"))
        XCTAssertTrue(current.textView.string.contains("# Current First"))
    }

    func testModeSwitchKeepsSelectedParagraphAndPropertiesWhenChangeOrderDiffers() async throws {
        _ = NSApplication.shared
        let root = try makeRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = DocumentReviewSession(reader: ReaderView())
        let window = NSWindow(contentViewController: session)
        defer { window.close() }
        window.setContentSize(NSSize(width: 720, height: 410))
        session.toggle(for: root.appendingPathComponent("Metadata.md"))
        try await waitForLoad(session)
        let gutter = try XCTUnwrap(
            descendants(session.view).compactMap { $0 as? ComparisonGutter }.first)
        let next = try XCTUnwrap(
            descendants(session.view).compactMap { $0 as? NSButton }
                .first { $0.toolTip == localized("changes.next") })
        let left = try revisionChoice("changes.before", in: session.view)
        func checkPosition(_ index: Int, file: StaticString = #filePath, line: UInt = #line) {
            let counter = String(format: localized("changes.position"), index + 1, 3)
            XCTAssertTrue(
                descendants(session.view).compactMap { $0 as? NSTextField }
                    .contains { $0.stringValue == counter && !$0.isHiddenOrHasHiddenAncestor }, file: file,
                line: line)
            XCTAssertEqual(next.isEnabled, index < 2, file: file, line: line)
        }
        func choose(_ mode: DocumentChangesView.RenderMode) throws {
            left.selectedSegment = mode.rawValue
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(left.action), to: left.target, from: left))
        }
        checkPosition(0)
        next.performClick(nil)
        checkPosition(1)
        try choose(.raw)
        checkPosition(2)
        XCTAssertEqual(gutter.selectedIndex, 2)
        session.setDisplayMode(.inline)
        checkPosition(1)
        session.setDisplayMode(.sideBySide)
        checkPosition(2)
        try choose(.rendered)
        checkPosition(1)
        var propertiesOpened = 0
        session.onShowProperties = { propertiesOpened += 1 }
        next.performClick(nil)
        checkPosition(2)
        XCTAssertEqual(propertiesOpened, 1)
        XCTAssertNil(gutter.selectedIndex)
        try choose(.raw)
        checkPosition(0)
        XCTAssertEqual(gutter.selectedIndex, 0)
        try choose(.rendered)
        checkPosition(2)
        XCTAssertNil(gutter.selectedIndex)
        XCTAssertEqual(propertiesOpened, 1)
    }

    private func revisionChoice(_ key: String, in view: NSView) throws -> NSSegmentedControl {
        let label = localized(key) + " · " + reviewControlsString("reviewControls.rendering")
        return try XCTUnwrap(
            descendants(view).compactMap { $0 as? NSSegmentedControl }.first {
                $0.accessibilityLabel() == label && !$0.isHiddenOrHasHiddenAncestor
            })
    }

    private func waitForLoad(_ session: DocumentReviewSession) async throws {
        for _ in 0..<200 where session.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(session.isLoading)
    }

    private func visibleLabel(_ key: String, in view: NSView) -> NSTextField? {
        let title = localized(key)
        return descendants(view).compactMap { $0 as? NSTextField }.first {
            $0.stringValue == title && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    private func assertInk(in rect: NSRect, of view: NSView, file: StaticString = #filePath, line: UInt = #line) throws
    {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: rep)
        let background: CGFloat = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0 : 1
        var darkest: CGFloat = 1
        var brightest: CGFloat = 0
        for y in 1..<(rep.pixelsHigh - 1) {
            for x in stride(from: 2, to: rep.pixelsWide - 2, by: 2) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceGray) else { continue }
                let value = color.whiteComponent * color.alphaComponent + background * (1 - color.alphaComponent)
                darkest = min(darkest, value)
                brightest = max(brightest, value)
                if brightest - darkest > 0.1 { return }
            }
        }
        XCTFail("No visible text in mounted region \(rect)", file: file, line: line)
    }

    private func makeRepository() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func git(_ args: String...) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.currentDirectoryURL = root
            process.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + args
            process.environment = [
                "PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
            ]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
        }
        func write(_ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: root.appendingPathComponent(name + ".md"))
        }
        try git("init", "-q")
        func metadata(_ version: String) -> String {
            "---\ntitle: \(version)\n---\n\nFirst **\(version)** paragraph.\n\nUnchanged.\n\nSecond **\(version)** paragraph."
        }
        try write("Metadata", metadata("old"))
        for name in ["First", "Second"] { try write(name, "# Previous \(name)\n\nOriginal text") }
        try write("Removed", "# Removed heading\n\nFormer text")
        let paragraphs = (1...24).map { "Step \($0) describes the setup procedure.\n\n" }.joined()
        let tail = "## Finish\n\n" + paragraphs
        try write("Long", "# Start\n\n" + paragraphs + tail)
        try git("add", ".")
        try git("commit", "-qm", "base")
        try write("Metadata", metadata("new"))
        for name in ["First", "Second"] { try write(name, "# Current \(name)\n\nUpdated text") }
        try write("Added", "# Added heading\n\nNew text")
        let inserted = (1...12).map { "Additional step \($0) in this revision.\n\n" }.joined()
        try write("Long", "# Start\n\n" + paragraphs + inserted + tail)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Removed.md"))
        return root
    }
}
