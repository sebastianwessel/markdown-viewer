import Foundation
import ReaderRendering

/// A recommendation belongs to the work the user opened. Read/Edit/Compare
/// only describe the visible document. Never infer PR ownership from HEAD.
enum ReviewDestination: Equatable {
    case local
    case author(GitHubReviewClient.Pull)
    case reviewer
    case history

    var isReview: Bool { self == .reviewer }
    var pull: GitHubReviewClient.Pull? {
        if case .author(let pull) = self { return pull }
        return nil
    }

    @MainActor func action(_ perform: @escaping () -> Void) -> EvidenceAction {
        EvidenceAction(
            title: isReview ? knowledgeFixString("comment") : proposalReviewString("draft"),
            symbol: isReview ? "bubble.left" : "square.and.pencil", perform: perform)
    }

    static func forPull(_ pull: GitHubReviewClient.Pull, feedback: PullRequestComments?) -> Self {
        guard let feedback, feedback.pull.matches(pull), feedback.canCompare,
            pull.state == "open", feedback.target.number == pull.number,
            pull.belongs(to: feedback.target.repository),
            feedback.isCheckedOut, feedback.pull.state == "open",
            let author = feedback.pull.user?.login, !author.isEmpty,
            pull.user == nil || pull.user?.login.lowercased() == author.lowercased(),
            author.lowercased() == feedback.login?.lowercased(),
            let repo = pull.base.repo?.name, feedback.pull.supportsCheckout(in: repo)
        else { return .reviewer }
        return .author(feedback.pull)
    }
}

@MainActor
extension ReaderWindow {
    var reviewDestination: ReviewDestination {
        if comparison.isPreviewingHistory { return .history }
        if let pull = activePull { return .forPull(pull, feedback: pullCommentsCache) }
        if let pull = writer?.reviewPull { return .author(pull) }
        if visitingReview { return .reviewer }
        if comparison.isActive {
            switch comparison.baseline {
            case .pair: return .reviewer
            case .branch: return .local
            case .workingTree:
                return comparison.summaryInput?.snapshot.currentCommit == nil ? .local : .history
            }
        }
        return .local
    }
}

extension KnowledgeFix {
    var change: PassageChange { PassageChange(source: source, replacement: replacement, fix: self) }
    var proposedComment: String? { change.proposedComment }
    func supports(_ snapshot: GitSnapshot?, destination: ReviewDestination) -> Bool {
        change.supports(snapshot, destination: destination)
    }
}

/// A visible before/after pair. A local definition is optional and is never
/// inferred from generated text.
struct PassageChange: Sendable {
    let source: RelatedPassage
    let replacement: String
    var fix: KnowledgeFix?

    static func mapped(_ item: AssistantFindings.Item, in snapshot: GitSnapshot, diff: Bool) -> Self? {
        guard !item.isProposal, item.evidence.count == 1, let citation = item.evidence.first,
            let replacement = item.replacement, !replacement.isEmpty,
            let bytes = snapshot.new, let text = String(data: bytes, encoding: .utf8)
        else { return nil }
        var span = citation.sourceRange
        var quote = citation.quote
        if diff {
            guard let mapped = snapshot.assistantDiffPassage(span), !mapped.previous else { return nil }
            span = mapped.range
            // A patch citation can include its "+" marker. Never guess whether
            // a replacement includes such a marker too.
            if quote.utf16.count == span.length + 1 {
                guard quote.hasPrefix("+"), !replacement.hasPrefix("+") else { return nil }
                quote.removeFirst()
            }
        }
        guard let range = Range(span, in: text), !quote.isEmpty, text[range].utf8.elementsEqual(quote.utf8),
            !quote.contains(where: \.isNewline), !replacement.contains(where: \.isNewline),
            !quote.utf8.elementsEqual(replacement.utf8)
        else { return nil }
        // A definition on a removed line is not evidence for a new value.
        // Leave numeric settings to the two-source path, even if a model
        // offered a plausible unit in a patch.
        let line = String(text[text.lineRange(for: range)])
        guard !AssistantClarity.Durations.mayContainInstruction(line),
            !KnowledgeFix.concernsUnits(item)
        else { return nil }
        let source = RelatedPassage(
            url: snapshot.change.url, bytes: bytes, range: span, quote: quote,
            heading: nil, metadata: "", reason: .selection, score: 0)
        return Self(source: source, replacement: replacement)
    }

