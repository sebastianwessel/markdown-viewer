import AppKit

enum ReviewProfile: CaseIterable {
    case standard, architecture, security, consistency, readiness

    var title: String {
        switch self {
        case .standard: workspaceString("No review focus")
        case .architecture: workspaceString("Architecture")
        case .security: workspaceString("Security")
        case .consistency: workspaceString("Consistency")
        case .readiness: workspaceString("Implementation readiness")
        }
    }

    var instructions: String? {
        switch self {
        case .standard: nil
        case .architecture:
            workspaceString("Check how the requested changes affect interfaces, dependencies and ownership.")
        case .security:
            workspaceString("Check the requested changes for permission, privacy and input validation risks.")
        case .consistency: workspaceString("Check terminology, examples and defaults across the reviewed files.")
        case .readiness:
            workspaceString("Identify missing prerequisites, acceptance criteria and unresolved decisions.")
        }
    }
}

extension ReviewEvidence {
    var statusTitle: String {
        if sources.unavailable || linkedSourceUnavailable { return reviewSourceString("unavailable") }
        if sources.due { return reviewSourceString("due") }
        if sources.changed || linkedSourceChanged { return reviewSourceString("changed") }
        if status == .unchanged && passages.contains(where: { $0.status != .unchanged }) {
            return workspaceString("Check linked passages")
        }
        if earlierDecision != nil && status == .unchanged { return reviewSourceString("recheck") }
        return Self.title(for: status)
    }

    private static func title(for status: ReviewStatus) -> String {
        switch status {
        case .changed: workspaceString("Passage changed")
        case .unchanged: workspaceString("No change detected")
        case .removed: workspaceString("Passage removed")
        case .uncertain: workspaceString("Check the location")
        case .missing: workspaceString("File unavailable")
        case .other: workspaceString("Other change")
        }
    }

    func label(for decision: ReviewDecision) -> String {
        switch decision {
        case .pending: statusTitle
        case .accepted: workspaceString(item == nil ? "Reviewed" : "Resolved")
        case .reopen: workspaceString(item == nil ? "Flagged" : "Kept open")
        case .dismissed: workspaceString("Dismissed")
        }
    }

    /// Emphasize the differing phrase without crossing grapheme boundaries.
    /// Identical tokens before or after an insertion remain easy to recognize.
    static func changedSpan(in text: String, comparedTo other: String) -> NSRange {
        var left = text[...]
        var right = other[...]
        while let first = left.first, first == right.first {
            left.removeFirst()
            right.removeFirst()
        }
        while let last = left.last, last == right.last {
            left.removeLast()
            right.removeLast()
        }
        return NSRange(left.startIndex..<left.endIndex, in: text)
    }

    @MainActor
    func preview(response: String?, split: Bool = false) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let caption = NSFont.systemFont(ofSize: 12, weight: .semibold)
        var cell: NSTextTableBlock?
        func paragraph(
            _ text: String, _ font: NSFont, _ color: NSColor = .labelColor,
            decoration: NSAttributedString.Key? = nil
        ) {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = font == caption ? 5 : 14
            style.lineSpacing = 3
            if let cell {
                style.textBlocks = [cell]
                style.lineBreakMode = .byWordWrapping
                style.paragraphSpacing = font == caption ? 6 : 0
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: color, .paragraphStyle: style,
            ]
            let start = result.length
            result.append(NSAttributedString(string: text + "\n", attributes: attributes))
            if let decoration {
                let removed = decoration == .strikethroughStyle
                let tint: NSColor = removed ? .systemRed : .systemGreen
                let focus = Self.changedSpan(in: text, comparedTo: removed ? after : before)
                result.addAttributes(
                    [
                        .backgroundColor: tint.withAlphaComponent(0.16),
                        decoration: NSUnderlineStyle.single.rawValue,
                    ],
                    range: NSRange(location: start + focus.location, length: focus.length))
            }
        }

