import AppKit
import XCTest

@testable import ReaderRendering

@MainActor
final class DotEnvHighlightTests: XCTestCase {
    func testDotEnvAliasesAndMultilineValuesWithLiteralHashes() throws {
        let sample = ##"""
            # local config
            export API_URL="https://$HOST:$PORT/#path" # endpoint
            HOST=localhost
            PORT=8080
            ENABLED=true
            PREFIX="${ROOT:-/app}/assets"
            PRIVATE='line one
            # inside $UNTOUCHED
            line three'
            TAG=release\#2
            EMPTY=
            """##
        for hint in ["dotenv", "env", ".env", ".env.local", "ENV title=config", "language-dotenv"] {
            let code = sample.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n"
            let source = "Notes 🦊\r\n\r\n```\(hint)\r\n\(code)```\r\n"
            let document = try MarkdownDocument(source: source, directory: FileManager.default.temporaryDirectory)
            XCTAssertEqual(document.codeBlocks.values.first?.contents, code)
            let storage = document.text
            func ink(_ phrase: String) throws -> NSColor {
                let range = (storage.string as NSString).range(of: phrase)
                XCTAssertNotEqual(range.location, NSNotFound, phrase)
                return try XCTUnwrap(
                    storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor)
            }
            let colors = try ["export", "API_URL", "https:", "$HOST", "# endpoint", "8080"].map(ink)
            XCTAssertEqual(Set(colors).count, 6, hint)
            XCTAssertFalse(colors.contains(.labelColor))
            XCTAssertEqual(try ink("# local"), colors[4])
            XCTAssertEqual(try ink("EMPTY"), colors[1])
            XCTAssertEqual(try ink("true"), colors[5])
            XCTAssertEqual(try ink("${ROOT"), colors[3])
            for value in ["localhost", "#path", "# inside", "$UNTOUCHED", "#2"] {
                XCTAssertEqual(try ink(value), colors[2], value)
            }
            for color in colors { try assertContrast(color, on: ReaderTextStyle.codeBackground) }
        }
    }

    func testCodeKeepsItsColorsWhenReaderResizesOrCopyIsDisabled() throws {
        _ = NSApplication.shared
        let reader = ReaderView()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Config.md")
        let source = "```env\nAPI_HOST=localhost\n```\n\n```bash\nexport APP=viewer\n```"
        for copy in [true, false] {
            reader.allowsCodeCopy = copy
            try reader.showDocument(source, at: url)
            for size in [ReaderTextSize.compact, .extraLarge] {
                reader.textSize = size
                let storage = try XCTUnwrap(reader.textView.textStorage)
                for phrase in ["API_HOST", "localhost", "export"] {
                    let range = (storage.string as NSString).range(of: phrase)
                    XCTAssertNotEqual(range.location, NSNotFound)
                    let ink = try XCTUnwrap(
                        storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor)
                    XCTAssertNotEqual(ink, .labelColor, phrase)
                }
            }
        }
    }
}
