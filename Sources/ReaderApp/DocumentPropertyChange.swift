import Foundation
import ReaderRendering

/// Match named properties in their own mapping. Lists have no reliable item
/// identity, so present the ordered value intact rather than pairing positions.
struct DocumentPropertyChange: Identifiable, Equatable {
    let path: [String]
    let previous: String?
    let current: String?
    var id: [String] { path }

    static func compare(_ before: ReaderDocumentProperties?, _ after: ReaderDocumentProperties?) -> [Self] {
        guard let before, let after, let old = before.items, let new = after.items else { return [] }
        typealias Item = ReaderDocumentProperties.Item
        let previousSource = before.rawYAML as NSString
        let currentSource = after.rawYAML as NSString
        var changes: [Self] = []

        // Collection end marks may include comments up to the next key.
        // Compare parsed values first. Source slices are for presentation.
        func equivalent(_ a: Item, _ b: Item) -> Bool {
            guard a.kind == b.kind, a.key == b.key, a.value == b.value else { return false }
            if a.kind == .mapping {
                // A reordered mapping inside a list still describes the same item.
                let lhs = a.children.sorted { ($0.key ?? "") < ($1.key ?? "") }
                let rhs = b.children.sorted { ($0.key ?? "") < ($1.key ?? "") }
                return lhs.elementsEqual(rhs, by: equivalent)
            }
            return a.children.elementsEqual(b.children, by: equivalent)
        }

        func wording(_ item: Item?, in source: NSString) -> String? {
            guard let item else { return nil }
            guard var range = item.sourceRange, range.length > 0 else { return item.value }
            var end = item
            // A block collection ends with its final value. A flow collection
            // includes its closing delimiter as well.
            while let collection = end.sourceRange, collection.length > 0,
                let child = end.children.last, let childRange = child.sourceRange
            {
                let opening = UnicodeScalar(source.character(at: collection.location))
                if opening == "[" || opening == "{" { break }
                range.length = childRange.upperBound - range.location
                end = child
            }
            return source.substring(with: range).trimmingCharacters(in: .newlines)
        }

        func visit(_ old: [Item], _ new: [Item], parent: [String]) {
            var remaining: [String: Item] = [:]
            for item in old {
                if let key = item.key { remaining[key] = item }
            }
            for item in new {
                guard let key = item.key else { continue }
                let previous = remaining.removeValue(forKey: key)
                let path = parent + [key]
                if let previous, previous.kind == .mapping, item.kind == .mapping,
                    !previous.children.isEmpty, !item.children.isEmpty
                {
                    visit(previous.children, item.children, parent: path)
                } else {
                    if let previous, equivalent(previous, item) { continue }
                    let left = wording(previous, in: previousSource)
                    let right = wording(item, in: currentSource)
                    if left != right { changes.append(Self(path: path, previous: left, current: right)) }
                }
            }
            for item in old {
                guard let key = item.key, remaining[key] != nil else { continue }
                changes.append(Self(path: parent + [key], previous: wording(item, in: previousSource), current: nil))
            }
        }

        visit(old, new, parent: [])
        return changes
    }
}
