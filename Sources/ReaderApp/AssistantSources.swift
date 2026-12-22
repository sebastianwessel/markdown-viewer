import AppKit
import CryptoKit
import ReaderRendering

struct AssistantPassage: Sendable {
    let url: URL
    let bytes: Data
    let range: NSRange
}

/// Only explicitly selected saved files or passages. Labels omit absolute paths.
/// Ranges come from concatenation here, never from a model-supplied filename.
struct AssistantProject: Sendable {
    struct File: Sendable {
        let url: URL
        let range: NSRange
        let bytes: Data
        var excerpt: NSRange?
    }
    let source: String
    let files: [File]

    var excerptsOnly: Bool { files.first?.excerpt != nil }
    var editable: Bool { !files.contains { ReaderMedia.isMermaidFile($0.url) } }

    init?(passages: [AssistantPassage]) {
        guard (1...12).contains(passages.count), Set(passages.map(\.url)).count == passages.count else { return nil }
        var result = ""
        var list: [File] = []
        var budget = 512 * 1024
        for passage in passages {
            let url = passage.url
            guard url.isFileURL, ProjectDocumentIndex.isDocument(url), passage.bytes.count <= budget,
                let text = String(data: passage.bytes, encoding: .utf8), !text.contains("\0"),
                passage.range.length > 0, let span = Range(passage.range, in: text),
                (try? ReaderFileData.read(url, maximumBytes: passage.bytes.count, requireSingleLink: true))
                    == passage.bytes
            else { return nil }
            budget -= passage.bytes.count
            result += "\n\n## \(list.count + 1) · \(url.lastPathComponent)\n\n"
            list.append(
                File(
                    url: url, range: NSRange(location: result.utf16.count, length: passage.range.length),
                    bytes: passage.bytes, excerpt: passage.range))
            result += text[span]
        }
        source = result
        files = list
    }

    init?(_ urls: [URL]) {
        guard (1...12).contains(urls.count), Set(urls.map(MarkdownDraft.key)).count == urls.count else { return nil }
        var result = ""
        var list: [File] = []
        var budget = 512 * 1024
        for url in urls {
            guard url.isFileURL, ["md", "markdown", "mdown", "mkd"].contains(url.pathExtension.lowercased()),
                let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize, size <= budget,
                let data = try? ReaderFileData.read(url, maximumBytes: budget, requireSingleLink: true),
                data.count <= budget,
                let text = String(data: data, encoding: .utf8), !text.contains("\0")
            else { return nil }
            budget -= data.count
            result += "\n\n## \(list.count + 1) · \(url.lastPathComponent)\n\n"
            list.append(
                File(url: url, range: NSRange(location: result.utf16.count, length: text.utf16.count), bytes: data))
            result += text
        }
        source = result
        files = list
    }

    var current: Bool {
        files.allSatisfy {
            (try? ReaderFileData.read($0.url, maximumBytes: $0.bytes.count, requireSingleLink: true)) == $0.bytes
        }
    }

    func resolve(_ item: AssistantEvidence) -> (URL, NSRange)? {
        guard let file = files.first(where: { NSIntersectionRange($0.range, item.sourceRange) == item.sourceRange }),
            let range = Range(item.sourceRange, in: source),
            source[range].utf8.elementsEqual(item.quote.utf8),
            (try? ReaderFileData.read(file.url, maximumBytes: file.bytes.count, requireSingleLink: true)) == file.bytes
        else { return nil }
        return (
            file.url,
            NSRange(
                location: item.sourceRange.location - file.range.location + (file.excerpt?.location ?? 0),
                length: item.sourceRange.length)
        )
    }
}

/// A checkpoint is local. The old text is shared only in a dedicated,
/// explicitly selected scope. Keep complete changed lines and label omissions.
enum AssistantCheckpoint {
    struct Change: Sendable {
        let line: Int
        let previous: String
        let current: String

        var patch: String {
            func mark(_ value: String, sign: String) -> String {
                let text = value as NSString
                var position = 0
                var result = ""
                while position < text.length {
                    let line = text.lineRange(for: NSRange(location: position, length: 0))
                    result += sign + text.substring(with: line)
                    position = line.upperBound
                }
                return result
            }
            let old = mark(previous, sign: "-")
            let separator = old.last?.isNewline == false && !current.isEmpty ? "\n" : ""
            return old + separator + mark(current, sign: "+")
        }
    }

    static func hunks(from before: String, to after: String) -> [Change] {
        guard !before.utf8.elementsEqual(after.utf8) else { return [] }
        let old = before as NSString
        let new = after as NSString
        return SnapshotEdit.markdown(before: before, current: after).map { edit in
            Change(
                line: edit.sourceLine ?? 1, previous: old.substring(with: edit.before),
                current: new.substring(with: edit.current))
        }
    }

    static func changes(from before: String, to after: String) -> String? {
        let diff = hunks(from: before, to: after)
        return diff.isEmpty ? nil : diff.map(\.patch).joined(separator: "\n@@\n")
    }
}

@MainActor
final class AssistantMemory {
    struct Key: Hashable {
        let document: URL
        let revision: String
        let scope: AssistantConversation.Scope
        let provider: AssistantModel?
        let digest: SHA256.Digest
    }

    static let shared = AssistantMemory()
    private var recent = [(Key, AssistantOverview)]()

    func overview(_ key: Key, create: () -> AssistantOverview) -> AssistantOverview {
        if let index = recent.firstIndex(where: { $0.0 == key }) {
            let item = recent.remove(at: index)
            let restored = item.1.copyForTab()
            recent.append((key, restored))
            return restored
        }
        let model = create()
        if recent.count == 12 { recent.removeFirst() }
        recent.append((key, model))
        return model
    }

    func forget(_ key: Key) { recent.removeAll { $0.0 == key } }
}
