import Foundation
import ReaderRendering

/// The review sheet may close, or the app may quit, between commit and push.
/// Keep only fingerprints and approved ranges. Reconstruct the preview from
/// the saved documents and actual Git history. The caller must still verify
/// every intermediate tree and author before offering or retrying the push.
private struct PendingTopics: Codable {
    struct Location: Codable {
        let path: String
        let original: NSRange
        let current: NSRange
    }

    let destination: String
    let saved: [String: String]
    let groups: [[Location]]

    static func fingerprints(_ files: [PullUpdateFile]) -> [String: String] {
        files.reduce(into: [:]) {
            $0[PassageAnchor.fingerprint($1.path)] = PassageAnchor.fingerprint($1.current)
        }
    }
}

extension PullUpdatePreview {
    private var publicationKey: String {
        PassageAnchor.fingerprint([root.path, repository, branch].joined(separator: "\0"))
    }

    private var destination: String {
        PassageAnchor.fingerprint(
            [login, email, String(number ?? 0), base.ref, base.sha, base.repo?.name ?? "", head]
                .joined(separator: "\0"))
    }

    private func topicKey(_ commit: String) -> String {
        "PendingReview.v1." + publicationKey + "." + commit
    }

    func rememberTopics(_ commit: String, defaults: UserDefaults = .standard) {
        guard !topics.isEmpty else { return }
        let groups = topics.map { topic in
            topic.edits.map {
                PendingTopics.Location(
                    path: PassageAnchor.fingerprint($0.path), original: $0.originalRange, current: $0.currentRange)
            }
        }
        let plan = PendingTopics(
            destination: destination, saved: PendingTopics.fingerprints(selectedFiles), groups: groups)
        if let data = try? JSONEncoder().encode(plan) {
            defaults.set(data, forKey: topicKey(commit))
        }
    }

    mutating func recoverTopics(_ local: PullUpdateGit, defaults: UserDefaults = .standard) throws {
        guard let commit = pendingCommit, let data = defaults.data(forKey: topicKey(commit)) else { return }
        guard let stored = try? JSONDecoder().decode(PendingTopics.self, from: data),
            stored.destination == destination, !stored.groups.isEmpty,
            stored.saved == PendingTopics.fingerprints(files)
        else { throw PullUpdateError.updateChanged }
        let summaries = try local.summaries(from: head, to: commit)
        guard summaries.count == stored.groups.count else { throw PullUpdateError.reviewPendingCommits }
        let documents = Dictionary(grouping: files) { PassageAnchor.fingerprint($0.path) }
        func text(_ source: String, _ range: NSRange) throws -> String {
            guard range.location >= 0, range.length >= 0, range.location <= source.utf16.count,
                range.length <= source.utf16.count - range.location, let bounds = Range(range, in: source)
            else { throw PullUpdateError.updateChanged }
            return String(source[bounds])
        }
        topics = try zip(summaries, stored.groups).map { message, locations in
            let edits = try locations.map { location in
                guard let matches = documents[location.path], matches.count == 1, let file = matches.first
                else { throw PullUpdateError.updateChanged }
                return PullUpdateEdit(
                    path: file.path, originalRange: location.original, currentRange: location.current,
                    original: try text(file.original ?? "", location.original),
                    replacement: try text(file.current, location.current))
            }
            return PullUpdateTopic(message: message, edits: edits)
        }
    }

    /// Keep evidence of server acceptance separate from the pending plan.
    /// Even after a restart, a lagging GitHub read cannot authorize a replay.
    func rememberPush(_ commit: String, defaults: UserDefaults = .standard) {
        defaults.set(commit, forKey: "LastAcceptedPush.v1." + publicationKey)
    }

    func pushAccepted(_ commit: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: "LastAcceptedPush.v1." + publicationKey) == commit
    }

    func clearTopics(_ commit: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: topicKey(commit))
    }
}
