import AppKit
import CryptoKit
import ReaderRendering

/// Only explicitly selected, saved Markdown files. Labels omit absolute paths.
/// Ranges come from concatenation here, never from a model-supplied filename.
struct AssistantProject: Sendable {
    struct File: Sendable {
        let url: URL
        let range: NSRange
        let bytes: Data
    }
    let source: String
    let files: [File]

    init?(_ urls: [URL]) {
        guard (1...12).contains(urls.count), Set(urls).count == urls.count else { return nil }
        var result = ""
        var list: [File] = []
        var budget = 512 * 1024
        for url in urls {
            guard url.isFileURL, ["md", "markdown", "mdown", "mkd"].contains(url.pathExtension.lowercased()),
                let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize, size <= budget,
                let data = try? ReaderFileData.read(url, maximumBytes: budget), data.count <= budget,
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
        files.allSatisfy { (try? ReaderFileData.read($0.url, maximumBytes: $0.bytes.count)) == $0.bytes }
    }

    func resolve(_ item: AssistantEvidence) -> (URL, NSRange)? {
        guard let file = files.first(where: { NSIntersectionRange($0.range, item.sourceRange) == item.sourceRange }),
            let range = Range(item.sourceRange, in: source),
            source[range].utf8.elementsEqual(item.quote.utf8),
            (try? ReaderFileData.read(file.url, maximumBytes: file.bytes.count)) == file.bytes
        else { return nil }
        return (
            file.url,
            NSRange(location: item.sourceRange.location - file.range.location, length: item.sourceRange.length)
        )
    }
}

/// A checkpoint is local. The old text is shared only in a dedicated,
/// explicitly selected scope. Keep complete changed lines and label omissions.
enum AssistantCheckpoint {
    static func changes(from before: String, to after: String) -> String? {
        guard !before.utf8.elementsEqual(after.utf8) else { return nil }
        let old = (before as NSString)
        let new = (after as NSString)
        var prefix = 0
        while prefix < min(old.length, new.length), old.character(at: prefix) == new.character(at: prefix) {
            prefix += 1
        }
        var suffix = 0
        while suffix < min(old.length, new.length) - prefix,
            old.character(at: old.length - suffix - 1) == new.character(at: new.length - suffix - 1)
        { suffix += 1 }
        func section(_ text: NSString, sign: String) -> String {
            let span = text.lineRange(for: NSRange(location: prefix, length: text.length - prefix - suffix))
            return text.substring(with: span).components(separatedBy: "\n").map { sign + $0 }.joined(separator: "\n")
        }
        return section(old, sign: "-") + "\n" + section(new, sign: "+")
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
