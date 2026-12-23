import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp
@testable import ReaderPreview

@MainActor
final class RenderingSurfaceTests: XCTestCase {
    private let corpus = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Rendering")
    private let sentence = "Review the rollout plan."

    private func fixtures(_ check: (URL, String, String, NSAppearance) async throws -> Void) async throws {
        _ = NSApplication.shared
        // Check a second passage after each document's tables, equations or media.
        for (file, ending) in [
            ("GitHub.md", "nested tasks"),
            ("Math.md", "The final paragraph must remain readable."),
            ("Showcase.md", "Recheck latency"),
        ] {
            let url = corpus.appendingPathComponent(file)
            let source = try String(contentsOf: url, encoding: .utf8)
            _ = try XCTUnwrap(source.range(of: sentence), file)
            _ = try XCTUnwrap(source.range(of: ending), file)
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                try await check(url, source, ending, XCTUnwrap(NSAppearance(named: name)))
            }
        }
    }

    private func checkPage(_ reader: ReaderView, source: String, ending: String, appearance: NSAppearance) throws {
        let window = try XCTUnwrap(reader.window)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(reader.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), appearance.name)
        XCTAssertFalse(reader.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(reader.documentVisibleRect.isEmpty)
        XCTAssertEqual(reader.textView.visibleRect.width, reader.contentSize.width, accuracy: 1)
        XCTAssertEqual(reader.rawMarkdown, source)
        let text = reader.textView
        XCTAssertFalse(reader.headings.isEmpty)
        XCTAssertFalse(text.string.hasPrefix("# "))
        let original = (source as NSString).range(of: sentence)
        let displayed = try XCTUnwrap(reader.displayRange(forSourceRange: original))
        XCTAssertEqual((text.string as NSString).substring(with: displayed), sentence)
        let font = try XCTUnwrap(
            text.attributedString().attribute(.font, at: displayed.location, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(font.pointSize, CGFloat(ReaderTextSize.extraLarge.rawValue))
        text.setSelectedRange(displayed)
        XCTAssertEqual(reader.sourceRange(for: text.selectedRange()), original)
        XCTAssertEqual(reader.assistantDisplayRange(forSourceRange: original), displayed)
        let last = (source as NSString).range(of: ending)
        let later = try XCTUnwrap(reader.assistantDisplayRange(forSourceRange: last))
        XCTAssertEqual(reader.sourceRange(for: later), last)
        XCTAssertEqual((text.string as NSString).substring(with: later), ending)
        XCTAssertGreaterThan(
            try XCTUnwrap(reader.verticalPosition(for: later)), try XCTUnwrap(reader.verticalPosition(for: displayed)))
    }

    func testLiveAndSourceShareOneDraftAndLeaveFileIntact() async throws {
        try await fixtures { url, source, ending, appearance in
            let owner = try ReaderWindow()
            defer { owner.close() }
            let window = try XCTUnwrap(owner.window)
            window.appearance = appearance
            window.setContentSize(NSSize(width: 560, height: 600))
            let writer = WritingWindow(draft: try MarkdownDraft(contentsOf: url), textSize: .extraLarge, owner: owner)
            defer { writer.detach() }
            let range = (source as NSString).range(of: sentence)
            let replacement = "**Draft 🖊️** " + sentence
            writer.editor.insertText(replacement, replacementRange: range)
            XCTAssertTrue(writer.hasChanges)
            let draft = (source as NSString).replacingCharacters(in: range, with: replacement)
            for live in [true, false, true] {
                writer.setLive(live)
                XCTAssertEqual(writer.live, live)
                XCTAssertEqual(writer.editor.string, draft)
                XCTAssertEqual(writer.editor.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), appearance.name)
                XCTAssertTrue(writer.editor.string.contains(ending))
                XCTAssertTrue(owner.reader.isHidden)
            }
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), source)
        }
    }

    func testRenderedComparisonKeepsSelectionsOnTheirRevision() async throws {
        try await fixtures { url, source, ending, appearance in
            let session = DocumentReviewSession(reader: ReaderView())
            let window = NSWindow(contentViewController: session)
            defer { window.close() }
            window.appearance = appearance
            window.setContentSize(NSSize(width: 640, height: 600))
            session.view.layoutSubtreeIfNeeded()
            session.setTextSize(.extraLarge)
            let previous = source.replacingOccurrences(of: sentence, with: "Before 📌. " + sentence)
            session.showCheckpoint(
                root: corpus, path: url.lastPathComponent,
                original: previous, current: source, excerpt: "")
            session.setRenderMode(.rendered)
            XCTAssertEqual(session.reviewContexts.map(\.side), ["previous", "current"])
            for context in session.reviewContexts {
                let revision = context.side == "previous" ? previous : source
                try checkPage(context.reader, source: revision, ending: ending, appearance: appearance)
                let note = try XCTUnwrap(context.capture())
                XCTAssertEqual(note.source?.side, context.side)
                XCTAssertEqual(note.source?.range, (revision as NSString).range(of: sentence))
                XCTAssertEqual(context.range(for: note, comparing: true), context.selection)
            }
        }
    }

    func testQuickLookCancelsReadsOnReplacementClosureAndTaskCancellation() async throws {
        _ = NSApplication.shared
        let controller = PreviewViewController()
        let url = corpus.appendingPathComponent("GitHub.md")
        let reader = try XCTUnwrap(controller.view as? ReaderView)
        for action in ["replace", "close", "cancel"] {
            let started = expectation(description: "Read began")
            let obsolete = Task {
                try await controller.preparePreview(at: url) {
                    started.fulfill()
                    try await Task.sleep(for: .seconds(2))
                    return "# Stale"
                }
            }
            await fulfillment(of: [started], timeout: 2)
            switch action {
            case "replace": try await controller.preparePreview(at: url) { "# Current" }
            case "close": controller.viewDidDisappear()
            default: obsolete.cancel()
            }
            do {
                try await obsolete.value
                XCTFail("Obsolete preview completed")
            } catch is CancellationError {}
            XCTAssertEqual(reader.rawMarkdown, "# Current")
            XCTAssertEqual(reader.isHidden, action != "replace")
        }
    }

    func testQuickLookLoadsFilesInTheExtensionController() async throws {
        _ = NSApplication.shared
        let controller = PreviewViewController()
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        window.setContentSize(NSSize(width: 320, height: 600))
        let reader = try XCTUnwrap(controller.view as? ReaderView)
        reader.textSize = .extraLarge
        try await fixtures { url, source, ending, appearance in
            window.appearance = appearance
            try await controller.preparePreviewOfFile(at: url)
            XCTAssertFalse(reader.allowsMediaInspection)
            XCTAssertFalse(reader.allowsCodeCopy)
            try checkPage(reader, source: source, ending: ending, appearance: appearance)
        }
    }
}
