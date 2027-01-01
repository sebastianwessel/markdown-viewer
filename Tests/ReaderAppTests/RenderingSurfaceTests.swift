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
            XCTAssertFalse(reader.allowsRemoteImages)
            XCTAssertFalse(reader.allowsCodeCopy)
            try checkPage(reader, source: source, ending: ending, appearance: appearance)
            guard ProcessInfo.processInfo.environment["MD_EXPLORE_CAPTURE"]?.isEmpty == false else { return }
            let mode = appearance.name == .aqua ? "light" : "dark"
            let name = "quick-look-\(url.deletingPathExtension().lastPathComponent.lowercased())-\(mode)"
            reader.textView.setSelectedRange(NSRange(location: 0, length: 0))
            defer { window.setContentSize(NSSize(width: 320, height: 600)) }
            for width in [320, 700] {
                window.setContentSize(NSSize(width: width, height: 600))
                reader.layoutSubtreeIfNeeded()
                for heading in reader.headings.prefix(3) {
                    let y = try XCTUnwrap(reader.verticalPosition(forHeading: heading.id))
                    reader.textView.scroll(NSPoint(x: 0, y: max(0, y - reader.textView.textContainerInset.height)))
                    try await captureExploreWindow(window, named: "\(name)-\(width)-\(heading.id)")
                }
            }
        }
    }

    func testQuickLookKeepsMultilingualTableValuesSelectableWhileResizing() async throws {
        _ = NSApplication.shared
        let controller = PreviewViewController()
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        let reader = try XCTUnwrap(controller.view as? ReaderView)
        reader.textSize = .extraLarge
        let source = """
            | المدينة | 確認方法 | Responsable de la vérification |
            | --- | --- | --- |
            | حلب | 展示室で確認 | Camille Martin et son équipe |
            | 京都 | 事務所で確認 | Lee |
            """
        try await controller.preparePreview(at: corpus.appendingPathComponent("Visitor.md")) { source }
        let original = reader.textView.string
        for width in [320, 700] {
            window.setContentSize(NSSize(width: width, height: 600))
            reader.layoutSubtreeIfNeeded()
            XCTAssertEqual(reader.textView.string, original)
            func frame(_ value: String) throws -> NSRect {
                let anchor = (source as NSString).range(of: value)
                let display = try XCTUnwrap(reader.displayRange(forSourceRange: anchor))
                XCTAssertEqual((reader.textView.string as NSString).substring(with: display), value)
                XCTAssertEqual(reader.sourceRange(for: display), anchor)
                return reader.textView.firstRect(forCharacterRange: display, actualRange: nil)
            }
            for (heading, first, second) in [
                ("المدينة", "حلب", "京都"), ("確認方法", "展示室で確認", "事務所で確認"),
                ("Responsable", "Camille", "Lee"),
            ] {
                let value = try frame(first)
                XCTAssertFalse(value.isEmpty)
                XCTAssertEqual(value.minX, try frame(second).minX, accuracy: 1)
                if width == 700 { XCTAssertEqual(value.minX, try frame(heading).minX, accuracy: 1) }
            }
            try await captureExploreWindow(window, named: "quick-look-table-\(width)")
        }
    }
}
