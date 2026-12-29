import AppKit
import ReaderRendering

/// The citation callbacks of one Assistant belong to one comparison revision
/// and one tab. Retiring a session releases this object and its location data.
@MainActor
final class ReaderAssistantCitations {
    @MainActor
    struct Selection {
        weak var view: NSTextView?
        let range: NSRange
        let text: String

        init?(_ target: NSTextView?) {
            guard let target else { return nil }
            let range = target.selectedRange()
            guard range.length > 0, let span = Range(range, in: target.string) else { return nil }
            self.view = target
            self.range = range
            self.text = String(target.string[span])
        }

        func current(in target: NSTextView?) -> String? {
            guard let target, target === view, target.selectedRange() == range,
                let span = Range(range, in: target.string)
            else { return nil }
            return String(target.string[span])
        }
    }

    private weak var owner: ReaderWindow?
    private let inspector: ReaderInspector
    let assistant: ReviewAssistant
    let revision: UUID?
    private(set) var selection: Selection?

    init(
        owner: ReaderWindow, inspector: ReaderInspector, assistant: ReviewAssistant, revision: UUID?,
        selection: Selection?
    ) {
        self.owner = owner
        self.inspector = inspector
        self.assistant = assistant
        self.revision = revision
        self.selection = selection
    }

    func forgetSelection() { selection = nil }

    func updateSelection(_ next: Selection?) {
        if let next, let selection, next.view === selection.view, next.range == selection.range,
            next.text.utf8.elementsEqual(selection.text.utf8)
        {
            assistant.preferSelection()
            return
        }
        guard next != nil || selection != nil else { return }
        let prior = selection
        selection = next
        if !assistant.replaceSelection(next?.text) { selection = prior }
    }

    func reveal() {
        guard let window = owner?.window else { return }
        if assistant.isDocked {
            inspector.item.isCollapsed = false
            inspector.sidebar.showChat()
        } else {
            assistant.present(in: window)
            assistant.setChatVisible(true)
        }
    }

    func follow(
        _ scope: ReviewAssistant.Scope, items: [AssistantEvidence], selected: Int, scroll: Bool
    ) -> Bool {
        guard let owner, owner.activeAssistant === assistant, items.indices.contains(selected),
            revision == owner.comparison.summaryInput?.id
        else { return false }
        guard scroll else { return show(scope, items: items, selected: selected, scroll: false) }
        let reader = owner.reader
        let writer = owner.writer
        let window = owner.window
        let visit = owner.reviewContent != nil && owner.onOpenSourceTab != nil
        if visit, scope == .document || scope == .excerpt, let url = owner.documentURL,
            let source = owner.readingSource, writer == nil, owner.isReadingPassage
        {
            let item = items[selected]
            guard let span = Range(item.sourceRange, in: source),
                source[span].utf8.elementsEqual(item.quote.utf8),
                let target = owner.openReadingTab(
                    for: url,
                    matching: {
                        $0.readingSource?.utf8.elementsEqual(source.utf8) == true
                    }), target.documentURL == url, target.readingSource?.utf8.elementsEqual(source.utf8) == true
            else { return false }
            rememberReturn(from: target, surface: reader, position: nil)
            return target.reader.showAssistantHighlights([item.sourceRange], selected: 0, scroll: true)
                || ReaderPassageSheet.showQuote(item.quote, title: url.lastPathComponent, in: target.window)
        }
        if scope == .project {
            let item = items[selected]
            guard let project = assistant.project, let (url, range) = project.resolve(item),
                let file = project.sourceFile(for: item), window?.attachedSheet == nil
            else { return false }
            let current = !visit && url == owner.documentURL && owner.isReadingPassage && writer == nil
            if current || owner.onOpenSourceTab != nil {
                let destination =
                    current
                    ? owner
                    : owner.openReadingTab(for: url) {
                        $0.readingSource?.utf8.elementsEqual(file.bytes) == true
                    }
                guard let target = destination, target.documentURL == url,
                    let text = target.readingSource, text.utf8.elementsEqual(file.bytes),
                    let span = Range(range, in: text), text[span].utf8.elementsEqual(item.quote.utf8)
                else { return false }
                let position = current ? PassagePosition.capture(reader) : nil
                let found = target.reader.showAssistantHighlights([range], selected: 0, scroll: true)
                if found || !current {
                    rememberReturn(from: target, surface: reader, position: position)
                }
                if found { return true }
                return ReaderPassageSheet.showQuote(item.quote, title: project.displayName(file), in: target.window)
            }
            return ReaderPassageSheet.showQuote(item.quote, title: project.displayName(file), in: window)
        }
        if [.notes, .checkpoint, .feedback].contains(scope) {
            return ReaderPassageSheet.showQuote(
                items[selected].quote, title: assistantString(scope.rawValue), in: window)
        }
        let surface = owner.comparison.focusedReader
        let position = writer.map { $0.capturePosition() } ?? PassagePosition.capture(surface)
        guard show(scope, items: items, selected: selected, scroll: true) else { return false }
        rememberReturn(from: owner, surface: surface, position: position)
        return true
    }

