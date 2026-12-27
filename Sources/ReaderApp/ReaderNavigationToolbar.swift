import AppKit
import ReaderRendering

/// A destination can change without altering the file's presentation or
/// draft. The last destination requires an eligible review or repository.
enum ReaderWorkspaceDestination: String, CaseIterable {
    case work, comments, reviews

    var title: String {
        switch self {
        case .work: localized("work", table: "WorkspaceNavigation")
        case .comments: localized("comments", table: "CommentCollection")
        case .reviews: localized("pulls", table: "RepositoryNavigation")
        }
    }
    var help: String { localized(rawValue + "Help", table: "WorkspaceNavigation") }

    var symbol: String {
        switch self {
        case .work: "doc.text"
        case .comments: "bubble.left.and.bubble.right"
        case .reviews: "arrow.triangle.pull"
        }
    }
}

@MainActor
extension ReaderWindow {
    @objc func navigateWorkspace(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String,
            let destination = ReaderWorkspaceDestination(rawValue: value),
            !isWelcome, canVisitWorkspaceSource
        else { return }
        showWorkspace(destination)
    }
}

/// Segment indices depend on the edition.
/// Keep each label, symbol and action tied to the same mode in every layout.
enum ReaderDocumentMode {
    case read, edit, compare

    var title: String {
        switch self {
        case .read: guidanceString("Read")
        case .edit: localized("Edit")
        case .compare: guidanceString("Compare")
        }
    }

    var symbol: String {
        switch self {
        case .read: "book"
        case .edit: "pencil"
        case .compare: "rectangle.split.2x1"
        }
    }
}

extension NSToolbarItemGroup {
    /// Keep the native picker, its selected segment and its localized menu
    /// labels. Only the visible face of each segment changes as space permits.
    func useCompactSymbols(_ symbols: @autoclosure () -> [String], when compact: Bool) {
        guard (subitems.first?.image != nil) != compact else { return }
        // A collapsed AppKit picker otherwise caches the previous segment's
        // title until the user next selects an item.
        let representation = controlRepresentation
        controlRepresentation = .expanded
        for (button, symbol) in zip(subitems, symbols()) {
            button.title = compact ? "" : button.label
            button.image = compact ? NSImage(systemSymbolName: symbol, accessibilityDescription: button.label) : nil
        }
        controlRepresentation = representation
    }
}

/// Native history controls and a path confined to the browser's current root.
@MainActor
final class ReaderNavigationToolbar: NSObject {
    var onBack: (() -> Void)?
    var onForward: (() -> Void)?
    var onRevealFolder: ((URL) -> Void)?

    private weak var history: NSToolbarItemGroup?
    private var returnTitle: String?
    private let pathControl = ReaderBreadcrumb()
    private weak var pathItem: NSToolbarItem?

    func setHistoricalTitle(_ name: String?) {
        pathControl.historicalTitle = name
    }

    func setEditingStatus(_ status: String, edited: Bool) {
        pathControl.edited = edited
        pathControl.editingStatus = status
    }

    func setPathWidth(_ width: CGFloat) { pathControl.pathWidth = width }

    private func updateOverflow() {
        guard let pathItem else { return }
        let menu = NSMenuItem(title: pathControl.toolTip ?? pathItem.label, action: nil, keyEquivalent: "")
        menu.submenu = pathControl.ancestorMenu()
        pathItem.menuFormRepresentation = menu
    }

