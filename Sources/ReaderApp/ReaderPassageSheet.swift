import AppKit

/// Passage sheets never transfer a tab's discussion or source to another tab.
@MainActor
enum ReaderPassageSheet {
    static func compare(
        _ items: [AssistantEvidence], in source: String, scope: ReviewAssistant.Scope, project: AssistantProject?,
        window: NSWindow
    ) {
        guard let view = comparisonView(items, in: source, scope: scope, project: project) else { return }
        let alert = NSAlert()
        alert.messageText = assistantString("Compare passages")
        alert.accessoryView = view
        alert.beginSheetModal(for: window)
    }

    /// Keep a comparison intact: a stale third source can change the meaning of the first two.
    static func comparisonView(
        _ items: [AssistantEvidence], in source: String, scope: ReviewAssistant.Scope, project: AssistantProject?
    ) -> NSScrollView? {
        guard items.count >= 2 else { return nil }
        if scope == .project {
            guard let project, project.source.utf8.elementsEqual(source.utf8) else { return nil }
        }
        let content = NSMutableAttributedString()
        for item in items {
            guard item.sourceRange.length > 0, let range = Range(item.sourceRange, in: source),
                source[range].utf8.elementsEqual(item.quote.utf8)
            else { return nil }
            var title = String(format: overviewString("source"), item.number)
            let prefix: Substring?
            if scope == .project {
                guard let project, let file = project.sourceFile(for: item), let (_, local) = project.resolve(item),
                    let text = String(data: file.bytes, encoding: .utf8), let span = Range(local, in: text),
                    text[span].utf8.elementsEqual(item.quote.utf8)
                else { return nil }
                let name = project.displayName(file)
                title += " · " + (name.hasPrefix("/") ? file.url.lastPathComponent + file.revisionLabel : name)
                prefix = text[..<span.lowerBound]
            } else {
                title += " · " + assistantString(scope.rawValue)
                // A position in a patch, selected text or a thread is not a document line.
                prefix =
                    [.document, .draft, .current, .previous, .excerpt].contains(scope)
                    ? source[..<range.lowerBound] : nil
            }
            if let prefix {
                title += " · " + proposalReviewString("line", 1 + prefix.lazy.filter(\.isNewline).count)
            }
            if content.length > 0 { content.append(NSAttributedString(string: "\n\n")) }
            content.append(
                NSAttributedString(
                    string: title + "\n",
                    attributes: [.font: ReviewSheetLayout.headingFont, .foregroundColor: NSColor.secondaryLabelColor]))
            content.append(
                NSAttributedString(
                    string: item.quote,
                    attributes: [
                        .font: NSFont.preferredFont(forTextStyle: .body), .foregroundColor: NSColor.labelColor,
                    ]))
        }
        let text = NSTextView()
        let scroll = text.makeReviewScrollView()
        scroll.frame.size = NSSize(width: 380, height: 240)
        text.isEditable = false
        text.isSelectable = true
        text.isAutomaticLinkDetectionEnabled = false
        text.setAccessibilityLabel(assistantString("Compare passages"))
        text.textStorage?.setAttributedString(content)
        return scroll
    }

    static func copyQuestion(_ body: String, about item: AssistantEvidence, file url: URL, in window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = assistantString("Ask author") + " · " + url.lastPathComponent
        alert.informativeText = item.quote
        let field = Self.passageView(body)
        (field.documentView as? NSTextView)?.isEditable = true
        alert.accessoryView = field
        alert.addButton(withTitle: assistantString("Copy Question"))
        alert.addButton(withTitle: assistantString("Cancel"))
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn, let text = field.documentView as? NSTextView else {
                return
            }
            NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
            NSPasteboard.general.setString(text.string, forType: .string)
        }
    }

    static func showQuote(_ quote: String, title: String, in window: NSWindow?) -> Bool {
        guard let window, window.attachedSheet == nil else { return false }
        let alert = NSAlert()
        alert.messageText = title
        alert.accessoryView = Self.passageView(quote)
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
        return true
    }

    static func passageView(_ value: String) -> NSScrollView {
        let view = NSTextView.scrollableTextView()
        view.frame.size = NSSize(width: 360, height: 150)
        if let text = view.documentView as? NSTextView {
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            text.string = value
        }
        return view
    }
}
