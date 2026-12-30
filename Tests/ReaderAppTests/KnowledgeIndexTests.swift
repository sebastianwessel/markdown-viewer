import Foundation
import XCTest

@testable import ReaderApp

final class KnowledgeIndexTests: XCTestCase {
    private func folder(_ files: [String: String] = [:]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return root
    }

    func testGitHubSpellingOfAHeadingLinkIsNotReportedAsMissing() throws {
        let root = try folder([
            "guide.md": """
            # Guide

            [fees](rules.md#fees--refunds)
            [gone](rules.md#fees--returns)
            """,
            "rules.md": "# Rules\n\n## Fees & Refunds\n\nRefunds take five days.",
        ])
        let index = try KnowledgeIndex.scan(root: root)
        let missing = index.issues.filter { $0.kind == .missingHeading }
        XCTAssertEqual(missing.count, 1)
        XCTAssertEqual(missing.first?.source.quote.contains("fees--returns"), true)
    }

    func testReconcileLinksAndFragmentsWithoutOpeningUntrustedPaths() throws {
        let root = try folder([
            "entrée.md": """
            # Atelier
            🍀 [détail](réglages.md#heure)
            [absent](missing.md)
            [cible](#absent)
            [autre](../autre.md)
            [exclu](vendor/absent.md)
            [nuage](redirection.md)
            [extérieur](https://external.invalid/livre.md)
            `[littéral](code.md)`
            [[Cible]]
            """,
            "réglages.md": "# Activité",
            "a/Cible.md": "Version A", "b/Cible.md": "Version B", "vendor/ignored.md": "Test",
        ])
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("redirection.md"),
            withDestinationURL: root.appendingPathComponent("réglages.md"))
        let index = try KnowledgeIndex.scan(root: root)
        XCTAssertEqual(index.coverage.checked, 4)
        XCTAssertFalse(index.coverage.partial)
        XCTAssertEqual(index.issues.filter { $0.kind == .missingLink }.map(\.title), ["missing.md"])
        XCTAssertEqual(index.issues.filter { $0.kind == .missingHeading }.count, 2)
        XCTAssertEqual(index.issues.first { $0.kind == .ambiguous }?.related.count, 2)
        try Data("# Heure".utf8).write(to: root.appendingPathComponent("réglages.md"))
        try Data("Hello".utf8).write(to: root.appendingPathComponent("missing.md"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("b/Cible.md"))
        let next = try KnowledgeIndex.scan(root: root, previous: index)
        XCTAssertEqual(next.issues.map(\.title), ["#absent"])
        XCTAssertEqual(next.issues.first?.id, index.issues.first { $0.title == "#absent" }?.id)
    }

    func testOverlappingGroupsAndTaskPathsKeepSourceRangesAndScope() throws {
        let root = try folder([
            "plant.md": """
            # Instalación
            - [ ] ¿Quién verifica el filtro de retorno?
              - [Manual](manual.md#válvula)
            - [x] Descargar
            ```
            - [ ] No inferir esta tarea
            ```

            Garantizar la presión de retorno mediante el regulador de presión a 400 kPa.

            Garantizar la presión de retorno mediante el regulador de presión a 500 kPa.
            """,
            "manual.md": """
            # Válvula
            Operadores prueban el filtro de retorno después del mantenimiento.
            """,
            "notices.md": """
            No modificar CALIBRATION_MIN sin autorización.
            """,
            "meter.md": "Las lecturas de CALIBRATION_MIN también requieren certificación independiente.",
            "station.md": "Installed wet weather barriers close before the first bus arrives.",
            "poster.md": "Installed wet weather barriers close before the first bus arrives.",
            "index.md": "[Uno](plant.md) [Dos](manual.md) [Tres](station.md) [Cuatro](meter.md)",
        ])
        let first = try KnowledgeIndex.scan(root: root)
        let tasks = first.issues.filter { $0.kind == .task }
        XCTAssertEqual(tasks.count, 1)
        XCTAssertTrue(tasks.first?.related.contains { $0.quote == "# Válvula" } == true)
        let pair = try XCTUnwrap(first.issues.first { $0.kind == .changedCopy })
        XCTAssertEqual(pair.source.url, pair.related.first?.url)
        XCTAssertTrue(pair.source.quote.contains("400"))
        XCTAssertTrue(pair.related.first?.quote.contains("500") == true)
        XCTAssertTrue(first.issues.contains { $0.kind == .repeated })
        let topic = try XCTUnwrap(
            first.issues.first { $0.kind == .topic && $0.source.quote.contains("CALIBRATION_MIN") })
        XCTAssertEqual(topic.related.count, 1)
        XCTAssertFalse(first.issues.contains { $0.source.url.lastPathComponent == "index.md" })
        for item in first.issues {
            for passage in [item.source] + item.related {
                let text = try String(contentsOf: passage.url, encoding: .utf8)
                XCTAssertEqual((text as NSString).substring(with: passage.range), passage.quote)
            }
        }
        try Data("Please measure CALIBRATION_MIN using a certified scale.".utf8)
            .write(to: root.appendingPathComponent("updated.md"))
        let next = try KnowledgeIndex.scan(root: root, previous: first)
        let updated = try XCTUnwrap(next.issues.first { $0.id == topic.id })
        XCTAssertEqual(updated.related.count, 2)
        XCTAssertNotEqual(updated.fingerprint, topic.fingerprint)
    }

