import Foundation

extension KnowledgeFix {
    static func concernsUnits(_ item: AssistantFindings.Item) -> Bool {
        (item.kind == .question || item.kind == .risk) && !item.isProposal && item.evidence.count == 1
            && item.text.range(
                of:
                    #"(?i)\b(?:units?|einheit\w*|unidad\w*|unités?|unità|μονάδ\w*|seconds?|milliseconds?|sekunden?|millisekunden?|ms)\b|وحد|単位|单位|秒"#,
                options: .regularExpression) != nil
    }

    /// Associate a local action with a model question only when it concerns
    /// this exact setting. Keep its saved definition out of the conversation.
    func answers(_ item: AssistantFindings.Item, patch: GitSnapshot?) -> Bool {
        guard Self.concernsUnits(item), let quote = item.evidence.first else { return false }
        let span: NSRange
        if let patch {
            guard patch.currentCommit == nil, patch.new == source.bytes, patch.change.url == source.url,
                let line = patch.assistantDiffPassage(quote.sourceRange), !line.previous
            else { return false }
            span = line.range
        } else {
            span = quote.sourceRange
        }
        return NSIntersectionRange(source.range, span) == span && span.length > 0
    }
}

@MainActor
extension AssistantOverview {
    /// Only explicit analyses can request this lookup. Do not copy the
    /// resulting evidence or callbacks into another tab's in-memory review.
    func findKnowledgeFixes(
        in owner: ReaderWindow, scope: AssistantConversation.Scope, source: String, document: URL,
        stillActive: @escaping () -> Bool
    ) {
        guard [.document, .current, .diff, .diffExcerpts].contains(scope),
            let root = owner.knowledgeRoot, let identity = ProjectFolderIdentity(root),
            owner.documentURL == document, let sessions = owner.writingSessions
        else { return }
        let input = owner.comparison.summaryInput
        let patch: GitSnapshot?
        let bytes: Data
        if scope == .document {
            guard input == nil, owner.matchesAssistantEdit(.document, source: source) else { return }
            patch = nil
            bytes = Data(source.utf8)
        } else {
            guard let snapshot = input?.snapshot, snapshot.currentCommit == nil,
                snapshot.change.url == document, let current = snapshot.new,
                scope == .current ? source.utf8.elementsEqual(current) : snapshot.diff.utf8.elementsEqual(source.utf8)
            else { return }
            patch = scope == .current ? nil : snapshot
            bytes = current
        }
        let session = owner.knowledgeSession
        var token = revision
        let valid = { [weak owner, weak self] in
            guard let owner, let self else { return false }
            return self.revision == token && !self.stale && stillActive() && owner.knowledgeRoot == root
                && owner.knowledgeSession === session && owner.documentURL == document
                && owner.comparison.summaryInput?.id == input?.id
        }
        knowledgeTask?.cancel()
        knowledgeTask = Task { [weak self, weak owner] in
            guard valid(), let items = await self?.completedItems(), valid(), !Task.isCancelled,
                items.contains(where: KnowledgeFix.concernsUnits),
                let index = try? await session.reconcile(root, authorizedBy: identity),
                !Task.isCancelled, valid()
            else { return }
            let candidates = index.fixes.filter { $0.source.url == document && $0.source.bytes == bytes }
            guard !candidates.isEmpty else { return }
            let scan = Task.detached(priority: .utility) {
                var matches = [Int: KnowledgeFix]()
                for (offset, item) in items.enumerated() {
                    if Task.isCancelled { break }
                    matches[offset] = candidates.first { $0.answers(item, patch: patch) }
                }
                return matches
            }
            let result = await withTaskCancellationHandler(operation: { await scan.value }, onCancel: { scan.cancel() })
            guard !Task.isCancelled, valid(), let self else { return }
            let available = result.filter { _, fix in
                fix.available(in: sessions) && fix.source.current && fix.evidence.current
            }
            guard !available.isEmpty else { return }
            self.attachKnowledgeFixes(available)
            token = self.revision
            self.onOpenReviewedDraft = { [weak owner] fix in
                guard valid(), available.values.contains(where: fix.matches) else { return }
                owner?.inspectKnowledgeFix(fix, passage: nil, previewed: true, stillActive: valid)
            }
            self.onKnowledgeFix = { [weak owner] fix, passage in
                guard valid() else { return }
                owner?.inspectKnowledgeFix(fix, passage: passage, stillActive: valid)
            }
        }
    }
}
