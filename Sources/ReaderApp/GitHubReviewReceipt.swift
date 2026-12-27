import Foundation
import ReaderRendering

func handoffString(_ key: String) -> String { localized(key, table: "PullHandoff") }

/// A local link to the last delivery of an individual copy. A receipt records
/// what GitHub confirmed at send time. It never changes the original's status.
/// Keep no comment, outgoing message, quote or file name in preferences.
struct GitHubReviewReceipt {
    static let changed = Notification.Name("GitHubReviewReceiptDidChange")
    enum State: String, Codable { case sent, pending, unconfirmed }

    private struct Delivery: Codable {
        let repository: String
        let number: Int
        let review: Int?
        let fingerprint: String
        let state: State
    }

    let state: State
    let url: URL
    let number: Int
    var title: String { String(format: handoffString(state.rawValue), number) }

    private static func key(for item: CommentItem, root: URL) -> String? {
        guard let path = CheckpointFile.path(of: item.url, in: root) else { return nil }
        return "ReviewDelivery.v1."
            + PassageAnchor.fingerprint(
                [root.path, path, item.note.id.uuidString].joined(separator: "\0"))
    }

    private static func fingerprint(_ item: CommentItem) -> String? {
        var note = item.note
        note.resolved = false
        note.topic = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(note) else { return nil }
        return PassageAnchor.fingerprint(String(decoding: data, as: UTF8.self))
    }

    static func latest(for item: CommentItem, root: URL, defaults: UserDefaults = .standard) -> Self? {
        guard let key = key(for: item, root: root), let data = defaults.data(forKey: key),
            let value = try? JSONDecoder().decode(Delivery.self, from: data),
            value.number > 0, value.fingerprint == fingerprint(item),
            GitHubReviewClient.repository("https://github.com/" + value.repository) == value.repository
        else { return nil }
        var link = "https://github.com/\(value.repository)/pull/\(value.number)"
        if value.state == .pending {
            link += "/files"
        } else if value.state == .sent, let review = value.review, review > 0 {
            link += "#pullrequestreview-\(review)"
        }
        guard let url = URL(string: link) else { return nil }
        return Self(state: value.state, url: url, number: value.number)
    }

    @MainActor static func record(
        items: [CommentItem], sent: [ReviewDraft], root: URL, repository: String, number: Int,
        state: State, review: Int? = nil, defaults: UserDefaults = .standard
    ) {
        let included = Set(sent.map { CommentItem.ID(url: $0.url, noteID: $0.id) })
        var changed = false
        for item in items where included.contains(item.id) {
            guard let key = key(for: item, root: root), let fingerprint = fingerprint(item) else { continue }
            let value = Delivery(
                repository: repository, number: number, review: review, fingerprint: fingerprint, state: state)
            guard let data = try? JSONEncoder().encode(value) else { continue }
            defaults.set(data, forKey: key)
            changed = true
        }
        if changed {
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }
}