    func testContentFailureDoesNotHideVerifiedMissingLinkAndImpactPromotesDraft() throws {
        let body = "The maximum AIR_PRESSURE is set at the station."
        let root = try folder([
            "in.md":
                "Read AIR_PRESSURE.\n\n[reference](missing.md)\n[empty](invalid.md)\n[file](large.md)\n[unverified](unknown/no.md)",
            "d.md": "---\nstatus: draft\n---\n\n" + body,
            "a.md": "---\nstatus: approved\n---\n\n" + body,
            "invalid.md": "A\0B",
            "large.md": String(repeating: "W", count: 512 * 1024 + 1),
        ])
        let first = try KnowledgeIndex.scan(root: root)
        XCTAssertTrue(first.coverage.partial)
        XCTAssertEqual(first.coverage.unavailable, 2)
        XCTAssertEqual(first.issues.filter { $0.kind == .missingLink }.map(\.title), ["missing.md"])
        let stopped = try RelatedPassageInventory.scan(root: root, limit: 1)
        XCTAssertTrue(stopped.coverage.limited)
        XCTAssertFalse(stopped.confirmsMissing("missing.md"))
        let file = root.appendingPathComponent("in.md")
        let source = try String(contentsOf: file, encoding: .utf8)
        let regular = try RelatedPassageIndex.scan(root: root, document: file, source: source, focus: "AIR_PRESSURE")
        let impact = try RelatedPassageIndex.scan(
            root: root, document: file, source: source, focus: "AIR_PRESSURE", impact: true)
        XCTAssertEqual(regular.matches.first?.url.lastPathComponent, "a.md")
        XCTAssertEqual(impact.matches.first?.url.lastPathComponent, "d.md")
    }

    func testExplicitSameFileEvidenceAndSeedValidation() throws {
        let quote = "Choose DELTA_FORCE."
        let body = "# Départ\n\n" + quote + "\n\n# Retour\n\nLa force DELTA_FORCE est en newtons."
        let root = try folder(["home.md": body, "extra.md": "Conseil de prudence uniquement."])
        let url = root.appendingPathComponent("home.md")
        let selection = (body as NSString).range(of: quote)
        let result = try RelatedPassageIndex.scan(
            root: root, document: url, source: body, focus: quote,
            focusRange: selection, includeAdditional: true, includeOrigin: true)
        let neighbor = try XCTUnwrap(result.matches.first { $0.url == url })
        XCTAssertEqual(neighbor.heading, "Retour")
        let original = result.selection(in: url, range: selection, text: quote, bytes: Data(body.utf8))
        let rows = result.including([neighbor, original, neighbor]).matches
        XCTAssertEqual(rows.filter { $0.url == url }.count, 1)
        XCTAssertEqual(rows.first?.quote, neighbor.quote)
        XCTAssertTrue(RelatedPassageIndex.suggestedRows(in: [original, neighbor]).isEmpty)
        let extra = root.appendingPathComponent("extra.md")
        let bytes = try Data(contentsOf: extra)
        let passage = RelatedPassage(
            url: extra, bytes: bytes, range: NSRange(0..<7),
            quote: "Conseil", heading: nil, metadata: "", reason: .possible, score: 0)
        XCTAssertEqual(result.including([passage]).matches.first?.quote, "Conseil")
        try Data("Changed on disk".utf8).write(to: extra)
        XCTAssertFalse(result.including([passage]).matches.contains { $0.quote == "Conseil" })
    }

    func testTechnicalReferenceKeepsTheTableHeaderAndDoesNotMakeAnExampleTask() throws {
        let root = try folder([
            "device.md": "| Paramètre | Durée (min) |\n| --- | --- |\n| FAN_CYCLE | 45 |",
            "config.md": "# Beispiel\n\n```yaml\nFAN_CYCLE: 12\n- [ ] Do not index as a task\n```",
        ])
        let result = try KnowledgeIndex.scan(root: root)
        XCTAssertFalse(result.issues.contains { $0.kind == .task })
        let group = try XCTUnwrap(result.issues.first { $0.kind == .topic })
        XCTAssertTrue(group.related.contains { $0.quote.contains("Durée (min)") })
        XCTAssertEqual(([group.source] + group.related).filter { $0.quote.contains("FAN_CYCLE") }.count, 2)
    }

