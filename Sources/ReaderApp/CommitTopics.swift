import Foundation
import ReaderRendering

func commitTopicString(_ key: String) -> String {
    localized(key, table: "CommitTopics")
}

/// A topic is local organization. Only its separately editable, public title
/// and exact selected edits enter PullUpdatePreview.
struct CommitTopics: Sendable {
    struct Topic: Identifiable, Sendable {
        let id = UUID()
        let name: String
        var title: String
        var automatic = true
    }

    struct Part: Identifiable, Sendable {
        let id = UUID()
        let edit: PullUpdateEdit
        let baseHeading: String?
        let caption: String
        var topic: Topic.ID
        var included: Bool

        init(edit: PullUpdateEdit, topic: Topic.ID, included: Bool, added: Bool, heading: String? = nil) {
            self.edit = edit
            self.topic = topic
            self.included = included
            baseHeading = heading
            // Build immutable row labels once in the background. A new file
            // can be several megabytes even when it contains only one line.
            let removal = edit.replacement.isEmpty
            let source = removal ? edit.original : edit.replacement
            let first = String(source.prefix(240).drop(while: \.isNewline).prefix(while: { !$0.isNewline }))
            let text = (try? AttributedString(markdown: first)).map { String($0.characters) } ?? first
            if removal || edit.original.isEmpty {
                let kind =
                    removal
                    ? localized("comparison.removed")
                    : (added ? pullUpdateString("new") : localized("comparison.added"))
                caption = text.isEmpty ? kind : kind + " · " + text
            } else {
                caption = text
            }
        }
    }

    var groups = [Topic]()
    var parts = [Part]()
    var matched = false
    var initialTopicMissing = false
    var focused: Part.ID?
    var focus: Part? { parts.first { $0.id == focused } }

    struct Scope: Sendable {
        var folder: URL?
        var document: URL?
        var requested: String?
        var selectedComments: [CommentItem]?

        func notes(at url: URL) -> [CommentItem] {
            guard !Task.isCancelled,
                url == document || folder.map({ CheckpointFile.path(of: url, in: $0) != nil }) == true
            else {
                return []
            }
            return (try? CommentCollection.load(root: nil, document: url)) ?? []
        }
    }

    init(_ draft: PullUpdatePreview, scope: Scope) {
        if draft.pendingCommit != nil {
            let added = Set(draft.files.filter { $0.original == nil }.map { Data($0.path.utf8) })
            for topic in draft.topics {
                let group = Topic(name: topic.message, title: topic.message)
                groups.append(group)
                for edit in topic.edits {
                    guard !Task.isCancelled else { return }
                    parts.append(
                        Part(edit: edit, topic: group.id, included: true, added: added.contains(Data(edit.path.utf8))))
                }
            }
            matched = !groups.isEmpty
            focused = parts.first?.id
            return
        }
        var names = [String?: Topic.ID]()
        let byName = CommentCollection.topicSections(
            draft.files.flatMap {
                scope.notes(at: draft.root.appendingPathComponent($0.path))
            })
        let notes = Dictionary(
            grouping: byName.flatMap { group in
                group.items.map { item in
                    // Linked notes can take their heading from an unchanged file
                    // that isn't part of this diff. Use the reviewed group name.
                    let visible =
                        scope.selectedComments?.contains(where: { $0.id == item.id && $0.note == item.note }) == true
                    return (item, (visible ? scope.requested : nil) ?? group.topic ?? item.topic)
                }
            }, by: { $0.0.url })

        for (index, file) in draft.files.enumerated() {
            guard !Task.isCancelled else { return }
            let url = draft.root.appendingPathComponent(file.path)
            let changes = Self.changes(file, notes: notes[url] ?? [], selected: scope.selectedComments)
            // Use the reader’s Markdown parser so fenced examples and private
            // discussion labels never become public topic titles. Reuse its
            // result across all changes to this file and all later toggles.
            let outline = file.original.map { ReaderDraftOutline(source: $0) }
            let titles = Dictionary(uniqueKeysWithValues: (outline?.headings ?? []).map { ($0.id, $0.title) })
            for (edit, name) in changes {
                guard !Task.isCancelled else { return }
                if name != nil { matched = true }
                let id: Topic.ID
                if let existing = names[name] {
                    id = existing
                } else {
                    let group = Topic(name: name ?? commitTopicString("other"), title: "")
                    groups.append(group)
                    id = group.id
                    names[name] = id
                }
                let included = scope.requested.map { $0 == name } ?? draft.selection.contains(index)
                let heading = outline?.headingID(at: edit.originalRange.location).flatMap { titles[$0] }
                parts.append(
                    Part(edit: edit, topic: id, included: included, added: file.original == nil, heading: heading))
            }
        }
        updateTitles(from: draft)
        if let requested = scope.requested {
            initialTopicMissing = names[requested] == nil
            if let index = groups.firstIndex(where: { $0.id == names[requested] }) {
                groups.insert(groups.remove(at: index), at: 0)
            }
        }
        focused = parts.first(where: \.included)?.id ?? parts.first?.id
    }

