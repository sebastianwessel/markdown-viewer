import XCTest

/// Observed on the labelled libraries in specs/verification.md. These are known
/// gaps in automatic selection, never alternative answers. An improvement passes.
/// Remove the corresponding entry after verifying a fix across the libraries.
enum RetrievalRegression {
    private static let unchecked: [String: Set<String>] = [
        "cielo04": ["archivo.md:5"],
        "fen07": ["stations.md:9"],
        "kiln05": ["buch.md:3", "muster.md:5"],
        "kiln08": ["buch.md:5"],
        "olio08": ["contatti.md:3"],
        "tate03": ["style.md:7"],
        "tate07": ["web.md:3"],
        "tate08": ["calendar.md:7"],
        "velos03": ["retours.md:5"],
        "ceramics-de/fragen.md:7": ["raum.md:7"],
        "garden-es/reunion.md:7": ["turnos.md:6"],
        "cinema-fr/equipe.md:9": ["permanence.md:7"],
    ]
    private static let extras: [String: Set<String>] = [
        "pool-it/domande.md:9": ["ingresso.md:6"],
        "press-en/brief.md:6": ["proofs.md:8"],
        "rail-ja/memo.md:7": ["guide.md:8"],
        "radio-es/questions.md:7": ["equipo.md:6"],
    ]

    // In a separate run without sentence embeddings, these two passages
    // were absent from the local list. They remain required in the report.
    private static let lexicalMisses: [String: Set<String>] = [
        "garden-es/reunion.md:7": ["turnos.md:6"],
        "cinema-fr/equipe.md:9": ["permanence.md:7"],
    ]

    static func check(
        _ id: String, required: Set<String>, results: ArraySlice<String>, selected: Set<String>, semantic: Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        // Apple language assets can affect rank. Check access to each passage
        // independently of order, including ones the reader selects manually.
        let missing = required.subtracting(results).subtracting(semantic ? [] : lexicalMisses[id] ?? [])
        let lost = required.subtracting(selected).subtracting(unchecked[id] ?? [])
        let added = selected.subtracting(required).subtracting(extras[id] ?? [])
        XCTAssertTrue(missing.isEmpty, "\(id) missing results: \(missing.sorted())", file: file, line: line)
        XCTAssertTrue(lost.isEmpty, "\(id) lost suggestions: \(lost.sorted())", file: file, line: line)
        XCTAssertTrue(added.isEmpty, "\(id) unrelated suggestions: \(added.sorted())", file: file, line: line)
    }
}
