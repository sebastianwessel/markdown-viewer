import AppKit
import ReaderRendering
import XCTest

@testable import ReaderApp

@MainActor
final class ProjectFileIconTests: XCTestCase {
    func testDocumentAndProjectSymbolsOnMissingFiles() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let examples = [
            "map.MMD": "point.3.connected.trianglepath.dotted",
            "map.mermaid": "point.3.connected.trianglepath.dotted",
            "Tests.swift": "swift",
            "client.ts": "chevron.left.forwardslash.chevron.right",
            "config.YML": "gearshape",
            "plan.json": "curlybraces",
            "run.sh": "terminal",
            "chart.svg": "photo",
            "movie.mp4": "film",
            "audio.mp3": "waveform",
            "files.ZIP": "doc.zipper",
            "data.csv": "tablecells",
            "Makefile": "hammer",
            "LICENSE": "checkmark.seal",
        ]
        func check(_ name: String, _ symbol: String) throws {
            let actual = ProjectFileIcon.image(for: folder.appendingPathComponent(name))
            let expected = try XCTUnwrap(NSImage(systemSymbolName: symbol, accessibilityDescription: nil))
            XCTAssertTrue(actual.isTemplate, name)
            XCTAssertEqual(try XCTUnwrap(actual.tiffRepresentation), expected.tiffRepresentation, name)
        }
        for ext in ReaderView.markdownExtensions { try check("Guide." + ext.uppercased(), "doc.richtext") }
        for (name, symbol) in examples { try check(name, symbol) }
    }

    func testUnknownTypeAndExtensionlessFilesHaveIcons() {
        _ = NSApplication.shared
        for name in ["unknown.xyz123", "empty"] {
            let icon = ProjectFileIcon.image(for: URL(fileURLWithPath: "/sample/" + name))
            XCTAssertTrue(icon.isValid)
            XCTAssertGreaterThan(icon.size.width, 0)
        }
    }
}