    func testTaskTechnicalEvidencePairsUnitsAtTheExcerptBoundary() throws {
        let docs = try folder([
            "ask.md": "- [ ] Check PURGE_RANGE before opening",
            "meter.md": "| Setting | Litres |\n|--|--|\n| PURGE_RANGE | 60 |",
        ])
        let first = try KnowledgeIndex.scan(root: docs)
        let item = try XCTUnwrap(first.issues.first { $0.kind == .task })
        XCTAssertEqual(item.related.map(\.quote), ["| Setting | Litres |", "| PURGE_RANGE | 60 |"])
        let links = (1...7).map { "[Note](note-\($0).md)" }
        for i in 1...7 {
            try Data("# Entry \(i)".utf8).write(to: docs.appendingPathComponent("note-\(i).md"))
        }
        let text = "- [ ] Check PURGE_RANGE before opening " + links.joined(separator: " ")
        try Data(text.utf8).write(to: docs.appendingPathComponent("ask.md"))
        let second = try KnowledgeIndex.scan(root: docs, previous: first)
        let filled = try XCTUnwrap(second.issues.first { $0.kind == .task })
        XCTAssertEqual(filled.related.count, 7)
        XCTAssertFalse(filled.related.contains { $0.url.lastPathComponent == "meter.md" })
    }

    func testTaskBoundariesExcludeSiblingLinksAndCommonRolePhrases() throws {
        let query = "Shift coordinator checks oxygen alarm"
        let absent = "Shift coordinator verifies loading bridge"
        let source = """
            # Shared checklist

            - [ ] \(query)
            - [ ] Shift coordinator checks parking location
              - [Locations](parking.md)
            - [ ] Shift coordinator schedules emergency badges
            - [ ] \(absent)
            """
        let root = try folder([
            "ask.md": source,
            "parking.md": "Shift coordinator checks the parking location.",
            "meter.md": "The oxygen alarm requires immediate inspection by the shift coordinator.",
            "badges.md": "Shift coordinator schedules emergency badges.",
        ])
        let snapshot = try KnowledgeIndex.scan(root: root)
        let match = try XCTUnwrap(snapshot.issues.first { $0.title == query })
        XCTAssertEqual(match.related.map { $0.url.lastPathComponent }, ["meter.md"])
        XCTAssertTrue(try XCTUnwrap(snapshot.issues.first { $0.title == absent }).related.isEmpty)
        let url = root.appendingPathComponent("ask.md")
        func checked(_ task: String) throws -> [String] {
            let range = (source as NSString).range(of: task)
            let index = try RelatedPassageIndex.scan(
                root: root, document: url, source: source,
                focus: task, focusRange: range, includeAdditional: true)
            XCTAssertTrue(index.matches.contains { $0.url.lastPathComponent == "parking.md" })
            let rows = [index.selection(in: url, range: range, text: task, bytes: Data(source.utf8))] + index.matches
            return RelatedPassageIndex.suggestedRows(in: rows).map { rows[$0].url.lastPathComponent }
        }
        XCTAssertEqual(try checked(query), ["meter.md"])
        XCTAssertTrue(try checked(absent).isEmpty)
    }

    func testExplicitTaskLinkDoesNotChooseAParagraphBySharedTemplateAlone() throws {
        let task = "Record provisional maintenance status of the bridge inspection"
        let question =
            "- [ ] " + task + "\n  - [Guide](rules.md)\n- [ ] Record provisional maintenance status of the ferry permit"
        let root = try folder([
            "ask.md": question,
            "rules.md":
                "Record provisional maintenance status of the bridge inspection after testing.\n\nRecord provisional maintenance status of the ferry permit monthly.",
        ])
        let file = root.appendingPathComponent("ask.md")
        let range = (question as NSString).range(of: task)
        let result = try RelatedPassageIndex.scan(
            root: root, document: file, source: question, focus: task,
            focusRange: range, includeAdditional: true)
        let rows = [result.selection(in: file, range: range, text: task, bytes: Data(question.utf8))] + result.matches
        XCTAssertTrue(rows.contains { $0.quote.contains("permit") })
        XCTAssertEqual(
            RelatedPassageIndex.suggestedRows(in: rows).map { rows[$0].quote },
            ["Record provisional maintenance status of the bridge inspection after testing."])
    }

