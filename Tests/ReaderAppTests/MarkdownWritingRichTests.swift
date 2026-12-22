import AppKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

@MainActor
final class MarkdownWritingRichTests: XCTestCase {
    private let sample = """
        # Atlas pilot handover

        > [!NOTE]
        > The pilot serves **one branch**. Check the [rollout plan](rollout.md).

        > [!TIP]
        > Press <kbd>⌘F</kbd> to find the branch in the shift log.

        > [!IMPORTANT]
        > Compare the index generation and checksum before moving traffic.

        > [!WARNING]
        > If errors exceed **2%** for five minutes, restore the previous route.

        > [!CAUTION]
        > Keep the old index until the next handover.

        ***

        > Record the new owner in the shift log.

        The sample excludes health checks.[^1]

        [^1]: Count only eligible requests.
        """

    func testInlineCommandsPreserveSelectionAcrossLiveSourceAndUndo() throws {
        _ = NSApplication.shared
        let reader = try ReaderWindow()
        defer { reader.close() }
        let writer = WritingSessions().show(owner: reader)
        let editor = writer.editor
        XCTAssertTrue(reader.window?.makeFirstResponder(editor) == true)
        let text = "Café 🦊"
        let source = text + " and more"
        editor.insertText(source, replacementRange: NSRange())
        let selection = (source as NSString).range(of: text)
        let undo = try XCTUnwrap(editor.undoManager)
        for marker in ["ins", "sup", "sub", "kbd", "$"] {
            // End the previous input event before issuing the next menu action.
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            let format: MarkdownWritingTextView.Format = marker == "$" ? .formula : .inlineTag(marker)
            let wrapped = marker == "$" ? "$" + text + "$" : "<" + marker + ">" + text + "</" + marker + ">"
            writer.setLive(true)
            editor.setSelectedRange(selection)
            editor.format(format)
            writer.setLive(false)
            XCTAssertEqual(editor.string, wrapped + " and more")
            XCTAssertEqual((editor.string as NSString).substring(with: editor.selectedRange()), text)
            undo.undo()
            XCTAssertEqual(editor.string, source)
            undo.redo()
            editor.setSelectedRange((editor.string as NSString).range(of: text))
            editor.format(format)
            XCTAssertEqual(editor.string, source)
            XCTAssertEqual(editor.selectedRange(), selection)
        }
    }

    func testLiveAlertsAndSourceInOneWindow() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Atlas")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = folder.appendingPathComponent("Handover.md")
        try sample.write(to: url, atomically: true, encoding: .utf8)
        let reader = try ReaderWindow(root: folder, document: url)
        defer { reader.close() }
        let window = try XCTUnwrap(reader.window)
        window.setContentSize(NSSize(width: 1280, height: 840))
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: url), owner: reader)
        let editor = writer.editor
        let storage = try XCTUnwrap(editor.textStorage)
        let raw = sample as NSString
        let beginning = NSRange(location: 0, length: 0)
        editor.setSelectedRange(beginning)
        writer.setLive(true)
        for kind in GitHubAlert.allCases {
            let at = raw.range(of: "[!" + kind.rawValue.uppercased() + "]").location
            XCTAssertEqual(
                storage.attribute(MarkdownWritingBlocks.title, at: at, effectiveRange: nil) as? String, kind.rawValue)
            XCTAssertEqual(
                storage.attribute(ReaderTextStyle.quoteTint, at: at, effectiveRange: nil) as? NSColor, kind.color)
        }
        let plain = raw.range(of: "Record the new owner").location
        XCTAssertNotNil(storage.attribute(MarkdownWritingBlocks.rail, at: plain, effectiveRange: nil))
        XCTAssertNil(storage.attribute(ReaderTextStyle.quoteTint, at: plain, effectiveRange: nil))
        XCTAssertNotNil(
            storage.attribute(MarkdownWritingBlocks.divider, at: raw.range(of: "***").location, effectiveRange: nil))
        XCTAssertEqual(
            storage.attribute(.toolTip, at: raw.range(of: "[^1]").location, effectiveRange: nil) as? String,
            "Count only eligible requests.")
        try await capture(window, name: "live")
        writer.setLive(false)
        XCTAssertNil(
            storage.attribute(MarkdownWritingBlocks.title, at: raw.range(of: "NOTE").location, effectiveRange: nil))
        try await capture(window, name: "source")
        XCTAssertFalse(writer.hasChanges)
        XCTAssertEqual(editor.string, sample)
        writer.setLive(true)
        let marker = raw.range(of: "NOTE")
        editor.setSelectedRange(marker)
        XCTAssertGreaterThan(
            (storage.attribute(.font, at: marker.location, effectiveRange: nil) as? NSFont)?.pointSize ?? 0, 10)
        editor.insertText("TEST", replacementRange: marker)
        let body = raw.range(of: "one branch")
        XCTAssertNil(storage.attribute(ReaderTextStyle.quoteTint, at: body.location, effectiveRange: nil))
        writer.undoMarkdown(nil)
        XCTAssertEqual(editor.string, sample)
        XCTAssertNotNil(storage.attribute(ReaderTextStyle.quoteTint, at: body.location, effectiveRange: nil))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), sample)
    }

    private func capture(_ window: NSWindow, name: String) async throws {
        guard let path = ProcessInfo.processInfo.environment["MD_WRITING_PROBE"] else { return }
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        for (width, appearance) in [(1280, NSAppearance.Name.aqua), (1280, .darkAqua), (520, .aqua), (520, .darkAqua)] {
            split.splitViewItems.first?.isCollapsed = width == 520
            split.splitViewItems.last?.isCollapsed = width == 520
            window.setContentSize(NSSize(width: width, height: 840))
            window.appearance = NSAppearance(named: appearance)
            window.makeKeyAndOrderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(480))
            let shot = Process()
            shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            shot.arguments = [
                "-x", "-o", "-l", String(window.windowNumber), path + "/\(name)-\(width)-\(appearance.rawValue).png",
            ]
            try shot.run()
            shot.waitUntilExit()
            XCTAssertEqual(shot.terminationStatus, 0)
        }
    }
}
