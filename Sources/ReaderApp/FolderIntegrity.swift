import Foundation

/// Keep the reason for visiting a report separate from the current folder
/// index. An outgoing selection can differ from both the app's save history
/// and the files on disk. Only show outgoing passages still present verbatim.
struct FolderIntegrity: Sendable {
    let id = UUID()
    let report: KnowledgeIntegrity
    private let outgoingFingerprints: Set<String>?

    init(_ report: KnowledgeIntegrity, outgoing: Bool) {
        self.report = report
        outgoingFingerprints = outgoing ? Set(report.issues.map(\.fingerprint)) : nil
    }

    private init(_ report: KnowledgeIntegrity, fingerprints: Set<String>?) {
        self.report = report
        outgoingFingerprints = fingerprints
    }

    var outgoing: Bool { outgoingFingerprints != nil }

    var issues: [KnowledgeIndex.Issue] {
        guard let outgoingFingerprints else { return report.issues }
        return report.issues.filter { outgoingFingerprints.contains($0.fingerprint) }
    }

    var needsOutgoingRefresh: Bool {
        guard let outgoingFingerprints else { return false }
        return issues.count != outgoingFingerprints.count
    }

    /// Reconcile against a fresh inventory, including external changes and
    /// grants revoked between the save notification and opening the report.
    func rechecked(with index: KnowledgeIndex) throws -> Self {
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
