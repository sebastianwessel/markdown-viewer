#if !APP_STORE
    import Foundation
    import XCTest
    @testable import ReaderApp

    final class ParallelCounterTests: XCTestCase {
        private func policy(_ inclusive: Bool) -> String {
            #"""
            ---
            project: Northwind
            release: 8.3
            ---
            ## Queue failover

            Fail over after 3 consecutive minutes \#(inclusive ? "≥" : ">") 15% for canary.
            $$
            \min_{j=s-2}^{s}\frac{x_j}{y_j} \#(inclusive ? ">=" : ">") 0.15
            $$

            Errors | Total | Start (UTC)
            ---: | ---: | :---
            3 | 20 | 12:57
            4 | 20 | 12:58
            4 | 20 | 12:59
            4 | 20 | 13:00

            Fail over at \#(inclusive ? "13:00" : "13:01") UTC.
            """#
        }

        private let claim =
            "For Northwind 8.3 canary simulation from 12:57 UTC, fail over at 13:01 UTC after 3 full minutes."

        private func checks(_ modified: String, peer: String? = nil) throws -> [ParallelFinding] {
            let snapshots = (0..<4).map { i in
                var texts = ["guide.md": i.isMultiple(of: 2) ? policy(false) : modified]
                if i > 1 { texts["shift.md"] = peer ?? claim }
                return ParallelView(tree: String(i), blobs: texts.mapValues { _ in String(i) }, texts: texts)
            }
            return try ParallelDrill.findings(snapshots, changed: ["guide.md", "shift.md"])
        }

        func testReorderedCountersVariableWindowAndHourBoundary() throws {
            let result = try XCTUnwrap(try checks(policy(true)).first { $0.topic == "training" })
            XCTAssertEqual(result.status(), .clarify)
            XCTAssertEqual(result.status(confirmed: true), .combined)
            XCTAssertEqual(result.observations.map(\.test), [.absent, .absent, .agrees, .disagrees])
            XCTAssertEqual(result.observations.last?.expected, "13:00 UTC")
            XCTAssertEqual(result.observations.last?.given, "13:01 UTC")
            XCTAssertTrue(result.observations[3].sources.contains { $0.text.contains("Errors | Total | Start") })
        }

        func testStructuredSchedulePreservesScopeAndUnits() throws {
            let schedule = """
                Project | Environment | Release | Action (UTC) | Window (minutes) | Start (UTC)
                --- | --- | --- | --- | --- | ---
                Northwind | canary | 8.3 | 13:01 | 3 | 12:57
                """
            let finding = try XCTUnwrap(try checks(policy(true), peer: schedule).first { $0.topic == "training" })
            XCTAssertEqual(finding.status(), .clarify)
            XCTAssertEqual(finding.status(confirmed: true), .combined)
            XCTAssertEqual(finding.observations.last?.expected, "13:00 UTC")
            for (from, to) in [("minutes", "seconds"), ("Action (UTC)", "Start (UTC)"), ("canary", "staging")] {
                let rows = try checks(policy(true), peer: schedule.replacingOccurrences(of: from, with: to))
                XCTAssertFalse(rows.contains { $0.topic == "training" })
            }
        }

        func testNoCombinedFindingFromAmbiguityGapsAndInvalidCounters() throws {
            for (from, to) in [
                ("Fail over after", "Do not fail over after"),
                ("3 | 20", "3 | 0"), ("3 | 20", "21 | 20"), ("12:58", "12:59"),
                ("3 | 20", "3 | 9223372036854775807"), ("Total", "Errors"),
                ("3 consecutive", "3 cumulative"), ("s-2", "s-3"), ("15%", "15 ms"),
                ("13:00 UTC.", "13:00 UTC.\nRoll back at 12:59 UTC."),
            ] {
                let findings = try checks(policy(true).replacingOccurrences(of: from, with: to))
                XCTAssertFalse(findings.contains { $0.status(confirmed: true) == .combined }, from)
            }
            for other in ["8.4", "8.3 preview", "8.30"] {
                let findings = try checks(policy(true), peer: claim.replacingOccurrences(of: "8.3", with: other))
                XCTAssertFalse(findings.contains { $0.topic == "training" })
            }
            let fenced = try checks(policy(true), peer: "~~~example\n" + claim + "\n~~~")
            XCTAssertFalse(fenced.contains { $0.topic == "training" })
        }

        func testUnsupportedExercisesCanStillSurfaceAsRelatedWording() throws {
            let phrase = "West warehouse routing exercise starting at "
            let views = (0..<4).map { i in
                var texts = [String: String]()
                if !i.isMultiple(of: 2) { texts["guide.md"] = phrase + "08:00." }
                if i > 1 { texts["notes.md"] = phrase + "09:00." }
                return ParallelView(tree: String(i), blobs: texts, texts: texts)
            }
            var partial = false
            let related = try ParallelTopics.candidates(
                views, changed: ["guide.md", "notes.md"], excluding: [], partial: &partial)
            XCTAssertEqual(related.first?.topic, "related")
            XCTAssertEqual(related.first?.status(), .clarify)
        }
    }
#endif
