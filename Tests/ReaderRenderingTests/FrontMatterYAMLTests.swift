import Foundation
import XCTest

@testable import ReaderRendering

final class FrontMatterYAMLTests: XCTestCase {
    func testOnlyStandaloneMarkersMaskHeadersAndPreserveByteAndLineOffsets() throws {
        let indent = String(repeating: " ", count: 8192)
        XCTAssertNil(DocumentFrontMatter(indent + "---\na: 1\n---"))
        XCTAssertNil(DocumentFrontMatter("---" + indent + "text\na: 1\n---"))
        XCTAssertNil(DocumentFrontMatter("---\na: 1\n... trailing text"))
        let payload = "title: \(indent)🦊\r\n"
        let prefix = "\u{feff}---\t \r\n" + payload + "... \t\r\n"
        let body = "# Grüße 🦊\r\n"
        let source = prefix + body
        let header = try XCTUnwrap(DocumentFrontMatter(source))
        XCTAssertEqual(header.headerRange, NSRange(0..<prefix.utf16.count))
        XCTAssertEqual(header.rawYAML, payload)
        XCTAssertEqual(header.rows?.first?.value, "🦊")
        let masked = header.maskingHeader(in: source)
        XCTAssertEqual(masked.prefix(while: { $0 == " " }).count, 8)
        XCTAssertEqual(masked.filter(\.isNewline), source.filter(\.isNewline))
        XCTAssertEqual(Array(masked.utf8.dropFirst(prefix.utf8.count)), Array(body.utf8))
    }

    func testOrderedNestedFlowCollectionsAndUTF16TokenExtents() throws {
        let source = #"""
            ---
            title: "Flight 🧭"
            "release: status": {owner: 'Zoë', flags: [true, null, 90071992547409931234]}
            hosts:
              - name: München
                roles: [reader, editor]
              - name: "test\u0020host"
                roles: []
            extras: {}
            ---
            # Body 🦊
            """#.replacingOccurrences(of: "\n", with: "\r\n")
        let withBOM = "\u{feff}" + source
        let header = try XCTUnwrap(DocumentFrontMatter(withBOM))
        let body = header.maskingHeader(in: withBOM)
        XCTAssertEqual(body.utf8.count, withBOM.utf8.count)
        XCTAssertTrue(body.hasSuffix("# Body 🦊"))
        let rows = try XCTUnwrap(header.rows)
        XCTAssertEqual(rows.map(\.depth), [0, 0, 1, 1, 2, 2, 2, 0, 1, 2, 2, 3, 3, 1, 2, 2, 0])
        XCTAssertEqual(
            rows.compactMap(\.key),
            ["title", "release: status", "owner", "flags", "hosts", "name", "roles", "name", "roles", "extras"])
        XCTAssertEqual(
            rows.compactMap(\.value),
            [
                "Flight 🧭", "Zoë", "true", "null", "90071992547409931234", "München", "reader", "editor", "test host",
                "[]", "{}",
            ])
        let raw = withBOM as NSString
        XCTAssertEqual(raw.substring(with: try XCTUnwrap(rows[1].keyRange)), #""release: status""#)
        XCTAssertEqual(raw.substring(with: try XCTUnwrap(rows[2].valueRange)), "'Zoë'")
        XCTAssertEqual(raw.substring(with: try XCTUnwrap(rows[14].valueRange)), #""test\u0020host""#)
        XCTAssertEqual(
            raw.substring(with: try XCTUnwrap(rows[1].valueRange)),
            "{owner: 'Zoë', flags: [true, null, 90071992547409931234]}")
    }

    func testCoreTypesAndComments() throws {
        let doc =
            "---\ntypes: [yes, 'true', TRUE, false, ~, NULL, 0x2a, 0o17, -3.2e+9, .Inf, v1.2, 2026-12-10] # inline\nblank:\n...\nBody"
        let rows = try XCTUnwrap(DocumentFrontMatter(doc)?.rows)
        XCTAssertEqual(
            rows.map(\.kind),
            [
                .sequence, .string, .string, .boolean, .boolean, .null, .null, .number, .number, .number, .number,
                .string, .string, .null,
            ])
        XCTAssertEqual(rows.map(\.value).suffix(4), [".Inf", "v1.2", "2026-12-10", "null"])
        XCTAssertEqual(rows.last?.valueRange?.length, 0)
    }

    func testQuotedKeysAndFoldedAndLiteralBlocks() throws {
        let source = #"""
            ---\#("   ")
            'owner''s name': "A: #B"
            text: |-
              first 🦊
              ---
              last
            folded: >-
              Two lines
              read as one.

              New paragraph.
            ...
            Markdown.
            """#
        let rows = try XCTUnwrap(DocumentFrontMatter(source)?.rows)
        XCTAssertEqual(rows.map(\.key), ["owner's name", "text", "folded"])
        XCTAssertEqual(rows.map(\.value), ["A: #B", "first 🦊\n---\nlast", "Two lines read as one.\nNew paragraph."])
        let token = (source as NSString).substring(with: try XCTUnwrap(rows[1].valueRange))
        XCTAssertEqual(token, "|-\n  first 🦊\n  ---\n  last\n")
    }

    func testUnrepresentableAndInvalidMappingsPreserveRawLines() throws {
        for yaml in [
            "broken: [unterminated", "shared: &base {a: 1}\ncopy: *base", "a: !special path", "x: 1\nx: 2",
            "? [a, b]\n: complex",
        ] {
            let source = "---\n" + yaml + "\n---\n# Body"
            let header = try XCTUnwrap(DocumentFrontMatter(source), yaml)
            XCTAssertNil(header.rows, yaml)
            XCTAssertEqual(header.lines.map { (source as NSString).substring(with: $0) }.joined(separator: "\n"), yaml)
            XCTAssertTrue(header.maskingHeader(in: source).hasSuffix("# Body"))
        }
        XCTAssertNil(DocumentFrontMatter("---\nSome ordinary text.\n---\n"))
        XCTAssertNil(DocumentFrontMatter("---\n# Heading\n---\n"))
        XCTAssertNil(DocumentFrontMatter("---\na: 1\n"))
        let empty = try XCTUnwrap(DocumentFrontMatter("---\n{}\n---\n")?.rows)
        XCTAssertEqual(empty.first?.value, "{}")
    }
}