    override init() {
        super.init()
        pathControl.onSelectFolder = { [weak self] url in self?.onRevealFolder?(url) }
        pathControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    func makeHistoryItem(identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let labels = [localized("Back"), localized("Forward")]
        let images = zip(["chevron.backward", "chevron.forward"], labels).map {
            NSImage(systemSymbolName: $0, accessibilityDescription: $1) ?? NSImage()
        }
        let item = NSToolbarItemGroup(
            itemIdentifier: identifier, images: images, selectionMode: .momentary,
            labels: labels, target: self, action: #selector(navigate(_:)))
        // A collapsed pop-up can be wider than both chevrons when Back
        // names a return destination. Let the pair overflow as a unit.
        item.controlRepresentation = .expanded
        item.label = localized("History")
        item.paletteLabel = item.label
        item.isNavigational = true
        item.autovalidates = false
        item.visibilityPriority = .init(rawValue: 1600)
        for (index, button) in item.subitems.enumerated() {
            button.toolTip = labels[index] + (index == 0 ? " (⌘[)" : " (⌘])")
            button.autovalidates = false
            button.isEnabled = false
        }
        history = item
        return item
    }

    func makePathItem(identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = localized("Document path")
        item.visibilityPriority = .user
        item.isNavigational = true
        item.isBordered = false
        item.autovalidates = false
        pathControl.inToolbar = true
        item.view = pathControl
        pathItem = item
        updateOverflow()
        return item
    }

    func makePathHeader() -> NSView {
        let header = NSView()
        pathControl.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(pathControl)
        NSLayoutConstraint.activate([
            pathControl.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            pathControl.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            pathControl.topAnchor.constraint(equalTo: header.topAnchor, constant: 6),
            pathControl.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -6),
            pathControl.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
        ])
        return header
    }

    func setPassageReturn(_ title: String?, canGoBack: Bool) {
        returnTitle = title
        guard let back = history?.subitems.first else { return }
        let label = title ?? localized("Back")
        if back.label != label {
            back.label = label
            back.image?.accessibilityDescription = label
            back.toolTip = label + " (⌘[)"
        }
        let enabled = title != nil || canGoBack
        if back.isEnabled != enabled { back.isEnabled = enabled }
    }

    func update(documentURL: URL, rootURL: URL, canGoBack: Bool, canGoForward: Bool) {
        history?.subitems[0].isEnabled = canGoBack || returnTitle != nil
        history?.subitems[1].isEnabled = canGoForward
        let urls = Self.pathURLs(documentURL: documentURL, rootURL: rootURL)
        guard pathControl.update(urls: urls) else { return }
        updateOverflow()
    }

    static func pathURLs(documentURL: URL, rootURL: URL) -> [URL] {
        let document = documentURL.standardizedFileURL
        let root = rootURL.standardizedFileURL
        let documentComponents = document.pathComponents
        let rootComponents = root.pathComponents
        guard documentComponents.starts(with: rootComponents) else { return [document] }
        var urls = [root]
        var current = root
        for component in documentComponents.dropFirst(rootComponents.count) {
            current.appendPathComponent(component)
            urls.append(current)
        }
        return urls
    }

    @objc private func navigate(_ sender: NSToolbarItemGroup) {
        let index = sender.selectedIndex
        guard sender.subitems.indices.contains(index), sender.subitems[index].isEnabled else { return }
        if index == 0 { onBack?() } else { onForward?() }
    }
}

/// Native text buttons provide visible path components even on systems where
/// NSPathControl's custom path items fail to paint. The overflow button keeps
/// every ancestor reachable without squeezing the document name out of view.
@MainActor
final class ReaderBreadcrumb: NSView {
    var onSelectFolder: ((URL) -> Void)?
    private(set) var componentNames: [String] = []
    private var urls: [URL] = []
    private var folders: [NSButton] = []
    private var separators: [NSImageView] = []
    private let file = NSTextField(labelWithString: "")
    private let overflow = ReaderActionButton()
    private var hiddenCount = 0
    var inToolbar = false {
        didSet {
            file.font = .systemFont(ofSize: 13, weight: .semibold)
            invalidateIntrinsicContentSize()
        }
    }

    init() {
        super.init(frame: .zero)
        setAccessibilityRole(.group)
        setAccessibilityLabel(localized("Document path"))
        file.font = .systemFont(ofSize: 12, weight: .medium)
        file.textColor = .labelColor
        file.lineBreakMode = .byTruncatingMiddle
        file.maximumNumberOfLines = 1
        let ancestorsLabel = localized("Show Parent Folders")
        overflow.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: ancestorsLabel)
        configure(overflow)
        overflow.target = self
        overflow.action = #selector(showAncestors)
        overflow.setAccessibilityLabel(ancestorsLabel)
        overflow.isHidden = true
        addSubview(file)
        addSubview(overflow)
    }

    required init?(coder: NSCoder) { nil }

    var historicalTitle: String? { didSet { if historicalTitle != oldValue { updateTitle() } } }
    var edited = false
    var editingStatus = "" { didSet { if editingStatus != oldValue { updateTitle() } } }

