import AppKit

struct ReaderCodeBlock {
    let language: String?
    let contents: String

    var label: String? {
        switch language {
        case "swift": "Swift"
        case "py", "python", "python3": "Python"
        case "js", "javascript", "mjs", "cjs": "JavaScript"
        case "ts", "typescript": "TypeScript"
        case "sh", "shell": "Shell"
        case "bash": "Bash"
        case "zsh": "Zsh"
        case "env", "dotenv", ".env", "shellenv": ".env"
        case "cpp", "c++", "hpp": "C++"
        case "go", "golang": "Go"
        case "rs", "rust": "Rust"
        case "java": "Java"
        case "yml": "YAML"
        case "docker", "dockerfile", "containerfile": "Dockerfile"
        case "diff", "patch", "udiff": "Diff"
        case "mermaid": "Mermaid"
        case "c", "html", "css", "sql", "json", "xml", "yaml", "jsx", "tsx", "toml", "ini", "svg", "jsonc":
            language?.uppercased()
        default: language
        }
    }

    @MainActor
    func copy(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(contents, forType: .string)
    }
}

@MainActor
final class CodeCopyButton: ReaderActionButton {
    private let block: ReaderCodeBlock
    private var feedback: Task<Void, Never>?

    init(block: ReaderCodeBlock) {
        self.block = block
        super.init(frame: .zero)
        controlSize = .small
        bezelStyle = .accessoryBarAction
        imagePosition = .imageLeading
        font = .systemFont(ofSize: 11, weight: .medium)
        target = self
        action = #selector(copyBlock)
        let accessibleName = block.label.map {
            String(format: NSLocalizedString("Copy %@ Code Block", comment: "Copies code in the named language"), $0)
        } ?? NSLocalizedString("Copy Code Block", comment: "Copies the entire code block")
        setAccessibilityLabel(accessibleName)
        toolTip = NSLocalizedString("Copy Code Block", comment: "Copies the entire code block") + " (⇧⌘C)"
        showFeedback(false)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func copyBlock() {
        guard block.copy(to: .general) else { NSSound.beep(); return }
        confirmCopy()
    }

    func confirmCopy() {
        feedback?.cancel()
        showFeedback(true)
        if let window {
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                .announcement: title, .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ])
        }
        feedback = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.showFeedback(false)
        }
    }

    private func showFeedback(_ copied: Bool) {
        title = copied ? NSLocalizedString("Copied", comment: "Code copy confirmation")
                       : NSLocalizedString("Copy", comment: "Copy the code block")
        image = NSImage(systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: nil)
    }
}

extension MediaTextView {
    func mountCodeControls() {
        guard allowsCodeCopy, !codeBlocks.isEmpty else { return }
        var visible: Set<Int> = []
        for panel in codePanels(in: visibleRect) {
            guard let header = panel.header, header.intersects(visibleRect),
                  let block = codeBlocks[panel.id] else { continue }
            visible.insert(panel.id)
            let button = codeButtons[panel.id] ?? CodeCopyButton(block: block)
            if button.superview == nil {
                addSubview(button)
                button.setAccessibilityParent(enclosingScrollView)
                codeButtons[panel.id] = button
            }
            let width = min(max(68, button.intrinsicContentSize.width + 12), max(1, header.width - 8))
            button.frame = CGRect(x: header.maxX - width - 4, y: header.midY - 11, width: width, height: 22).integral
        }
        for id in codeButtons.keys.filter({ !visible.contains($0) }) {
            codeButtons.removeValue(forKey: id)?.removeFromSuperview()
        }
    }

    func codeBlockID(at index: Int) -> Int? {
        guard allowsCodeCopy, let storage = textStorage, index >= 0, index < storage.length else { return nil }
        return storage.attribute(ReaderTextStyle.codeBlock, at: index, effectiveRange: nil) as? Int
    }

    @objc func copyReaderCodeBlock(_ sender: Any?) {
        guard allowsCodeCopy, let id = (sender as? NSMenuItem)?.representedObject as? Int ?? codeBlockID(at: selectedRange().location),
              let block = codeBlocks[id] else { return }
        if block.copy(to: .general) {
            codeButtons[id]?.confirmCopy()
        } else {
            NSSound.beep()
        }
    }
}
