import Foundation
import ReaderRendering

/// Both ranges refer to the unmodified review snapshots, in UTF-16. A topic
/// never uses offsets into a previous topic's partially updated file.
struct PullUpdateEdit: Sendable, Equatable {
    let path: String
    let originalRange: NSRange
    let currentRange: NSRange
    let original: String
    let replacement: String

    fileprivate func checkedRange(in file: PullUpdateFile) throws -> Range<String.Index> {
        func checked(_ range: NSRange, _ quote: String, in text: String) throws -> Range<String.Index> {
            guard range.location >= 0, range.length >= 0, range.location <= text.utf16.count,
                range.length <= text.utf16.count - range.location,
                let bounds = Range(range, in: text), text[bounds].utf8.elementsEqual(quote.utf8)
            else { throw PullUpdateError.updateChanged }
            return bounds
        }
        guard !original.utf8.elementsEqual(replacement.utf8),
            file.original != nil || replacement.utf8.elementsEqual(file.current.utf8)
        else { throw PullUpdateError.updateChanged }
        _ = try checked(currentRange, replacement, in: file.current)
        return try checked(originalRange, original, in: file.original ?? "")
    }
}

struct PullUpdateTopic: Sendable, Equatable {
    var message: String
    let edits: [PullUpdateEdit]
}

extension PullUpdatePreview {
    /// The saved file remains the stale-check input. Display only what will be committed.
    func topicFiles() throws -> [PullUpdateFile] {
        try PullUpdatePlan(self).files()
    }
}

/// Project the same approved ranges for the sheet, Git and retry verification.
/// Reconstruct one step at a time to avoid retaining a large file per commit.
struct PullUpdatePlan {
    private struct Change {
        let step: Int
        let edit: PullUpdateEdit
        let range: Range<String.Index>
    }

    private let selected: [PullUpdateFile]
    private let changes: [Data: [Change]]
    let messages: [String?]

    init(_ preview: PullUpdatePreview, message: String? = nil) throws {
        for (step, topic) in preview.topics.enumerated() {
            guard PullUpdatePreview.isValidSummary(topic.message),
                !topic.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                step != 0 || message.map({ $0.utf8.elementsEqual(topic.message.utf8) }) != false
            else { throw PullUpdateError.invalidSummary }
        }
        try self.init(
            files: preview.selectedFiles, steps: preview.topics.map(\.edits),
            messages: preview.topics.isEmpty ? [message] : preview.topics.map(\.message))
    }

    /// Reading a diff or checking a selection depends only on the chosen edits.
    /// No public title is required while typing. Git always uses the validating initializer.
    static func project(_ files: [PullUpdateFile], steps: [[PullUpdateEdit]], at step: Int? = nil) throws
        -> [PullUpdateFile]
    {
        try Self(files: files, steps: steps, messages: []).files(at: step)
    }

    private init(files: [PullUpdateFile], steps: [[PullUpdateEdit]], messages: [String?]) throws {
        selected = files
        self.messages = messages
        var sources = [Data: PullUpdateFile]()
        for file in selected {
            guard sources.updateValue(file, forKey: Data(file.path.utf8)) == nil else {
                throw PullUpdateError.selectFiles
            }
        }
        guard !sources.isEmpty else { throw PullUpdateError.selectFiles }
        guard !steps.isEmpty else {
            changes = [:]
            return
        }
        var groups = [Data: [Change]]()
        for (step, edits) in steps.enumerated() {
            try Task.checkCancellation()
            guard !edits.isEmpty else { throw PullUpdateError.selectFiles }
            for edit in edits {
                let key = Data(edit.path.utf8)
                guard let file = sources[key] else { throw PullUpdateError.selectFiles }
                let range = try edit.checkedRange(in: file)
                groups[key, default: []].append(Change(step: step, edit: edit, range: range))
            }
        }
        guard groups.count == sources.count else { throw PullUpdateError.selectFiles }
        for key in groups.keys {
            groups[key]?.sort { $0.edit.originalRange.location < $1.edit.originalRange.location }
            guard let sorted = groups[key] else { continue }
            // Reject overlaps, crossed mappings and ties at an insertion/deletion point.
            for (left, right) in zip(sorted, sorted.dropFirst()) {
                let a = left.edit
                let b = right.edit
                guard a.originalRange.location < b.originalRange.location,
                    a.currentRange.location < b.currentRange.location,
                    NSMaxRange(a.originalRange) <= b.originalRange.location,
                    NSMaxRange(a.currentRange) <= b.currentRange.location
                else { throw PullUpdateError.updateChanged }
            }
        }
        changes = groups
    }

    /// Without a step this returns the aggregate diff against the pinned head.
    func files(at step: Int? = nil) throws -> [PullUpdateFile] {
        guard !changes.isEmpty else { return selected }
        return try selected.compactMap { file in
            try Task.checkCancellation()
            guard let edits = changes[Data(file.path.utf8)],
                step == nil || edits.contains(where: { $0.step == step })
            else { return nil }
            func snapshot(through last: Int) throws -> String {
                let text = file.original ?? ""
                var cursor = text.startIndex
                var result = ""
                for change in edits where change.step <= last {
                    result += text[cursor..<change.range.lowerBound]
                    result += change.edit.replacement
                    cursor = change.range.upperBound
                }
                result += text[cursor...]
                guard result.utf8.count <= ReaderFileData.markdownLimit else { throw PullUpdateError.updateTooLarge }
                return result
            }
            var before = file.original
            if let step, step > 0, before != nil { before = try snapshot(through: step - 1) }
            let after = try snapshot(through: step ?? Int.max)
            guard before?.utf8.elementsEqual(after.utf8) != true else { throw PullUpdateError.changeRequired }
            return PullUpdateFile(path: file.path, original: before, current: after)
        }
    }
}
