import Accelerate
import CryptoKit
import Foundation
import NaturalLanguage
import Synchronization

/// One query against one installed Natural Language sentence model. A miss
/// leaves the caller's link and term evidence intact. No assets are requested.
final class PassageEmbeddings: Sendable {
    private let model: Mutex<NLEmbedding?>
    private let query: [Double]?
    var available: Bool { query != nil }

    init(query text: String) {
        guard !Task.isCancelled, text.contains(where: \.isLetter),
            let language = NLLanguageRecognizer.dominantLanguage(for: text),
            let embedding = NLEmbedding.sentenceEmbedding(for: language)
        else {
            query = nil
            model = Mutex(nil)
            return
        }
        query = Self.vector(for: text, using: embedding, detected: language)
        model = Mutex(embedding)
    }

    func similarity(to passage: String) throws -> Double? {
        try Task.checkCancellation()
        guard let query else { return nil }
        // Never use the same NLEmbedding concurrently. Separate searches can
        // still run in parallel, including cache misses in different windows.
        let candidate = try model.withLock { model -> [Double]? in
            try Task.checkCancellation()
            return model.flatMap { Self.vector(for: passage, using: $0) }
        }
        try Task.checkCancellation()
        guard let candidate, candidate.count == query.count else { return nil }
        return max(0, min(1, vDSP.dot(query, candidate)))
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
