import Foundation
import ReaderRendering

/// A read-only, first-parent history of one Markdown document. Both loading
/// and freshness checks run off the main actor. No branch or index is changed.
struct DocumentTimeline: Sendable {
    struct Entry: Equatable, Sendable {
        let before: String
        let after: String
        let date: Date
        let title: String
        let author: String
        let commit: String?
        let path: String
        let parent: String?
        let oldPath: String?
        let isAddition: Bool
        let isDeletion: Bool
    }

    let entries: [Entry]
    let partial: Bool
    let current: String

    private let file: URL
    private let head: String?
    let branch: String?
    let root: URL
    private let exists: Bool

    private static let recordLimit = 48
    private static var inspection: GitInspection { GitInspection(timeout: .seconds(6), outputLimit: 2 * 1024 * 1024) }

    func matches(_ snapshot: GitSnapshot) -> Bool {
        guard snapshot.currentCommit == nil, head == snapshot.baseCommit, root == snapshot.change.root,
            file.standardizedFileURL.path.utf8.elementsEqual(snapshot.change.url.standardizedFileURL.path.utf8),
            matchesWorkingBytes(snapshot.new)
        else { return false }
        guard let last = entries.last, last.commit == nil else { return snapshot.old == snapshot.new }
        return snapshot.change.oldPath == last.oldPath
            && snapshot.old == (last.isAddition ? nil : Data(last.before.utf8))
    }

    func isCurrent() -> Bool {
        guard let source = try? GitInspection(timeout: .seconds(4)).timelineSource(file),
            source.root == root, source.head == head, source.branch == branch
        else { return false }
        return matchesWorkingBytes(source.data)
    }

    private func matchesWorkingBytes(_ data: Data?) -> Bool {
        guard let data else { return !exists }
        // Contiguous Data equality compares exact bytes without iterating
        // millions of individual UTF-8 elements for each slider movement.
        return exists && data == Data(current.utf8)
    }

    /// If another editor saved while the reader chose a commit, resolve that
    /// immutable change in a fresh timeline. A working-copy slot has no stable
    /// identity, and even a branch switch at the same HEAD ends this selection.
    func reloadingCommit(at index: Int) throws -> (document: Self, slot: Int) {
        guard entries.indices.contains(index), let commit = entries[index].commit else {
            throw GitInspectionError.failed
        }
        let fresh = try Self.load(file, replacing: self)
        guard let slot = fresh.entries.firstIndex(where: { $0.commit == commit }),
            fresh.entries[slot] == entries[index]
        else { throw GitInspectionError.failed }
        return (fresh, slot)
    }

    func patch(for index: Int) throws -> String {
        guard entries.indices.contains(index), isCurrent() else { throw GitInspectionError.failed }
        let entry = entries[index]
        let change = GitChange(
            root: root, path: entry.path, oldPath: entry.oldPath,
            status: entry.isAddition
                ? .added : entry.isDeletion ? .deleted : entry.oldPath == nil ? .modified : .renamed)
        let diff = try GitInspection(timeout: .seconds(8)).patch(
            change, old: entry.isAddition ? nil : Data(entry.before.utf8),
            new: entry.isDeletion ? nil : Data(entry.after.utf8))
        guard isCurrent() else { throw GitInspectionError.failed }
        return diff
    }

