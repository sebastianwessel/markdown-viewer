import AppKit
import XCTest
@testable import ReaderRendering

final class ReaderHTMLTests: XCTestCase {
    @MainActor
    func testReadmeInlineMarkupAndBadgePreserveTextSourcesAndLink() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples")
        let source = """
        # Use <kbd>⌘</kbd>

        Formula H<sub>2</sub>O<br>10<sup>3</sup>. `<kbd>` and \\<kbd> stay literal.

        <p align="center"><a href='https://example.org'><img alt="Build &amp; tests" src='Assets/Trail%20profile.svg'></a></p>

        <a name="overview"></a>Overview

        <script>ignore this</script>

        After
        """
        let doc = try MarkdownDocument(source: source, directory: directory)
        XCTAssertEqual(doc.headings.map(\.title), ["Use ⌘"])
        XCTAssertTrue(doc.text.string.contains("H2O\u{2028}103. <kbd> and <kbd> stay literal."))
        XCTAssertFalse(doc.text.string.contains("ignore this"))
        let key = doc.text.mutableString.range(of: "⌘")
        XCTAssertTrue((doc.text.attribute(.font, at: key.location, effectiveRange: nil) as? NSFont)?.isFixedPitch == true)
        XCTAssertEqual(doc.sourceRange(for: key), (source as NSString).range(of: "⌘"))
        let subscriptRange = doc.text.mutableString.range(of: "2"), superscriptRange = doc.text.mutableString.range(of: "3")
        XCTAssertLessThan(try XCTUnwrap(doc.text.attribute(.baselineOffset, at: subscriptRange.location, effectiveRange: nil) as? CGFloat), 0)
        XCTAssertGreaterThan(try XCTUnwrap(doc.text.attribute(.baselineOffset, at: superscriptRange.location, effectiveRange: nil) as? CGFloat), 0)
        let badge = doc.text.mutableString.range(of: "\u{fffc}")
        let media = try XCTUnwrap(doc.text.attribute(.attachment, at: badge.location, effectiveRange: nil) as? MediaAttachment)
        XCTAssertEqual(media.title, "Build & tests")
        XCTAssertEqual(media.image?.size.width, 1000)
        XCTAssertEqual((doc.text.attribute(.link, at: badge.location, effectiveRange: nil) as? URL)?.absoluteString, "https://example.org")
        XCTAssertEqual(doc.destinations["overview"]?.location, doc.text.mutableString.range(of: "Overview").location)
    }

    @MainActor
    func testPictureUsesLocalAppearanceVariantsExplicitSizeAndFallback() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (name, width) in [("day", 240), ("night", 480)] {
            let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='\(width)' height='\(width/2)'><rect width='100%' height='100%' fill='blue'/></svg>"
            try svg.write(to: directory.appendingPathComponent(name + ".svg"), atomically: true, encoding: .utf8)
        }
        let source = """
        <p align="center"><picture>
          <source media="(prefers-color-scheme: dark)" srcset="night.svg">
          <img alt="Logo" width=120 src="day.svg">
        </picture></p>
        """
        for mode in [NSAppearance.Name.darkAqua, .aqua] {
            let appearance = NSAppearance(named: mode)!
            let doc = try MarkdownDocument(source: source, directory: directory, appearance: appearance)
            let (attachment, range) = try XCTUnwrap(doc.themedMedia.first)
            XCTAssertEqual(attachment.resolvedImage?.size.width, mode == .aqua ? 240 : 480)
            XCTAssertEqual(attachment.title, "Logo")
            XCTAssertEqual((doc.text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?.alignment, .center)
            for width in [CGFloat(80), 380] {
                let frame = attachment.attachmentBounds(for: nil, proposedLineFragment: NSRect(x: 0, y: 0, width: width, height: 600),
                                                        glyphPosition: .zero, characterIndex: range.location)
                XCTAssertEqual(frame.size, CGSize(width: min(120, width), height: min(120, width) / 2))
            }
        }
        let missing = source.replacingOccurrences(of: "night.svg", with: "../outside.svg")
        let fallback = try MarkdownDocument(source: missing, directory: directory, appearance: NSAppearance(named: .darkAqua)!)
        XCTAssertEqual(fallback.themedMedia.first?.attachment.resolvedImage?.size.width, 240)
    }

    @MainActor
    func testDisclosureHidesTextKitParagraphsAndNavigationRevealsNestedHeading() throws {
        _ = NSApplication.shared
        let source = """
        # Guide

        <details><summary>Setup 🧪</summary>

        First step

        <details open><summary>Internals</summary>

        ## Inside

        Body

        </details>

        </details>

        After
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try source.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = ReaderView()
        reader.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
        try reader.openDocument(at: url)
        let text = reader.textView
        let backing = text.string
        let summary = (backing as NSString).range(of: "Setup 🧪")
        XCTAssertTrue(text.accessibilityCustomActions()?.contains { $0.name.contains("Setup 🧪") } == true)
        XCTAssertEqual(reader.sourceRange(for: summary), (source as NSString).range(of: "Setup 🧪"))
        func paragraphs() -> [String] {
            let layout = text.textLayoutManager!
            layout.ensureLayout(for: layout.documentRange)
            var found: [String] = []
            layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
                if let p = fragment.textElement as? NSTextParagraph { found.append(p.attributedString.string) }
                return true
            }
            return found
        }
        XCTAssertFalse(paragraphs().joined().contains("First step"))
        XCTAssertTrue(paragraphs().joined().contains("After"))
        let link = try XCTUnwrap(text.textStorage?.attribute(.link, at: summary.location, effectiveRange: nil))
        XCTAssertTrue(reader.textView(text, clickedOnLink: link, at: summary.location))
        XCTAssertTrue(paragraphs().joined().contains("First step"))
        XCTAssertTrue(paragraphs().joined().contains("Inside"))
        text.setSelectedRange(NSRange(location: summary.location, length: 0))
        let window = NSWindow(contentViewController: NSViewController())
        window.contentView = reader
        window.makeFirstResponder(text)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))
        text.keyDown(with: event)
        XCTAssertFalse(paragraphs().joined().contains("Inside"))
        reader.scrollToHeading(id: "inside")
        XCTAssertTrue(paragraphs().joined().contains("Inside"))
        XCTAssertEqual(text.string, backing)
        XCTAssertEqual(reader.sourceRange(for: (backing as NSString).range(of: "First step")),
                       (source as NSString).range(of: "First step"))
    }
}
