#if !APP_STORE
    import XCTest

    @testable import ReaderApp

    final class MergeSelectionTests: XCTestCase {
        func testSelectionUsesExactPRLineAndOneRegionOnly() throws {
            let path = "operations/rollback.md"
            let proposal = "Switch at 🕑.\r\nWhen the rate is at least 2%.\r\n"
            let source = "\u{feff}# 😃\r\nDo not switch at 🕑.\r\n" + proposal + "Explain the result."
            let conflict = MergeConflict(
                id: "region", path: path, original: "When above 2%.", proposed: proposal,
                team: "When strictly above 2%.", originalLine: 3, line: 3, teamLine: 3)
            func match(
                _ passage: String, at file: String = "operations/rollback.md", text: String? = nil,
                duplicate: Bool = false
            ) -> String? {
                MergeSelection.conflict(
                    duplicate ? [conflict, conflict] : [conflict], path: file, source: text ?? source,
                    selection: (source as NSString).range(of: passage))?.id
            }
            XCTAssertEqual(match("at least 2%"), conflict.id)
            XCTAssertEqual(match("Switch at 🕑."), conflict.id)
            XCTAssertNil(match("switch at 🕑."))
            XCTAssertNil(match("at least 2%", at: "operations/rollout.md"))
            XCTAssertNil(match("at least 2%", text: source.replacingOccurrences(of: "2%", with: "3%")))
            XCTAssertNil(match("at least 2%", duplicate: true))
            XCTAssertNil(match("at least 2%.\r\nExplain"))
        }
    }
#endif