    static func load(_ url: URL, replacing previous: Self? = nil) throws -> Self {
        let source = try GitInspection(timeout: .seconds(4)).timelineSource(url)
        if let previous {
            guard previous.file == url, source.root == previous.root, source.branch == previous.branch,
                source.head == previous.head, !previous.matchesWorkingBytes(source.data)
            else { throw GitInspectionError.failed }
        }
        let current =
            try source.data.map { data in
                guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
                    throw GitInspectionError.unsupported
                }
                return text
            } ?? ""
        var entries = [Entry]()
        var partial = false
        var headBlob: String?
        var oldPath: String?
        var versions = [String: String]()
        func version(_ id: String?) -> String? {
            guard let id else { return "" }
            return versions[id]
        }
        if let commit = source.head {
            guard GitInspection.isCommitID(commit) else { throw GitInspectionError.failed }
            var path = source.path
            headBlob = try blob(at: path, commit: commit, root: source.root)
            if headBlob == nil, source.data != nil,
                let old = try stagedOrigin(of: path, commit: commit, root: source.root)
            {
                path = old
                oldPath = old
                headBlob = try blob(at: path, commit: commit, root: source.root)
            }
            let history = try changes(path, headBlob: headBlob, commit: commit, root: source.root)
            partial = history.partial
            let ids = [headBlob].compactMap { $0 } + history.changes.compactMap(\.before)
            versions = try inspection.readMarkdownBlobs(ids, root: source.root, byteLimit: ReaderFileData.markdownLimit)
            for change in history.changes {
                guard let before = version(change.before), let after = version(change.after)
                else {
                    partial = true
                    break
                }
                entries.append(
                    Entry(
                        before: before, after: after, date: change.date, title: change.title,
                        author: change.author, commit: change.commit, path: change.path,
                        parent: change.parent, oldPath: change.oldPath,
                        isAddition: change.before == nil, isDeletion: change.after == nil))
            }
            entries.reverse()
        }
        // Compare with HEAD, not the index or the last historical entry that
        // happened to fit. Never synthesize an addition from a missing blob.
        if let before = version(headBlob) {
            let committed = headBlob == nil ? nil : Data(before.utf8)
            if source.data != committed {
                let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                entries.append(
                    Entry(
                        before: before, after: current, date: date ?? Date(),
                        title: localized("workingCopy", table: "ComparisonFooter"), author: "", commit: nil,
                        path: source.path, parent: source.head, oldPath: oldPath,
                        isAddition: headBlob == nil, isDeletion: source.data == nil))
            }
        } else {
            partial = true
        }
        let result = Self(
            entries: entries, partial: partial, current: current, file: url, head: source.head,
            branch: source.branch, root: source.root, exists: source.data != nil)
        try Task.checkCancellation()
        guard result.isCurrent() else { throw GitInspectionError.failed }
        return result
    }

    private static func blob(at path: String, commit: String, root: URL) throws -> String? {
        let files = try inspection.markdownBlobs(at: commit, in: root, paths: [path])
        return files.first { $0.path.utf8.elementsEqual(path.utf8) }?.id
    }

    private static func stagedOrigin(of path: String, commit: String, root: URL) throws -> String? {
        let raw = try inspection.run(
            [
                "diff", "--cached", "--no-ext-diff", "--no-textconv", "--find-renames", "-l128",
                "--name-status", "-z", "--diff-filter=R", commit, "--",
            ], in: root)
        let fields = raw.split(separator: 0)
        for index in stride(from: 0, to: fields.count - 2, by: 3) where fields[index + 2].elementsEqual(path.utf8) {
            guard let old = String(data: fields[index + 1], encoding: .utf8),
                ReaderView.isMarkdownFile(root.appendingPathComponent(old))
            else { return nil }
            return old
        }
        return nil
    }

    private struct Change {
        let before: String?
        let after: String?
        let commit: String
        let date: Date
        let author: String
        let title: String
        let path: String
        let parent: String?
        let oldPath: String?
    }

    /// Git supplies both sides as immutable object IDs. Follow the rename
    /// chain backwards and stop at a gap rather than pairing unrelated texts.
    private static func changes(_ path: String, headBlob: String?, commit: String, root: URL) throws
        -> (changes: [Change], partial: Bool)
    {
        let raw = try inspection.run(
            [
                "--literal-pathspecs", "log", "--first-parent", "--diff-merges=first-parent", "--follow",
                "--no-ext-diff", "--no-textconv", "--no-color", "--no-show-signature", "--no-notes",
                "--find-renames", "-l128", "--format=%H%x00%at%x00%an%x00%s%x00%P", "--raw", "--no-abbrev", "-z",
                "--max-count=\(recordLimit + 1)", commit, "--", path,
            ], in: root)
        let fields = String(decoding: raw, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false)
        var index = 0
        var expected = headBlob
        var name = path
        var changes = [Change]()
        var remaining = recordLimit
        while index < fields.count - 1 {
            try Task.checkCancellation()
            guard remaining > 0, fields.count - index >= 8 else { return (changes, true) }
            remaining -= 1
            let start = index
            let sha = String(fields[index])
            let parent = fields[index + 4].split(separator: " ").first.map(String.init)
            let diff = fields[index + 5].split(separator: " ")
            guard GitInspection.isCommitID(sha), let seconds = Int64(fields[index + 1]),
                parent.map(GitInspection.isCommitID) != false,
                diff.count == 5, ["\n:000000", "\n:100644", "\n:100755"].contains(diff[0]),
                ["000000", "100644", "100755"].contains(diff[1]),
                GitInspection.isCommitID(String(diff[2])), GitInspection.isCommitID(String(diff[3])),
                let status = diff[4].first, "AMDR".contains(status)
            else { return (changes, true) }
            let old = String(fields[index + 6])
            index += 7
            if status == "R" {
                guard index < fields.count - 1, fields[index].utf8.elementsEqual(name.utf8) else {
                    return (changes, true)
                }
                index += 1
            } else if !old.utf8.elementsEqual(name.utf8) {
                return (changes, true)
            }
            let before = status == "A" ? nil : String(diff[2])
            let after = status == "D" ? nil : String(diff[3])
            guard after == expected else { return (changes, true) }
            // At a shallow boundary Git reports an artificial root and an
            // addition. Never label that snapshot as the document's origin.
            if parent == nil,
                try inspection.run(["rev-parse", "--is-shallow-repository"], in: root) == Data("true\n".utf8)
            {
                return (changes, true)
            }
            if before != after {
                changes.append(
                    Change(
                        before: before, after: after, commit: sha, date: Date(timeIntervalSince1970: Double(seconds)),
                        author: String(fields[start + 2].prefix(160)), title: String(fields[start + 3].prefix(512)),
                        path: name, parent: parent, oldPath: status == "R" ? old : nil))
            }
            expected = before
            name = old
        }
        return (changes, expected != nil)
    }
}
