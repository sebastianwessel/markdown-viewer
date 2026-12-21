import Foundation
import FoundationModels
import ReaderRendering

func replyString(_ key: String) -> String {
    localized(key, table: "AssistantReply")
}

/// The user chooses a finding and types the answer. Keep the question out
/// of the editor and undo history. This context lasts for just one request.
struct AssistantReply: Sendable {
    let question: String
    let passage: String?
    let canEdit: Bool
    let fileNumber: Int?

    init?(_ item: AssistantFindings.Item, source: String, canEdit: Bool, project: AssistantProject? = nil) {
        guard item.kind == .question || item.check != nil else { return nil }
        question = item.check?.question ?? item.text
        guard !question.isEmpty, question.utf8.count <= 4096 else { return nil }
        if let location = item.evidence.first {
            guard let span = Range(location.sourceRange, in: source),
                source[span].utf8.elementsEqual(location.quote.utf8)
            else { return nil }
            passage = location.quote
            if let project {
                guard project.source.utf8.elementsEqual(source.utf8),
                    let index = project.files.firstIndex(where: {
                        NSIntersectionRange($0.range, location.sourceRange) == location.sourceRange
                    })
                else { return nil }
                fileNumber = index + 1
            } else {
                // Include Files always appends to the document that owns this question.
                fileNumber = canEdit ? 1 : nil
            }
        } else {
            passage = nil
            fileNumber = nil
        }
        self.canEdit = canEdit
    }

    func message(_ answer: String) -> String { question + "\n\n" + answer }

    func prompt(answer: String, source: String, contentOnly: Bool = false) -> String {
        var parts = contentOnly ? [] : [replyString(canEdit ? "propose" : "discuss")]
        if let fileNumber { parts.append(String(format: replyString("origin"), fileNumber)) }
        parts.append(replyString("question") + "\n" + question)
        if let passage, passage != question { parts.append(replyString("passage") + "\n" + passage) }
        parts.append(replyString("answer") + "\n" + answer)
        parts.append(replyString("source") + "\n" + source)
        return parts.joined(separator: "\n\n")
    }

    struct Response: Codable {
        let summary: String
        let changes: [Change]

        struct Change: Codable {
            let file: Int
            let before: String
            let after: String
            let reason: String
        }
    }

    enum Failure: Error { case unreadable }

    /// The provider cannot choose a path, offset or command. An ordinal
    /// identifies a user-approved snapshot. Resolve each quote in that file,
    /// so the same instruction can safely occur in different documents.
    func review(_ output: String, answer: String, source: String, project: AssistantProject?) throws
        -> (turn: AssistantConversation.Turn, partial: Bool)
    {
        guard canEdit, output.utf8.count <= 256 * 1024, project?.source.utf8.elementsEqual(source.utf8) != false
        else { throw Failure.unreadable }
        var json = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```"), json.hasSuffix("```"), let start = json.firstIndex(of: "\n") {
            json = String(json[start...].dropLast(3))
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: Data(json.utf8)) else {
            throw Failure.unreadable
        }
        let text = source as NSString
        let files = project?.files.map(\.range) ?? [NSRange(location: 0, length: text.length)]
        let summary = String(response.summary.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(360))
        let fallback = replyString(response.changes.isEmpty ? "noChanges" : "review")
        var body = summary.isEmpty ? fallback : summary
        var evidence = [AssistantEvidence]()
        var proposals = [Int: String]()
        for change in response.changes.prefix(24) {
            guard change.file > 0, change.file <= files.count,
                !change.before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !change.after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                change.before.utf8.count <= 4096, change.after.utf8.count <= 4096,
                !change.before.utf8.elementsEqual(change.after.utf8),
                !change.after.contains("\0"), !change.reason.isEmpty, change.reason.utf8.count <= 512,
                !change.reason.contains(where: \.isNewline)
            else { continue }
            let file = files[change.file - 1]
            let excerpt = text.substring(with: file) as NSString
            guard let match = excerpt.uniqueRange(of: change.before) else { continue }
            let range = NSRange(location: file.location + match.location, length: match.length)
            guard Range(range, in: source) != nil,
                !evidence.contains(where: { NSIntersectionRange($0.sourceRange, range).length > 0 })
            else { continue }
            let number = evidence.count + 1
            body += "\n" + change.reason + " "
            let marker = "[\(number)]"
            let location = NSRange(location: body.utf16.count, length: marker.utf16.count)
            body += marker
            evidence.append(
                AssistantEvidence(number: number, quote: change.before, sourceRange: range, markerRange: location))
            proposals[number] = change.after
        }
        let partial = evidence.count != response.changes.count
        if evidence.isEmpty { body = partial ? replyString("unverified") : body }
        let turn = AssistantConversation.Turn(
            question: message(answer), answer: body, evidence: evidence, proposals: proposals)
        return (turn, partial)
    }
}

extension AppleAssistant {
    @available(macOS 26, *)
    @Generable
    struct ProposedEdit {
        @Guide(description: "The supplied file number, starting at 1. Use 1 for a single document.")
        var file: Int
        @Guide(description: "Copy the exact unique Markdown passage from that file, without surrounding quotes.")
        var before: String
        @Guide(description: "The proposed replacement based on the user's answer. Preserve surrounding formatting.")
        var after: String
        @Guide(description: "One brief reason for changing this passage.")
        var reason: String
    }

    @available(macOS 26, *)
    @Generable
    struct ProposedEdits {
        @Guide(description: "One sentence about the proposed changes or why there are none.")
        var summary: String
        @Guide(description: "A proposal for each affected passage in the supplied files.", .maximumCount(24))
        var changes: [ProposedEdit]
    }

    static func propose(_ prompt: String) async throws -> String {
        guard #available(macOS 26, *) else { throw Failure.unavailable }
        return try await request(prompt, availability: availability()) { text in
            let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
            let edits = try await session.respond(to: text, generating: ProposedEdits.self).content
            let response = AssistantReply.Response(
                summary: edits.summary,
                changes: edits.changes.map {
                    .init(file: $0.file, before: $0.before, after: $0.after, reason: $0.reason)
                })
            return String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
        }
    }
}