    mutating func updateTitles(from draft: PullUpdatePreview) {
        let files = Dictionary(uniqueKeysWithValues: draft.files.indices.map { (Data(draft.files[$0].path.utf8), $0) })
        let selected = Dictionary(grouping: parts.filter(\.included), by: \.topic)
        for index in groups.indices where groups[index].automatic {
            // Derive public defaults only from included paths or headings
            // already present in the base revision. Never use private notes.
            let included = selected[groups[index].id] ?? []
            var paths = IndexSet()
            var headings = Set<String>()
            for part in included {
                guard let row = files[Data(part.edit.path.utf8)] else { continue }
                paths.insert(row)
                if let heading = part.baseHeading, !heading.isEmpty { headings.insert(heading) }
            }
            var subset = draft
            subset.topics = []
            subset.selection = paths
            let suggestion = headings.first.map { String(format: pullRequestString("updateMessage"), $0) }
            if headings.count == 1, let title = suggestion, PullUpdatePreview.isValidSummary(title) {
                groups[index].title = title
            } else {
                groups[index].title = subset.message
            }
        }
    }

    mutating func move(_ id: Part.ID, to destination: Topic.ID?) {
        guard let index = parts.firstIndex(where: { $0.id == id }) else { return }
        if let destination {
            guard groups.contains(where: { $0.id == destination }) else { return }
            parts[index].topic = destination
        } else {
            let name = commitTopicString("split")
            let group = Topic(name: name, title: "")
            groups.append(group)
            parts[index].topic = group.id
        }
        let used = Set(parts.map(\.topic))
        groups.removeAll { !used.contains($0.id) }
        focused = id
    }

    func applying(to base: PullUpdatePreview) -> PullUpdatePreview {
        var result = base
        let included = parts.filter(\.included)
        let paths = Set(included.map { Data($0.edit.path.utf8) })
        result.selection = IndexSet(base.files.indices.filter { paths.contains(Data(base.files[$0].path.utf8)) })
        let grouped = Dictionary(grouping: included, by: \.topic)
        result.topics = groups.compactMap { topic in
            guard let entries = grouped[topic.id] else { return nil }
            return PullUpdateTopic(
                message: topic.title.trimmingCharacters(in: .whitespacesAndNewlines), edits: entries.map(\.edit))
        }
        return result
    }

