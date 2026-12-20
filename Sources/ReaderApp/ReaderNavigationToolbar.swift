import AppKit

/// Native history controls and a path confined to the browser's current root.
@MainActor
final class ReaderNavigationToolbar: NSObject {
    var onBack: (() -> Void)?
    var onForward: (() -> Void)?
    var onRevealFolder: ((URL) -> Void)?

    private let backButton = NSButton()
    private let forwardButton = NSButton()
    private let backMenuItem = NSMenuItem(title: localized("Back"), action: #selector(goBack), keyEquivalent: "")
    private let forwardMenuItem = NSMenuItem(title: localized("Forward"), action: #selector(goForward), keyEquivalent: "")
    private let pathControl = ReaderBreadcrumb()

    override init() {
        super.init()
        configure(backButton, symbol: "chevron.left", label: localized("Back"), action: #selector(goBack))
        configure(forwardButton, symbol: "chevron.right", label: localized("Forward"), action: #selector(goForward))
        backButton.toolTip = backMenuItem.title + " (⌘[)"
        forwardButton.toolTip = forwardMenuItem.title + " (⌘])"
        backButton.isEnabled = false
        forwardButton.isEnabled = false
        for item in [backMenuItem, forwardMenuItem] {
            item.target = self
            item.isEnabled = false
        }
        pathControl.onSelectFolder = { [weak self] url in self?.onRevealFolder?(url) }
        pathControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    func makeHistoryItem(identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let stack = NSStackView(views: [backButton, forwardButton])
        stack.orientation = .horizontal
        stack.spacing = 0
        stack.alignment = .centerY
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = localized("History")
        item.paletteLabel = item.label
        item.isNavigational = true
        item.visibilityPriority = .high
        item.view = stack
        let overflow = NSMenuItem(title: item.label, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: item.label)
        menu.autoenablesItems = false
        for command in [backMenuItem, forwardMenuItem] {
            command.menu?.removeItem(command)
            menu.addItem(command)
        }
        overflow.submenu = menu
        item.menuFormRepresentation = overflow
        stack.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return item
    }

    func makePathHeader() -> NSView {
        let header = NSView()
        let separator = NSBox()
        separator.boxType = .separator
        for view in [pathControl, separator] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        NSLayoutConstraint.activate([
            pathControl.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            pathControl.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            pathControl.topAnchor.constraint(equalTo: header.topAnchor, constant: 4),
            pathControl.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -4),
            pathControl.heightAnchor.constraint(equalToConstant: 28),
            separator.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
        ])
        return header
    }

    func update(documentURL: URL, rootURL: URL, canGoBack: Bool, canGoForward: Bool) {
        backButton.isEnabled = canGoBack
        forwardButton.isEnabled = canGoForward
        backMenuItem.isEnabled = canGoBack
        forwardMenuItem.isEnabled = canGoForward
        pathControl.update(urls: Self.pathURLs(documentURL: documentURL, rootURL: rootURL))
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

    private func configure(_ button: NSButton, symbol: String, label: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly
        button.bezelStyle = .automatic
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
    }

    @objc private func goBack() { if backButton.isEnabled { onBack?() } }
    @objc private func goForward() { if forwardButton.isEnabled { onForward?() } }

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
    private let overflow = NSButton()
    private var hiddenCount = 0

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

    func update(urls: [URL]) {
        // History availability can change while the path stays put. Preserve
        // keyboard focus and avoid looking up every folder name again.
        guard self.urls != urls else { return }
        self.urls = urls
        componentNames = urls.map { FileManager.default.displayName(atPath: $0.path) }
        toolTip = componentNames.joined(separator: " / ")
        setAccessibilityValue(toolTip)
        overflow.toolTip = toolTip
        for view in folders as [NSView] + separators as [NSView] { view.removeFromSuperview() }
        folders = []
        separators = []
        for (index, name) in componentNames.dropLast().enumerated() {
            let button = NSButton(title: name, target: self, action: #selector(selectFolder(_:)))
            configure(button)
            button.tag = index
            button.attributedTitle = NSAttributedString(string: name, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor
            ])
            button.toolTip = urls[index].path
            button.setAccessibilityLabel(String(format: localized("Reveal %@ in Files"), name))
            addSubview(button)
            folders.append(button)
            let separator = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())
            separator.symbolConfiguration = .init(pointSize: 8, weight: .medium)
            separator.contentTintColor = .tertiaryLabelColor
            separator.setAccessibilityElement(false)
            addSubview(separator)
            separators.append(separator)
        }
        file.stringValue = componentNames.last ?? ""
        file.toolTip = urls.last?.path
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let available = bounds.width
        guard available > 1 else { return }
        let filenameWidth = (file.stringValue as NSString).size(withAttributes: [.font: file.font ?? NSFont.systemFont(ofSize: 12)]).width
        let naturalFile = max(24, ceil(filenameWidth) + 12)
        let widths = folders.map { min(280, max(24, ceil($0.attributedTitle.size().width) + 6)) }
        let separatorWidth: CGFloat = 15
        let overflowWidth: CGFloat = 26
        var start = 0
        var remaining = widths.reduce(0, +) + CGFloat(folders.count) * separatorWidth + naturalFile
        while start < folders.count && remaining + (start > 0 ? overflowWidth : 0) > available {
            remaining -= widths[start] + separatorWidth
            start += 1
        }
        hiddenCount = start
        overflow.isHidden = start == 0
        let y = (bounds.height - 22) / 2
        var x: CGFloat = 0
        if start > 0 {
            overflow.frame = NSRect(x: x, y: y, width: overflowWidth - 3, height: 22)
            x += overflowWidth
        }
        for (index, button) in folders.enumerated() {
            let shown = index >= start
            button.isHidden = !shown
            separators[index].isHidden = !shown
            guard shown else { continue }
            button.frame = NSRect(x: x, y: y, width: widths[index], height: 22)
            x += widths[index]
            separators[index].frame = NSRect(x: x + 3, y: (bounds.height - 10) / 2, width: 9, height: 10)
            x += separatorWidth
        }
        let fileHeight = file.intrinsicContentSize.height
        file.frame = NSRect(x: x, y: (bounds.height - fileHeight) / 2,
                            width: max(0, min(naturalFile, available - x)), height: fileHeight)
    }

    private func configure(_ button: NSButton) {
        button.isBordered = false
        button.bezelStyle = .inline
        button.controlSize = .small
        button.font = .systemFont(ofSize: 12)
        button.cell?.lineBreakMode = .byTruncatingMiddle
        button.imagePosition = button === overflow ? .imageOnly : .noImage
    }

    @objc private func selectFolder(_ sender: NSButton) {
        guard urls.indices.contains(sender.tag), sender.tag < urls.count - 1 else { return }
        onSelectFolder?(urls[sender.tag])
    }

    @objc private func selectAncestor(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        onSelectFolder?(url)
    }

    @objc private func showAncestors() {
        let menu = NSMenu()
        for (index, name) in componentNames.prefix(hiddenCount).enumerated() {
            let item = menu.addItem(withTitle: name, action: #selector(selectAncestor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = urls[index]
        }
        menu.popUp(positioning: nil, at: NSPoint(x: overflow.frame.minX, y: overflow.frame.minY), in: self)
    }
}
