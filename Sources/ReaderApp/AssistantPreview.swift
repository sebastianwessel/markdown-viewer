import Foundation

/// A snapshot is display-only. The ordinary completion path independently
/// decodes the final answer and verifies every range before enabling actions.
enum AssistantPreview {
    static func prose(_ text: String, analysis: Bool) -> String {
        guard text.utf8.count <= 256 * 1024 else { return "" }
        // A provider can stop anywhere inside a control token. Hold back the
        // unfinished part, even when the quote contains several source lines.
        var body = text.replacing(#/(?is)\[\[\h*(?:cite|excerpt)\h*:\h*.*?(?:\]\]|\z)/#, with: "")
            .replacing(#/(?i)\[\h*cite\h*:[^\]]*(?:\]|\z)/#, with: "")
            .replacing(#/(?i)\[{1,2}\h*(?:c(?:i(?:t(?:e)?)?)?|e(?:x(?:c(?:e(?:r(?:p(?:t)?)?)?)?)?)?)?\h*\z/#, with: "")
        if analysis {
            body = body.replacing(
                #/(?im)^\h*(?:[-*+]\h+|\d+[.)]\h+)?\[(?:risk|conflict|task|decision|question|diagram|fact)\]\h*/#,
                with: "• "
            ).replacing(#/(?m)^\h*(?:[-*+]\h+)?\[[a-z]*\z/#, with: "")
            body = body.replacing(#/ => [^\r\n]*/#, with: "").replacing(" \n", with: "\n")
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Take only complete fields or array elements. Decode the prefix as a
    /// typed reply, never search inside quoted strings for individual keys.
    static func edits(_ snapshot: String, names: [String]) -> String {
        guard snapshot.utf8.count <= 256 * 1024 else { return "" }
        var text = snapshot.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        if text.hasPrefix("```"), let line = text.firstIndex(of: "\n") { text = text[line...] }
        let bytes = Array(text.utf8)
        var quoted = false
        var escaped = false
        var stack = [UInt8]()
        var value = false
        var end = 0
        var suffix = ""
        for (index, byte) in bytes.enumerated() {
            if quoted {
                if escaped {
                    escaped = false
                } else if byte == 92 {
                    escaped = true
                } else if byte == 34 {
                    quoted = false
                    if stack.count == 1 && value {
                        end = index + 1
                        suffix = "}"
                    }
                }
                continue
            }
            switch byte {
            case 58: value = true
            case 44: value = false
            case 34: quoted = true
            case 123, 91:
                guard stack.count < 8 else { return "" }
                stack.append(byte == 123 ? 125 : 93)
            case 125, 93:
                guard stack.popLast() == byte else { return "" }
                if stack.isEmpty || stack == [125] || stack == [125, 93] {
                    end = index + 1
                    suffix = String(decoding: stack.reversed(), as: UTF8.self)
                }
            default: break
            }
            if stack.isEmpty && end > 0 { break }
        }
        struct Partial: Decodable {
            let summary: String?
            struct Change: Decodable {
                let file: Int?
                let before: String?
                let after: String?
                let reason: String?
            }
            let changes: [Change]?
        }
        guard end > 0,
            let result = try? JSONDecoder().decode(Partial.self, from: Data(bytes.prefix(end)) + Data(suffix.utf8))
        else { return "" }
        var lines = [String]()
        if let summary = result.summary { lines.append(String(summary.prefix(360))) }
        for item in (result.changes ?? []).prefix(24) {
            guard let file = item.file, let before = item.before, let after = item.after, let reason = item.reason,
                file > 0, file <= names.count,
                !before.isEmpty, !after.isEmpty, before != after,
                before.utf8.count <= 4096, after.utf8.count <= 4096,
                !reason.isEmpty, reason.utf8.count <= 512
            else { continue }
            lines.append("**\(names[file - 1])** · \(reason)\n− \(before)\n＋ \(after)")
        }
        return prose(lines.joined(separator: "\n\n"), analysis: false)
    }
}
