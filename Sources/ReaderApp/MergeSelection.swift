#if !APP_STORE
    import Foundation
    import ReaderRendering

    /// A rendered selection is mapped to the current source, never to the
    /// nearest diff hunk or to a matching phrase in another revision.
    enum MergeSelection {
        static func conflict(
            _ conflicts: [MergeConflict], path: String, source: String, selection: NSRange
        ) -> MergeConflict? {
            guard selection.length > 0, let span = Range(selection, in: source) else { return nil }
            let bytes = source.utf8
            let start = bytes.distance(from: bytes.startIndex, to: span.lowerBound)
            let end = bytes.distance(from: bytes.startIndex, to: span.upperBound)
            // Git counts LF only. Retain the CR, multibyte scalars and any
            // byte-order mark in the verified passage and selection offsets.
            let candidates = conflicts.filter { $0.line > 0 && $0.path.utf8.elementsEqual(path.utf8) }
            guard !candidates.isEmpty else { return nil }
            var lineStarts = [0]
            for (index, byte) in bytes.prefix(start).enumerated() where byte == 10 {
                lineStarts.append(index + 1)
            }
            var match: MergeConflict?
            for candidate in candidates where candidate.line <= lineStarts.count {
                let first = lineStarts[candidate.line - 1]
                let text = candidate.proposed.utf8
                guard first + text.count >= end, bytes.dropFirst(first).starts(with: text) else { continue }
                guard match == nil else { return nil }
                match = candidate
            }
            return match
        }
    }

    @MainActor
    extension ReaderWindow {
        func mergeConflictAction(in reader: ReaderView) -> (title: String, perform: () -> Void)? {
            // A file opened from the report normally has its own comparison
            // tab. Follow its validated Back destination instead of copying
            // the owner's decisions or starting a second review there.
            let origin = mergeSourceWindow.flatMap { $0.pullReport?.merge != nil ? $0 : nil } ?? self
            guard let review = origin.mergeReview, review.canDecide, let plan = review.plan,
                origin === self || (origin.pullReport?.merge === review && origin.window?.attachedSheet == nil),
                let pull = activePull, review.pull.matches(pull), review.root == repositoryRoot,
                let input = comparison.summaryInput, input.snapshot.currentCommit == plan.head,
                input.snapshot.targetCommit == plan.target, input.snapshot.baseCommit == plan.base,
                let current = comparison.reviewContexts.first(where: { $0.reader === reader && $0.side == "current" }),
                let selection = current.selection, let range = reader.sourceRange(for: selection),
                let source = reader.rawMarkdown, let data = input.snapshot.new,
                plan.proposed[input.snapshot.change.path] == data, source.utf8.elementsEqual(data),
                let conflict = MergeSelection.conflict(
                    plan.conflicts, path: input.snapshot.change.path, source: source, selection: range)
            else { return nil }
            let revision = input.id
            return (
                mergeReasoningString("reviewConflict"),
                { [weak self, weak origin, weak review, weak reader] in
                    guard let self, let origin, let review, let reader, origin.mergeReview === review, review.canDecide,
                        comparison.summaryInput?.id == revision, activePull?.matches(review.pull) == true,
                        reader.selectedPassageRange == selection, reader.sourceRange(for: selection) == range
                    else { return }
                    if origin === self {
                        presentPullReport(revision)
                        guard pullReport?.input.id == revision else { return }
                    } else {
                        guard mergeSourceWindow === origin, origin.pullReport?.merge === review,
                            let host = origin.window, host.attachedSheet == nil
                        else { return }
                        goBack(nil)
                        guard host.tabGroup?.selectedWindow === host else { return }
                    }
                    guard origin.pullReport?.merge === review else { return }
                    review.show(conflict)
                }
            )
        }
    }
#endif
