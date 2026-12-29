import AppKit
import ReaderRendering

/// A visit records only opaque identifiers. Previous text must still be
/// recoverable from the same checkout's bounded, verified history.
struct TimelineVisit: Sendable {
    let identity: String
    let digest: String
    let path: String
    private let revisions: [String: Int]

    init?(document: DocumentTimeline) {
        guard let branch = document.branch, let last = document.entries.last, !last.isDeletion,
            let attributes = try? FileManager.default.attributesOfItem(atPath: document.root.path),
            let id = attributes[.systemFileNumber] as? NSNumber, let volume = attributes[.systemNumber] as? NSNumber
        else { return nil }
        path = last.path
        identity = ReviewEvidence.key([document.root.path, volume.stringValue, id.stringValue, branch, path])
        digest = PassageAnchor.fingerprint(document.current)
        var indices = [String: Int]()
        for (index, entry) in document.entries.dropLast().enumerated() {
            if Task.isCancelled { return nil }
            guard !entry.isDeletion, entry.path == last.path else { continue }
            indices[PassageAnchor.fingerprint(entry.after)] = index
        }
        revisions = indices
    }

    func previousIndex(_ previous: String?) -> Int? {
        guard let previous, previous != digest else { return nil }
        return revisions[previous]
    }
}

@MainActor
final class TimelineVisits {
    static let cleared = Notification.Name("ReaderTimelineVisitsCleared")
    static let key = "ReaderLastVisits"
    private let defaults: UserDefaults
    private var active: String?
    private var previous: String?

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func leave() {
        active = nil
        previous = nil
    }

    /// Rebuilding the timeline during Read → Edit → Read, refreshing Git or
    /// returning from a sheet must not consume the previous visit.
    func enter(_ visit: TimelineVisit) -> Int? {
        var items = defaults.array(forKey: Self.key) as? [[String: String]] ?? []
        if active != visit.identity {
            active = visit.identity
            previous = items.first { $0["id"] == visit.identity }?["digest"]
            items.removeAll { $0["id"] == visit.identity }
            items.insert(["id": visit.identity, "digest": visit.digest], at: 0)
            defaults.set(Array(items.prefix(100)), forKey: Self.key)
        }
        return items.contains { $0["id"] == visit.identity } ? visit.previousIndex(previous) : nil
    }
}
