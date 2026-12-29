import ReaderRendering

/// Both panes and the Properties row belong to one rendering. Replace them
/// together so an inline or failed render never retains another revision's ranges.
struct ComparisonChanges {
    var earlier: [ReaderChange] = []
    var current: [ReaderChange] = []
    var beforeProperties: ReaderDocumentProperties?
    var afterProperties: ReaderDocumentProperties?
    var selected = 0

    var hasPropertyChanges: Bool { beforeProperties?.rawYAML != afterProperties?.rawYAML }
    var selectedChange: ReaderChange? { current.indices.contains(selected) ? current[selected] : nil }

    func titles(includePropertiesChange: Bool) -> [String] {
        var titles = current.map { change in
            let key: String
            switch change.kind {
            case .added: key = "comparison.added"
            case .removed: key = "comparison.removed"
            case .modified: key = "comparison.modified"
            }
            return localized(key) + " · " + change.title
        }
        if includePropertiesChange { titles.append(localized("comparison.propertiesChanged")) }
        return titles
    }

    /// Rendered edits can group several source lines, and the Properties
    /// entry moves from the end of the list to the start in Markdown.
    mutating func restoreSelection(from previous: ComparisonChanges, includePropertiesChange: Bool) {
        func isProperty(_ change: ReaderChange) -> Bool {
            let properties = change.kind == .removed ? beforeProperties : afterProperties
            guard let line = change.sourceLine, let properties else { return false }
            return line <= properties.sourceLineCount
        }
        guard let prior = previous.selectedChange else {
            // A selected Properties row has no corresponding text range.
            if includePropertiesChange {
                selected = current.count
            } else {
                selected = current.firstIndex(where: isProperty) ?? 0
            }
            return
        }
        if includePropertiesChange, isProperty(prior) {
            selected = current.count
            return
        }
        func score(_ index: Int) -> (Int, Int, Int) {
            let next = current[index]
            let distance: Int
            if let a = prior.sourceLine, let b = next.sourceLine {
                distance = abs(a - b)
            } else {
                distance = .max
            }
            let titleMatches = prior.kind == next.kind && prior.title == next.title
            return (distance, titleMatches ? 0 : 1, abs(index - previous.selected))
        }
        selected = current.indices.min { score($0) < score($1) } ?? 0
    }
}