    func rememberReturn(from destination: ReaderWindow, surface: ReaderView, position: PassagePosition?) {
        guard let owner else { return }
        let editorText = owner.writer?.editor.string
        let restoreBrief = destination === owner ? assistant.leaveBriefForSource() : nil
        destination.rememberPassageReturn(to: owner, assistant: assistant) { [weak self, weak surface] in
            guard let self, let owner = self.owner, owner.activeAssistant === assistant, owner.window != nil else {
                return
            }
            reveal()
            if let writer = owner.writer, let editorText, writer.editor.string.utf8.elementsEqual(editorText.utf8) {
                if let position { writer.restorePosition(position) }
            } else if owner.writer == nil, let surface, !surface.isHiddenOrHasHiddenAncestor {
                position?.restore(in: surface)
            }
            restoreBrief?()
        }
    }

    func selectComment(_ item: AssistantEvidence, scope: ReviewAssistant.Scope) -> ReaderView? {
        guard let owner, owner.writer == nil, show(scope, items: [item], selected: 0, scroll: true) else { return nil }
        let comparison = owner.comparison
        var previous = scope == .previous
        var range = item.sourceRange
        if scope == .diff || scope == .diffExcerpts {
            guard let id = revision, let mapped = comparison.assistantDiffPassage(range, revision: id) else {
                return nil
            }
            previous = mapped.previous
            range = mapped.range
        }
        guard
            let surface = scope == .document
                ? owner.reader
                : comparison.reviewContexts.first(where: { ($0.side == "previous") == previous })?.reader,
            let display = surface.assistantDisplayRange(forSourceRange: range)
        else { return nil }
        surface.textView.setSelectedRange(display)
        return surface
    }

    private func show(
        _ scope: ReviewAssistant.Scope, items: [AssistantEvidence], selected: Int, scroll: Bool
    ) -> Bool {
        guard let owner, owner.activeAssistant === assistant, revision == owner.comparison.summaryInput?.id,
            !assistant.isDocked || (inspector.sidebar.documentChatVisible && !inspector.item.isCollapsed)
        else { return false }
        let writer = owner.writer
        let comparison = owner.comparison
        let ranges = items.map(\.sourceRange)
        switch scope {
        case .draft:
            guard let writer, let range = Range(ranges[selected], in: writer.editor.string),
                writer.editor.string[range].utf8.elementsEqual(items[selected].quote.utf8)
            else { return false }
            if let surface = writer.draftSurface {
                return surface.showAssistantHighlights(ranges, selected: selected, scroll: scroll)
            }
            if scroll {
                writer.editor.setSelectedRange(ranges[selected])
                writer.editor.scrollRangeToVisible(ranges[selected])
            }
            return true
        case .project, .feedback, .notes, .checkpoint:
            return false
        case .document, .excerpt:
            guard !comparison.isActive else { return false }
            return owner.reader.showAssistantHighlights(ranges, selected: selected, scroll: scroll)
        case .selection:
            guard let selection else { return false }
            if let writer, selection.view === writer.editor {
                let range = NSRange(
                    location: selection.range.location + ranges[selected].location, length: ranges[selected].length)
                guard let span = Range(range, in: writer.editor.string),
                    writer.editor.string[span].utf8.elementsEqual(items[selected].quote.utf8)
                else { return false }
                if let surface = writer.draftSurface {
                    return surface.showAssistantHighlights([range], selected: 0, scroll: scroll)
                }
                if scroll { writer.editor.scrollRangeToVisible(range) }
                return true
            }
            guard let surface = selection.view?.enclosingScrollView as? ReaderView,
                !surface.isHiddenOrHasHiddenAncestor,
                let span = Range(selection.range, in: surface.textView.string),
                surface.textView.string[span].utf8.elementsEqual(selection.text.utf8)
            else { return false }
            let absolute = ranges.map {
                NSRange(location: $0.location + selection.range.location, length: $0.length)
            }
            let found = surface.showAssistantHighlights(absolute, selected: selected, source: false, scroll: scroll)
            if found && scroll { comparison.followPassage(surface, range: absolute[selected]) }
            return found
        case .diff, .diffExcerpts, .current, .previous:
            guard let revision else { return false }
            var passages = [(range: NSRange, previous: Bool)]()
            var focus: Int?
            for (index, range) in ranges.enumerated() {
                let passage =
                    scope == .diff || scope == .diffExcerpts
                    ? comparison.assistantDiffPassage(range, revision: revision)
                    : (range: range, previous: scope == .previous)
                guard let passage else { continue }
                if index == selected { focus = passages.count }
                passages.append(passage)
            }
            guard let focus else { return false }
            return comparison.showAssistantHighlights(passages, revision: revision, selected: focus, scroll: scroll)
        }
    }
}