    /// A definition discovered in a checkout can support a committed instruction
    /// only when it is also present, unchanged, at the compared revision.
    func supports(_ snapshot: GitSnapshot?, destination: ReviewDestination) -> Bool {
        guard let snapshot else { return destination == .local }
        guard destination != .history else { return false }
        guard snapshot.change.url == source.url, snapshot.new == source.bytes else { return false }
        guard let head = snapshot.currentCommit else { return destination == .local }
        let git = GitInspection()
        if let evidence = fix?.evidence {
            guard let path = CheckpointFile.path(of: evidence.url, in: snapshot.change.root),
                let text = try? git.reviewText(path: path, commit: head, root: snapshot.change.root),
                text.utf8.elementsEqual(evidence.bytes)
            else { return false }
        }
        if destination.isReview { return true }
        guard let local = try? git.timelineSource(source.url), local.root == snapshot.change.root,
            local.head == head, local.data == source.bytes
        else { return false }
        guard let pull = destination.pull else { return true }
        return local.branch?.utf8.elementsEqual(("refs/heads/" + pull.head.ref).utf8) == true && head == pull.head.sha
    }

    /// GitHub suggestions replace entire lines. Preserve indentation and the
    /// rest of the line even when only a few words were selected.
    var proposedComment: String? {
        guard let text = String(data: source.bytes, encoding: .utf8),
            let range = Range(source.range, in: text), text[range].utf8.elementsEqual(source.quote.utf8),
            !replacement.contains(where: \.isNewline), !source.quote.contains(where: \.isNewline),
            !replacement.isEmpty, !replacement.contains("\0")
        else { return nil }
        let line = text.lineRange(for: range)
        let updated =
            String(text[line.lowerBound..<range.lowerBound]) + replacement
            + String(text[range.upperBound..<line.upperBound].prefix(while: { !$0.isNewline }))
        let lead = fix == nil ? "" : knowledgeFixString("suggest") + "\n\n"
        return lead + GitHubReviewPreview.suggestionBlock(String(updated))
    }
}

extension ReaderWindow {
    /// A selection is sufficient for a question or manual edit. A proposed
    /// replacement has its own, stricter two-source approval route.
    func passageAction(
        _ anchor: ExploreAnchor, destination: ReviewDestination,
        valid: @escaping () -> Bool
    ) -> EvidenceAction? {
        guard destination != .history else { return nil }
        if destination.isReview || anchor.previous {
            guard canDraftPassageComment else { return nil }
            return EvidenceAction(title: knowledgeFixString("ask"), symbol: "bubble.left") { [weak self] in
                guard let self, valid() else { return }
                if !self.composePassageReview(
                    source: anchor.source, range: anchor.range, previous: anchor.previous,
                    suggestion: nil)
                {
                    self.relatedPassages.list?.notice(knowledgeFixString("unavailable"))
                }
            }
        }
        guard !anchor.historical, writer == nil, onOpenSourceTab != nil, writingSessions != nil else { return nil }
        return EvidenceAction(title: knowledgeFixString("edit"), symbol: "square.and.pencil") { [weak self] in
            guard let self, valid(), let sessions = self.writingSessions else { return }
            let url = anchor.document
            if let existing = sessions.existing(for: url) {
                existing.activate()
                return
            }
            guard !sessions.isReserved(url),
                (try? ReaderFileData.read(url, maximumBytes: anchor.source.utf8.count)) == Data(anchor.source.utf8),
                let target = self.onOpenSourceTab?(url), target !== self, target.canBeginEditing(url),
                target.readingSource?.utf8.elementsEqual(anchor.source.utf8) == true
            else {
                self.relatedPassages.list?.notice(knowledgeFixString("unavailable"))
                return
            }
            target.rememberPassageReturn(to: self) {}
            sessions.edit(url, selection: anchor.range, source: anchor.source, owner: target)
        }
    }
}
