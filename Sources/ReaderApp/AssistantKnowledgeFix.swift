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
            guard patch.new == source.bytes, patch.change.url == source.url,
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
        let snapshot = input?.snapshot
        let destination = owner.reviewDestination
        guard destination != .history, !destination.isReview || snapshot != nil else { return }
        let patch: GitSnapshot?
        let bytes: Data
        if scope == .document {
            guard input == nil, owner.matchesAssistantEdit(.document, source: source) else { return }
            patch = nil
            bytes = Data(source.utf8)
        } else {
            guard let snapshot,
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
                && owner.comparison.summaryInput?.id == input?.id && owner.reviewDestination == destination
        }
        knowledgeTask?.cancel()
        knowledgeTask = Task { [weak self, weak owner] in
            guard valid(), let items = await self?.completedItems(), valid(), !Task.isCancelled else { return }
            let index =
                items.contains(where: KnowledgeFix.concernsUnits)
                ? try? await session.reconcile(root, authorizedBy: identity) : nil
            guard valid(), !Task.isCancelled else { return }
            let scan = Task.detached(priority: .utility) {
                var matches = [Int: KnowledgeFix]()
                var suggestions = [NSRange: PassageChange]()
                if let snapshot {
                    var checkoutMatches: Bool?
                    for item in items where !Task.isCancelled {
                        guard let edit = PassageChange.mapped(item, in: snapshot, diff: patch != nil),
                            let citation = item.evidence.first
                        else { continue }
                        // Every mapped change has the same document, bytes and Git head.
                        if checkoutMatches == nil {
                            checkoutMatches = edit.supports(snapshot, destination: destination)
                        }
                        guard checkoutMatches == true else { break }
                        suggestions[citation.sourceRange] = edit
                    }
                }
                guard let index, let fixes = try? index.corrections(for: snapshot) else {
                    return (matches, suggestions)
                }
                let candidates = fixes.filter {
                    $0.source.url == document && $0.source.bytes == bytes
                        && $0.supports(snapshot, destination: destination)
                }
                for (offset, item) in items.enumerated() {
                    if Task.isCancelled { break }
                    matches[offset] = candidates.first { $0.answers(item, patch: patch) }
                }
                return (matches, suggestions)
            }
            let result = await withTaskCancellationHandler(operation: { await scan.value }, onCancel: { scan.cancel() })
            guard !Task.isCancelled, valid(), let self else { return }
            let available = result.0.filter { _, fix in
                fix.available(in: sessions) && (destination.isReview || fix.source.current) && fix.evidence.current
            }
            self.attachKnowledgeFixes(available)
            token = self.revision
            let draftOpened: (Int) -> Void = { [weak self] index in
                self?.markDraftOpened([index], revision: token)
            }
            var actions = [Int: EvidenceAction]()
            for (position, item) in self.findings.items.enumerated() where self.knowledgeFixes[position] == nil {
                guard let citation = item.evidence.first, let edit = result.1[citation.sourceRange],
                    item.replacement?.utf8.elementsEqual(edit.replacement.utf8) == true,
                    destination.isReview
                        ? owner?.canDraftPassageComment == true
                        : (owner?.onOpenSourceTab != nil && edit.source.current
                            && sessions.existing(for: document) == nil
                            && !sessions.isReserved(document))
                else { continue }
                actions[position] = destination.action { [weak self, weak owner] in
                    guard valid(), self?.status[position] == nil, self?.briefBusy == false else { return }
                    owner?.inspectChange(edit, onDraftOpened: { draftOpened(position) }) { [weak self] in
                        valid() && self?.status[position] == nil
                    }
                }
            }
            self.comparisonActions = actions
            guard !available.isEmpty else { return }
            if !destination.isReview, let owner {
                for (index, fix) in self.knowledgeFixes {
                    let decision = SuggestionDecision(fix, destination: destination, owner: owner) { [weak self] in
                        valid() && self?.status[index] == nil && self?.knowledgeFixes[index]?.matches(fix) == true
                    }
                    decision.onDispositionChange = { [weak self, weak decision] in
                        guard let self, decision?.savedTopic != nil else { return }
                        self.mark(index, .reviewed, revision: token)
                    }
                    decision.onDraftOpened = { draftOpened(index) }
                    self.suggestionDecisions[index] = decision
                }
            }
            self.fixActionTitle = destination.isReview ? knowledgeFixString("comment") : nil
            let open = { [weak self, weak owner] (fix: KnowledgeFix, passage: RelatedPassage?, approved: Bool) in
                guard valid(), let index = self?.knowledgeFixes.first(where: { fix.matches($0.value) })?.key else {
                    return
                }
                owner?.inspectKnowledgeFix(
                    fix, passage: passage, previewed: approved,
                    onDraftOpened: {
                        draftOpened(index)
                    }
                ) { [weak self] in
                    valid() && self?.status[index] == nil && self?.knowledgeFixes[index]?.matches(fix) == true
                }
            }
            self.onOpenReviewedDraft = { open($0, nil, true) }
            self.onKnowledgeFix = { open($0, $1, false) }
        }
    }
}
