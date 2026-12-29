import AppKit
import XCTest

@testable import ReaderRendering

final class ReaderAppearanceTests: XCTestCase {
    @MainActor
    func testTextSizesPreserveSelectionMappingAndColumnAlignment() throws {
        _ = NSApplication.shared
        let source =
            "# Heading\n\nBody **prüfen 🦊** and `inline`.\n\n| Left | Right |\n|---|---|\n| One | Two |\n\n1. [x] Ordered task"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try source.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let reader = ReaderView()
        reader.textSize = .extraLarge
        try reader.openDocument(at: url)
        let text = try XCTUnwrap(reader.textView.textStorage)
        func range(_ word: String) -> NSRange { (text.string as NSString).range(of: word) }
        func font(_ word: String) throws -> NSFont {
            try XCTUnwrap(text.attribute(.font, at: range(word).location, effectiveRange: nil) as? NSFont)
        }
        func columnTab() throws -> CGFloat {
            let style = try XCTUnwrap(
                text.attribute(.paragraphStyle, at: range("Right").location, effectiveRange: nil) as? NSParagraphStyle)
            return try XCTUnwrap(style.tabStops.last?.location)
        }
        let fullSizeTab = try columnTab()
        let selected = range("prüfen 🦊")
        reader.textView.setSelectedRange(selected)
        let layout = try XCTUnwrap(reader.textView.textLayoutManager)
        let content = try XCTUnwrap(layout.textContentManager)
        let start = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: selected.location))
        let end = try XCTUnwrap(content.location(start, offsetBy: selected.length))
        let highlighted = try XCTUnwrap(NSTextRange(location: start, end: end))
        layout.addRenderingAttribute(.backgroundColor, value: NSColor.systemYellow, for: highlighted)
        for size in [ReaderTextSize.compact, .standard, .large, .extraLarge] {
            reader.textSize = size
            let body = CGFloat(size.rawValue)
            XCTAssertEqual(try font("Body").pointSize, body)
            XCTAssertEqual(try font("Heading").pointSize, 2 * body)
            XCTAssertEqual(try font("inline").pointSize, body * 14 / 16)
            XCTAssertEqual(try columnTab(), fullSizeTab * body / 24, accuracy: 0.1)
            let marker = range("1. ☑")
            let list = try XCTUnwrap(
                text.attribute(.paragraphStyle, at: marker.location, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertGreaterThan(list.headIndent, text.attributedSubstring(from: marker).size().width + 3)
            XCTAssertEqual(list.tabStops.last?.location, list.headIndent)
            XCTAssertEqual(reader.textView.selectedRange(), selected)
            var highlightRemains = false
            layout.enumerateRenderingAttributes(from: start, reverse: false) { _, attributes, _ in
                highlightRemains = (attributes[.backgroundColor] as? NSColor) == .systemYellow
                return false
            }
            XCTAssertTrue(highlightRemains)
            XCTAssertEqual(reader.sourceRange(for: selected), (source as NSString).range(of: "prüfen 🦊"))
        }
    }

    @MainActor
    func testMultilineFenceDrawsOneContinuousBackgroundBeyondItsText() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try "Before\n\n```swift\nlet n = 1\nlet s = \"x\"\n```\n\nAfter".write(
            to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = ReaderView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 240), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.contentView = reader
        try reader.openDocument(at: url)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            window.appearance = appearance
            reader.layoutSubtreeIfNeeded()
            let text = reader.textView
            let layout = try XCTUnwrap(text.textLayoutManager)
            let content = try XCTUnwrap(layout.textContentManager)
            layout.ensureLayout(for: content.documentRange)
            let bounds = text.visibleRect
            let bitmap = try XCTUnwrap(text.bitmapImageRepForCachingDisplay(in: bounds))
            appearance.performAsCurrentDrawingAppearance { text.cacheDisplay(in: bounds, to: bitmap) }
            // Sample empty space to the right of both short code lines and
            // compare against the page on the same display color profile.
            let x = bitmap.pixelsWide * 3 / 4
            let page = try XCTUnwrap(bitmap.colorAt(x: x, y: 1)?.usingColorSpace(.sRGB))
            var run = 0
            var longest = 0
            for y in 0..<bitmap.pixelsHigh {
                let pixel = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let difference = abs(pixel.greenComponent - page.greenComponent)
                run = difference > 0.025 ? run + 1 : 0
                longest = max(longest, run)
            }
            let pixelsPerPoint = CGFloat(bitmap.pixelsHigh) / bounds.height
            let panel = try XCTUnwrap((text as? MediaTextView)?.codePanels(in: bounds).first)
            for token in ["let n", "let s"] {
                let y = try XCTUnwrap(reader.verticalPosition(for: (text.string as NSString).range(of: token)))
                XCTAssertTrue((panel.frame.minY...panel.frame.maxY).contains(y))
            }
            // Rasterizing a rounded frame can lose a fractional pixel at either edge.
            XCTAssertEqual(CGFloat(longest), panel.frame.height * pixelsPerPoint, accuracy: 2, name.rawValue)
        }
    }

    @MainActor
    func testRemovedDiagramInInlineReviewStillFollowsAppearance() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        reader.allowsMediaInspection = false
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = reader
        window.appearance = NSAppearance(named: .aqua)
        let source = "# Keep\n\n```mermaid\nflowchart LR\nA-->B\n```"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("diagram.md")
        try reader.showDocument("# Keep", at: url, comparedWith: source)
        let storage = try XCTUnwrap(reader.textView.textStorage)
        let range = storage.mutableString.range(of: "\u{fffc}")
        XCTAssertNotEqual(range.location, NSNotFound)
        guard range.location != NSNotFound else { return }
        let attachment = try XCTUnwrap(
            storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? MediaAttachment)
        let before = try XCTUnwrap(attachment.resolvedImage)
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        window.appearance = dark
        window.displayIfNeeded()
        XCTAssertFalse(attachment.resolvedImage === before)
        XCTAssertTrue(attachment.resolvedImage === attachment.media?.image(for: dark))
    }

    @MainActor
    func testDiagramChangesPaletteInPlaceAndSharesVariantsWithInspector() throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try "```mermaid\nflowchart LR\nA-->B\n```".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let reader = ReaderView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 480), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.contentView = reader
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        window.appearance = light
        try reader.openDocument(at: url)
        let storage = try XCTUnwrap(reader.textView.textStorage)
        let attachment = try XCTUnwrap(storage.attribute(.attachment, at: 0, effectiveRange: nil) as? MediaAttachment)
        let media = try XCTUnwrap(attachment.media)
        let lightImage = try XCTUnwrap(attachment.resolvedImage)
        window.appearance = dark
        window.displayIfNeeded()
        let darkImage = try XCTUnwrap(attachment.resolvedImage)
        XCTAssertFalse(lightImage === darkImage)
        XCTAssertTrue(media.image(for: dark) === darkImage)
        XCTAssertTrue(darkImage.representations.first is NSPDFImageRep)
        XCTAssertEqual(lightImage.size, darkImage.size)
        window.appearance = light
        window.displayIfNeeded()
        XCTAssertTrue(attachment.resolvedImage === lightImage)
    }
}
