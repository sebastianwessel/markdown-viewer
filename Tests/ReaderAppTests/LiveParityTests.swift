import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class LiveParityTests: XCTestCase {
    private func rect(_ phrase: String, in view: NSTextView) throws -> NSRect {
        let span = (view.string as NSString).range(of: phrase, options: .backwards)
        guard span.location != NSNotFound else {
            XCTFail("Missing phrase: " + phrase)
            return .zero
        }
        let rect = view.firstRect(forCharacterRange: span, actualRange: nil)
        XCTAssertFalse(rect.isEmpty, phrase)
        return rect
    }

    // firstRect is an input-method API and can return an empty rectangle for
    // offscreen text. Measure both TextKit layouts in the same window instead.
    private func lineTop(_ phrase: String, in view: NSTextView) throws -> CGFloat {
        let span = (view.string as NSString).range(of: phrase, options: .backwards)
        guard span.location != NSNotFound else {
            XCTFail("Missing phrase: " + phrase)
            return .nan
        }
        let y: CGFloat
        if let reader = view.enclosingScrollView as? ReaderView {
            y = try XCTUnwrap(reader.verticalPosition(for: span))
        } else {
            let layout = try XCTUnwrap(view.layoutManager)
            let glyph = layout.glyphIndexForCharacter(at: span.location)
            let line = layout.boundingRect(
                forGlyphRange: NSRange(location: glyph, length: 1), in: try XCTUnwrap(view.textContainer))
            XCTAssertFalse(line.isEmpty, phrase)
            y = view.textContainerOrigin.y + line.minY
        }
        return view.convert(NSPoint(x: 0, y: y), to: nil).y
    }

    private func openAtlas() throws -> (ReaderWindow, NSWindow, NSSplitViewItem, MarkdownDraft) {
        _ = NSApplication.shared
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
                "Examples/Atlas/product/clarity.md")
        let owner = try ReaderWindow(url: url)
        let window = try XCTUnwrap(owner.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let inspector = try XCTUnwrap(split.splitViewItems.last)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1120, height: 900))
        inspector.isCollapsed = true
        // Use the reader launch path so the tab strip is already included
        // in the first measurement, even when XCTest is in the background.
        owner.showWindow(nil)
        XCTAssertEqual(window.tabGroup?.isTabBarVisible, true)
        let draft = try MarkdownDraft(contentsOf: url)
        let sessions = WritingSessions()
        owner.onEditMarkdown = { [weak owner] _, selection, source in
            guard let owner else { return }
            sessions.show(draft, selection: draft.selection(selection, in: source), owner: owner)
        }
        return (owner, window, inspector, draft)
    }

    func testDraftMatchesSystemPathAliasesButNotOtherDocuments() throws {
        let folder = FileManager.default.temporaryDirectory
        let file = folder.appendingPathComponent(UUID().uuidString + ".md")
        let path = try ReaderFileData.physicalPath(file)
        try "# Body".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let draft = try MarkdownDraft(contentsOf: URL(fileURLWithPath: path))
        XCTAssertTrue(draft.displays(file.resolvingSymlinksInPath()))
        XCTAssertFalse(draft.displays(folder.appendingPathComponent("Other.md")))
        XCTAssertFalse(draft.displays(nil))
    }

    func testAtlasPresentationInDocumentWindow() async throws {
        let (owner, window, inspector, draft) = try openAtlas()
        defer { owner.close() }
        let reader = owner.reader.textView
        let request = "Set the request timeout to 30."
        let selection = (reader.string as NSString).range(of: request)
        reader.setSelectedRange(selection)
        let phrases = [
            "East Quay pilot", "Use the operations", "Prepare the gateway", "Set the request", "Start the pilot",
            "Open the branch", "Sign in to", "Verify the deployment", "Notify the desk", "Export a report",
        ]
        window.contentView?.layoutSubtreeIfNeeded()
        try await captureExploreWindow(window, named: "atlas-read")
        let positions = try phrases.map { try rect($0, in: reader) }
        owner.editMarkdown(nil)
        let writer = try XCTUnwrap(owner.writer)
        if !writer.live { writer.setLive(true) }
        let editor = writer.editor
        window.contentView?.layoutSubtreeIfNeeded()
        try await captureExploreWindow(window, named: "atlas-live")
        XCTAssertTrue(inspector.isCollapsed)
        XCTAssertTrue(owner.fileBar.summary.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(editor.selectedRange(), (draft.text as NSString).range(of: request))
        for (phrase, expected) in zip(phrases, positions) {
            let frame = try rect(phrase, in: editor)
            XCTAssertEqual(frame.minX, expected.minX, accuracy: 1 / window.backingScaleFactor, phrase)
            XCTAssertEqual(frame.minY, expected.minY, accuracy: 1 / window.backingScaleFactor, phrase)
        }
        let properties = try XCTUnwrap(editor.propertiesButton)
        XCTAssertFalse(properties.isHidden)
        XCTAssertFalse(editor.style.headerVisible)
        properties.performClick(nil)
        XCTAssertTrue(editor.style.headerVisible)
        try await captureExploreWindow(window, named: "atlas-properties")
        editor.setSelectedRange(NSRange(location: editor.style.bodyStart, length: 0))
        properties.performClick(nil)
        XCTAssertFalse(editor.style.headerVisible)
        XCTAssertEqual(editor.blockPreviews.count, 1)
        let button = try XCTUnwrap(editor.subviews.compactMap { $0 as? NSButton }.first { $0.title == "mermaid" })
        editor.setSelectedRange(
            NSRange(location: (draft.text as NSString).range(of: "Allowed range:").upperBound, length: 0))
        window.setContentSize(NSSize(width: 1120, height: 680))
        window.contentView?.layoutSubtreeIfNeeded()
        editor.scrollToEndOfDocument(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        try await captureExploreWindow(window, named: "atlas-diagram")
        XCTAssertFalse(button.isHidden)
        XCTAssertEqual(button.imagePosition, .imageOnly)
        XCTAssertEqual(editor.string, draft.text)
        XCTAssertFalse(writer.hasChanges)
        let bottom = ["Before leaving", "Ask the duty", "Configure retries", "Choose a retry", "Roll back"]
        let viewport = "Edit \(editor.visibleRect), page height \(editor.bounds.height), \(writer.scroll.contentInsets)"
        XCTAssertEqual(
            writer.scroll.contentView.bounds.maxY - writer.scroll.contentInsets.bottom, editor.frame.maxY,
            accuracy: 1 / window.backingScaleFactor, viewport)
        let lastLines = try bottom.map { try lineTop($0, in: editor) }
        owner.editMarkdown(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        try await captureExploreWindow(window, named: "atlas-read-diagram")
        XCTAssertNil(owner.writer)
        XCTAssertTrue(inspector.isCollapsed)
        for (phrase, expected) in zip(bottom, lastLines) {
            XCTAssertEqual(
                try lineTop(phrase, in: reader), expected, accuracy: 1 / window.backingScaleFactor,
                "\(phrase) · \(viewport) · Read \(reader.visibleRect), page height \(reader.bounds.height), \(owner.reader.contentInsets)"
            )
        }
    }

    func testReadHeaderAndLiveShareDisclosureAndBodyPosition() async throws {
        let (owner, window, _, _) = try openAtlas()
        defer { owner.close() }
        let reader = owner.reader
        let button = try XCTUnwrap(reader.propertiesButton)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(button.isHidden)
        XCTAssertFalse(button.isAccessibilityExpanded())
        XCTAssertTrue(
            reader.textView.hitTest(
                reader.textView.convert(
                    NSPoint(x: button.frame.midX, y: button.frame.midY), to: reader.textView.superview)) === button)
        let selection = (reader.textView.string as NSString).range(of: "Set the request timeout to 30.")
        let source = try XCTUnwrap(reader.sourceRange(for: selection))
        reader.textView.setSelectedRange(selection)
        let title = "East Quay pilot"
        let closed = try rect(title, in: reader.textView)
        try await captureExploreWindow(window, named: "read-folded")
        _ = button.accessibilityPerformPress()
        window.contentView?.layoutSubtreeIfNeeded()
        try await captureExploreWindow(window, named: "read-properties")
        let preview = try XCTUnwrap(reader.propertiesPreview)
        XCTAssertFalse(preview.isEditable)
        XCTAssertTrue(preview.isSelectable)
        XCTAssertTrue(preview.string.contains("status: draft"))
        let key = (preview.string as NSString).range(of: "title")
        let color = try XCTUnwrap(
            preview.textStorage?.attribute(.foregroundColor, at: key.location, effectiveRange: nil) as? NSColor)
        XCTAssertNotEqual(color, .labelColor)
        XCTAssertEqual(reader.textView.selectedRange(), selection)
        XCTAssertEqual(reader.sourceRange(for: selection), source)
        XCTAssertTrue(button.isAccessibilityExpanded())
        let opened = try rect(title, in: reader.textView)
        XCTAssertLessThan(opened.minY, closed.minY)
        owner.editMarkdown(nil)
        let writer = try XCTUnwrap(owner.writer)
        if !writer.live { writer.setLive(true) }
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(writer.editor.style.headerVisible)
        XCTAssertEqual(try rect(title, in: writer.editor).minY, opened.minY, accuracy: 1 / window.backingScaleFactor)
        XCTAssertEqual(writer.editor.propertiesButton?.frame, button.frame)
        XCTAssertFalse(writer.hasChanges)
        owner.editMarkdown(nil)
        XCTAssertTrue(reader.propertiesExpanded)
        XCTAssertTrue(window.makeFirstResponder(preview))
        button.performClick(nil)
        XCTAssertNil(reader.propertiesPreview)
        XCTAssertEqual(try rect(title, in: reader.textView).minY, closed.minY, accuracy: 1 / window.backingScaleFactor)
        window.setContentSize(NSSize(width: 720, height: 640))
        window.contentView?.layoutSubtreeIfNeeded()
        button.performClick(nil)
        try await captureExploreWindow(window, named: "read-properties-narrow")
        XCTAssertTrue(reader.propertiesExpanded)
        owner.editMarkdown(nil)
        let active = try XCTUnwrap(owner.writer)
        if !active.live { active.setLive(true) }
        active.editor.propertiesButton?.performClick(nil)
        owner.editMarkdown(nil)
        XCTAssertNil(reader.propertiesPreview)
        try await captureExploreWindow(window, named: "read-after-live")
    }

    func testReadDraftShowsUnsavedHeaderAndCollapsesWhenReturningToLive() throws {
        _ = NSApplication.shared
        let owner = try ReaderWindow()
        defer { owner.close() }
        let sessions = WritingSessions()
        let writer = sessions.show(owner: owner)
        if !writer.live { writer.setLive(true) }
        let source = "---\ntitle: Voyage\n---\n\n# Voyage\n\nDépart"
        writer.editor.insertText(source, replacementRange: NSRange())
        owner.showDraftMode(.read)
        let surface = try XCTUnwrap(writer.draftSurface)
        XCTAssertFalse(surface.textView.string.contains("title:"))
        let item = NSMenuItem(title: "", action: #selector(ReaderWindow.showDocumentProperties(_:)), keyEquivalent: "")
        XCTAssertTrue(owner.validateMenuItem(item))
        owner.showDocumentProperties(item)
        XCTAssertTrue(try XCTUnwrap(surface.propertiesPreview).string.contains("title: Voyage"))
        owner.showDraftMode(.edit)
        XCTAssertTrue(writer.editor.style.headerVisible)
        XCTAssertEqual(writer.editor.string, source)
        XCTAssertTrue(writer.hasChanges)
        writer.editor.setSelectedRange((source as NSString).range(of: "title"))
        owner.showDraftMode(.read)
        let draft = try XCTUnwrap(writer.draftSurface)
        XCTAssertTrue(draft.propertiesExpanded)
        draft.propertiesButton?.performClick(nil)
        owner.showDraftMode(.edit)
        XCTAssertFalse(writer.editor.style.headerVisible)
        writer.editor.undoManager?.undo()
        XCTAssertEqual(writer.editor.string, "")
    }

    func testReadHeaderResizesAndClearsForANewFile() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        reader.enablePropertiesHeader(title: "Properties")
        let file = URL(fileURLWithPath: "/tmp/header.md")
        reader.setFrameSize(NSSize(width: 850, height: 400))
        let header = "---\r\nname: " + String(repeating: "長い名前 ", count: 15) + "\r\n...\r\n"
        try reader.showDocument(header + "\r\n# Heading", at: file)
        let button = try XCTUnwrap(reader.propertiesButton)
        button.performClick(nil)
        let wide = try XCTUnwrap(reader.propertiesPreview).frame
        reader.setFrameSize(NSSize(width: 300, height: 400))
        let narrow = try XCTUnwrap(reader.propertiesPreview).frame
        XCTAssertLessThan(narrow.width, wide.width)
        XCTAssertGreaterThan(narrow.height, wide.height)
        XCTAssertGreaterThan(reader.textView.textContainerOrigin.y, narrow.maxY)
        try reader.showDocument(
            header + "# Other", at: file.deletingLastPathComponent().appendingPathComponent("other.md"))
        XCTAssertFalse(reader.propertiesExpanded)
        XCTAssertNil(reader.propertiesPreview)
        try reader.showDocument(header, at: file)
        XCTAssertTrue(button.isHidden)
        XCTAssertNotNil(reader.propertiesPreview)
        try reader.showDocument("No properties", at: file)
        XCTAssertNil(reader.propertiesPreview)
        XCTAssertTrue(button.isHidden)
        XCTAssertFalse(reader.propertiesExpanded)
        try reader.showDocument(header + "Body", at: file)
        XCTAssertFalse(button.isHidden)
        XCTAssertNil(reader.propertiesPreview)
    }

    func testReadLongHeaderScrollsWithTheBodyWithoutExtraSpaceAtTheEnd() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        reader.enablePropertiesHeader(title: "Properties")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 360),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = reader
        window.makeKeyAndOrderFront(nil)
        let source = "---\ntags:\n" + String(repeating: "  - 中文\n", count: 40) + "---\n\n# Start\n\nEnd"
        try reader.showDocument(source, at: URL(fileURLWithPath: "/tmp/long-header.md"))
        let button = try XCTUnwrap(reader.propertiesButton)
        button.performClick(nil)
        let panel = try XCTUnwrap(reader.propertiesPreview)
        let standardHeight = panel.frame.height
        XCTAssertGreaterThan(standardHeight, reader.contentSize.height)
        reader.textSize = .extraLarge
        XCTAssertGreaterThan(panel.frame.height, standardHeight)
        reader.textView.scrollToEndOfDocument(nil)
        reader.layoutSubtreeIfNeeded()
        let last = try rect("End", in: reader.textView)
        let visible = window.convertToScreen(reader.textView.convert(reader.textView.visibleRect, to: nil))
        XCTAssertTrue(visible.contains(last))
        reader.textView.scrollToBeginningOfDocument(nil)
        button.performClick(nil)
        XCTAssertNil(reader.propertiesPreview)
        XCTAssertTrue(reader.textView.visibleRect.contains(button.frame))
    }

    func testLeadingDiagramAndMetadataRemainEditableWithoutChangingSource() throws {
        _ = NSApplication.shared
        let header = "---\r\ntitle: 'Résumé'\r\ncount: 19\r\n---\r\n\r\n"
        let source = header + "~~~mermaid\r\nflowchart LR\r\n  A --> B\r\n~~~\r\n"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try Data(source.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let owner = try ReaderWindow(url: file)
        defer { owner.close() }
        let sessions = WritingSessions()
        let writer = try sessions.show(MarkdownDraft(contentsOf: file), owner: owner)
        let editor = writer.editor
        let storage = try XCTUnwrap(editor.textStorage)
        let button = try XCTUnwrap(editor.propertiesButton)
        let title = storage.mutableString.range(of: "title")
        func ink() -> NSColor? {
            storage.attribute(.foregroundColor, at: title.location, effectiveRange: nil) as? NSColor
        }
        XCTAssertEqual(ink(), .clear)
        let diagram = try XCTUnwrap(editor.subviews.compactMap { $0 as? NSButton }.first { $0.title == "mermaid" })
        XCTAssertFalse(diagram.isHidden)
        XCTAssertEqual(diagram.imagePosition, .imageOnly)
        editor.deleteBackward(nil)
        XCTAssertEqual(editor.string, writer.draft.text)
        XCTAssertNotEqual(ink(), .clear)
        XCTAssertNotEqual(ink(), .labelColor)
        editor.insertText("24", replacementRange: storage.mutableString.range(of: "19"))
        XCTAssertTrue(writer.hasChanges)
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, writer.draft.text)
        writer.setLive(false)
        XCTAssertTrue(button.isHidden)
        XCTAssertNotEqual(ink(), .clear)
        XCTAssertNotEqual(ink(), .labelColor)
        XCTAssertEqual(try Data(contentsOf: file), Data(source.utf8))
    }

    func testHeaderOnlyDraftStaysVisible() throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try Data("---\nname: ABC\n---".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let owner = try ReaderWindow(url: file)
        defer { owner.close() }
        let sessions = WritingSessions()
        let writer = try sessions.show(MarkdownDraft(contentsOf: file), owner: owner)
        XCTAssertTrue(writer.editor.style.headerVisible)
        XCTAssertTrue(try XCTUnwrap(writer.editor.propertiesButton).isHidden)
    }
}
