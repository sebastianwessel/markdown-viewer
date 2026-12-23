import AppKit

/// Passage sheets never transfer a tab's discussion or source to another tab.
@MainActor
enum ReaderPassageSheet {
    static func compare(
        _ items: [AssistantEvidence], in source: String, scope: ReviewAssistant.Scope, project: AssistantProject?,
        window: NSWindow
    ) {
        guard items.count >= 2 else { return }
        let alert = NSAlert()
        alert.messageText = assistantString("Compare passages")
        let passages = items.prefix(2).compactMap { item -> String? in
            guard let range = Range(item.sourceRange, in: source), source[range].utf8.elementsEqual(item.quote.utf8)
            else { return nil }
            let location: String
            if scope == .project {
                guard let resolved = project?.resolve(item) else { return nil }
                location = resolved.0.lastPathComponent
            } else {
                location = assistantString(scope.rawValue)
            }
            return location + "\n" + item.quote
        }
        guard passages.count == 2 else { return }
        alert.accessoryView = Self.passageView(passages.joined(separator: "\n\n"))
        alert.beginSheetModal(for: window)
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
