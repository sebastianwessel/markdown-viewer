import AppKit
import XCTest

@testable import ReaderApp
@testable import ReaderRendering

/// Exercise the same synthetic source files used for manual provider evaluations.
@MainActor
final class AtlasAssistantTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private var atlas: URL { root.appendingPathComponent("Examples/Atlas") }
    private var fixtures: URL { root.appendingPathComponent("Tests/AtlasEvaluation") }

    private func read(_ path: String, from base: URL? = nil) throws -> String {
        try String(contentsOf: (base ?? atlas).appendingPathComponent(path), encoding: .utf8)
    }

    func testReadEveryLinkedPageOfflineWithNativeMedia() throws {
        _ = NSApplication.shared
        let references = try NSRegularExpression(pattern: #"\]\(([^)]+)\)"#)
        let diagrams = [
            "indexing.md": "Catalog publication and regional search",
            "clarity.md": "Desk export recovery",
            "search.md": "Cursor after regional failover",
            "recovery.mmd": "Atlas recovery and restart",
        ]
        var todo = [atlas.appendingPathComponent("README.md")]
        var visited = Set<URL>()
        var pages = 0
        while let page = todo.popLast() {
            guard visited.insert(page).inserted else { continue }
            let source = try String(contentsOf: page, encoding: .utf8)
            let directory = page.deletingLastPathComponent()
            if page.pathExtension == "svg" { continue }
            let standalone = page.pathExtension == "mmd"
            let markdown = standalone ? "```mermaid\n\(source)```\n" : source
            let doc = try MarkdownDocument(source: markdown, directory: directory)
            XCTAssertTrue(doc.downloads.isEmpty)
            if !standalone {
                pages += 1
                XCTAssertNotNil(doc.documentProperties, page.path)
                XCTAssertFalse(doc.headings.isEmpty, page.path)
            }
            if source.contains("```mermaid") || standalone {
                let title = try XCTUnwrap(diagrams[page.lastPathComponent])
                let image = try XCTUnwrap(doc.themedMedia.first?.attachment.resolvedImage, page.path)
                XCTAssertTrue(image.accessibilityDescription?.contains(title) == true)
                XCTAssertFalse(doc.codeBlocks.values.contains { $0.contents.contains("accTitle:") }, page.path)
            }
            if page.lastPathComponent == "README.md" {
                var image: NSImage?
                doc.text.enumerateAttribute(.attachment, in: NSRange(0..<doc.text.length)) { value, _, _ in
                    if let attachment = value as? MediaAttachment { image = attachment.resolvedImage }
                }
                XCTAssertNotNil(image)
            }
            let lines = source as NSString
            for match in references.matches(in: source, range: NSRange(0..<lines.length)) {
                let target = directory.appendingPathComponent(lines.substring(with: match.range(at: 1)))
                    .standardizedFileURL
                XCTAssertTrue(target.path.hasPrefix(atlas.path + "/"))
                todo.append(target)
            }
        }
        XCTAssertEqual(pages, 14)
        XCTAssertEqual(visited.count, 16)
    }

    func testOfflineTasksAndChangeAnchors() throws {
        let path = "operations/rollout.md"
        let old = try read("Before/rollout.md", from: fixtures)
        let current = try read(path)
        let facts = AssistantFindings.local(current)
        XCTAssertFalse(facts.partial)
        XCTAssertEqual(facts.items.filter { $0.kind == .completed }.count, 2)
        let tasks = facts.items.filter { $0.kind == .task }
        XCTAssertEqual(tasks.count, 4)
        let nested = try XCTUnwrap(tasks.first { $0.text.contains("café") })
        let range = try XCTUnwrap(nested.evidence.first?.sourceRange)
        let checked = try XCTUnwrap(nested.replacement)
        let draft = (current as NSString).replacingCharacters(in: range, with: checked)
        XCTAssertEqual(draft, current.replacing("  - [ ] Compare", with: "  - [x] Compare"))
        XCTAssertEqual(AssistantFindings.local(draft).items.filter { $0.kind == .task }.count, 3)

        let brief = ReviewBrief(before: old, current: current, path: path)
        XCTAssertEqual(brief.items.map(\.section), ["Copy the index", "Rollback"])
        XCTAssertEqual(brief.items.first?.transition, "15 → 30")
        for item in brief.items {
            XCTAssertEqual((old as NSString).substring(with: try XCTUnwrap(item.beforeRange)), item.before)
            XCTAssertEqual((current as NSString).substring(with: try XCTUnwrap(item.currentRange)), item.current)
        }
    }

    func testPilotDraftNeedsClarificationAndPointsToTheExactInstructions() throws {
        let path = "product/clarity.md"
        let source = try read(path)
        let report = AssistantClarity.scan(source)
        XCTAssertFalse(report.partial)
        let lines = source.components(separatedBy: "\n")
        let checks: [(Int, AssistantClarity.Kind)] = [
            (13, .unit), (15, .timezone), (19, .prerequisite), (22, .step), (22, .outcome), (24, .vague),
            (26, .threshold), (32, .vague), (42, .definition), (53, .rollback),
        ]
        for (line, kind) in checks {
            XCTAssertTrue(
                report.issues.contains { $0.kind == kind && $0.evidence.first?.quote == lines[line - 1] },
                "Missing \(kind) on line \(line)")
        }
        let first = try XCTUnwrap(report.issues.first)
        XCTAssertEqual(first.kind, .unit)
        XCTAssertNil(first.replacement)
        XCTAssertEqual(first.message, localized("unit.title", table: "AssistantClarity"))
        XCTAssertEqual(first.question, localized("unit.question", table: "AssistantClarity"))
        XCTAssertTrue(first.explanation.contains("1,000") || first.explanation.contains("1.000"))
        XCTAssertEqual(first.evidence.map(\.quote), ["Set the request timeout to 30."])
        let item = try XCTUnwrap(first.evidence.first)
        XCTAssertEqual((source as NSString).substring(with: item.sourceRange), item.quote)
        let doc = try MarkdownDocument(source: source, directory: atlas.appendingPathComponent("product"))
        let displayed = try XCTUnwrap(doc.displayRange(forSourceRange: item.sourceRange))
        XCTAssertEqual(doc.text.mutableString.substring(with: displayed), item.quote)
        XCTAssertEqual(doc.sourceRange(for: displayed), item.sourceRange)

        let changed = (source as NSString).replacingCharacters(
            in: item.sourceRange, with: "Set the request timeout to 30 seconds.")
        let remaining = AssistantClarity.scan(changed).issues
        XCTAssertFalse(remaining.contains { $0.kind == .unit })
        XCTAssertTrue(remaining.contains { $0.kind == .step })
    }

    func testPilotContractExplainsTheUnitAndConflictsOnlyWithTheExportTimer() throws {
        let settings = atlas.appendingPathComponent("product/settings.md")
        let draft = atlas.appendingPathComponent("product/clarity.md")
        let scope = try XCTUnwrap(AssistantProject([draft, settings]))
        let result = AssistantClarity.scan(scope.source, project: scope)
        XCTAssertFalse(result.partial)
        let definition = try XCTUnwrap(
            result.issues.first { $0.evidence.first?.quote == "Set the request timeout to 30." })
        XCTAssertEqual(definition.replacement, "Set the request timeout to 30 seconds.")
        XCTAssertEqual(
            definition.evidence.map(\.quote),
            ["Set the request timeout to 30.", "The request timeout is measured in seconds."])
        let conflicts = result.issues.filter { $0.kind == .conflict }
        XCTAssertEqual(conflicts.count, 1)
        let disagreement = try XCTUnwrap(conflicts.first)
        XCTAssertNil(disagreement.replacement)
        XCTAssertEqual(
            Set(disagreement.evidence.map(\.quote)),
            ["Set the export timeout to 10 seconds.", "Set the export timeout to 20 seconds."])
        for issue in [definition, disagreement] {
            var resolved = Set<URL>()
            for evidence in issue.evidence {
                let (url, range) = try XCTUnwrap(scope.resolve(evidence))
                let contents = try String(contentsOf: url, encoding: .utf8)
                XCTAssertEqual((contents as NSString).substring(with: range), evidence.quote)
                resolved.insert(url)
            }
            XCTAssertEqual(resolved, [draft, settings])
        }

        let findings = AssistantFindings.local(scope.source, project: scope)
        XCTAssertEqual(findings.items.filter(\.canCompare).count, 1)
        let corrected = fixtures.appendingPathComponent("Fixed/product/clarity.md")
        let fixed = try XCTUnwrap(AssistantProject([corrected, settings]))
        let updated = AssistantClarity.scan(fixed.source, project: fixed)
        XCTAssertFalse(updated.partial)
        // Even after the draft is corrected the contract still has a nearby, established search timer unit.
        XCTAssertEqual(updated.issues.compactMap(\.replacement), ["Set the search timeout to 800 milliseconds."])
        XCTAssertTrue(updated.issues.filter { $0.replacement == nil }.isEmpty, String(describing: updated.issues))
        XCTAssertNil(fixed.resolve(try XCTUnwrap(definition.evidence.first)))
    }

    func testSelectionDoesNotCarryDocumentAnswerOrOtherProviderHistory() throws {
        let source = try read("operations/rollout.md")
        let selection = "export ATLAS_TIMEOUT=30\nexport ATLAS_REGION=eu-west"
        XCTAssertTrue(source.contains(selection))
        var chat = AssistantConversation(markdown: source, diff: nil, selection: selection)
        chat.append(
            question: "What is the timer unit?", answer: "Seconds [[cite:seconds per copy attempt]]",
            scope: .document, provider: .onDevice)
        let query = "Which region and timer? Who signed off?"
        let prompt = chat.prompt(query, scope: .selection, provider: .onDevice)
        XCTAssertTrue(prompt.hasSuffix(selection))
        XCTAssertFalse(prompt.contains("seconds per copy attempt"))
        XCTAssertFalse(prompt.contains("Search operations"))
        XCTAssertFalse(prompt.contains("for five consecutive minutes"))
        let response = """
            - [fact] Set 30 [[cite:ATLAS_TIMEOUT=30]] [[cite:seconds per copy attempt]]
            - [fact] Route to eu-west [[cite:ATLAS_REGION=eu-west]]
            - [question] Signer unknown [[cite:Search operations]]
            """
        chat.append(question: query, answer: response, scope: .selection, provider: .onDevice)
        let turn = try XCTUnwrap(chat.turns(scope: .selection, provider: .onDevice).first)
        XCTAssertEqual(turn.evidence.map(\.quote), ["ATLAS_TIMEOUT=30", "ATLAS_REGION=eu-west"])
        XCTAssertTrue(chat.prompt("Why?", scope: .selection, provider: .onDevice).contains("Signer unknown"))
        XCTAssertFalse(chat.prompt("Why?", scope: .selection, provider: .external(.codex)).contains("Signer unknown"))
    }

    func testSelectedFilesResolveBothConflictsAndRejectAmbiguousQuotes() throws {
        let files = ["operations/rollout.md", "architecture/indexing.md", "releases/2.4.md"].map {
            atlas.appendingPathComponent($0)
        }
        let project = try XCTUnwrap(AssistantProject(files))
        var chat = AssistantConversation(markdown: nil, diff: nil, selection: nil)
        chat.setContext(project.source, for: .project)
        let question = "Which documents disagree with the approved settings?"
        let prompt = chat.prompt(question, scope: .project, provider: .onDevice)
        XCTAssertTrue(prompt.contains("ATLAS_MAX_ATTEMPTS"))
        XCTAssertFalse(prompt.contains("HB-17"))
        XCTAssertFalse(prompt.contains(root.path))
        let answer = """
            Two drafts disagree with the procedure.
            - [conflict] Copy timer [[cite:ATLAS_TIMEOUT=15]] [[cite:ATLAS_TIMEOUT=30]]
            - [conflict] Alarm [[cite:5% for ten consecutive minutes]] [[cite:2% for five consecutive minutes]]
            - [fact] Ambiguous or absent [[cite:Keep the new index for diagnosis.]] [[cite:ATLAS_TIMEOUT=90]]
            """
        chat.append(question: question, answer: answer, scope: .project, provider: .onDevice)
        let turn = try XCTUnwrap(chat.turns(scope: .project, provider: .onDevice).first)
        let findings = AssistantFindings.analysis(turn, source: project.source, project: project)
        XCTAssertEqual(findings.items.filter { $0.kind == .conflict }.map { $0.evidence.count }, [2, 2])
        XCTAssertEqual(turn.evidence.count, 4)
        for (reference, file) in zip(turn.evidence, [files[1], files[0], files[2], files[0]]) {
            let (target, range) = try XCTUnwrap(project.resolve(reference))
            XCTAssertEqual(target, file)
            XCTAssertTrue(findings.fileLabel(for: reference)?.contains(file.lastPathComponent) == true)
            let source = try String(contentsOf: target, encoding: .utf8)
            XCTAssertEqual((source as NSString).substring(with: range), reference.quote)
        }

        let fixed = try XCTUnwrap(
            AssistantProject([
                files[0],
                fixtures.appendingPathComponent("Fixed/architecture/indexing.md"),
                fixtures.appendingPathComponent("Fixed/releases/2.4.md"),
            ]))
        XCTAssertNil(fixed.resolve(try XCTUnwrap(turn.evidence.first)))
        chat.setContext(fixed.source, for: .project)
        let followUp = chat.prompt("Did I fix it?", scope: .project, provider: .onDevice)
        XCTAssertFalse(followUp.contains("ATLAS_TIMEOUT=15"))
        XCTAssertFalse(followUp.contains("5% for ten"))
        XCTAssertTrue(followUp.contains("800 ms"))
    }
}