        let location = previousPath.map { "\($0) → \(path)" } ?? path
        let context = [location, item?.note.source?.heading].compactMap { $0 }.joined(separator: " · ")
        paragraph(context, caption, .secondaryLabelColor)
        if let note = item?.note {
            paragraph(note.comment, .systemFont(ofSize: 16, weight: .medium))
        } else {
            paragraph(workspaceString("This edit is outside the requested passages."), .systemFont(ofSize: 14))
        }
        if let earlierDecision {
            paragraph(reviewSourceString("previous", label(for: earlierDecision)), caption, .secondaryLabelColor)
        }
        if let date = sources.upcoming {
            paragraph(
                reviewSourceString("reviewDate", date.formatted(date: .abbreviated, time: .omitted)), caption,
                sources.due ? .controlAccentColor : .secondaryLabelColor)
        }
        if !sources.sources.isEmpty {
            paragraph(reviewSourceString("sources"), caption, .controlAccentColor)
            for reference in sources.sources {
                let state =
                    reference.text == nil
                    ? reviewSourceString("unavailable")
                    : reference.changed ? reviewSourceString("changed") : Self.title(for: .unchanged)
                paragraph(reference.path + " · " + state, caption, .secondaryLabelColor)
            }
        }
        if sources.unavailable || linkedSourceUnavailable {
            paragraph(reviewSourceString("restore"), caption, .secondaryLabelColor)
        }
        if !sources.suggestions.isEmpty {
            paragraph(reviewSourceString("suggestions"), caption, .controlAccentColor)
            paragraph(sources.suggestions.joined(separator: " · "), caption, .secondaryLabelColor)
        }
        if sources.partial { paragraph(reviewSourceString("partial"), caption, .secondaryLabelColor) }
        let source = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let changed = status == .changed || status == .removed || status == .other
        let unmapped =
            (status == .missing || status == .uncertain) && item?.range == nil && item?.note.isDocument == false
        // Both cells are in one selectable text view. VoiceOver, Find and
        // copying follow the same reading order as the compact layout.
        let table = NSTextTable()
        table.numberOfColumns = 2
        table.layoutAlgorithm = .fixedLayoutAlgorithm
        func column(_ index: Int) -> NSTextTableBlock? {
            guard split else { return nil }
            let block = NSTextTableBlock(table: table, startingRow: 0, rowSpan: 1, startingColumn: index, columnSpan: 1)
            block.setValue(50, type: .percentageValueType, for: .width)
            block.setWidth(12, type: .absoluteValueType, for: .padding)
            block.setWidth(4, type: .absoluteValueType, for: .margin)
            let tint: NSColor = changed ? (index == 0 ? .systemRed : .systemGreen) : .secondaryLabelColor
            block.backgroundColor = tint.withAlphaComponent(0.08)
            return block
        }
        cell = column(0)
        paragraph(workspaceString(unmapped ? "Original selection" : "At handoff"), caption, .secondaryLabelColor)
        paragraph(
            before.isEmpty ? workspaceString("No previous text") : before, source,
            decoration: changed && !before.isEmpty ? .strikethroughStyle : nil)
        cell = column(1)
        paragraph(workspaceString("Now"), caption, .secondaryLabelColor)
        if !after.isEmpty {
            paragraph(after, source, decoration: changed ? .underlineStyle : nil)
        } else {
            let message: String
            switch status {
            case .missing: message = workspaceString("The file is missing or could not be read.")
            case .uncertain: message = workspaceString("The original passage could not be matched reliably.")
            default: message = workspaceString("No current text")
            }
            paragraph(message, .systemFont(ofSize: 14), .secondaryLabelColor)
        }
        cell = nil
        if !passages.isEmpty {
            paragraph(workspaceString("Linked requests"), caption, .controlAccentColor)
            for passage in passages where passage.id != id {
                paragraph(passage.path + " · " + Self.title(for: passage.status), caption, .secondaryLabelColor)
                if !passage.excerpt.isEmpty { paragraph(passage.excerpt, .systemFont(ofSize: 14)) }
            }
        }
        if let response {
            paragraph(workspaceString("Imported response · unverified"), caption, .secondaryLabelColor)
            paragraph(response, .systemFont(ofSize: 14))
        }
        return result
    }
}

/// A reading view of the selected fields. Keep the precise Markdown payload
/// separate so a change of presentation never changes what leaves the app.
@MainActor
struct ReviewOverview {
    let text: NSAttributedString
    let ranges: [UUID: NSRange]

    init(_ selection: ReviewSelection) {
        let body = NSMutableAttributedString()
        var ranges: [UUID: NSRange] = [:]
        func line(_ value: String, _ font: NSFont, _ color: NSColor, spacing: CGFloat) {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = spacing
            style.lineSpacing = 2
            body.append(
                NSAttributedString(
                    string: value + "\n",
                    attributes: [
                        .font: font, .foregroundColor: color, .paragraphStyle: style,
                    ]))
        }
        let caption = NSFont.systemFont(ofSize: 12, weight: .semibold)
        if let instructions = selection.instructions {
            line(instructions, .systemFont(ofSize: 14), .secondaryLabelColor, spacing: 16)
        }
        let drafts = selection.selected
        for (path, indices) in ReviewDiscussion.sections(drafts, root: selection.root) {
            let title = path ?? workspaceString("Linked requests")
            line(title, .systemFont(ofSize: 16, weight: .semibold), .labelColor, spacing: 10)
            for index in indices {
                let request = drafts[index]
                let note = request.note
                let start = body.length
                let context = note.isDocument ? reviewString("Whole document") : note.source?.heading
                let file = path == nil ? request.path(in: selection.root) : nil
                let label = [file, note.intent.reviewTitle, context].compactMap { $0 }.joined(separator: " · ")
                line(label, caption, .controlAccentColor, spacing: 4)
                line(note.comment, .systemFont(ofSize: 15), .labelColor, spacing: note.isDocument ? 18 : 5)
                if !note.isDocument {
                    line(
                        workspaceString("“%@”", note.anchor.quote), .systemFont(ofSize: 14),
                        .secondaryLabelColor, spacing: 18)
                }
                ranges[request.id] = NSRange(location: start, length: body.length - start)
            }
        }
        self.text = body
        self.ranges = ranges
    }
}
