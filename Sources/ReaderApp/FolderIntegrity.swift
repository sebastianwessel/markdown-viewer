import Foundation

/// Keep the reason for visiting a report separate from the current folder
/// index. An outgoing selection can differ from both the app's save history
/// and the files on disk. Only show outgoing passages still present verbatim.
struct FolderIntegrity: Sendable {
    let id = UUID()
    let report: KnowledgeIntegrity
    private let outgoingFingerprints: Set<String>?
    let issues: [KnowledgeIndex.Issue]
    private let fingerprints: Set<String>

    init(_ report: KnowledgeIntegrity, outgoing: Bool) {
        self.init(report, fingerprints: outgoing ? Set(report.issues.map(\.fingerprint)) : nil)
    }

    private init(_ report: KnowledgeIntegrity, fingerprints: Set<String>?) {
        self.report = report
        outgoingFingerprints = fingerprints
        issues =
            fingerprints.map { approved in
                report.issues.filter { approved.contains($0.fingerprint) }
            } ?? report.issues
        self.fingerprints = Set(issues.map(\.fingerprint))
    }

    var outgoing: Bool { outgoingFingerprints != nil }

    func contains(_ issue: KnowledgeIndex.Issue) -> Bool {
        fingerprints.contains(issue.fingerprint)
    }

    var needsOutgoingRefresh: Bool {
        guard let outgoingFingerprints else { return false }
        return issues.count != outgoingFingerprints.count
    }

    /// Reconcile against a fresh inventory, including external changes and
    /// grants revoked between the save notification and opening the report.
    @concurrent
    func rechecked(with index: KnowledgeIndex) async throws -> Self {
        try Task.checkCancellation()
        guard index.root == report.index.root else { throw CocoaError(.fileReadNoPermission) }
        if index.generation == report.index.generation { return self }
        return try Self(report.rechecking(index: index), fingerprints: outgoingFingerprints)
    }
}

/// Prepare only visible suggestions. Verifying a link can require parsing
/// the source again, so serialize the work away from the editor.
actor FolderRepairPreparation {
    func plan(for issue: KnowledgeIndex.Issue, report: KnowledgeIntegrity) -> IntegrityRepair? {
        guard !Task.isCancelled else { return nil }
        return IntegrityRepair(issue: issue, report: report)
    }
}
