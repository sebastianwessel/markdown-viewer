import AppKit
import Combine
import ReaderRendering

func integrityAction(_ key: String, _ values: CVarArg...) -> String {
    String(format: localized(key, table: "IntegrityActions"), arguments: values)
}

/// A project may contain independent checkouts. Never carry the baseline from
/// one folder, checkout or window grant into a different one.
@MainActor
final class KnowledgeIntegrityScopes {
    nonisolated init() {}
    private var scopes: [URL: KnowledgeIntegritySession] = [:]
    private let inactive = KnowledgeIntegritySession(root: nil)

    func session(for root: URL?, sharing knowledge: KnowledgeSession? = nil) -> KnowledgeIntegritySession {
        guard let root else { return inactive }
        if let scope = scopes[root], scope.current { return scope }
        let scope = KnowledgeIntegritySession(root: root, sharing: knowledge)
        scopes[root] = scope
        return scope
    }
}

/// Compare the first saved version of each touched file with its latest
/// version. Cancelling an intermediate scan must not lose another tab's edit.
@MainActor
final class KnowledgeIntegritySession: NSObject, ObservableObject {
    typealias Change = KnowledgeIntegrity.Change
    let root: URL?
    private let identity: ProjectFolderIdentity?
    // The session owns this scope.
    private weak var knowledge: KnowledgeSession?
    private var changes = [URL: Change]()
    private var check: Task<Void, Never>?
    private var token = UUID()
    private var unchecked = Set<URL>()
    @Published private(set) var report: KnowledgeIntegrity?
    @Published private(set) var state = State.idle

    enum State: Equatable {
        case idle, working, complete
        case attention(Int)
        case partial, failed
        var title: String {
            switch self {
            case .idle: knowledgeString("check")
            case .working: integrityAction("checking")
            case .complete: integrityAction("done")
            case .attention(let count): integrityAction("attention", count)
            case .partial: integrityAction("partial")
            case .failed: integrityAction("retry")
            }
        }
        var needsReview: Bool {
            switch self {
            case .attention, .partial, .failed: true
            default: false
            }
        }
    }

    init(root: URL?, sharing knowledge: KnowledgeSession? = nil) {
        self.root = root
        self.knowledge = knowledge
        identity = root.flatMap(ProjectFolderIdentity.init)
    }

    var current: Bool { identity != nil && root.flatMap(ProjectFolderIdentity.init) == identity }

    func reset() {
        token = UUID()
        check?.cancel()
        check = nil
        changes.removeAll()
        unchecked.removeAll()
        report = nil
        state = .idle
    }

    func unavailable(_ url: URL) {
        unchecked.insert(url)
        recheck()
    }

    func record(_ updates: [Change]) {
        guard let root, current else { return reset() }
        var dirty = false
        var priorSize = 0
        var nextSize = 0
        for change in changes.values {
            priorSize += change.before?.count ?? 0
            nextSize += change.after?.count ?? 0
        }
        for change in updates {
            let file = change.url
            guard file.pathComponents.starts(with: root.pathComponents), file.standardizedFileURL.path == file.path,
                file.pathComponents.count > root.pathComponents.count,
                change.before != change.after
            else { continue }
            dirty = true
            unchecked.remove(file)
            let previous = changes.removeValue(forKey: file)
            priorSize -= previous?.before?.count ?? 0
            nextSize -= previous?.after?.count ?? 0
            // Treat a file edited outside this session as a new baseline.
            let before: Data?
            if let previous, previous.after == change.before {
                before = previous.before
            } else {
                before = change.before
            }
            guard before != change.after else { continue }
            guard priorSize + (before?.count ?? 0) <= RelatedPassageInventory.byteLimit,
                nextSize + (change.after?.count ?? 0) <= RelatedPassageInventory.byteLimit,
                (before?.count ?? 0) <= RelatedPassageInventory.fileByteLimit,
                (change.after?.count ?? 0) <= RelatedPassageInventory.fileByteLimit
            else {
                unchecked.insert(file)
                continue
            }
            priorSize += before?.count ?? 0
            nextSize += change.after?.count ?? 0
            changes[file] = Change(url: file, before: before, after: change.after)
        }
        if dirty { recheck() }
    }

    func reconciled(_ updated: KnowledgeIntegrity, replacing previous: KnowledgeIntegrity) {
        guard check == nil, current, previous.index.root == root, updated.index.root == root,
            previous.baseline.generation == updated.baseline.generation,
            previous.hasSameInputs(as: report),
            previous.index.generation != updated.index.generation
        else { return }
        publish(updated)
    }

    private func publish(_ value: KnowledgeIntegrity) {
        report = value
        if !value.issues.isEmpty {
            state = .attention(value.issues.count)
        } else {
            state = value.partial ? .partial : .complete
        }
    }

    func recheck() {
        guard let root, let identity, current else { return reset() }
        check?.cancel()
        token = UUID()
        let revision = token
        let input = Array(changes.values)
        let omitted = unchecked
        let previous = report
        let knowledge = knowledge
        if state != .working { state = .working }
        check = Task { [weak self] in
            // A new save in the same main actor turn supersedes this input.
            guard !Task.isCancelled else { return }
            let result = Task.detached(priority: .utility) {
                guard ProjectFolderIdentity(root) == identity else { throw CocoaError(.fileReadNoPermission) }
                // Share the scan with an open folder review. A review that moved
                // on to other files covers a different set, so check separately.
                let shared = try await knowledge?.reconcile(root, authorizedBy: identity)
                let window = previous?.index.window ?? KnowledgeWindow()
                return try KnowledgeIntegrity.check(
                    root: root, changes: input, previous: previous, latest: shared?.window == window ? shared : nil
                ).markingUnchecked(omitted)
            }
            let outcome = await withTaskCancellationHandler(
                operation: { await result.result }, onCancel: { result.cancel() })
            guard let self, token == revision, !Task.isCancelled else { return }
            guard current else { return reset() }
            check = nil
            switch outcome {
            case .failure:
                report = nil
                state = .failed
            case .success(let value):
                publish(value)
            }
        }
    }

    deinit { check?.cancel() }
}

extension ReaderWindow {
    var integritySession: KnowledgeIntegritySession {
        knowledgeSession.integrity.session(for: knowledgeRoot, sharing: knowledgeSession)
    }

    func integrityScope(for url: URL) -> KnowledgeIntegritySession? {
        guard let root = knowledgeRoot, url.pathComponents.starts(with: root.pathComponents) else { return nil }
        return integritySession
    }

    func checkSavedChanges(_ changes: [KnowledgeIntegrity.Change]) {
        guard let url = changes.first?.url else { return }
        integrityScope(for: url)?.record(changes)
    }

    @objc func reviewSavedChanges(_ sender: Any?) {
        guard knowledgeRoot != nil else { return }
        let session = integritySession
        if session.state == .failed {
            session.recheck()
        } else if let result = session.report, session.state.needsReview {
            showIntegrity(result)
        } else {
            checkFolder(nil)
        }
    }
}
