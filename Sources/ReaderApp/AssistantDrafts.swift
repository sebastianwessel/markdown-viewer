import Foundation

/// One per tab. Keep the question and its disclosure limits, never the source,
/// replies or approvals. A comparison is separate from the saved document.
struct AssistantDrafts {
    typealias Version = WorkspaceFile.Version
    private struct Entry {
        var url: URL
        var version: Version
        let revisions: String?
        let question: ReviewAssistant.QuestionDraft

        func matches(_ file: URL, _ pair: String?) -> Bool {
            url == file && revisions == pair
        }
    }

    private var entries = [Entry]()

    mutating func save(_ question: ReviewAssistant.QuestionDraft, at url: URL, version: Version, revisions: String?) {
        entries.removeAll { $0.matches(url, revisions) }
        if entries.count == 8 { entries.removeFirst() }
        entries.append(Entry(url: url, version: version, revisions: revisions, question: question))
    }

    mutating func take(at url: URL, version: Version?, revisions: String?) -> ReviewAssistant.QuestionDraft? {
        guard let index = entries.firstIndex(where: { $0.matches(url, revisions) }) else { return nil }
        let saved = entries.remove(at: index)
        return saved.version == version ? saved.question : nil
    }

    /// Only our own atomic save may carry a pending question across a file-number change.
    mutating func didSave(_ url: URL, replacing prior: Version?, with saved: Version?) {
        guard let saved, let index = entries.firstIndex(where: { $0.matches(url, nil) }),
            entries[index].version == prior
        else { return }
        entries[index].version = saved
    }

    mutating func move(_ source: URL, to destination: URL?) {
        guard let destination else { return forget(source) }
        forget(destination)
        for index in entries.indices where entries[index].url == source {
            entries[index].url = destination
        }
    }

    mutating func forget(_ url: URL) {
        entries.removeAll { $0.url.path == url.path }
    }
}
