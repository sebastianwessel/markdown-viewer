import Foundation

/// Produce exactly the ID-to-text object accepted by Import Responses. The
/// caller chooses where to save it. Preparing a reply performs no file I/O.
struct ReviewResponse: Equatable {
    enum Kind: String, CaseIterable {
        case evidence, question
    }

    struct Invalid: LocalizedError {
        var errorDescription: String? {
            "Use a shared request ID, evidence or question, and nonempty text. The JSON must fit in 1 MiB."
        }
    }

    let json: String

    init(id: String, kind: String, text: String, allowed: Set<UUID>? = nil) throws {
        let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = UUID(uuidString: id), allowed?.contains(id) ?? true, let kind = Kind(rawValue: kind),
            !reply.isEmpty, reply.utf8.count <= 1_048_576
        else { throw Invalid() }
        let heading = kind == .evidence ? "Evidence" : "Clarification requested"
        let data = try JSONEncoder().encode([id.uuidString: heading + "\n" + reply])
        guard data.count < 1_048_576 else { throw Invalid() }
        json = String(decoding: data, as: UTF8.self)
    }

    /// ReviewDraft.markdown places an unquoted ID directly after each request
    /// heading. Ignore IDs embedded in examples, block quotes or plain prose.
    static func sharedIDs(in feedback: String) -> Set<UUID> {
        var ids = Set<UUID>()
        var afterHeading = false
        for line in feedback.split(separator: "\n", omittingEmptySubsequences: false) {
            if afterHeading, line.hasPrefix("ID: "), let id = UUID(uuidString: String(line.dropFirst(4))) {
                ids.insert(id)
            }
            afterHeading =
                line.hasPrefix("## Question · ") || line.hasPrefix("## Change · ")
                || line.hasPrefix("## Preserve · ")
        }
        return ids
    }
}
