import CLibYAML
import Foundation

/// Read events instead of constructing language objects. Events retain the source
/// span and spelling of every property, and never instantiate tagged objects.
enum FrontMatterYAML {
    typealias Row = DocumentFrontMatter.Row
    typealias Kind = DocumentFrontMatter.Kind

    enum Result {
        case properties([Row])
        case raw
        case ordinary
    }

    private struct Scalar {
        let value: String
        let kind: Kind
        let range: NSRange

        var displayValue: String {
            switch kind {
            case .null: return "null"
            case .boolean: return value.lowercased()
            default: return value
            }
        }
    }

    private struct Event {
        let type: yaml_event_type_t
        let range: NSRange
        let scalar: Scalar?
        let hasUnsupportedProperties: Bool
    }

    private struct Collection {
        let mapping: Bool
        let row: Int?
        var nextKey: Scalar?
        var keys = Set<String>()
    }

    private enum ParseError: Error { case unsupported }

    static func parse(_ yaml: String, sourceOffset: Int) -> Result {
        // LibYAML's mark.index counts Unicode scalars, while TextKit measures UTF-16.
        var offsets = [sourceOffset]
        for scalar in yaml.unicodeScalars {
            offsets.append(offsets[offsets.count - 1] + scalar.utf16.count)
        }
        let bytes = yaml.utf8CString
        return bytes.withUnsafeBytes { input in
            var parser = yaml_parser_t()
            guard yaml_parser_initialize(&parser) != 0 else { return .raw }
            defer { yaml_parser_delete(&parser) }
            yaml_parser_set_input_string(&parser, input.bindMemory(to: UInt8.self).baseAddress, bytes.count - 1)
            var foundMapping = false
            do {
                guard try event(&parser, offsets: offsets).type == YAML_STREAM_START_EVENT,
                    try event(&parser, offsets: offsets).type == YAML_DOCUMENT_START_EVENT
                else { return .ordinary }
                let root = try event(&parser, offsets: offsets)
                guard root.type == YAML_MAPPING_START_EVENT else { return .ordinary }
                foundMapping = true
                guard !root.hasUnsupportedProperties else { return .raw }
                let rows = try readMapping(&parser, root: root, offsets: offsets)
                guard try event(&parser, offsets: offsets).type == YAML_DOCUMENT_END_EVENT,
                    try event(&parser, offsets: offsets).type == YAML_STREAM_END_EVENT
                else { return .raw }
                return .properties(rows)
            } catch {
                // Invalid mapping-shaped metadata remains available verbatim. Ordinary
                // Markdown between thematic breaks must still pass through to the reader.
                let first =
                    yaml.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                    .first { !$0.isEmpty && !$0.hasPrefix("#") } ?? ""
                return foundMapping || first.hasPrefix("{")
                    || first.range(of: #":(?:\s|$)"#, options: .regularExpression) != nil
                    ? .raw : .ordinary
            }
        }
    }

    private static func readMapping(_ parser: inout yaml_parser_t, root: Event, offsets: [Int]) throws -> [Row] {
        var rows: [Row] = []
        var stack = [Collection(mapping: true, row: nil)]
        // An explicit stack also handles deeply nested flow or block collections.
        while !stack.isEmpty {
            let item = try event(&parser, offsets: offsets)
            guard !item.hasUnsupportedProperties else { throw ParseError.unsupported }
            let top = stack.count - 1
            if item.type == YAML_MAPPING_END_EVENT || item.type == YAML_SEQUENCE_END_EVENT {
                let collection = stack.removeLast()
                guard (item.type == YAML_MAPPING_END_EVENT) == collection.mapping, collection.nextKey == nil else {
                    throw ParseError.unsupported
                }
                if let index = collection.row, let start = rows[index].valueRange?.location {
                    rows[index].valueRange = NSRange(location: start, length: NSMaxRange(item.range) - start)
                    if index == rows.count - 1 { rows[index].value = collection.mapping ? "{}" : "[]" }
                } else if rows.isEmpty {
                    let range = NSRange(
                        location: root.range.location, length: NSMaxRange(item.range) - root.range.location)
                    rows.append(Row(depth: 0, key: nil, value: "{}", kind: .mapping, keyRange: nil, valueRange: range))
                }
            } else if stack[top].mapping && stack[top].nextKey == nil {
                guard let scalar = item.scalar, stack[top].keys.insert(scalar.value).inserted else {
                    throw ParseError.unsupported
                }
                stack[top].nextKey = scalar
            } else {
                let key = stack[top].nextKey
                stack[top].nextKey = nil
                let kind: Kind
                switch item.type {
                case YAML_SCALAR_EVENT:
                    guard let scalar = item.scalar else { throw ParseError.unsupported }
                    kind = scalar.kind
                case YAML_MAPPING_START_EVENT: kind = .mapping
                case YAML_SEQUENCE_START_EVENT: kind = .sequence
                default: throw ParseError.unsupported
                }
                rows.append(
                    Row(
                        depth: top, key: key?.value, value: item.scalar?.displayValue, kind: kind,
                        keyRange: key?.range, valueRange: item.range))
                if kind == .sequence || kind == .mapping {
                    stack.append(Collection(mapping: kind == .mapping, row: rows.count - 1))
                }
            }
        }
        return rows
    }

    private static func event(_ parser: inout yaml_parser_t, offsets: [Int]) throws -> Event {
        var event = yaml_event_t()
        guard yaml_parser_parse(&parser, &event) != 0 else { throw ParseError.unsupported }
        defer { yaml_event_delete(&event) }
        guard offsets.indices.contains(event.start_mark.index), offsets.indices.contains(event.end_mark.index) else {
            throw ParseError.unsupported
        }
        let start = offsets[event.start_mark.index]
        let end = offsets[event.end_mark.index]
        let range = NSRange(location: start, length: end - start)
        var scalar: Scalar?
        let unsupported: Bool
        switch event.type {
        case YAML_SCALAR_EVENT:
            let data = event.data.scalar
            let raw = String(decoding: UnsafeBufferPointer(start: data.value, count: data.length), as: UTF8.self)
            let tag = data.tag.map { String(cString: $0) }
            let kind = scalarKind(raw, style: data.style, tag: tag)
            scalar = Scalar(value: raw, kind: kind ?? .string, range: range)
            unsupported = data.anchor != nil || kind == nil
        case YAML_MAPPING_START_EVENT:
            let data = event.data.mapping_start
            unsupported =
                data.anchor != nil || (data.tag.map { String(cString: $0) != "tag:yaml.org,2002:map" } ?? false)
        case YAML_SEQUENCE_START_EVENT:
            let data = event.data.sequence_start
            unsupported =
                data.anchor != nil || (data.tag.map { String(cString: $0) != "tag:yaml.org,2002:seq" } ?? false)
        case YAML_ALIAS_EVENT: unsupported = true
        default: unsupported = false
        }
        return Event(type: event.type, range: range, scalar: scalar, hasUnsupportedProperties: unsupported)
    }

    // YAML 1.2 core scalar resolution. Keep numeric lexemes intact for display,
    // including arbitrarily large versions, hexadecimal numbers and exponents.
    private static let number = try! NSRegularExpression(
        pattern:
            #"^(?:[-+]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][-+]?[0-9]+)?|0o[0-7]+|0x[0-9A-Fa-f]+|[-+]?\.(?:inf|Inf|INF)|\.(?:nan|NaN|NAN))\z"#
    )

    private static func scalarKind(_ value: String, style: yaml_scalar_style_t, tag: String?) -> Kind? {
        switch tag {
        case "tag:yaml.org,2002:str", "!": return .string
        case "tag:yaml.org,2002:bool": return .boolean
        case "tag:yaml.org,2002:null": return .null
        case "tag:yaml.org,2002:int", "tag:yaml.org,2002:float": return .number
        case nil: break
        default: return nil
        }
        guard style == YAML_PLAIN_SCALAR_STYLE else { return .string }
        switch value {
        case "", "~", "null", "Null", "NULL": return .null
        case "true", "True", "TRUE", "false", "False", "FALSE": return .boolean
        default:
            return number.firstMatch(in: value, range: NSRange(location: 0, length: value.utf16.count)) == nil
                ? .string : .number
        }
    }
}
