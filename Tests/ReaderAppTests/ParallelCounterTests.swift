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

        func testSharedScheduleDoesNotConfuseProjectsUsingTheSameWindow() throws {
            let schedule = """
                Project | Environment | Release | Action (UTC) | Window (minutes) | Start (UTC)
                --- | --- | --- | --- | --- | ---
                Northwind | canary | 8.3 | 13:01 | 3 | 12:57
                Southwind | canary | 8.3 | 13:01 | 3 | 12:57
                """
            let snapshots = (0..<4).map { i in
                var texts = [
                    "north.md": policy(!i.isMultiple(of: 2)).replacingOccurrences(of: "Northwind", with: "'Northwind'"),
                    "south.md": policy(false).replacingOccurrences(of: "Northwind", with: "Southwind"),
                ]
                if i > 1 { texts["shift.md"] = schedule }
                return ParallelView(tree: String(i), blobs: texts, texts: texts)
            }
            let results = try ParallelDrill.findings(snapshots, changed: ["north.md", "shift.md"])
                .filter { $0.topic == "training" }
            XCTAssertEqual(results.count, 1)
            let result = try XCTUnwrap(results.first)
            XCTAssertEqual(result.status(confirmed: true), .combined)
            XCTAssertFalse(result.observations.flatMap(\.sources).contains { $0.text.contains("Southwind") })
        }

        func testScopeRequiresRealHeaderAndIsIndependentOfYAMLQuoting() throws {
            func training(_ overview: String) throws -> ParallelFinding? {
                let snapshots = (0..<4).map { i in
                    var texts = [
                        "guide.md": policy(!i.isMultiple(of: 2)).replacingOccurrences(
                            of: "project: Northwind\n", with: ""),
                        "intro.md": overview,
                    ]
                    if i > 1 { texts["shift.md"] = claim }
                    return ParallelView(tree: String(i), blobs: texts, texts: texts)
                }
                return try ParallelDrill.findings(snapshots, changed: ["guide.md", "shift.md"]).first {
                    $0.topic == "training"
                }
            }
            let header = "---\ntitle: 'Northwind'\nrelease: 8.3\n---\n\n# Northwind"
            XCTAssertEqual(try training(header)?.status(confirmed: true), .combined)
            let example = "~~~\n---\ntitle: Northwind\nrelease: \"8.3\"\n---\n# Northwind\n~~~"
            XCTAssertEqual(try training(example)?.status(confirmed: true), .unknown)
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

        func testFallbackDoesNotTreatExamplesAndPropertiesAsInstructions() throws {
            let rule = "Suspend every warehouse dispatch at "
            let views = (0..<4).map { i in
                var texts = [String: String]()
                if !i.isMultiple(of: 2) { texts["guide.md"] = rule + "08:00." }
                if i > 1 {
                    texts["notes.md"] = """
                        ---
                        description: \(rule)09:00.
                        ---
                        ~~~~markdown
                        ~~~
                        \(rule)09:30.
                        ~~~~
                        """
                }
                return ParallelView(tree: String(i), blobs: texts, texts: texts)
            }
            var partial = false
            let related = try ParallelTopics.candidates(
                views, changed: ["guide.md", "notes.md"], excluding: [], partial: &partial)
            XCTAssertTrue(related.isEmpty)
        }

        func testMovingAnExampleIntoInstructionsCountsAsAChange() throws {
            let policy = "Rangers should check the trail register before sunrise."
            let note = "Rangers should check the trail register after sunset."
            let views = (0..<4).map { i in
                let active = !i.isMultiple(of: 2)
                var texts = ["guide.md": active ? "# Procedure\n\n" + policy : "```text\n" + policy + "\n```"]
                if i > 1 { texts["notes.md"] = note }
                return ParallelView(tree: String(i), blobs: texts, texts: texts)
            }
            var partial = false
            let related = try ParallelTopics.candidates(
                views, changed: ["guide.md", "notes.md"], excluding: [], partial: &partial)
            let hit = try XCTUnwrap(related.first)
            XCTAssertEqual(hit.status(), .clarify)
            XCTAssertTrue(hit.observations[0].sources.isEmpty)
            XCTAssertEqual(hit.observations[1].sources.first?.line, 3)
            XCTAssertEqual(hit.observations[1].sources.first?.text, policy)
            XCTAssertEqual(hit.observations[2].sources.first?.text, note)
        }

        func testRemovedPassageIsStillShownAlongsideANewInstructionAtItsOwnRevision() throws {
            let removed = "Rangers should check the trail register before sunrise."
            let instruction = "Rangers should check the trail register after sunset."
            let views = (0..<4).map { i in
                var texts = [String: String]()
                if i.isMultiple(of: 2) { texts["register.md"] = removed }
                if i > 1 { texts["arrival.md"] = instruction }
                return ParallelView(tree: String(i), blobs: texts, texts: texts)
            }
            var partial = false
            let related = try ParallelTopics.candidates(
                views, changed: ["register.md", "arrival.md"], excluding: [], partial: &partial)
            let hit = try XCTUnwrap(related.first)
            XCTAssertEqual(hit.evidenceIndices, [0, 2])
            XCTAssertEqual(
                hit.evidenceIndices.flatMap { hit.observations[$0].sources.map(\.text) }, [removed, instruction])
            XCTAssertEqual(hit.status(), .clarify)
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