    /// Compute the two visible sides from this file alone. The cumulative
    /// edits of earlier topics appear on both sides. Inspecting an unchecked
    /// passage may preview it, but never changes the publication plan.
    func inspection(in draft: PullUpdatePreview) -> Inspection? {
        guard let focus, let step = groups.firstIndex(where: { $0.id == focus.topic }),
            let file = draft.files.first(where: { $0.path.utf8.elementsEqual(focus.edit.path.utf8) })
        else { return nil }
        let earlier = Set(groups.prefix(step).map(\.id))
        var previous = [Part]()
        var current = [Part]()
        for part in parts
        where (part.included || part.id == focus.id) && part.edit.path.utf8.elementsEqual(file.path.utf8) {
            if part.topic == focus.topic {
                current.append(part)
            } else if earlier.contains(part.topic) {
                previous.append(part)
            }
        }
        return Inspection(file: file, focus: focus, previous: previous, current: current)
    }

    struct Inspection {
        let file: PullUpdateFile
        let focus: Part
        let previous: [Part]
        let current: [Part]

        var steps: [[Part]] { previous.isEmpty ? [current] : [previous, current] }

        func projection() throws -> PullUpdateFile? {
            let edits = steps.map { $0.map(\.edit) }
            return try PullUpdatePlan.project([file], steps: edits, at: edits.count - 1).first
        }

        /// Project the original offset through only the edits on that side.
        /// Searching for replacement text would jump to the first occurrence.
        func passage(in snapshot: PullUpdateFile) -> (side: String, range: NSRange)? {
            let removal = focus.edit.replacement.isEmpty
            var offset = focus.edit.originalRange.location
            for part in removal ? previous : previous + current
            where part.edit.originalRange.location < focus.edit.originalRange.location {
                offset += part.edit.currentRange.length - part.edit.originalRange.length
            }
            let quote = removal ? focus.edit.original : focus.edit.replacement
            let range = NSRange(location: offset, length: quote.utf16.count)
            guard let source = removal ? snapshot.original : snapshot.current,
                let bounds = Range(range, in: source), source[bounds].utf8.elementsEqual(quote.utf8)
            else { return nil }
            return (removal ? "previous" : "current", range)
        }
    }
}

extension CommitTopics {
    fileprivate typealias Change = (PullUpdateEdit, String?)

    private static func verifiedRevisions(
        original: String, digest: String, notes: [(CommentItem, String)]
    ) -> Set<String> {
        // Follow a sequence of accepted drafts only when the exact earlier
        // replacement reproduces the next recorded revision. File names and
        // a repeated number are never evidence of a shared decision.
        let decisions = notes.flatMap { item, _ in
            item.note.author == .assistant || item.note.author == .local ? item.note.acceptedEdits : []
        }
        var revisions = Set([digest])
        var snapshot = original
        var revision = digest
        let batches = Dictionary(grouping: decisions, by: \.digest)
        while let batch = batches[revision] {
            var end = snapshot.utf16.count
            let projected = NSMutableString(string: snapshot)
            for decision in batch.sorted(by: { $0.range.location > $1.range.location }) {
                guard decision.range.location >= 0, decision.range.length > 0,
                    decision.range.location <= end, decision.range.length <= end - decision.range.location,
                    let range = Range(decision.range, in: snapshot),
                    snapshot[range].utf8.elementsEqual(decision.before.utf8)
                else {
                    return revisions
                }
                projected.replaceCharacters(in: decision.range, with: decision.after)
                end = decision.range.location
            }
            snapshot = projected as String
            revision = PassageAnchor.fingerprint(snapshot)
            if !revisions.insert(revision).inserted { break }
        }
        return revisions
    }

