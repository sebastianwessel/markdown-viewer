#if !APP_STORE
    import Foundation

    @MainActor
    extension PullReviewReport {
        /// A local decision never grants permission to post. The normal PR
        /// composer still owns review, delivery and the final freshness check.
        func prepareMergeDiscussion(_ message: String, conflict: MergeConflict?, review: MergeReview) -> Bool {
            guard message.utf8.count <= 65_536, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                let list = mergeFeedback(for: conflict, review: review)
            else { return false }
            if let conflict, let root = discussionRoot(for: conflict, in: list) {
                // A draft bound to this thread must never be displaced or
                // redirected into the general conversation.
                guard drafts.text[root.id] == nil, drafts.suggestedUpdates[root.id] == nil else { return false }
                drafts.beginReply(to: root)
                drafts.text[root.id] = message
                browsing.expanded.insert(root.id)
                preparedDraft = .thread(root.id)
            } else {
                guard list.conversation?.partial == false, drafts.general.isEmpty else { return false }
                drafts.general = message
                browsing.conversation = true
                browsing.composing = true
                preparedDraft = .conversation
            }
            notice = nil
            return true
        }

        func mergeDiscussion(for conflict: MergeConflict, review: MergeReview) -> PullRequestComment? {
            guard let list = mergeFeedback(for: conflict, review: review) else { return nil }
            return discussionRoot(for: conflict, in: list)
        }

        private func mergeFeedback(for conflict: MergeConflict?, review: MergeReview) -> PullRequestComments? {
            let snapshot = input.snapshot
            guard merge === review, review.valid(), !review.needsScope, !review.stale, review.activity == nil,
                review.receipt == nil, !busy, acceptsChanges, pull.state == "open", review.pull.matches(pull),
                review.root == snapshot.change.root, let list = feedback, list.matchesDestination(pull),
                let ready = review.readiness, ready.pin.matches(pull), ready.login == list.login,
                ready.restriction != .stale, ready.restriction != .closed,
                let plan = review.plan, snapshot.currentCommit == plan.head, snapshot.targetCommit == plan.target,
                snapshot.baseCommit == plan.base
            else { return nil }
            if let conflict {
                guard let current = plan.conflicts.first(where: { $0.id == conflict.id }),
                    current.path.utf8.elementsEqual(conflict.path.utf8),
                    snapshot.changes.contains(where: {
                        $0.root == review.root && $0.path.utf8.elementsEqual(current.path.utf8)
                    }),
                    current.line == conflict.line, current.originalLine == conflict.originalLine,
                    current.teamLine == conflict.teamLine,
                    current.proposed.utf8.elementsEqual(conflict.proposed.utf8),
                    current.original.utf8.elementsEqual(conflict.original.utf8),
                    current.team.utf8.elementsEqual(conflict.team.utf8)
                else { return nil }
                if snapshot.change.path.utf8.elementsEqual(current.path.utf8) {
                    guard snapshot.new == plan.proposed[current.path], snapshot.old == plan.original[current.path]
                    else { return nil }
                }
            }
            return list
        }

        /// A GitHub LEFT anchor describes the common original, never the
        /// current team tip. Match a whole line range in one verified region.
        /// Replies, file-level comments and historical offsets cannot pick a
        /// destination. Unknown status on a competing root prevents guessing.
        private func discussionRoot(for conflict: MergeConflict, in list: PullRequestComments) -> PullRequestComment? {
            guard list.canCompare else { return nil }
            func lines(_ text: String, from start: Int) -> Range<Int> {
                guard start > 0, !text.isEmpty else { return 0..<0 }
                let count = text.utf8.count(where: { $0 == 10 }) + (text.utf8.last == 10 ? 0 : 1)
                return start..<(start + count)
            }
            let proposed = lines(conflict.proposed, from: conflict.line)
            let original = lines(conflict.original, from: conflict.originalLine)
            var found: PullRequestComment?
            for root in conversations where root.inReplyTo == nil && root.path.utf8.elementsEqual(conflict.path.utf8) {
                guard let anchor = root.anchor(in: list) else { continue }
                let span = anchor.previous ? original : proposed
                guard span.contains(anchor.startLine ?? anchor.line), span.contains(anchor.line) else { continue }
                guard found == nil, root.id > 0, let thread = list.thread(for: root), !thread.isResolved,
                    !thread.id.isEmpty, thread.comments.nodes.first?.databaseId == root.id
                else { return nil }
                found = root
            }
            // The currently displayed page has a local patch as well as
            // Git's verified conflict stages. Both must identify this line.
            if let root = found, input.snapshot.change.path.utf8.elementsEqual(root.path.utf8),
                let anchor = root.anchor(in: list),
                input.snapshot.verifiedCommentLine(
                    path: root.path, line: anchor.line, startLine: anchor.startLine,
                    previous: anchor.previous, head: pull.head.sha) == nil
            {
                return nil
            }
            return found
        }
    }
#endif
