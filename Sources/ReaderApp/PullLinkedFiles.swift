import Foundation

/// Check only the saved Markdown already admitted to the review. A link can
/// suggest another file but cannot grant access, check it, or add it to Git.
struct PullLinkedFiles: Sendable {
    private struct Link: Sendable {
        let source: Int
        let line: NSRange
        let target: Int
    }
    private var links: [Link] = []

    init(_ draft: PullUpdatePreview) {
        guard draft.pendingCommit == nil else { return }
        var additions: [Data: Int] = [:]
        for (index, file) in draft.files.enumerated() where file.original == nil {
            additions[Data(draft.root.appendingPathComponent(file.path).path.utf8)] = index
        }
        guard !additions.isEmpty else { return }
        for (index, file) in draft.files.enumerated() {
            if Task.isCancelled { return }
            guard file.current.contains("["),
                let parsed = try? AttributedString(
                    markdown: file.current, options: .init(appliesSourcePositionAttributes: true))
            else { continue }
            let directory = draft.root.appendingPathComponent(file.path).deletingLastPathComponent()
            let source = file.current as NSString
            var lines: [NSRange] = []
            for run in parsed.runs {
                if Task.isCancelled { return }
                guard let link = run.link, run.imageURL == nil, link.scheme == nil, link.host == nil,
                    !link.path.isEmpty, !link.path.hasPrefix("/"), !link.path.contains("\\"),
                    let number = run.markdownSourcePosition?.startLine, number > 0
                else { continue }
                let url = URL(filePath: link.path, directoryHint: .notDirectory, relativeTo: directory)
                    .standardizedFileURL
                guard let target = additions[Data(url.path.utf8)], target != index else { continue }
                while lines.count < number {
                    let offset = lines.last.map(NSMaxRange) ?? 0
                    guard offset < source.length else { break }
                    lines.append(source.lineRange(for: NSRange(location: offset, length: 0)))
                }
                guard lines.count >= number else { continue }
                links.append(Link(source: index, line: lines[number - 1], target: target))
            }
        }
    }

    /// The first missing target is offered by name, never a bulk opt-in. When
    /// committing parts of a file, ignore links in other, unchecked changes.
    func missing(in draft: PullUpdatePreview) -> Int? {
        for link in links where draft.selection.contains(link.source) && !draft.selection.contains(link.target) {
            guard draft.files.indices.contains(link.source), draft.files.indices.contains(link.target) else { continue }
            if draft.topics.isEmpty
                || draft.topics.contains(where: { topic in
                    topic.edits.contains {
                        $0.path.utf8.elementsEqual(draft.files[link.source].path.utf8)
                            && NSIntersectionRange(link.line, $0.currentRange).length > 0
                    }
                })
            {
                return link.target
            }
        }
        return nil
    }
}
