import XCTest

@testable import ReaderApp

final class LocalEvidenceRecoveryTests: XCTestCase {
    private let sources = ["Price includes delivery.", "The envelope is sealed."]

    func testReadsWholeFencedResponseAndKeepsSpecificUnknown() throws {
        let reply = #"""
            ```yaml
            parts:
              - detail: "Que comprend l’offre ?"
                evidence: [S2, S1]
                answer: "L’offre \"courrier\" comprend une enveloppe scellée et la livraison."

              - detail: 'Qui s''en charge ?'
                evidence: []
                answer: ""
            ```
            """#
        let result = try LocalEvidenceReasoner.recover(
            reply.replacingOccurrences(of: "\n", with: "\r\n"), passages: sources)
        XCTAssertThrowsError(try LocalEvidenceReasoner.recover(reply, passages: sources, explainsSelection: true))
        XCTAssertFalse(result.rejected)
        XCTAssertEqual(
            result.points,
            [
                .init(
                    detail: "Que comprend l’offre ?", sources: [2, 1],
                    answer: "L’offre \"courrier\" comprend une enveloppe scellée et la livraison."),
                .init(detail: "Qui s'en charge ?", sources: [], answer: ""),
            ])
    }

    func testBareTemplateKeepsSourceNumbersAndChecksQuantities() throws {
        let raw = """
            parts:
              - detail: どのように梱包するか？
                evidence: [S2]
                answer: 封筒を封印する。
            """
        let reply = try LocalEvidenceReasoner.recover(raw, passages: sources)
        XCTAssertEqual(reply.points, [.init(detail: "どのように梱包するか？", sources: [2], answer: "封筒を封印する。")])
        let altered = raw.replacingOccurrences(of: "封筒を封印する。", with: "Delivery costs 850 euros.")
        let result = try LocalEvidenceReasoner.recover(altered, passages: sources)
        XCTAssertTrue(result.rejected)
        XCTAssertTrue(result.points.isEmpty)
    }

    func testRejectsBrokenEnvelopesAndFabricatedSourcesWithoutSalvagingAPrefix() {
        let raw = "parts:\n  - detail: Delivery?\n    evidence: [S1]\n    answer: Included"
        let badAnswers = [
            "!custom value", "&a value", "*a", "|", ">-", "value # note", "answer: nested",
            "value [S3]", "'unterminated", "'a' 'b'", "\"quoted\" extra", "\"ok\\nnew key\"",
            "\"\\u0000\"", "\"```yaml\"", "value\tbad", "~", "null", "\"\\u202e\"",
        ]
        let badIDs = ["[S0]", "[S3]", "[S01]", "[S1,]", "[S1, S1]", "[]", "S1", "[S1] # extra", "[S1, *a]"]
        let invalid =
            [
                "", "parts:", "prefix\n" + raw, raw + "\n...", raw + "\n    answer: again",
                raw + "\n  - detail: another",
                "```yaml\n" + raw, "```json\n" + raw + "\n```", raw + "\n" + raw,
                raw.replacingOccurrences(of: "Delivery?", with: "\"\\u005bS3\\u005d\""),
                raw.replacingOccurrences(of: "Included", with: "\"\""),
            ] + badIDs.map { raw.replacingOccurrences(of: "[S1]", with: $0) }
            + badAnswers.map { raw.replacingOccurrences(of: "Included", with: $0) }
        for output in invalid {
            XCTAssertThrowsError(try LocalEvidenceReasoner.recover(output, passages: sources), output)
        }
    }
}
