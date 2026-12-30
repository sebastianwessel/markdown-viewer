import Foundation

/// A re-read supplies fresh content, never fresh defaults for an existing review.
struct PullReviewRetry: Sendable {
    let previous: PullUpdatePreview
    let topics: CommitTopics?

    /// Returns true if the author needs to review a changed selection.
    @discardableResult
    func restore(in draft: inout PullUpdatePreview) throws -> Bool {
        guard previous.pendingCommit == nil, draft.pendingCommit == nil,
            previous.root.path.utf8.elementsEqual(draft.root.path.utf8),
            previous.repository == draft.repository, previous.number == draft.number,
            previous.login == draft.login, previous.email == draft.email,
            previous.base.repo == draft.base.repo, previous.base.ref.utf8.elementsEqual(draft.base.ref.utf8),
            previous.number == nil || previous.branch.utf8.elementsEqual(draft.branch.utf8)
        else { throw GitHubReviewError.stale }

        var rows = [Data: Int]()
        for (index, file) in draft.files.enumerated() {
            guard rows.updateValue(index, forKey: Data(file.path.utf8)) == nil else {
                throw PullUpdateError.updateChanged
            }
        }
        let selected = previous.selectedFiles
        draft.selection = []
        var unchanged = 0
        for old in selected {
            guard let row = rows[Data(old.path.utf8)] else { continue }
            let fresh = draft.files[row]
            guard (old.original == nil) == (fresh.original == nil) else { continue }
            if old.current.utf8.elementsEqual(fresh.current.utf8),
                (old.original ?? "").utf8.elementsEqual((fresh.original ?? "").utf8)
            {
                unchanged += 1
            } else if selected.count != 1 {
                // A sole selected file is itself the visible diff on the next
                // confirmation. Never include a changed file hidden in a batch.
                continue
            }
            draft.selection.insert(row)
        }
        return unchanged != previous.selection.count
    }

    /// Keep manual groupings and titles only for the same changes. Newly
    /// discovered edits (even in a selected file) must start unchecked.
    func restoreTopics(in fresh: inout CommitTopics, draft: PullUpdatePreview) {
        guard let topics else { return }
        struct Key: Hashable {
            let path: Data
            let range: NSRange
            init(_ edit: PullUpdateEdit) {
                path = Data(edit.path.utf8)
                range = edit.originalRange
            }
        }
        let sources = Dictionary(grouping: previous.files, by: { Data($0.path.utf8) })
        let stable = Set(
            draft.files.compactMap { file -> Data? in
                let path = Data(file.path.utf8)
                guard let matches = sources[path], matches.count == 1, let old = matches.first,
                    (old.original == nil) == (file.original == nil),
                    (old.original ?? "").utf8.elementsEqual((file.original ?? "").utf8)
                else { return nil }
                return path
            })
        let prior = Dictionary(grouping: topics.parts, by: { Key($0.edit) })
        let current = Dictionary(grouping: fresh.parts, by: { Key($0.edit) })
        var used = Set<UUID>()
        for index in fresh.parts.indices {
            let part = fresh.parts[index]
            let key = Key(part.edit)
            fresh.parts[index].included = false
            if stable.contains(key.path), current[key]?.count == 1,
                let matches = prior[key], matches.count == 1, let old = matches.first,
                old.edit.original.utf8.elementsEqual(part.edit.original.utf8),
                old.edit.replacement.utf8.elementsEqual(part.edit.replacement.utf8)
            {
                fresh.parts[index].topic = old.topic
                fresh.parts[index].included = old.included
            }
            used.insert(fresh.parts[index].topic)
        }
        fresh.groups = (topics.groups + fresh.groups).filter { used.contains($0.id) }
        fresh.focused = fresh.parts.first(where: \.included)?.id ?? fresh.parts.first?.id
        fresh.updateTitles(from: draft)
    }
}
