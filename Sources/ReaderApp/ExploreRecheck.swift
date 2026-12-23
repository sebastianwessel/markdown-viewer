import Foundation
import ReaderRendering

/// Recheck exactly the approved excerpts. A new review is separate from the
/// old conversation and still needs an explicit send. Fail closed if edits
/// cannot be isolated to the selected line or the quote moved ambiguously.
extension AssistantProject {
    func revisited(in root: URL) throws -> [RelatedPassage] {
        guard excerptsOnly, let first = files.first, !files.contains(where: \.snapshot) else {
            throw CocoaError(.fileReadNoPermission)
        }
        let context = AssistantRelatedContext(document: first.url, source: "", root: root, included: [])
        let urls = Array(Set(files.map(\.url)))
        guard try context.admits(urls, checkout: GitInspection.root(containing: root)) else {
            throw CocoaError(.fileReadNoPermission)
        }
        var versions = [URL: Data]()
        var result = [RelatedPassage]()
        for file in files {
            try Task.checkCancellation()
            let data =
                try versions[file.url]
                ?? ReaderFileData.read(
                    file.url, maximumBytes: AssistantProject.maxBytes, requireSingleLink: true)
            versions[file.url] = data
            guard let original = String(data: file.bytes, encoding: .utf8),
                let current = String(data: data, encoding: .utf8), !current.contains("\0"),
                let range = file.excerpt, let old = Range(range, in: original),
                let updated = Self.corresponding(original, old, current)
            else { throw CocoaError(.fileReadUnknown) }
            let quote = String(current[updated])
            let span = NSRange(updated, in: current)
            guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !result.contains(where: { $0.url == file.url && NSIntersectionRange($0.range, span).length > 0 })
            else { throw CocoaError(.fileReadUnknown) }
            result.append(
                RelatedPassage(
                    url: file.url, bytes: data, range: span, quote: quote,
                    heading: nil, metadata: "", reason: .possible, score: 0))
        }
        return result
    }

    private static func corresponding(_ old: String, _ range: Range<String.Index>, _ new: String) -> Range<
        String.Index
    >? {
        if new.utf8.elementsEqual(old.utf8) { return range }
        // A retained quote can move if its exact wording is unique on both sides.
        let quote = String(old[range])
        if let match = new.range(of: quote, options: .literal) {
            guard new.range(of: quote, options: [.literal, .backwards]) == match,
                old.range(of: quote, options: .literal) == range,
                old.range(of: quote, options: [.literal, .backwards]) == range
            else { return nil }
            // Preserve the rest of the line too. A substring match inside
            // an expanded value would otherwise turn “10” into “10” in “100”.
            let oldLine = (old as NSString).lineRange(for: NSRange(range, in: old))
            let newLine = (new as NSString).lineRange(for: NSRange(match, in: new))
            if let before = Range(oldLine, in: old), let after = Range(newLine, in: new),
                old[before].trimmingCharacters(in: .newlines).utf8.elementsEqual(
                    new[after].trimmingCharacters(in: .newlines).utf8)
            {
                return match
            }
        }
        // A change inside the excerpt must leave *all* surrounding bytes intact.
        // Never absorb an inserted paragraph or adjacent line.
        let left = old[..<range.lowerBound]
        let right = old[range.upperBound...]
        guard !quote.contains(where: \.isNewline), new.utf8.starts(with: left.utf8),
            new.utf8.reversed().starts(with: right.utf8.reversed()),
            let span = Range(
                NSRange(
                    location: left.utf16.count, length: max(0, new.utf16.count - left.utf16.count - right.utf16.count)),
                in: new),
            !span.isEmpty, !new[span].contains(where: \.isNewline), new[span].utf8.count <= 8192
        else { return nil }
        // Keep only small edits anchored to the original wording. A new
        // sentence in the same slot needs an explicit new selection.
        let replacement = new[span]
        let prefix = zip(quote, replacement).prefix(while: ==).count
        let suffix = zip(quote.dropFirst(prefix).reversed(), replacement.dropFirst(prefix).reversed()).prefix(while: ==)
            .count
        guard prefix + suffix >= max(4, (max(quote.count, replacement.count) + 1) / 2) else { return nil }
        return span
    }
}

extension AssistantRelatedContext {
    func admits(_ files: [URL], checkout: URL?) throws -> Bool {
        guard accepts(files, allowMermaid: true), GitInspection.root(containing: root) == checkout,
            files.allSatisfy({ GitInspection.root(containing: $0.deletingLastPathComponent()) == checkout })
        else { return false }
        let allowed = try AssistantProjectSearch.inventory(root, limitingTo: files)
        return files.allSatisfy { allowed?.contains($0.standardizedFileURL.path) != false }
    }
}
