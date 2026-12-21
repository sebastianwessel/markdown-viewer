import AppKit
import ReaderRendering

/// Inspect the current document's actual Markdown links, never model output.
/// Discovery reads names and metadata only. The existing project picker path
/// reads the saved bytes after an explicit click or drop.
struct AssistantRelatedContext: Equatable, Sendable {
    let document: URL
    let source: String
    let root: URL
    let included: [URL]

    func suggestions() async -> [URL] {
        guard !Task.isCancelled, source.utf8.count <= 512 * 1024, source.contains("["),
            let parsed = try? AttributedString(markdown: source)
        else { return [] }
        var seen = Set<URL>()
        var files: [URL] = []
        runs: for run in parsed.runs {
            if Task.isCancelled || seen.count >= 64 || files.count >= 12 { break }
            guard run.imageURL == nil, let link = run.link, link.scheme == nil, link.host == nil,
                link.query == nil, !link.path.isEmpty, !link.path.hasPrefix("/"),
                !link.path.contains("\\"), !link.path.contains(":")
            else { continue }
            var directory = document.deletingLastPathComponent()
            var parts = link.path.split(separator: "/")[...]
            while parts.first == "." || parts.first == ".." {
                if parts.removeFirst() == ".." {
                    guard directory.pathComponents.count > root.pathComponents.count else { continue runs }
                    directory.deleteLastPathComponent()
                }
            }
            guard !parts.isEmpty, parts.allSatisfy({ !$0.hasPrefix(".") }) else { continue }
            let file = directory.appendingPathComponent(parts.joined(separator: "/"), isDirectory: false)
            if seen.insert(file).inserted, accepts([file]) { files.append(file) }
        }
        return files
    }

    /// Reject the whole drop if one item is unsuitable. Never resolve a
    /// document-supplied symlink, including in an intermediate directory.
    func accepts(_ files: [URL], allowExisting: Bool = false) -> Bool {
        guard !files.isEmpty || (allowExisting && included.contains(document)), included.count + files.count <= 12,
            root.isFileURL,
            (root.host ?? "").isEmpty, root.pathComponents.count > 1,
            document.pathComponents.starts(with: root.pathComponents),
            (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true
        else { return false }
        guard let path = try? ReaderFileData.physicalPath(root) else { return false }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
        let device = info.st_dev
        var remaining = 512 * 1024
        var identities = Set<ino_t>()
        for file in included + files {
            guard file.isFileURL, (file.host ?? "").isEmpty, file.query == nil, file.fragment == nil,
                !file.hasDirectoryPath,
                ["md", "markdown", "mdown", "mkd"].contains(file.pathExtension.lowercased()),
                file.pathComponents.starts(with: root.pathComponents)
            else { return false }
            var candidate = path
            for part in file.pathComponents.dropFirst(root.pathComponents.count) {
                guard !part.hasPrefix("."), part.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
                candidate += "/" + part
                guard lstat(candidate, &info) == 0, info.st_dev == device, info.st_mode & S_IFMT != S_IFLNK,
                    info.st_flags & UInt32(UF_HIDDEN) == 0
                else { return false }
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, identities.insert(info.st_ino).inserted,
                info.st_size <= remaining, access(candidate, R_OK) == 0
            else { return false }
            remaining -= Int(info.st_size)
        }
        return true
    }

    func label(_ file: URL) -> String {
        let directory = document.deletingLastPathComponent().pathComponents
        let path = file.pathComponents
        let shared = zip(directory, path).prefix(while: ==).count
        return String(repeating: "../", count: directory.count - shared) + path.dropFirst(shared).joined(separator: "/")
    }
}

@MainActor
final class AssistantRelatedFiles: NSStackView {
    var onInclude: (([URL], Bool) -> Bool)?
    private var offerReply = false
    private let include = ReaderActionButton()
    private let others = NSPopUpButton(frame: .zero, pullsDown: true)
    private(set) var context: AssistantRelatedContext?
    private var discovery: Task<Void, Never>?
    private var options: [URL] = []
    private var enabled = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        spacing = 4
        alignment = .centerY
        include.target = self
        include.action = #selector(addFirst)
        include.image = NSImage(systemSymbolName: "plus.circle", accessibilityDescription: nil)
        include.imagePosition = .imageLeading
        include.bezelStyle = .accessoryBarAction
        include.showsBorderOnlyWhileMouseInside = true
        include.lineBreakMode = .byTruncatingMiddle
        include.contentTintColor = .controlAccentColor
        include.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        include.heightAnchor.constraint(greaterThanOrEqualToConstant: ReaderChrome.actionSize).isActive = true
        others.isBordered = false
        others.toolTip = localized("others", table: "AssistantRelated")
        others.setAccessibilityLabel(others.toolTip)
        others.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [include, others, NSView()] { addArrangedSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func update(document: URL, source: String?, root: URL?, included: [URL], enabled: Bool, offerReply: Bool = false) {
        let changed = self.offerReply != offerReply
        self.offerReply = offerReply
        self.enabled = enabled
        isHidden = !enabled || options.isEmpty
        let next = source.map {
            AssistantRelatedContext(
                document: document, source: $0, root: root ?? document.deletingLastPathComponent(), included: included)
        }
        guard next != context else {
            if changed { updateTitles() }
            return
        }
        context = next
        discovery?.cancel()
        options.removeAll()
        others.removeAllItems()
        isHidden = true
        guard let next else { return }
        discovery = Task { [weak self] in
            let files = await next.suggestions()
            guard !Task.isCancelled, let self else { return }
            options = files
            updateTitles()
            isHidden = !self.enabled || files.isEmpty
        }
    }

    private func updateTitles() {
        guard let next = context, let first = options.first else { return }
        let document = next.document
        others.removeAllItems()
        let format = localized(offerReply ? "replyWith" : "include", table: "AssistantRelated")
        include.title = String(format: format, next.label(first))
        include.toolTip = String(format: localized("hint", table: "AssistantRelated"), document.lastPathComponent)
        include.setAccessibilityHelp(include.toolTip)
        others.isHidden = options.count == 1
        others.addItem(withTitle: "+\(options.count - 1)")
        for file in options.dropFirst() {
            let item = NSMenuItem(
                title: String(format: format, next.label(file)), action: #selector(addOther(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = file
            others.menu?.addItem(item)
        }
    }

    @objc private func addFirst() {
        if let first = options.first { _ = add([first], asReply: offerReply) }
    }

    @objc private func addOther(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL, options.contains(url) { _ = add([url], asReply: offerReply) }
    }

    func accepts(_ urls: [URL]) -> Bool {
        enabled && onInclude != nil && context?.accepts(urls) == true
    }

    func add(_ urls: [URL], asReply: Bool = false) -> Bool {
        guard accepts(urls) else { return false }
        return onInclude?(urls, asReply) == true
    }
}
