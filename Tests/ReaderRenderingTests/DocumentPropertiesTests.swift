import AppKit
import XCTest

@testable import ReaderRendering

final class DocumentPropertiesTests: XCTestCase {
    @MainActor
    func testOpeningPropertiesInTheReaderAndPreviewKeepsSourceAnchors() throws {
        _ = NSApplication.shared
        let source = """
            ---
            owner: "Zoë 🧭"
            release:
              channels: [beta, stable]
              enabled: true
              count: 3
              name: ""
            description: >-
              Ships from München
              on Tuesday.
            ---
            # Changes

            Deploy **carefully**.
            """.replacingOccurrences(of: "\n", with: "\r\n")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try source.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        for preview in [false, true] {
            let reader = ReaderView()
            reader.allowsMediaInspection = !preview
            reader.allowsCodeCopy = !preview
            let controller = NSViewController()
            controller.view = reader
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 520, height: 600))
            try reader.openDocument(at: url)
            window.contentView?.layoutSubtreeIfNeeded()
            let text = reader.textView
            let body = text.string as NSString
            let title = NSLocalizedString("Document properties", comment: "")
            let summary = body.range(of: title)
            XCTAssertNotEqual(summary.location, NSNotFound)
            guard summary.location != NSNotFound else { return }
            XCTAssertTrue(text.accessibilityCustomActions()?.contains { $0.name.contains(title) } == true)
            XCTAssertEqual(visibleText(in: text).contains("Zoë 🧭"), preview)
            XCTAssertTrue(visibleText(in: text).contains("Deploy carefully."))

            let quote = body.range(of: "carefully")
            text.setSelectedRange(quote)
            let summaryLink = try XCTUnwrap(
                text.textStorage?.attribute(.link, at: summary.location, effectiveRange: nil))
            XCTAssertTrue(reader.textView(text, clickedOnLink: summaryLink, at: summary.location))
            XCTAssertEqual(text.selectedRange(), quote)
            XCTAssertEqual(text.string, body as String)
            XCTAssertEqual(visibleText(in: text).contains("Zoë 🧭"), !preview)

            let property = body.range(of: "beta")
            reader.revealRange(property)
            let visible = visibleText(in: text)
            XCTAssertTrue(visible.contains("beta"))
            XCTAssertTrue(visible.contains("stable"))
            XCTAssertTrue(visible.contains("name: \"\""))
            XCTAssertTrue(visible.contains("Ships from München on Tuesday."))
            let root = try XCTUnwrap(paragraph(at: "owner", in: text))
            let child = try XCTUnwrap(paragraph(at: "enabled", in: text))
            XCTAssertGreaterThan(child.firstLineHeadIndent, root.firstLineHeadIndent)
            for value in ["owner", "Zoë 🧭", "stable", "enabled", "3", "Tuesday.", "carefully"] {
                XCTAssertEqual(
                    reader.sourceRange(for: body.range(of: value)), (source as NSString).range(of: value), value)
            }
            text.setSelectedRange(NSRange(location: summary.location, length: 0))
            window.makeFirstResponder(text)
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r",
                    isARepeat: false, keyCode: 36))
            text.keyDown(with: event)
            XCTAssertFalse(visibleText(in: text).contains("Zoë 🧭"))
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), source)
        }
    }

    @MainActor
    func testUnrepresentedMetadataStaysSelectableInTheSameDisclosure() throws {
        let source = "---\nbase: &defaults\n  name: Zürich\ncopy: *defaults\n---\n# Body\n"
        let doc = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
        let disclosure = try XCTUnwrap(doc.disclosures.first)
        let body = doc.text.attributedSubstring(from: disclosure.body).string
        XCTAssertEqual(body, "base: &defaults\n  name: Zürich\ncopy: *defaults\n")
        let selection = doc.text.mutableString.range(of: "*defaults")
        XCTAssertEqual(doc.sourceRange(for: selection), (source as NSString).range(of: "*defaults"))
        XCTAssertEqual(doc.headings.map(\.title), ["Body"])

        let detached = try MarkdownDocument(
            source: source, directory: FileManager.default.temporaryDirectory,
            showsInlineDocumentProperties: false)
        XCTAssertNil(detached.documentProperties?.items)
        XCTAssertEqual(detached.documentProperties?.rawYAML, body)
        XCTAssertFalse(detached.text.string.contains("*defaults"))
    }

    @MainActor
    func testDetachedPropertiesKeepHierarchyAndBodySourceAnchors() throws {
        let source = """
            ---
            release:
              channels:
                - beta
                - stable
              notes: |-
                First line
                Second line
            ---
            # Changes

            Deploy **carefully**.
            """
        let document = try MarkdownDocument(
            source: source, directory: FileManager.default.temporaryDirectory,
            showsInlineDocumentProperties: false)
        XCTAssertTrue(document.disclosures.isEmpty)
        XCTAssertFalse(document.text.string.contains("First line"))
        let release = try XCTUnwrap(document.documentProperties?.items?.first)
        XCTAssertEqual(release.key, "release")
        let channels = try XCTUnwrap(release.children.first)
        XCTAssertEqual(channels.kind, .sequence)
        XCTAssertEqual(channels.children.compactMap(\.value), ["beta", "stable"])
        XCTAssertTrue(channels.children.allSatisfy(\.isSequenceElement))
        XCTAssertEqual(release.children.last?.value, "First line\nSecond line")
        let rendered = document.text.mutableString.range(of: "carefully")
        XCTAssertEqual(document.sourceRange(for: rendered), (source as NSString).range(of: "carefully"))
    }

    @MainActor
    private func visibleText(in text: NSTextView) -> String {
        let layout = text.textLayoutManager!
        layout.ensureLayout(for: layout.documentRange)
        var result = ""
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) {
            fragment in
            if let paragraph = fragment.textElement as? NSTextParagraph { result += paragraph.attributedString.string }
            return true
        }
        return result
    }

    @MainActor
    private func paragraph(at word: String, in text: NSTextView) -> NSParagraphStyle? {
        let index = (text.string as NSString).range(of: word).location
        guard index != NSNotFound else { return nil }
        return text.textStorage?.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
    }
}
