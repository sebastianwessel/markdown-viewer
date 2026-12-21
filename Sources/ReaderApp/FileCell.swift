import AppKit

@MainActor
final class FileCell: NSTableCellView {
    private let subtitle = NSTextField(labelWithString: "")
    private let indicator = NSImageView()
    private let history = NSImageView()
    private var tint: NSColor = .labelColor
    private var subdued = false

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColors() }
    }

    private func applyColors() {
        let selected = backgroundStyle == .emphasized
        let foreground = NSColor.alternateSelectedControlTextColor
        textField?.textColor = selected ? foreground : subdued ? .secondaryLabelColor : .labelColor
        subtitle.textColor = selected ? foreground : .secondaryLabelColor
        for marker in [indicator, history] {
            (marker.cell as? MarkerImageCell)?.selected = selected
            marker.needsDisplay = true
        }
        imageView?.contentTintColor = imageView?.image?.isTemplate == true ? (selected ? foreground : tint) : nil
        imageView?.alphaValue = !selected && subdued && imageView?.image?.isTemplate == false ? 0.65 : 1
    }

    func configure(
        url: URL, folder: Bool, document: Bool, subdued: Bool,
        favorite: Bool, status: GitChange.Status?, subtitle path: String?, historical: Bool = false
    ) {
        self.subdued = subdued
        let name = url.lastPathComponent
        textField?.stringValue = name
        textField?.font = .systemFont(
            ofSize: NSFont.systemFontSize, weight: document || !subdued && folder ? .medium : .regular)
        subtitle.stringValue = path ?? ""
        subtitle.isHidden = path == nil
        if folder || favorite {
            let symbol = favorite ? "star.fill" : document ? "folder.fill" : "folder"
            imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        } else {
            imageView?.image = ProjectFileIcon.image(for: url)
        }
        let marker = status.flatMap { FileMarker($0, folder: folder) }
        history.isHidden = !historical
        indicator.isHidden = marker == nil
        indicator.image = marker.flatMap { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil) }
        indicator.contentTintColor = marker?.color
        let ordinaryTint: NSColor = document ? .controlAccentColor : .secondaryLabelColor
        tint = favorite ? .systemOrange : marker?.color ?? (historical ? .systemTeal : ordinaryTint)
        applyColors()
        let kind = folder && document ? sidebarString("containsDocuments") : nil
        let favoriteLabel = favorite ? sidebarString("Favorite") : nil
        let revision = historical ? sidebarString(folder ? "containsHistoricalFile" : "historicalFile") : nil
        let details = [marker?.description, revision, kind, favoriteLabel].compactMap { $0 }
        toolTip = ([url.path] + details).joined(separator: "\n")
        let label = ([name] + details + [path].compactMap { $0 }).joined(separator: ", ")
        setAccessibilityLabel(label)
        textField?.setAccessibilityLabel(label)
        textField?.setAccessibilityHelp(toolTip)
        setAccessibilityHelp(toolTip)
    }

    init() {
        super.init(frame: .zero)
        let icon = NSImageView()
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingMiddle
        subtitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        subtitle.lineBreakMode = .byTruncatingTail
        let labels = NSStackView(views: [label, subtitle])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        for field in [label, subtitle] {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor).isActive = true
        }
        indicator.identifier = .init("fileChange")
        history.identifier = .init("fileHistory")
        for marker in [history, indicator] {
            marker.cell = MarkerImageCell()
            marker.setAccessibilityElement(false)
            marker.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            marker.widthAnchor.constraint(equalToConstant: 18).isActive = true
            marker.heightAnchor.constraint(equalToConstant: 18).isActive = true
        }
        history.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        history.contentTintColor = .systemTeal
        let content = NSStackView(views: [labels, history, indicator])
        content.spacing = 4
        content.alignment = .centerY
        for child in [icon, content] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        imageView = icon
        textField = label
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            content.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }
}

private struct FileMarker {
    let description: String
    let symbol: String
    let color: NSColor

    init?(_ status: GitChange.Status, folder: Bool) {
        guard status != .clean else { return nil }
        switch folder ? .modified : status {
        case .modified:
            description = folder ? sidebarString("containsChanges") : localized("comparison.modified")
            symbol = folder ? "circle.fill" : "pencil"
            color = .systemOrange
        case .added, .untracked:
            description = status == .added ? localized("comparison.added") : sidebarString("untrackedFile")
            symbol = status == .added ? "plus.circle.fill" : "plus.circle"
            color = .systemGreen
        case .deleted:
            description = localized("comparison.removed")
            symbol = "minus.circle.fill"
            color = .systemRed
        case .renamed:
            description = localized("comparison.renamed")
            symbol = "arrow.right.circle.fill"
            color = .systemPurple
        case .clean: return nil
        }
    }
}

// AppKit turns template symbols white on selected rows. Preserve the status
// color and give it a neutral backing even if the user's accent matches it.
@MainActor
private final class MarkerImageCell: NSImageCell {
    var selected = false

    override var backgroundStyle: NSView.BackgroundStyle {
        get { .normal }
        set {}
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        if selected {
            NSColor.black.withAlphaComponent(0.65).setFill()
            NSBezierPath(ovalIn: NSRect(x: cellFrame.midX - 8, y: cellFrame.midY - 8, width: 16, height: 16)).fill()
        }
        super.draw(withFrame: cellFrame, in: controlView)
    }
}