    func testCompetingTaskWithMoreSpecificStepsStaysAvailableWithoutAPrecheck() throws {
        let task = "Inspect the drilling platform supports"
        let source = "- [ ] " + task + "\n- [ ] Inspect the drilling platform after moving scaffolding"
        let answer = "Inspect the drilling platform supports before starting work."
        let second = "Inspect the drilling platform after moving scaffolding. Have a technician protect the supports."
        let root = try folder(["check.md": source, "a.md": answer, "b.md": second])
        let url = root.appendingPathComponent("check.md")
        let range = (source as NSString).range(of: task)
        let result = try RelatedPassageIndex.scan(
            root: root, document: url, source: source, focus: task, focusRange: range, includeAdditional: true)
        let rows = [result.selection(in: url, range: range, text: task, bytes: Data(source.utf8))] + result.matches
        XCTAssertTrue(rows.contains { $0.quote == second })
        XCTAssertEqual(RelatedPassageIndex.suggestedRows(in: rows).map { rows[$0].quote }, [answer])
    }

    func testReversedSequenceStaysInspectableButDoesNotDisplaceSameFileExactOrder() throws {
        let task = "Check ventilation before heating the reservoir"
        let source = "1. " + task
        let first = "Check ventilation before heating the reservoir using the wall switch."
        let second = "Check heating before ventilation in the reservoir during a drill."
        let root = try folder(["start.md": source, "procedures.md": first + "\n\n" + second])
        let url = root.appendingPathComponent("start.md")
        let range = (source as NSString).range(of: task)
        let result = try RelatedPassageIndex.scan(
            root: root, document: url, source: source, focus: task, focusRange: range, includeAdditional: true)
        let rows = [result.selection(in: url, range: range, text: task, bytes: Data(source.utf8))] + result.matches
        XCTAssertTrue(rows.contains { $0.quote == second })
        XCTAssertEqual(RelatedPassageIndex.suggestedRows(in: rows).map { rows[$0].quote }, [first])
    }

    func testComplementaryQuantityAndDifferentEquipmentCode() throws {
        let task = "When does the M3 shuttle leave for the island and where do we board?"
        let source = "- " + task
        let first = "The M3 shuttle leaves for the island at 17:45."
        let second = "Board the M3 shuttle for the island at the west gate."
        let other = "Board the M9 shuttle for the island at the south gate."
        let root = try folder(["ask.md": source, "departures.md": first, "pier.md": second, "terminal.md": other])
        let url = root.appendingPathComponent("ask.md")
        let range = (source as NSString).range(of: task)
        let result = try RelatedPassageIndex.scan(
            root: root, document: url, source: source, focus: task, focusRange: range, includeAdditional: true)
        let rows = [result.selection(in: url, range: range, text: task, bytes: Data(source.utf8))] + result.matches
        XCTAssertTrue(rows.contains { $0.quote == other })
        let checked = Set(RelatedPassageIndex.suggestedRows(in: rows).map { rows[$0].quote })
        XCTAssertEqual(checked, [first, second])
    }

    func testAtlasAndBoundedLibrary() throws {
        let atlas = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Atlas")
        let root = try folder().appendingPathComponent("Corpus", isDirectory: true)
        try FileManager.default.copyItem(at: atlas, to: root)
        // Review branches can add pages. Count the source documents independently of the scan.
        let atlasSize = try FileManager.default.subpathsOfDirectory(atPath: atlas.path)
            .filter { ProjectDocumentIndex.isDocument(atlas.appendingPathComponent($0)) }.count
        var existing = atlasSize
        for size in [atlasSize, 500, 5000] where size >= existing {
            for number in existing..<size {
                let text = "# Entry \(number)\n\nFollow park route \(number) to the entrance hall."
                try Data(text.utf8).write(to: root.appendingPathComponent("item-\(number).md"))
            }
            existing = size
            let start = ContinuousClock.now
            let snapshot = try KnowledgeIndex.scan(root: root)
            let mid = ContinuousClock.now
            let checked = try KnowledgeIndex.scan(root: root, previous: snapshot)
            let end = ContinuousClock.now
            print(
                "Folder scan \(size) files. Cold \(start.duration(to: mid)), warm \(mid.duration(to: end)), \(checked.coverage.checked) read."
            )
            XCTAssertEqual(checked.coverage.checked, min(512, size))
            XCTAssertEqual(checked.coverage.limited, size > 512)
            XCTAssertEqual(snapshot.issues.map(\.id), checked.issues.map(\.id))
            if size == atlasSize {
                XCTAssertFalse(checked.coverage.partial)
                XCTAssertFalse(checked.issues.contains { $0.kind == .missingHeading || $0.kind == .missingLink })
                XCTAssertTrue(checked.issues.contains { $0.kind == .task && $0.title.contains("evening") })
                XCTAssertTrue(
                    checked.issues.contains {
                        $0.source.quote.contains("export timeout")
                            && $0.related.contains { $0.quote.contains("export timeout") }
                    })
                XCTAssertTrue(
                    checked.issues.contains {
                        $0.kind == .task && $0.title.contains("evening")
                            && $0.related.contains { $0.quote.contains("evening shift") }
                    })
                print("Atlas groups by kind", Dictionary(grouping: checked.issues, by: \.kind).mapValues(\.count))
            }
        }
    }
}