    private static func verifyContext(_ anchors: inout [Change], old: NSString, new: NSString) {
        anchors.sort { $0.0.originalRange.location < $1.0.originalRange.location }
        for (lhs, rhs) in zip(anchors, anchors.dropFirst()) {
            if NSMaxRange(lhs.0.originalRange) > rhs.0.originalRange.location
                || NSMaxRange(lhs.0.currentRange) > rhs.0.currentRange.location
            {
                anchors = []
                break
            }
        }
        // A unique replacement can have moved to another field. Accept
        // only if replaying the recorded choices reproduces the saved line,
        // including its surrounding words and any other accepted changes.
        let lines = Dictionary(grouping: anchors, by: { old.lineRange(for: $0.0.originalRange) })
        let verified = Set(
            lines.compactMap { line, edits -> NSRange? in
                guard let first = edits.first else { return nil }
                let target = new.lineRange(for: first.0.currentRange)
                let projected = NSMutableString(string: old.substring(with: line))
                for (edit, _) in edits.reversed() {
                    guard new.lineRange(for: edit.currentRange) == target else { return nil }
                    projected.replaceCharacters(
                        in: NSRange(
                            location: edit.originalRange.location - line.location,
                            length: edit.originalRange.length), with: edit.replacement)
                }
                return (projected as String).utf8.elementsEqual(new.substring(with: target).utf8) ? line : nil
            })
        // An independent sentence on the same line may also have been
        // edited by hand. Check the complete enclosing sentence separately.
        func sentence(_ text: NSString, _ range: NSRange) -> NSRange? {
            var found: NSRange?
            text.enumerateSubstrings(in: text.lineRange(for: range), options: [.bySentences, .substringNotRequired]) {
                _, span, _, stop in
                if NSIntersectionRange(span, range) == range {
                    found = span
                    stop.pointee = true
                }
            }
            return found
        }
        anchors.removeAll { edit, _ in
            if verified.contains(old.lineRange(for: edit.originalRange)) { return false }
            guard let a = sentence(old, edit.originalRange), let b = sentence(new, edit.currentRange) else {
                return true
            }
            let projected = NSMutableString(string: old.substring(with: a))
            let local = NSRange(location: edit.originalRange.location - a.location, length: edit.originalRange.length)
            projected.replaceCharacters(in: local, with: edit.replacement)
            return !(projected as String).utf8.elementsEqual(new.substring(with: b).utf8)
        }
    }

