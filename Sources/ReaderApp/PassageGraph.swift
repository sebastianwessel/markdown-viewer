import Foundation
import NaturalLanguage

/// A temporary neighborhood of the selected passage, scoped to one admitted inventory.
/// Edges mean “both sources mention this literal”, never “these policies agree”.
struct PassageGraph {
    struct Edge: Sendable {
        let literal: String
        let weight: Int
        let identifier: Bool
    }

    private struct Node {
        let focused: Bool
        let name: Bool
        var documents = Set<URL>()
    }

    var hasAnchors: Bool { !nodes.isEmpty }

    private var nodes = [String: Node]()
    private let names: [String]
    private var links = [URL: [Int: [String]]]()

    init(subject: String, context: String, section: String, useLanguageModels: Bool = true) {
        let scope = String(context.prefix(4096))
        names = Self.entities(scope, useLanguageModels: useLanguageModels)
        for literal in PassageFacts.extract(String(section.prefix(6144))) {
            nodes[literal] = Node(focused: false, name: false)
        }
        for literal in PassageFacts.extract(scope) + names {
            nodes[literal] = Node(focused: false, name: names.contains(literal))
        }
        for literal in PassageFacts.extract(String(subject.prefix(4096))) {
            nodes[literal] = Node(focused: true, name: false)
        }
    }

    /// Keep a bounded set of names only when the original text supplies a
    /// multiword anchor. A lone capitalized command is too often a false positive.
    private static func entities(_ text: String, useLanguageModels: Bool) -> [String] {
        guard !text.isEmpty, !Task.isCancelled else { return [] }
        var found = [String]()
        if useLanguageModels, let language = NLLanguageRecognizer.dominantLanguage(for: text),
            NLTagger.availableTagSchemes(for: .word, language: language).contains(.nameType)
        {
            let tagger = NLTagger(tagSchemes: [.nameType])
            tagger.string = text
            tagger.enumerateTags(
                in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                options: [.joinNames, .omitWhitespace, .omitPunctuation]
            ) { tag, span in
                let value = text[span]
                if let tag, [.personalName, .placeName, .organizationName].contains(tag),
                    value.count <= 64, value.contains(" ")
                {
                    found.append(String(value))
                }
                return found.count < 12 && !Task.isCancelled
            }
        }
        // Project-specific names (e.g. fictional places) need not be in the system model.
        for match in text.matches(of: #/\b\p{Lu}\p{Ll}{2,}(?: +\p{Lu}\p{Ll}{2,}){1,3}\b/#) {
            let value = String(match.0)
            if value.count <= 64 && !found.contains(value) { found.append(value) }
            if found.count >= 12 { break }
        }
        return found
    }

    mutating func index(file: URL, offset: Int, text: String, facts: [String]) {
        guard !nodes.isEmpty else { return }
        let shared = facts.filter { nodes[$0] != nil } + names.filter { text.contains($0) }
        guard !shared.isEmpty else { return }
        for literal in shared { nodes[literal]?.documents.insert(file) }
        links[file, default: [:]][offset] = shared
    }

    func connection(file: URL, offset: Int) -> Edge? {
        guard let shared = links[file]?[offset] else { return nil }
        var best: Edge?
        for literal in shared {
            guard let node = nodes[literal] else { continue }
            let identifier = literal.contains("_") || (literal.contains("-") && literal.contains(where: \.isUppercase))
            let specificity = identifier ? 8 : node.name ? 4 : 2
            let rarity = node.documents.count <= 3 ? 2 : 0
            let weight = specificity + rarity + (node.focused ? 3 : 0)
            if weight > (best?.weight ?? 0) {
                best = Edge(literal: literal, weight: weight, identifier: identifier && node.focused)
            }
        }
        return best
    }
}
