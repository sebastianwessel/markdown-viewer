import NaturalLanguage
import XCTest

@testable import ReaderApp

final class PassageEmbeddingsTests: XCTestCase {
    private let query =
        "The alarm fires after five consecutive complete minutes above two percent in the western region."
    private let german = "Die Fehlerquote im Westen liegt seit fünf Minuten über zwei Prozent."

    func testNumericAndBlankQueriesHaveNoSentenceModel() throws {
        for text in ["", "  ", "2%"] {
            let search = PassageEmbeddings(query: text)
            XCTAssertFalse(search.available)
            XCTAssertNil(try search.similarity(to: query))
        }
    }

    func testSimilarityUsesOneLanguageAndExactContent() throws {
        let english = PassageEmbeddings(query: query)
        guard NLEmbedding.sentenceEmbedding(for: .english) != nil else {
            XCTAssertFalse(english.available)
            return
        }
        XCTAssertTrue(english.available)
        XCTAssertEqual(try XCTUnwrap(english.similarity(to: query)), 1, accuracy: 1e-6)
        let changed = "The librarian chose a red cover for the new book on the shelf."
        let similarity = try XCTUnwrap(english.similarity(to: changed))
        XCTAssertTrue((0..<1).contains(similarity))
        XCTAssertEqual(try PassageEmbeddings(query: query).similarity(to: changed), similarity)
        XCTAssertNil(try english.similarity(to: german))
        XCTAssertNil(try english.similarity(to: ""))
        let other = PassageEmbeddings(query: german)
        if other.available {
            XCTAssertEqual(try XCTUnwrap(other.similarity(to: german)), 1, accuracy: 1e-6)
            XCTAssertNil(try other.similarity(to: query))
        }
    }

    private func project(_ source: String, with passages: [String]) throws -> AssistantRelatedContext {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let document = root.appendingPathComponent("questions.md")
        try Data(source.utf8).write(to: document)
        for (index, passage) in passages.enumerated() {
            try Data(passage.utf8).write(to: root.appendingPathComponent("rule-\(index).md"))
        }
        return AssistantRelatedContext(document: document, source: source, root: root, included: [document])
    }

    func testDiscoveryAndProjectSearchUseTheSameInjectedSimilarity() throws {
        let question = "Where are annual dues paid?"
        let answer = "Settle membership fees at reception."
        let context = try project(question, with: [answer, "Tennis courts close at sunset."])
        let provider = LocalEmbeddingProvider(
            sentenceSimilarity: { _ in { $0 == answer ? 1 : nil } }, wordDistances: { _ in nil })
        let index = try RelatedPassageIndex.scan(
            context, focus: question, forAssistant: false, embeddingProvider: provider)
        XCTAssertTrue(index.semantic)
        XCTAssertEqual(index.matches.map(\.quote), [answer])
        XCTAssertEqual(index.matches.first?.reason, .semantic)
        let search = try AssistantProjectSearch.scan(context, focus: question, embeddingProvider: provider)
        XCTAssertTrue(search.semantic)
        XCTAssertEqual(search.matches.filter(\.suggested).map(\.excerpt), [answer])
    }

    func testIsolatedChecklistLookupUsesTheInjectedProviderAndStaysManual() throws {
        let question = "Where are annual dues paid?"
        let answer = "Settle membership fees at reception."
        let source = "# Club\n\n- [ ] " + question + "\n- [ ] When does the pool close?"
        let context = try project(source, with: [answer, "Tennis courts close at sunset."])
        let provider = LocalEmbeddingProvider(
            sentenceSimilarity: { query in
                XCTAssertFalse(query.contains("pool"))
                return { query == question && $0 == answer ? 1 : 0 }
            }, wordDistances: { _ in nil })
        let index = try RelatedPassageIndex.scan(
            context, focus: question, focusRange: (source as NSString).range(of: question),
            forAssistant: false, includeAdditional: true, embeddingProvider: provider)
        XCTAssertEqual(index.matches.map(\.quote), [answer])
        XCTAssertFalse(try XCTUnwrap(index.matches.first).supportsTask)
    }

    func testUnavailableAndInvalidEmbeddingsKeepLocalLinks() throws {
        let focus = "Where are annual dues paid?"
        let answer = "Membership fees are collected at reception."
        let context = try project(focus + "\n\n[Office](rule-0.md)", with: [answer])
        let unavailable = LocalEmbeddingProvider(sentenceSimilarity: { _ in nil }, wordDistances: { _ in nil })
        let invalid = LocalEmbeddingProvider(sentenceSimilarity: { _ in { _ in .nan } }, wordDistances: { _ in nil })
        for provider in [unavailable, invalid] {
            let index = try RelatedPassageIndex.scan(
                context, focus: focus, forAssistant: false, embeddingProvider: provider)
            XCTAssertFalse(index.semantic)
            XCTAssertEqual(index.matches.first?.quote, answer)
            XCTAssertEqual(index.matches.first?.reason, .linked)
        }
    }

    func testDisabledLanguageToolsDoNotPrepareTheProvider() throws {
        let context = try project(query, with: [query])
        let provider = LocalEmbeddingProvider(
            sentenceSimilarity: { _ in
                XCTFail("Sentence model used during a lexical search")
                return nil
            },
            wordDistances: { _ in
                XCTFail("Word model used during a lexical search")
                return nil
            })
        let index = try RelatedPassageIndex.scan(
            context, focus: query, forAssistant: false, includeAdditional: true,
            useLanguageModels: false, embeddingProvider: provider)
        XCTAssertFalse(index.semantic)
        XCTAssertEqual(index.matches.first?.quote, query)
    }

    func testCancellationDuringScoringDiscardsTheResult() async throws {
        let provider = LocalEmbeddingProvider(
            sentenceSimilarity: { _ in
                { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return 1
                }
            }, wordDistances: { _ in nil })
        let search = PassageEmbeddings(query: query, provider: provider)
        let task = Task.detached { try search.similarity(to: "An eligible passage.") }
        do {
            _ = try await task.value
            XCTFail("A cancelled provider result must not affect ranking.")
        } catch is CancellationError {}
    }

    func testCancellationAppliesEvenForCachedPassages() async throws {
        let text = query
        let search = PassageEmbeddings(query: text)
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try search.similarity(to: text)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled searches cannot return cached hits.")
        } catch is CancellationError {}
    }

    func testConcurrentSearchesKeepTheirOwnLanguage() async throws {
        let text = query
        let translation = german
        let shared = PassageEmbeddings(query: text)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<12 {
                group.addTask {
                    let search = index.isMultiple(of: 2) ? shared : PassageEmbeddings(query: text)
                    XCTAssertNil(try search.similarity(to: translation))
                    if search.available {
                        XCTAssertEqual(try XCTUnwrap(search.similarity(to: text)), 1, accuracy: 1e-6)
                    }
                }
            }
            try await group.waitForAll()
        }
    }
}
