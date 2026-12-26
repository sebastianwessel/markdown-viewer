import Foundation
import ReaderRendering

/// A note belongs to its original file. Two companions can contain the same
/// UUID, and two independent questions can refer to the same sentence.
struct CommentItem: Identifiable, Equatable, Sendable {
    struct ID: Hashable, Sendable {
        let url: URL
        let noteID: UUID
    }

    let url: URL
    let note: ReviewNote
    let path: String

    var id: ID { ID(url: url, noteID: note.id) }
    var isReference: Bool { note.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

enum CommentCollection {
    /// A granted project and an individual file have different lifetimes.
    /// Switching the current file inside the same grant preserves filters.
    enum Scope: Equatable, Sendable {
        case file(URL?)
        case folder(URL, ProjectFolderIdentity?)

        var current: Bool {
            guard case .folder(let root, let grant) = self else { return true }
            return grant != nil && ProjectFolderIdentity(root) == grant
        }

        func load() throws -> [CommentItem] {
            guard current else { throw CocoaError(.fileReadNoPermission) }
            switch self {
            case .file(let document): return try CommentCollection.load(root: nil, document: document)
            case .folder(let root, _): return try CommentCollection.load(root: root, document: nil)
            }
        }
    }

    /// Use the already-authorized folder, never infer a wider scope from Git
    /// or the file's parent. Enumerate private records, not the working tree.
    static func load(root: URL?, document: URL?) throws -> [CommentItem] {
        if let root {
            guard ReviewStore.isPinned(root) else { throw CocoaError(.fileReadNoPermission) }
            var items: [CommentItem] = []
            try ReviewStore.forEachDocument(in: root) { url, notes in
                guard let path = CheckpointFile.path(of: url, in: root) else { return }
                items += notes.map { CommentItem(url: url, note: $0, path: path) }
            }
            return items.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        guard let document else { return [] }
        guard ReviewStore.isPinned(document) else { throw CocoaError(.fileReadNoPermission) }
        return try ReviewStore(pinnedDocument: document).load().map {
            CommentItem(url: document, note: $0, path: document.lastPathComponent)
        }
    }

    /// Compare complete records including visibility, author, resolution and
    /// anchor. The caller must still verify source bytes before a file action.
    static func isCurrent(_ items: [CommentItem]) -> Bool {
        guard !items.isEmpty else { return false }
        for (url, group) in Dictionary(grouping: items, by: \.url) {
            guard ReviewStore.isPinned(url), let notes = try? ReviewStore(pinnedDocument: url).load() else {
                return false
            }
            let byID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
            guard group.allSatisfy({ byID[$0.note.id] == $0.note }) else { return false }
        }
        return true
    }

    static func toggleResolution(_ item: CommentItem) throws {
        guard ReviewStore.isPinned(item.url) else { throw CocoaError(.fileReadNoPermission) }
        try ReviewStore(pinnedDocument: item.url).update { notes in
            guard let index = notes.firstIndex(of: item.note) else { throw CocoaError(.fileWriteFileExists) }
            notes[index].resolved.toggle()
        }
    }

    struct Section: Identifiable {
        let id: CommentItem.ID
        let path: String?
        let items: [CommentItem]
        var topic: String?
    }

    /// Keep a linked discussion together until someone organizes its members
    /// explicitly. Topic membership never creates a review link or a selection.
    static func topicSections(_ items: [CommentItem]) -> [Section] {
        var names = items.map(\.topic)
        let links = ReviewDiscussion.groups(items.map { ($0.note.id, $0.note.relatedID) })
        for indices in links where indices.allSatisfy({ items[$0].note.topic == nil }) {
            guard let first = indices.first(where: { items[$0].note.relatedID == nil }) ?? indices.first else {
                continue
            }
            for index in indices { names[index] = names[first] }
        }
        var order = [String]()
        var groups = [String: [CommentItem]]()
        for (name, item) in zip(names, items) {
            if groups[name] == nil { order.append(name) }
            groups[name, default: []].append(item)
        }
        return order.compactMap { name in
            guard let group = groups[name], let first = group.first else { return nil }
            return Section(id: first.id, path: nil, items: group, topic: name)
        }
    }

    /// Preserve links across documents. An unlinked sibling never enters a
    /// group because it happens to sit next to a selected comment.
    static func sections(_ items: [CommentItem]) -> [Section] {
        let links = ReviewDiscussion.groups(items.map { ($0.note.id, $0.note.relatedID) })
        let linked = Set(links.joined())
        let remaining = items.indices.filter { !linked.contains($0) }
        let groups = Dictionary(grouping: remaining, by: { items[$0].url })
        let files = groups.values.sorted { ($0.first ?? 0) < ($1.first ?? 0) }
        return (links + files).compactMap { indices in
            guard let first = indices.first else { return nil }
            let item = items[first]
            return Section(
                id: item.id, path: linked.contains(first) ? nil : item.path,
                items: indices.map { items[$0] })
        }
    }
}
