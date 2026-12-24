import AppKit

/// One bounded conversation per pinned selection. Detaching the view to
/// inspect evidence leaves the composer, draft and transcript intact.
@MainActor
final class ExploreChat {
    let view: NSView
    let assistant: ReviewAssistant
    var onSource: ((URL, NSRange) -> Void)?
    var onApplied: (() -> Void)?
    private let anchor: ExploreAnchor
    private weak var owner: ReaderWindow?

    var hasConversation: Bool { assistant.hasExplorationConversation }

    init?(
        owner: ReaderWindow, anchor: ExploreAnchor, passages: [RelatedPassage], question: String? = nil,
        services: ReviewAssistant.Services = .init()
    ) {
        let folderID = anchor.root.flatMap(ProjectFolderIdentity.init)
        guard anchor.root == nil || folderID != nil, owner.exploreAnchorIsCurrent(anchor),
            let selection = Self.collection(anchor, passages),
            let range = Range(anchor.range, in: anchor.source),
            let assistant = ReviewAssistant(
                document: anchor.document, markdown: nil, diff: nil, selection: String(anchor.source[range]))
        else { return nil }
        assistant.services = services
        assistant.requiresExploreSourcePreview = anchor.requiresSourcePreview
        guard
            let content = assistant.embedExploration(
                selection, question: question,
                validate: { [weak owner] in
                    guard let owner else { return false }
                    guard let root = anchor.root else { return owner.exploreAnchorIsCurrent(anchor) }
                    guard owner.projectAccessCurrent, ProjectFolderIdentity(root) == folderID else { return false }
                    if owner.documentURL == anchor.document { return owner.exploreAnchorIsCurrent(anchor) }
                    // During a source jump only saved, re-readable anchors can
                    // remain live. AssistantProject rechecks every member on disk.
                    guard !anchor.isDraft, !anchor.historical, owner.documentURL != nil,
                        let grant = owner.openedProjectRoot, owner.relatedDocumentRoot == root,
                        root.pathComponents.starts(with: grant.pathComponents)
                    else { return false }
                    return true
                })
        else { return nil }
        // Approval can outlive a folder scan. Recheck only the agreed file
        // paths, including Git exclusions, before delivering any request.
        if let root = anchor.root {
            let context = AssistantRelatedContext(
                document: anchor.document, source: anchor.source, root: root, included: [])
            let checkout = GitInspection.root(containing: root)
            assistant.validateExploreFiles = { project in
                let files = Array(Set(project.files.map(\.url)))
                let scan = Task.detached(priority: .userInitiated) {
                    ProjectFolderIdentity(context.root) == folderID
                        && (try? context.admits(files, checkout: checkout)) == true
                }
                return await withTaskCancellationHandler(operation: { await scan.value }, onCancel: { scan.cancel() })
            }
        } else {
            assistant.validateExploreFiles = { [weak owner] project in
                project.revision == selection.revision && project.current
                    && owner?.exploreAnchorIsCurrent(anchor) == true
            }
        }
        self.owner = owner
        self.anchor = anchor
        self.assistant = assistant
        view = content
        assistant.onEvidence = { [weak self] scope, items, index, scroll in
            guard let self, scroll, scope == .project, items.indices.contains(index),
                let onSource = self.onSource, self.assistant.explorationIsCurrent,
                let (url, location) = self.assistant.project?.resolve(items[index])
            else { return false }
            onSource(url, location)
            return true
        }
        assistant.onAction = { [weak self] scope, action, source in
            guard let self, scope == .project, self.assistant.explorationIsCurrent else { return }
            if case .replace = action, self.assistant.project?.editable != true { return }
            self.owner?.assistantAction(scope, action: action, source: source, from: self.assistant)
        }
    }

    /// The first source is the sentence shown in Sources. Keep the precise
    /// highlight separate so a citation still resolves to one original range.
    static func collection(_ anchor: ExploreAnchor, _ passages: [RelatedPassage]) -> AssistantProject? {
        let pinned = anchor.historical || anchor.saved != nil
        let first = AssistantPassage(url: anchor.document, bytes: Data(anchor.source.utf8), range: anchor.contextRange)
        var selected = [first]
        for passage in passages {
            guard passage.reason != .ambiguous else { return nil }
            if passage.url == first.url && passage.range == first.range {
                guard passage.bytes == first.bytes else { return nil }
                continue
            }
            guard passage.reason != .selection else { return nil }
            selected.append(.init(url: passage.url, bytes: passage.bytes, range: passage.range))
        }
        if let root = anchor.root {
            let context = AssistantRelatedContext(
                document: anchor.document, source: anchor.source, root: root, included: [])
            let urls = Array(Set(selected.map(\.url)))
            guard context.accepts(urls, allowMermaid: true) else { return nil }
        } else {
            guard passages.isEmpty, anchor.range == anchor.contextRange else { return nil }
        }
        return AssistantProject(
            passages: selected, highlight: anchor.highlight,
            pinnedRevision: pinned ? (anchor.isDraft ? assistantString("Draft") : anchor.label) : nil)
    }

    @discardableResult
    func update(passages: [RelatedPassage], question: String? = nil) -> Bool {
        guard assistant.explorationIsCurrent, let next = Self.collection(anchor, passages) else { return false }
        return assistant.updateExploration(next, question: question)
    }

    func savedProjectFile(_ url: URL) {
        guard let project = assistant.project,
            project.files.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }),
            !assistant.explorationIsCurrent
        else { return }
        assistant.savedProjectFile(url)
        onApplied?()
    }

    func focus() { assistant.setChatVisible(true) }
    func resume() { assistant.setChatVisible(true, focus: false) }
    func pause() { assistant.pauseExploration() }
    func close() { assistant.close() }
}