    fileprivate static func changes(_ file: PullUpdateFile, notes: [(CommentItem, String)], selected: [CommentItem]?)
        -> [Change]
    {
        let original = file.original ?? ""
        let current = file.current
        let old = original as NSString
        let new = current as NSString
        func edit(_ a: NSRange, _ b: NSRange) -> PullUpdateEdit {
            PullUpdateEdit(
                path: file.path, originalRange: a, currentRange: b,
                original: old.substring(with: a), replacement: new.substring(with: b))
        }
        let full = edit(NSRange(0..<old.length), NSRange(0..<new.length))
        guard file.original != nil else { return [(full, nil)] }
        let digest = PassageAnchor.fingerprint(original)
        let revisions = verifiedRevisions(original: original, digest: digest, notes: notes)
        // Split a line only at actual accepted replacements. Both literals
        // must be unambiguous in the two saved snapshots. Crossing or stale
        // anchors never entitle a whole line to a comment's topic.
        var anchors = [Change]()
        var comments = [(NSRange, String)]()
        for (item, name) in notes where item.note.source?.side == "current" {
            guard item.note.author == .local || item.note.author == .assistant else { continue }
            // Unchecked or filtered-out edits can establish the surrounding
            // context but never select themselves through a shared name.
            let visible = selected?.contains { $0.id == item.id && $0.note == item.note } ?? true
            let topic = visible ? name : nil
            for accepted in item.note.acceptedEdits {
                guard revisions.contains(accepted.digest),
                    item.note.source?.digest == accepted.digest,
                    !accepted.before.isEmpty, !accepted.after.isEmpty,
                    let a = old.uniqueRange(of: accepted.before), let b = new.uniqueRange(of: accepted.after),
                    accepted.digest != digest || a == accepted.range,
                    !original.contains(accepted.after) || accepted.before.contains(accepted.after),
                    !current.contains(accepted.before) || accepted.after.contains(accepted.before),
                    Range(a, in: original) != nil, Range(b, in: current) != nil
                else { continue }
                let part = edit(a, b)
                if !anchors.contains(where: { $0.0 == part && $0.1 == topic }) { anchors.append((part, topic)) }
            }
            if let topic, item.note.acceptedEdits.isEmpty, !item.note.resolved, !item.note.isDocument,
                item.note.author == .local,
                item.note.source?.digest == digest,
                let range = old.uniqueRange(of: item.note.anchor.quote), item.note.source?.range == range
            {
                comments.append((range, topic))
            }
        }
        verifyContext(&anchors, old: old, new: new)
        var result = [Change]()
        var left = 0
        var right = 0
        func appendGap(_ end: Int, _ next: Int) {
            let a = old.substring(with: NSRange(left..<end))
            let b = new.substring(with: NSRange(right..<next))
            guard !a.utf8.elementsEqual(b.utf8) else { return }
            for diff in SnapshotEdit.markdown(before: a, current: b) {
                let part = edit(
                    NSRange(location: left + diff.before.location, length: diff.before.length),
                    NSRange(location: right + diff.current.location, length: diff.current.length))
                let topics = Set(
                    comments.compactMap { range, topic -> String? in
                        guard part.originalRange.length > 0 else { return nil }
                        // A paragraph comment cannot claim adjacent changed lines.
                        let lines = old.lineRange(for: range)
                        guard NSIntersectionRange(lines, part.originalRange) == part.originalRange,
                            range.location >= part.originalRange.location,
                            NSMaxRange(range) <= NSMaxRange(part.originalRange)
                        else { return nil }
                        // Require the text outside the cited passage in the same
                        // hunk to be unchanged as well.
                        let prefix = old.substring(with: NSRange(part.originalRange.location..<range.location))
                        let suffix = old.substring(with: NSRange(NSMaxRange(range)..<NSMaxRange(part.originalRange)))
                        guard part.replacement.utf8.count >= prefix.utf8.count + suffix.utf8.count,
                            part.replacement.utf8.starts(with: prefix.utf8),
                            part.replacement.utf8.suffix(suffix.utf8.count).elementsEqual(suffix.utf8)
                        else { return nil }
                        let quote = old.substring(with: range)
                        return current.contains(quote) ? nil : topic
                    })
                result.append((part, topics.count == 1 ? topics.first : nil))
            }
        }
        for (part, topic) in anchors {
            appendGap(part.originalRange.location, part.currentRange.location)
            result.append((part, topic))
            left = NSMaxRange(part.originalRange)
            right = NSMaxRange(part.currentRange)
        }
        appendGap(old.length, new.length)
        // Avoid competing insertions/deletions at the same offset. Keep
        // ambiguous edits together, available for explicit manual selection.
        guard !result.isEmpty,
            zip(result, result.dropFirst()).allSatisfy({ a, b in
                a.0.originalRange.location < b.0.originalRange.location
                    && a.0.currentRange.location < b.0.currentRange.location
            })
        else { return [(full, nil)] }
        return result
    }
}

extension PullUpdatePreview {
    var suggestedTopicTitle: String? {
        guard !topics.isEmpty else { return nil }
        var seen = Set<String>()
        let title = topics.map(\.message).filter { seen.insert($0).inserted }.joined(separator: " · ")
        return Self.isValidSummary(title) ? title : pullRequestString("newFilesMessage")
    }

    var fullyIncludedPaths: Set<String> {
        guard !topics.isEmpty else { return Set(selectedFiles.map(\.path)) }
        guard let committed = try? topicFiles() else { return [] }
        let included = Dictionary(uniqueKeysWithValues: committed.map { (Data($0.path.utf8), $0.current) })
        return Set(
            selectedFiles.compactMap { file in
                included[Data(file.path.utf8)]?.utf8.elementsEqual(file.current.utf8) == true ? file.path : nil
            })
    }

    func fullyIncludes(_ file: URL) -> Bool {
        guard let path = CheckpointFile.path(of: file, in: root) else { return false }
        return fullyIncludedPaths.contains(path)
    }
}
