import AppKit
import ReaderRendering

/// A visible revision. Selections are in display coordinates, while exported
/// locations and revision identity always refer to the unmodified Markdown.
@MainActor
struct ReviewCaptureContext {
    let reader: ReaderView
    let side: String
    let commit: String?
    let path: String?
    let comparisonHead: String?
    let rawLength: Int
    private let rawDigest: String
    private let displayDigest: String

    init(
        reader: ReaderView, raw: String, side: String = "current", commit: String? = nil, path: String? = nil,
        comparisonHead: String? = nil
    ) {
        self.reader = reader
        self.side = side
        self.commit = commit
        self.path = path
        self.comparisonHead = comparisonHead
        rawLength = raw.utf16.count
        rawDigest = PassageAnchor.fingerprint(raw)
        displayDigest = PassageAnchor.fingerprint(reader.textView.string)
    }

    var selection: NSRange? { reader.selectedPassageRange }

    func capture(wholeDocument: Bool = false) -> ReviewNote? {
        if wholeDocument {
            return ReviewNote(anchor: .document, source: source(for: nil), isDocument: true)
        }
        guard let selection else { return nil }
        let location = source(for: selection)
        // Inline deletions, spans crossing a removed run and synthetic syntax
        // do not have a safe source anchor on the selected Git revision.
        guard (side == "current" && path == nil && commit == nil) || location.range != nil else { return nil }
        guard
            let anchor = PassageAnchor(
                text: reader.textView.string, selection: selection, sourceRange: location.range, digest: displayDigest
            )
        else { return nil }
        return ReviewNote(anchor: anchor, source: location)
    }

    private func source(for selection: NSRange?) -> ReviewSource {
        ReviewSource(
            digest: rawDigest, range: selection.flatMap { reader.sourceRange(for: $0) },
            side: side, commit: commit, path: path,
            heading: selection.flatMap { reader.heading(at: $0.location) }, comparisonHead: comparisonHead)
    }

    /// A note taken in Reading belongs to Current when its bytes are identical.
    /// A Git annotation also needs its own revision, including the pre-rename path.
    func matchesRevision(of note: ReviewNote) -> Bool {
        guard let source = note.source, source.side == side, source.digest == rawDigest else { return false }
        if side == "previous" || source.comparisonHead != nil {
            guard source.comparisonHead == comparisonHead else { return false }
        }
        if source.commit == nil && source.path == nil && source.side == "current" { return true }
        return source.commit == commit && source.path == path
    }

    func range(for note: ReviewNote, comparing: Bool) -> NSRange? {
        guard !note.isDocument else { return nil }
        if comparing {
            guard matchesRevision(of: note) else { return nil }
        } else if let source = note.source {
            // Previous never overlays a working copy. A pinned Current note can
            // appear in Reading only if the local file is still byte-identical.
            guard source.side == side else { return nil }
            if source.commit != nil || source.path != nil {
                guard source.digest == rawDigest else { return nil }
            }
        }
        if let source = note.source, source.digest == rawDigest, let expected = source.range {
            // A repeated quote or Markdown syntax may look entirely different
            // on this surface. Require an exact, round-trippable mapping.
            return reader.displayRange(forSourceRange: expected)
        }
        // Unpinned notes survive an external edit if their context is unique.
        // Never locate a synthetic Reading passage inside an inline deletion.
        guard !comparing else { return nil }
        return note.anchor.resolve(in: reader.textView.string, digest: displayDigest)
    }
}