    private func updateTitle() {
        let name = historicalTitle ?? componentNames.last ?? ""
        let full = editingStatus.isEmpty ? name : name + " — " + editingStatus
        file.setAccessibilityLabel(full)
        file.toolTip = [urls.last?.path, editingStatus.isEmpty ? nil : editingStatus]
            .compactMap { $0 }.joined(separator: "\n")
        if editingStatus.isEmpty {
            file.stringValue = name
        } else {
            let title = NSMutableAttributedString()
            let width = (full as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold)
            ]).width
            let short = edited && width + 17 > pathWidth
            if short {
                title.append(
                    NSAttributedString(
                        string: "● ",
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.controlAccentColor,
                        ]))
            }
            title.append(
                NSAttributedString(
                    string: name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]))
            if !short {
                title.append(
                    NSAttributedString(
                        string: " — " + editingStatus,
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
                        ]))
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingMiddle
            title.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(0..<title.length))
            file.attributedStringValue = title
        }
        needsLayout = true
    }

    @discardableResult
    func update(urls: [URL]) -> Bool {
        // History availability can change while the path stays put. Preserve
        // keyboard focus and avoid looking up every folder name again.
        guard self.urls != urls else { return false }
        self.urls = urls
        componentNames = urls.map { FileManager.default.displayName(atPath: $0.path) }
        toolTip = componentNames.joined(separator: " / ")
        setAccessibilityValue(toolTip)
        overflow.toolTip = toolTip
        for view in folders as [NSView] + separators as [NSView] { view.removeFromSuperview() }
        folders = []
        separators = []
        for (index, name) in componentNames.dropLast().enumerated() {
            let button = ReaderActionButton(title: name, target: self, action: #selector(selectFolder(_:)))
            configure(button)
            button.tag = index
            button.attributedTitle = NSAttributedString(
                string: name,
                attributes: [
                    .font: NSFont.systemFont(ofSize: inToolbar ? 11 : 12),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ])
            button.toolTip = urls[index].path
            button.setAccessibilityLabel(String(format: localized("Reveal %@ in Files"), name))
            addSubview(button)
            folders.append(button)
            let separator = NSImageView(
                image: NSImage(systemSymbolName: "chevron.forward", accessibilityDescription: nil) ?? NSImage())
            separator.symbolConfiguration = .init(pointSize: 8, weight: .medium)
            separator.contentTintColor = .tertiaryLabelColor
            separator.setAccessibilityElement(false)
            addSubview(separator)
            separators.append(separator)
        }
        updateTitle()
        needsLayout = true
        return true
    }

    var pathWidth: CGFloat = 188 {
        didSet {
            guard pathWidth != oldValue else { return }
            updateTitle()
            invalidateIntrinsicContentSize()
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: pathWidth, height: inToolbar ? 40 : ReaderChrome.actionSize)
    }

    override func layout() {
        super.layout()
        let available = bounds.width
        guard available > 1 else { return }
        let mirrored = userInterfaceLayoutDirection == .rightToLeft
        func pathFrame(leading: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> NSRect {
            NSRect(x: mirrored ? available - leading - width : leading, y: y, width: width, height: height)
        }
        let filenameWidth = file.attributedStringValue.size().width
        let naturalFile = max(24, ceil(filenameWidth) + 12)
        let widths = folders.map { min(280, max(ReaderChrome.actionSize, ceil($0.attributedTitle.size().width) + 18)) }
        let separatorWidth: CGFloat = 15
        let overflowWidth = ReaderChrome.actionSize + 4
        var start = 0
        let subtitle = inToolbar && !folders.isEmpty
        let gapCount = max(0, folders.count - (subtitle ? 1 : 0))
        var remaining = widths.reduce(0, +) + CGFloat(gapCount) * separatorWidth + (subtitle ? 0 : naturalFile)
        while start < folders.count && remaining + (start > 0 ? overflowWidth : 0) > available {
            remaining -= widths[start] + separatorWidth
            start += 1
        }
        hiddenCount = start
        overflow.isHidden = start == 0
        let height: CGFloat = subtitle ? 20 : ReaderChrome.actionSize
        let y = subtitle ? 0 : (bounds.height - height) / 2
        var x: CGFloat = 0
        if start > 0 {
            overflow.frame = pathFrame(leading: x, y: y, width: min(available, overflowWidth - 3), height: height)
            x += overflowWidth
        }
        for (index, button) in folders.enumerated() {
            let shown = index >= start
            button.isHidden = !shown
            separators[index].isHidden = !shown || (subtitle && index == folders.count - 1)
            guard shown else { continue }
            button.frame = pathFrame(leading: x, y: y, width: widths[index], height: height)
            x += widths[index]
            separators[index].frame = pathFrame(leading: x + 3, y: y + (height - 10) / 2, width: 9, height: 10)
            x += separatorWidth
        }
        let fileHeight = file.intrinsicContentSize.height
        if subtitle { x = 5 }
        file.frame = pathFrame(
            leading: min(x, available), y: subtitle ? height : (bounds.height - fileHeight) / 2,
            width: max(0, min(naturalFile, available - x)), height: fileHeight)
    }

    private func configure(_ button: NSButton) {
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.controlSize = .regular
        button.font = .systemFont(ofSize: 12)
        button.cell?.lineBreakMode = .byTruncatingMiddle
        button.imagePosition = button === overflow ? .imageOnly : .noImage
    }

    @objc private func selectFolder(_ sender: NSButton) {
        // A delayed press must not follow the same index in a new path.
        guard folders.indices.contains(sender.tag), folders[sender.tag] === sender else { return }
        onSelectFolder?(urls[sender.tag])
    }

    @objc private func selectAncestor(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, urls.dropLast().contains(url) else { return }
        onSelectFolder?(url)
    }

    func ancestorMenu(limit: Int = .max) -> NSMenu {
        let menu = NSMenu()
        for (index, name) in componentNames.dropLast().prefix(limit).enumerated() {
            let item = menu.addItem(withTitle: name, action: #selector(selectAncestor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = urls[index]
        }
        return menu
    }

    @objc private func showAncestors() {
        let leading = userInterfaceLayoutDirection == .rightToLeft ? overflow.frame.maxX : overflow.frame.minX
        ancestorMenu(limit: hiddenCount).popUp(
            positioning: nil, at: NSPoint(x: leading, y: overflow.frame.minY), in: self)
    }
}
