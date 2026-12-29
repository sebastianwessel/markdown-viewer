import Foundation

/// Older versions wrote Markdown discussions into the user's folder.
/// Leave those files intact, but never treat them as authoritative evidence.
enum LegacyDiscussion {
    /// Metadata-only suggestions must not read an unselected file to inspect its header.
    static func hasRecordName(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix("Review-")
            && url.lastPathComponent.wholeMatch(of: #/Review-[a-f0-9]{20}\.md/#) != nil
    }

    static func isRecord(_ file: URL, bytes: Data) -> Bool {
        hasRecordName(file) && bytes.starts(with: "# Review question".utf8)
    }

    static func isRecord(_ page: PassageLibrary.Page, root: URL) -> Bool {
        page.url.isWithin(root) && isRecord(page.url, bytes: page.bytes)
    }
}
