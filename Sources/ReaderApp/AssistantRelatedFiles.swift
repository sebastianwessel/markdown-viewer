import AppKit
import ReaderRendering

/// Inspect the current document's actual Markdown links, never model output.
/// Link suggestions use metadata only. A successful document analysis also
/// enables the bounded local content search in AssistantProjectSearch.
struct AssistantRelatedContext: Equatable, Sendable {
    let document: URL
    let source: String
    let root: URL
    let included: [URL]

    struct Selection: Sendable {
        let root: URL
        let checkout: URL?
        var files: [URL]

        func isEligible(for document: URL) async -> Bool {
            let context = AssistantRelatedContext(document: document, source: "", root: root, included: [document])
            return await context.eligibleLinks(files, checkout: checkout) == files
        }
    }

    func suggestions() async -> [URL] {
        guard !Task.isCancelled, source.utf8.count <= 512 * 1024, source.contains("["),
            let parsed = try? AttributedString(markdown: source)
        else { return [] }
        var seen = Set<URL>()
        var files: [URL] = []
        runs: for run in parsed.runs {
            if Task.isCancelled { break }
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
        return await eligibleLinks(files, checkout: GitInspection.root(containing: root))
    }

    /// Resolve only the named links, without enumerating the folder or opening their content.
    func eligibleLinks(_ files: [URL], checkout: URL?) async -> [URL] {
        guard !Task.isCancelled, !files.isEmpty, GitInspection.root(containing: root) == checkout else { return [] }
        let candidates = files.filter { file in
            let folders = file.pathComponents.dropFirst(root.pathComponents.count).dropLast()
            return !LegacyDiscussion.hasRecordName(file)
                && !folders.contains { ProjectDocumentIndex.ignoredDirectories.contains($0.lowercased()) }
                && accepts([file]) && GitInspection.root(containing: file.deletingLastPathComponent()) == checkout
        }
        guard !candidates.isEmpty else { return [] }
        do {
            let allowed = try AssistantProjectSearch.inventory(root, limitingTo: candidates)
            return candidates.filter { allowed?.contains($0.standardizedFileURL.path) != false }
        } catch { return [] }
    }

    /// Reject the whole drop if one item is unsuitable. Never resolve a
    /// document-supplied symlink, including in an intermediate directory.
    func accepts(_ files: [URL], allowExisting: Bool = false, allowMermaid: Bool = false) -> Bool {
        guard !files.isEmpty || (allowExisting && included.contains(document)),
            var boundary = boundary(allowMermaid: allowMermaid)
        else { return false }
        return files.allSatisfy { boundary.accept($0) }
    }

    /// Build the same permission boundary once per inventory. Candidate
    /// admissions are independent copies. A user selection shares one budget.
    func boundary(allowMermaid: Bool) -> Boundary? {
        guard document.isWithin(root),
            var boundary = Boundary(folder: root, allowMermaid: allowMermaid)
        else { return nil }
        for file in included where !boundary.accept(file) { return nil }
        return boundary
    }

    struct Boundary {
        let root: [String]
        let path: String
        let device: dev_t
        let allowMermaid: Bool
        var remaining = AssistantProject.maxBytes
        var identities = Set<ino_t>()

        init?(folder: URL, allowMermaid: Bool) {
            guard folder.isFileURL, (folder.host ?? "").isEmpty,
                folder.query == nil, folder.fragment == nil, folder.pathComponents.count > 1,
                (try? folder.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true,
                let base = try? ReaderFileData.physicalPath(folder)
            else { return nil }
            let fd = open(base, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { return nil }
            root = folder.pathComponents
            path = base
            device = info.st_dev
            self.allowMermaid = allowMermaid
        }

        mutating func accept(_ file: URL) -> Bool {
            var info = stat()
            let components = file.pathComponents
            guard file.isFileURL, (file.host ?? "").isEmpty, file.query == nil, file.fragment == nil,
                !file.hasDirectoryPath,
                ["md", "markdown", "mdown", "mkd"].contains(file.pathExtension.lowercased())
                    || (allowMermaid && ReaderMedia.isMermaidFile(file)),
                components.starts(with: root)
            else { return false }
            var candidate = path
            for part in components.dropFirst(root.count) {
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
            return true
        }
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
    private let second = ReaderActionButton()
    private let both = ReaderActionButton()
    private var revision: UUID?
    private var recommendations: [AssistantProjectSearch.Match] = []
    private var checkout: URL?
    private var canIncludeBoth = false
    private var links = Set<URL>()
    var onLinksChanged: (() -> Void)?

    /// Only actual Markdown links that passed the local inventory and content
    /// check can start a review. Never resolve a name from generated prose.
    var reviewedLinks: [AssistantProjectSearch.Match] {
        recommendations.filter { links.contains($0.id) }
    }
    var reviewCheckout: URL? { checkout }
    private(set) var options: [URL] = []
    var onRecommendation: (([AssistantProjectSearch.Match], URL?, Bool) async -> Void)?
    var onUnavailable: (() -> Void)?
    private let progress = NSProgressIndicator.smallSpinner()
    private let status = NSTextField(labelWithString: relatedString("searching"))
    private let others = NSPopUpButton(frame: .zero, pullsDown: true)
    private(set) var context: AssistantRelatedContext?
    private var discovery: Task<Void, Never>?
    private var inclusion: Task<Void, Never>?
    private var enabled = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        spacing = 4
        alignment = .centerY
        for button in [include, second, both] {
            button.target = self
            button.action = #selector(addSuggestion(_:))
            button.bezelStyle = .accessoryBarAction
            button.showsBorderOnlyWhileMouseInside = true
            button.lineBreakMode = .byTruncatingMiddle
            button.contentTintColor = .controlAccentColor
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: ReaderChrome.actionSize).isActive = true
            if button !== both {
                button.image = NSImage(systemSymbolName: "plus.circle", accessibilityDescription: nil)
                button.imagePosition = .imageLeading
            }
        }
        both.setContentCompressionResistancePriority(.required, for: .horizontal)
        both.isHidden = true
        second.isHidden = true
        others.isBordered = false
        others.toolTip = localized("others", table: "AssistantRelated")
        others.setAccessibilityLabel(others.toolTip)
        others.setContentCompressionResistancePriority(.required, for: .horizontal)
        status.font = .preferredFont(forTextStyle: .callout)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [include, second, both, others, progress, status, NSView()] { addArrangedSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func update(
        document: URL, source: String?, root: URL?, included: [URL], enabled: Bool, offerReply: Bool = false,
        analysis: UUID? = nil, evidence: @autoclosure () -> [String] = []
    ) {
        let analysis = root == nil ? nil : analysis
        let next = source.map {
            AssistantRelatedContext(
                document: document, source: $0, root: root ?? document.deletingLastPathComponent(), included: included)
        }
        let changed = self.offerReply != offerReply
        let sameSearch = next == context && revision == analysis
        guard !sameSearch || changed || self.enabled != enabled else { return }
        self.offerReply = offerReply
        self.enabled = enabled
        if sameSearch {
            if changed || !enabled { stopInclusion() } else { updateProgress() }
            if changed { updateTitles() }
            return
        }
        cancel()
        // Keep the remaining choices while the user adds files one at a time.
        // Never carry them to a different document or a new analysis.
        if let next, let context, next.root == context.root, next.source == context.source,
            next.document == context.document, next.included.count > context.included.count,
            next.included.starts(with: context.included), analysis == nil, !recommendations.isEmpty
        {
            self.context = next
            revision = nil
            let remaining = options.filter { next.accepts([$0]) }
            recommendations.removeAll { !remaining.contains($0.id) }
            show(remaining)
            return
        }
        let retained = next == context ? options.filter(links.contains) : []
        context = next
        revision = analysis
        recommendations = []
        canIncludeBoth = false
        if retained.isEmpty { checkout = nil }
        others.removeAllItems()
        show(retained)
        guard let next else { return }
        let quotes = evidence()
        discovery = Task { [weak self] in
            defer {
                if !Task.isCancelled {
                    self?.discovery = nil
                    self?.updateProgress()
                }
            }
            let initialCheckout = GitInspection.root(containing: next.root)
            let files = await next.suggestions()
            guard !Task.isCancelled else { return }
            self?.checkout = initialCheckout
            self?.links = Set(files)
            self?.show(files)
            guard analysis != nil, root != nil, AssistantProjectSearch.canSuggest(in: next.root) else { return }
            let job = Task.detached(priority: .utility) {
                try AssistantProjectSearch.scan(next, focus: nil, evidence: quotes)
            }
            let search = try? await withTaskCancellationHandler {
                try await job.value
            } onCancel: {
                job.cancel()
            }
            guard let search, !Task.isCancelled, let self else { return }
            let linked = search.matches.filter { self.links.contains($0.id) }
            var combined = Array(linked.prefix(1).map(\.id))
            var offered = Set(combined)
            for match in search.matches where match.suggested && offered.insert(match.id).inserted {
                combined.append(match.id)
            }
            links = Set(linked.map(\.id))
            combined += files.filter { self.links.contains($0) && offered.insert($0).inserted }
            checkout = search.checkout
            recommendations = search.matches.filter { offered.contains($0.id) }
            show(combined)
        }
        updateProgress()
    }

    private func updateProgress() {
        let searching = discovery != nil && revision != nil
        let checking = inclusion != nil
        isHidden = !enabled || (options.isEmpty && !searching)
        status.isHidden = !options.isEmpty
        include.isHidden = options.isEmpty
        second.isHidden = !canIncludeBoth
        both.isHidden = !canIncludeBoth
        others.isHidden = options.count <= (canIncludeBoth ? 2 : 1)
        for button in [include, second, both, others] { button.isEnabled = !checking }
        let label = checking ? relatedString("localProgress") : searching ? status.stringValue : nil
        progress.indicate(isHidden ? nil : label)
        progress.toolTip = label
    }

    func cancel() {
        discovery?.cancel()
        discovery = nil
        stopInclusion()
    }

    private func stopInclusion() {
        inclusion?.cancel()
        inclusion = nil
        updateProgress()
    }

    func clearRecommendations() {
        stopInclusion()
        recommendations.removeAll()
        show(options.filter(links.contains))
    }

    private func show(_ files: [URL]) {
        options = files
        onLinksChanged?()
        canIncludeBoth =
            files.count > 1
            && files.prefix(2).allSatisfy { url in recommendations.contains { $0.id == url } }
            && context?.accepts(Array(files.prefix(2))) == true
        updateTitles()
        updateProgress()
    }

    private func updateTitles() {
        guard let next = context, !options.isEmpty else { return }
        others.removeAllItems()
        let format = localized(offerReply ? "replyWith" : "include", table: "AssistantRelated")
        both.title = relatedString(offerReply ? "replyBoth" : "both")
        let visible = canIncludeBoth ? 2 : 1
        for (button, file) in zip([include, second], options.prefix(visible)) {
            let fullTitle = String(format: format, next.label(file))
            let simple = options.prefix(visible).count { $0.lastPathComponent == file.lastPathComponent } == 1
            button.title = canIncludeBoth ? (simple ? file.lastPathComponent : next.label(file)) : fullTitle
            button.setAccessibilityLabel(fullTitle)
            if links.contains(file) {
                button.toolTip = relatedString("hint", next.document.lastPathComponent)
            } else {
                button.toolTip = relatedString(
                    "match", next.label(file), recommendations.first { $0.id == file }?.excerpt ?? "")
            }
            button.setAccessibilityHelp(button.toolTip)
        }
        if canIncludeBoth {
            let names = options.prefix(2).map(next.label).joined(separator: ", ")
            both.toolTip = String(format: format, names)
            both.setAccessibilityHelp(both.toolTip)
        }
        others.addItem(withTitle: "+\(options.count - visible)")
        for file in options.dropFirst(visible) {
            let item = NSMenuItem(
                title: String(format: format, next.label(file)), action: #selector(addOther(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = file
            others.menu?.addItem(item)
        }
    }

    @objc private func addSuggestion(_ button: NSButton) {
        guard !options.isEmpty else { return }
        if button === both && canIncludeBoth {
            choose(Array(options.prefix(2)))
        } else if button === second && canIncludeBoth {
            choose([options[1]])
        } else if button === include {
            choose([options[0]])
        }
    }

    @objc private func addOther(_ sender: NSMenuItem) {
        if let file = sender.representedObject as? URL, options.contains(file) { choose([file]) }
    }

    /// One validation per click, whether the file came from a link or
    /// search. A scope change cancels both paths and their progress.
    private func choose(_ files: [URL]) {
        guard enabled, inclusion == nil, !files.isEmpty, let context else { return }
        let needsLinkCheck = files.contains { file in !recommendations.contains { $0.id == file } }
        guard !needsLinkCheck || files.allSatisfy(links.contains) else { return }
        inclusion = Task { [weak self, checkout] in
            defer {
                if !Task.isCancelled {
                    self?.inclusion = nil
                    self?.updateProgress()
                }
            }
            let allowed = needsLinkCheck ? await context.eligibleLinks(files, checkout: checkout) : files
            guard let self, !Task.isCancelled, self.context == context, self.checkout == checkout,
                files.allSatisfy(options.contains)
            else { return }
            guard allowed == files else {
                links.subtract(files)
                show(options.filter { !files.contains($0) })
                onUnavailable?()
                return
            }
            // Prefer a byte-verified match if discovery finished during the metadata check.
            let matches = files.compactMap { file in self.recommendations.first { $0.id == file } }
            if matches.count == files.count {
                await onRecommendation?(matches, checkout, offerReply)
            } else if !add(files, asReply: offerReply) {
                onUnavailable?()
            }
        }
        updateProgress()
    }

    func accepts(_ urls: [URL]) -> Bool {
        enabled && onInclude != nil && context?.accepts(urls) == true
    }

    func add(_ urls: [URL], asReply: Bool = false) -> Bool {
        guard accepts(urls) else { return false }
        return onInclude?(urls, asReply) == true
    }
}
