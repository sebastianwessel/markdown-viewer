import Foundation

/// Only user-made links between included requests join discussions.
/// The undirected traversal also handles cycles and chains across folders.
enum ReviewDiscussion {
    static func groups(_ links: [(id: UUID, target: UUID?)]) -> [[Int]] {
        var indices: [UUID: Int] = [:]
        for (index, link) in links.enumerated() {
            if indices.updateValue(index, forKey: link.id) != nil { indices[link.id] = -1 }
        }
        var edges = [[Int]](repeating: [], count: links.count)
        for (index, link) in links.enumerated() {
            guard indices[link.id] == index, let target = link.target, let other = indices[target],
                other >= 0, index != other
            else { continue }
            edges[index].append(other)
            edges[other].append(index)
        }
        var visited = Set<Int>()
        var groups = [[Int]]()
        for index in links.indices where !edges[index].isEmpty && visited.insert(index).inserted {
            var queue = [index]
            var cursor = 0
            while cursor < queue.count {
                for next in edges[queue[cursor]] where visited.insert(next).inserted { queue.append(next) }
                cursor += 1
            }
            groups.append(queue.sorted())
        }
        return groups
    }

    static func sections(_ drafts: [ReviewDraft], root: URL) -> [(path: String?, indices: [Int])] {
        let linked = groups(drafts.map { ($0.id, $0.note.relatedID) })
        let members = Set(linked.joined())
        let files = Dictionary(grouping: drafts.indices.filter { !members.contains($0) }) { drafts[$0].path(in: root) }
        let paths = files.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return paths.map { ($0, files[$0] ?? []) } + linked.map { (nil, $0) }
    }

    struct Passage: Sendable {
        let id: UUID
        let path: String
        let status: ReviewStatus
        let excerpt: String
    }

    static func connect(_ rows: inout [ReviewEvidence]) {
        for group in groups(rows.map { ($0.id, $0.item?.note.relatedID) }) {
            let key = ReviewEvidence.key(group.flatMap { [rows[$0].id.uuidString, rows[$0].fingerprint] })
            let passages = group.map { index in
                let row = rows[index]
                return Passage(id: row.id, path: row.path, status: row.status, excerpt: String(row.after.prefix(240)))
            }
            let changed = group.contains { rows[$0].sources.changed }
            let unavailable = group.contains { rows[$0].sources.unavailable }
            for index in group {
                rows[index].linkedSourceChanged = changed
                rows[index].linkedSourceUnavailable = unavailable
                rows[index].discussion = key
                rows[index].passages = passages
            }
        }
    }
}
