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
