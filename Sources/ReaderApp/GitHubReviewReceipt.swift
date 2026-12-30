import Foundation
import ReaderRendering

func handoffString(_ key: String) -> String { localized(key, table: "PullHandoff") }

/// A link to the last delivery of an individual copy during this run. This
/// is a navigation hint. Only a fresh GitHub read establishes current status.
struct GitHubReviewReceipt {
    static let changed = Notification.Name("GitHubReviewReceiptDidChange")
    enum State: String { case sent, pending, unconfirmed }

    let state: State
    let url: URL
    let number: Int
    var title: String { String(format: handoffString(state.rawValue), number) }

    @MainActor
    final class Session {
        static let shared = Session()
        private var entries = [String: (fingerprint: String, receipt: GitHubReviewReceipt)]()

        private func key(for item: CommentItem, root: URL) -> String? {
            guard let path = CheckpointFile.path(of: item.url, in: root) else { return nil }
            return ReviewEvidence.key([root.path, path, item.note.id.uuidString])
        }

        private func fingerprint(_ item: CommentItem) -> String? {
            var note = item.note
            note.resolved = false
            note.topic = nil
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard let data = try? encoder.encode(note) else { return nil }
            return PassageAnchor.fingerprint(String(decoding: data, as: UTF8.self))
        }

        func latest(for item: CommentItem, root: URL) -> GitHubReviewReceipt? {
            guard let key = key(for: item, root: root), let entry = entries[key],
                entry.fingerprint == fingerprint(item)
            else { return nil }
            return entry.receipt
        }

        func record(
            items: [CommentItem], sent: [ReviewDraft], root: URL, repository: String, number: Int,
            state: State, review: Int? = nil
        ) {
            guard number > 0, GitHubReviewClient.repository("https://github.com/" + repository) == repository
            else { return }
            var link = "https://github.com/\(repository)/pull/\(number)"
            if state == .pending {
                link += "/files"
            } else if state == .sent, let review, review > 0 {
                link += "#pullrequestreview-\(review)"
            }
            guard let url = URL(string: link) else { return }
            let receipt = GitHubReviewReceipt(state: state, url: url, number: number)
            let included = Set(sent.map { CommentItem.ID(url: $0.url, noteID: $0.id) })
            var changed = false
            for item in items where included.contains(item.id) {
                guard let key = key(for: item, root: root), let fingerprint = fingerprint(item) else { continue }
                entries[key] = (fingerprint, receipt)
                changed = true
            }
            if changed { NotificationCenter.default.post(name: GitHubReviewReceipt.changed, object: nil) }
        }
    }
}
