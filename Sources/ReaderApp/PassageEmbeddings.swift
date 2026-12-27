import Accelerate
import CryptoKit
import Foundation
import NaturalLanguage
import Synchronization

/// Discovery may inspect private text before any sharing decision. Providers
/// run entirely on device, with no network, downloads or persistent text storage.
/// A missing capability or unsupported passage leaves lexical ranking intact.
struct LocalEmbeddingProvider: Sendable {
    typealias Similarity = @Sendable (String) -> Double?

    /// Word distances are optional and used synchronously within one tie-break pass.
    struct WordDistances {
        let contains: (String) -> Bool
        let distance: (String, String) -> Double
    }

    let sentenceSimilarity: @Sendable (String) -> Similarity?
    let wordDistances: @Sendable (NLLanguage) -> WordDistances?

    static let apple = Self(
        sentenceSimilarity: { AppleSentenceEmbeddings.similarity(for: $0) },
        wordDistances: { language in
            guard !Task.isCancelled, let model = NLEmbedding.wordEmbedding(for: language) else { return nil }
            return WordDistances(
                contains: { model.contains($0) },
                distance: { model.distance(between: $0, and: $1) })
        })
}

/// A query is prepared once. Do not retain the provider or expose vectors to ranking.
struct PassageEmbeddings: Sendable {
    private let score: LocalEmbeddingProvider.Similarity?
    var available: Bool { score != nil }

    init(query text: String, provider: LocalEmbeddingProvider = .apple) {
        score = Task.isCancelled ? nil : provider.sentenceSimilarity(text)
    }

    func similarity(to passage: String) throws -> Double? {
        try Task.checkCancellation()
        let similarity = score?(passage)
        try Task.checkCancellation()
        guard let similarity, similarity.isFinite else { return nil }
        return max(0, min(1, similarity))
    }
}

private enum AppleSentenceEmbeddings {
    static func similarity(for text: String) -> LocalEmbeddingProvider.Similarity? {
        guard text.contains(where: \.isLetter),
            let language = NLLanguageRecognizer.dominantLanguage(for: text),
            let embedding = NLEmbedding.sentenceEmbedding(for: language),
            let query = vector(for: text, using: embedding, detected: language)
        else { return nil }
        // Never use the same NLEmbedding concurrently. Separate searches can
        // still run in parallel, including cache misses in different windows.
        let model = Mutex(embedding)
        return { passage in
            let candidate = model.withLock { vector(for: passage, using: $0) }
            guard let candidate, candidate.count == query.count else { return nil }
            return vDSP.dot(query, candidate)
        }
    }

    /// Cache normalized vectors only. An edit, different model revision or
    /// different language cannot reuse the previous vector for this snippet.
    private struct Key: Hashable {
        let language: NLLanguage
        let revision: Int
        let digest: SHA256.Digest
    }

    private struct Cache {
        var entries: [Key: [Double]] = [:]
        var order: [Key] = []
        var oldest = 0

        mutating func insert(_ vector: [Double], for key: Key) {
            guard entries[key] == nil else { return }
            if order.count < 2048 {
                order.append(key)
            } else {
                entries.removeValue(forKey: order[oldest])
                order[oldest] = key
                oldest = (oldest + 1) % order.count
            }
            entries[key] = vector
        }
    }

    private static let cache = Mutex(Cache())

    private static func vector(for text: String, using model: NLEmbedding, detected: NLLanguage? = nil) -> [Double]? {
        guard let language = model.language, !Task.isCancelled else { return nil }
        let key = Key(language: language, revision: model.revision, digest: SHA256.hash(data: Data(text.utf8)))
        if let hit = cache.withLock({ $0.entries[key] }) { return hit }
        guard (detected ?? NLLanguageRecognizer.dominantLanguage(for: text)) == language,
            let vector = model.vector(for: text), vector.count == model.dimension
        else { return nil }
        let norm = sqrt(vDSP.sumOfSquares(vector))
        guard norm.isFinite, norm > 0 else { return nil }
        let unit = vDSP.divide(vector, norm)
        cache.withLock { $0.insert(unit, for: key) }
        return unit
    }
}
