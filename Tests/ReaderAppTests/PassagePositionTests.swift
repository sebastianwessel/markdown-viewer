import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class PassagePositionTests: XCTestCase {
    let phrase = "Pilot café 👩🏽‍🚀"
    private func mount() throws -> (ReaderWindow, WritingSessions) {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("pilot.md")
        let rows = (0..<90).map {
            "## Step \($0)\r\n\r\nStart the **\(phrase)** at the branch desk. Confirm the request timeout with the lead and check the migration schedule.\r\n\r\n"
        }.joined()
        try Data(("\u{feff}# Instructions\r\n\r\n" + rows).utf8).write(to: url)
        #if !APP_STORE
            let git = GitInspection()
            _ = try git.run(["init", "-q", "--template="], in: folder)
            _ = try git.run(["add", "pilot.md"], in: folder)
            _ = try git.run(
                [
                    "-c", "user.name=Test", "-c", "user.email=reader@example.invalid", "-c", "commit.gpgsign=false",
                    "commit", "-qm", "Base",
                ], in: folder)
            try Data(("\u{feff}# Changed instructions\r\n\r\n" + rows).utf8).write(to: url)
        #endif
        let owner = try ReaderWindow(root: folder, document: url)
        let writer = WritingSessions()
        writer.onSave = { [weak owner] in owner?.markdownSaved(at: $0) }
        owner.onEditMarkdown = { [weak owner] url, range, source in
            if let owner { writer.edit(url, selection: range, source: source, owner: owner) }
        }
        let window = try XCTUnwrap(owner.window)
        window.setContentSize(NSSize(width: 1280, height: 660))
        window.contentView?.layoutSubtreeIfNeeded()
        return (owner, writer)
    }

    private func settle(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() {
                try await Task.sleep(for: .milliseconds(130))
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Mode never settled")
    }

    private func occurrence(_ step: Int, in view: NSTextView) -> NSRange {
        let text = view.string as NSString
        let start = text.range(of: "Step \(step)").location
        return text.range(of: phrase, options: .literal, range: NSRange(start..<text.length))
    }

    private func position(_ reader: ReaderView, step: Int = 53) throws -> CGFloat {
        let range = occurrence(step, in: reader.textView)
        let y = try XCTUnwrap(reader.verticalPosition(for: range))
        return y - reader.contentView.bounds.minY - reader.contentInsets.top
    }

    private func editorPosition(_ editor: NSTextView, step: Int = 53) throws -> CGFloat {
        let range = occurrence(step, in: editor)
        let layout = try XCTUnwrap(editor.layoutManager)
        let glyph = layout.glyphIndexForCharacter(at: range.location)
        let y = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + editor.textContainerOrigin.y
        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        return y - scroll.contentView.bounds.minY - scroll.contentInsets.top
    }

    func testRestoresWindowPositionWhenTheSafeTopChanges() throws {
        let (owner, _) = try mount()
        defer { owner.close() }
        let reader = owner.reader
        reader.automaticallyAdjustsContentInsets = false
        let range = occurrence(53, in: reader.textView)
        reader.textView.setSelectedRange(range)
        let line = try XCTUnwrap(reader.verticalPosition(for: range))
        reader.restoreScrollPosition(CGPoint(x: 0, y: line - 160))
        let point = NSPoint(x: 0, y: line)
        let before = reader.textView.convert(point, to: nil).y
        let passage = PassagePosition.capture(reader)
        reader.contentInsets.top += 12
        reader.layoutSubtreeIfNeeded()
        passage.restore(in: reader, alignment: .window)
        XCTAssertEqual(reader.textView.convert(point, to: nil).y, before, accuracy: 0.5)
    }

    func testReadLiveSourceAndBackAcrossReflow() async throws {
        let (owner, sessions) = try mount()
        defer {
            owner.close()
            withExtendedLifetime(sessions) {}
        }
        let reader = owner.reader
        let selection = occurrence(53, in: reader.textView)
        reader.textView.setSelectedRange(selection)
        let y = try XCTUnwrap(reader.verticalPosition(for: selection))
        reader.restoreScrollPosition(CGPoint(x: 0, y: y - 164 - reader.contentInsets.top))
        owner.editMarkdown(nil)
        try await settle { owner.writer != nil }
        let writer = try XCTUnwrap(owner.writer)
        for live in [true, false, true] {
            if writer.live != live { writer.setLive(live) }
            try await Task.sleep(for: .milliseconds(110))
            XCTAssertEqual(writer.editor.selectedRange(), occurrence(53, in: writer.editor))
            XCTAssertEqual(try editorPosition(writer.editor), 164, accuracy: 3)
        }
        owner.editMarkdown(nil)
        try await settle { owner.writer == nil }
        XCTAssertEqual(reader.textView.selectedRange(), selection)
        XCTAssertEqual(try position(reader), 164, accuracy: 3)
    }

    func testFirstPageSelectionRemainsVisibleWhenFormattingExpands() async throws {
        let (owner, sessions) = try mount()
        defer {
            owner.close()
            withExtendedLifetime(sessions) {}
        }
        owner.editMarkdown(nil)
        try await settle { owner.writer != nil }
        let writer = try XCTUnwrap(owner.writer)
        writer.setLive(false)
        let editor = writer.editor
        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        let selection = occurrence(3, in: editor)
        editor.setSelectedRange(selection)
        scroll.contentView.scroll(to: .zero)
        let distance = try editorPosition(editor, step: 3)
        XCTAssertLessThan(distance, scroll.contentView.bounds.height)
        writer.setLive(true)
        try await Task.sleep(for: .milliseconds(130))
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertEqual(try editorPosition(editor, step: 3), distance, accuracy: 3)
    }

    func testSavedInsertionKeepsTheNewSelectionAndLineInRead() async throws {
        let (owner, sessions) = try mount()
        defer {
            owner.close()
            withExtendedLifetime(sessions) {}
        }
        owner.editMarkdown(nil)
        try await settle { owner.writer != nil }
        let writer = try XCTUnwrap(owner.writer)
        let editor = writer.editor
        let file = try XCTUnwrap(writer.draft.fileURL)
        editor.insertText("New paragraph.\n\n", replacementRange: NSRange(location: 0, length: 0))
        let selection = occurrence(53, in: editor)
        editor.setSelectedRange(selection)
        editor.scrollRangeToVisible(selection)
        try await Task.sleep(for: .milliseconds(130))
        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        let top = try editorPosition(editor) + scroll.contentView.bounds.minY
        scroll.contentView.scroll(to: CGPoint(x: 0, y: top - 160))
        let saved = await withCheckedContinuation { result in
            writer.write(to: file) { result.resume(returning: $0) }
        }
        XCTAssertTrue(saved)
        owner.editMarkdown(nil)
        try await settle { owner.writer == nil }
        XCTAssertTrue(owner.reader.textView.string.contains("New paragraph."))
        XCTAssertEqual(owner.reader.textView.selectedRange(), occurrence(53, in: owner.reader.textView))
        XCTAssertEqual(try position(owner.reader), 160, accuracy: 5)
    }

    func testIndependentOffscreenSelectionDoesNotPullScrollBack() async throws {
        let (owner, sessions) = try mount()
        defer {
            owner.close()
            withExtendedLifetime(sessions) {}
        }
        let reader = owner.reader
        reader.textView.setSelectedRange(occurrence(6, in: reader.textView))
        let top = try XCTUnwrap(reader.verticalPosition(for: occurrence(53, in: reader.textView)))
        reader.restoreScrollPosition(CGPoint(x: 0, y: top - 4 - reader.contentInsets.top))
        owner.editMarkdown(nil)
        try await settle { owner.writer != nil }
        let editor = try XCTUnwrap(owner.writer?.editor)
        XCTAssertEqual(editor.selectedRange(), occurrence(6, in: editor))
        XCTAssertEqual(try editorPosition(editor), 4, accuracy: 22)
        owner.editMarkdown(nil)
        try await settle { owner.writer == nil }
        XCTAssertEqual(reader.textView.selectedRange(), occurrence(6, in: reader.textView))
        XCTAssertEqual(try position(reader), 4, accuracy: 22)
    }

    #if !APP_STORE
        func testRevisionGlassContainsBothRenderingButtonsAfterRemount() async throws {
            let (owner, sessions) = try mount()
            defer {
                owner.close()
                withExtendedLifetime(sessions) {}
            }
            let window = try XCTUnwrap(owner.window)
            let root = try XCTUnwrap(window.contentView)
            let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
            let compare = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
            func descendants(_ view: NSView) -> [NSView] {
                view.subviews.flatMap { [$0] + descendants($0) }
            }
            owner.toggleChanges(nil)
            root.layoutSubtreeIfNeeded()
            XCTAssertTrue(compare.isLoading)
            // Hidden revision surfaces still sample the document and can leave
            // empty glass behind. Only mount them once a split comparison is ready.
            let header = try XCTUnwrap(descendants(root).compactMap { $0 as? ComparisonHeader }.first)
            let glass = try XCTUnwrap(descendants(header).compactMap { $0 as? NSGlassEffectContainerView }.first)
            XCTAssertEqual(glass.spacing, 0)
            func revisionGroups() -> [NSGlassEffectView] {
                descendants(header).compactMap { $0 as? NSGlassEffectView }.filter { surface in
                    guard let group = surface.contentView else { return false }
                    return group.subviews.contains { $0 is NSSegmentedControl }
                        && group.subviews.contains { $0 is NSTextField }
                }
            }
            XCTAssertTrue(revisionGroups().isEmpty)
            try await settle { compare.isReady }
            for width in [1280, 780, 1120] {
                compare.setDisplayMode(.inline)
                root.layoutSubtreeIfNeeded()
                XCTAssertTrue(revisionGroups().isEmpty)
                XCTAssertFalse(split.splitViewItems[0].isCollapsed)
                window.setContentSize(NSSize(width: width, height: 660))
                root.layoutSubtreeIfNeeded()
                let inlineWidth = compare.view.bounds.width
                let originalFrame = window.frame
                compare.setDisplayMode(.sideBySide)
                root.layoutSubtreeIfNeeded()
                XCTAssertTrue(compare.fitsSplit)
                if width == 780 {
                    XCTAssertTrue(split.splitViewItems[2].isCollapsed)
                    XCTAssertGreaterThan(compare.view.bounds.width, inlineWidth)
                    try await captureExploreWindow(window, named: "compare-requested-narrow")
                    XCTAssertLessThanOrEqual(window.frame.width, originalFrame.width)
                    owner.toggleChanges(nil)
                    root.layoutSubtreeIfNeeded()
                    XCTAssertLessThanOrEqual(window.frame.width, originalFrame.width)
                    owner.toggleChanges(nil)
                    try await settle { compare.isReady }
                    root.layoutSubtreeIfNeeded()
                    XCTAssertLessThanOrEqual(window.frame.width, originalFrame.width)
                    XCTAssertTrue(compare.requestsSplit)
                    XCTAssertTrue(compare.fitsSplit)
                    XCTAssertFalse(split.splitViewItems[0].isCollapsed)
                    XCTAssertTrue(split.splitViewItems[2].isCollapsed)
                }
                try await captureExploreWindow(window, named: "compare-\(width)")
                let groups = revisionGroups()
                XCTAssertEqual(groups.count, 2)
                XCTAssertTrue(groups.allSatisfy { $0.isDescendant(of: glass) && !$0.isHiddenOrHasHiddenAncestor })
                let mounted = descendants(root).filter { !$0.isHiddenOrHasHiddenAncestor }
                for key in ["changes.before", "changes.current"] {
                    let name = localized(key) + " · " + reviewControlsString("reviewControls.rendering")
                    let choice = try XCTUnwrap(
                        mounted.compactMap { $0 as? NSSegmentedControl }.first { $0.accessibilityLabel() == name })
                    let group = try XCTUnwrap(choice.superview)
                    let label = try XCTUnwrap(group.subviews.compactMap { $0 as? NSTextField }.first)
                    XCTAssertGreaterThanOrEqual(label.frame.width, label.intrinsicContentSize.width - 1)
                    XCTAssertGreaterThanOrEqual(choice.frame.width, ReaderChrome.actionSize * 2)
                    XCTAssertTrue(group.bounds.contains(choice.frame))
                    XCTAssertTrue(group.bounds.contains(label.frame))
                    if group.userInterfaceLayoutDirection == .rightToLeft {
                        XCTAssertLessThanOrEqual(choice.frame.maxX, label.frame.minX)
                    } else {
                        XCTAssertGreaterThanOrEqual(choice.frame.minX, label.frame.maxX)
                    }
                    let side = key == "changes.before" ? "previous" : "current"
                    let pane = try XCTUnwrap(compare.reviewContexts.first { $0.side == side }?.reader)
                    let headerX = group.convert(group.bounds, to: root).midX
                    let column = pane.convert(pane.bounds, to: root)
                    XCTAssertTrue((column.minX...column.maxX).contains(headerX))
                }
            }
        }

        func testCompareEditCompareReadPreservesSelectedLine() async throws {
            let (owner, sessions) = try mount()
            defer {
                owner.close()
                withExtendedLifetime(sessions) {}
            }
            let reader = owner.reader
            let split = try XCTUnwrap(owner.window?.contentViewController as? NSSplitViewController)
            let compare = try XCTUnwrap(split.splitViewItems[1].viewController as? DocumentReviewSession)
            let selection = occurrence(53, in: reader.textView)
            reader.textView.setSelectedRange(selection)
            let top = try XCTUnwrap(reader.verticalPosition(for: selection))
            reader.restoreScrollPosition(CGPoint(x: 0, y: top - 151 - reader.contentInsets.top))
            for _ in 0..<2 {
                owner.toggleChanges(nil)
                try await settle { compare.isReady }
                let pane = compare.focusedReader
                XCTAssertEqual(pane.textView.selectedRange(), occurrence(53, in: pane.textView))
                XCTAssertEqual(try position(pane), 151, accuracy: 4)
                owner.editMarkdown(nil)
                try await settle { owner.writer != nil }
                let editor = try XCTUnwrap(owner.writer?.editor)
                XCTAssertEqual(editor.selectedRange(), occurrence(53, in: editor))
                XCTAssertEqual(try editorPosition(editor), 151, accuracy: 4)
            }
            owner.toggleChanges(nil)
            try await settle { compare.isReady }
            owner.toggleChanges(nil)
            try await settle { !compare.isActive }
            XCTAssertEqual(reader.textView.selectedRange(), selection)
            XCTAssertEqual(try position(reader), 151, accuracy: 4)
        }
    #endif
}
