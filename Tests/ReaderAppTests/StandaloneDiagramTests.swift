import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class StandaloneDiagramTests: XCTestCase {
    func testDiagramUsesNativeArtworkAndReportsInvalidStatements() throws {
        _ = NSApplication.shared
        let appearance = try XCTUnwrap(NSAppearance(named: .aqua))
        let source = "flowchart TD\nA --> B"
        let media = try ReaderMedia.mermaid(source, filename: "Map.mmd", appearance: appearance)
        XCTAssertTrue(media.image.representations.first is NSPDFImageRep)
        XCTAssertTrue(media.image === media.image(for: appearance))
        XCTAssertFalse(media.image === media.image(for: try XCTUnwrap(NSAppearance(named: .darkAqua))))
        XCTAssertNil(media.diagramWarning)
        let styled = try ReaderMedia.mermaid(
            source + "\nstyle B fill:#fff", filename: "Map.mermaid", appearance: appearance)
        XCTAssertTrue(styled.diagramWarning?.contains("3") == true)
        XCTAssertThrowsError(
            try ReaderMedia.mermaid(
                source + "\nReview requires two approvals", filename: "Map.mmd", appearance: appearance)
        ) { XCTAssertTrue($0.localizedDescription.contains("3")) }
    }

    func testPreviewKeepsDraftAndRejectsMissingOversizeAndReplacedFiles() async throws {
        _ = NSApplication.shared
        try XCTSkipIf(CGSessionCopyCurrentDictionary() == nil, "Requires a logged-in macOS desktop.")
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Guide.md")
        try Data("# Guide".utf8).write(to: file)
        let diagram = root.appendingPathComponent("Flow.MERMAID")
        try Data("flowchart TD\nStart --> Finish".utf8).write(to: diagram)
        let owner = try ReaderWindow(root: root, document: file)
        defer { owner.close() }
        let window = try XCTUnwrap(owner.window)
        window.makeKeyAndOrderFront(nil)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? ReviewSidebar)
        let preview = try XCTUnwrap(sidebar.onPreviewDiagram)
        let sessions = WritingSessions()
        let writer = sessions.show(try MarkdownDraft(contentsOf: file), owner: owner)
        writer.editor.insertText("Draft ", replacementRange: NSRange(location: 0, length: 0))
        let selection = writer.editor.selectedRange()
        func wait(_ ready: () -> Bool) async throws {
            for _ in 0..<150 where !ready() { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(ready())
        }
        func inspector() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && $0.contentView is MediaViewport }
        }
        let changed = root.appendingPathComponent("Changed.mmd")
        preview(changed)
        preview(diagram)
        try await wait { inspector() != nil }
        let opened = try XCTUnwrap(inspector())
        XCTAssertEqual(opened.title, diagram.lastPathComponent)
        XCTAssertTrue(opened.contentView?.accessibilityLabel()?.contains("Start") == true)
        XCTAssertNil(window.attachedSheet)
        opened.close()
        func expectError() async throws {
            preview(changed)
            try await wait { window.attachedSheet != nil }
            XCTAssertNil(inspector())
            window.endSheet(try XCTUnwrap(window.attachedSheet))
            try await wait { window.attachedSheet == nil }
        }
        try await expectError()
        try Data().write(to: changed)
        let handle = try FileHandle(forWritingTo: changed)
        try handle.truncate(atOffset: UInt64(ReaderFileData.markdownLimit + 1))
        try handle.close()
        try await expectError()
        try FileManager.default.removeItem(at: changed)
        try FileManager.default.createSymbolicLink(at: changed, withDestinationURL: diagram)
        try await expectError()
        XCTAssertTrue(owner.writer === writer)
        XCTAssertEqual(owner.documentURL, file)
        XCTAssertTrue(writer.hasChanges)
        XCTAssertEqual(writer.editor.string, "Draft # Guide")
        XCTAssertEqual(writer.editor.selectedRange(), selection)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "# Guide")
    }
}
