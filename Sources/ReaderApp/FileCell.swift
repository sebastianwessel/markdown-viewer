import AppKit

@MainActor
final class FileCell: NSTableCellView {
    private let subtitle = NSTextField(labelWithString: "")
    private let indicator = NSImageView()
    private var tint: NSColor = .labelColor
    private var markerColor: NSColor = .labelColor
    private var subdued = false

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColors() }
    }

    private func applyColors() {
        let selected = backgroundStyle == .emphasized
        let foreground = NSColor.alternateSelectedControlTextColor
        textField?.textColor = selected ? foreground : subdued ? .secondaryLabelColor : .labelColor
        subtitle.textColor = selected ? foreground : .secondaryLabelColor
        indicator.contentTintColor = selected ? foreground : markerColor
        imageView?.contentTintColor = imageView?.image?.isTemplate == true ? (selected ? foreground : tint) : nil
        imageView?.alphaValue = !selected && subdued && imageView?.image?.isTemplate == false ? 0.65 : 1
    }

    func configure(
        url: URL, folder: Bool, document: Bool, subdued: Bool,
        favorite: Bool, status: GitChange.Status?, subtitle path: String?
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
        indicator.isHidden = marker == nil
        indicator.image = marker.flatMap { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil) }
        markerColor = marker?.color ?? .secondaryLabelColor
        tint = favorite ? .systemOrange : marker?.color ?? (document ? .controlAccentColor : .secondaryLabelColor)
        applyColors()
        let kind = folder && document ? sidebarString("containsDocuments") : nil
        let favoriteLabel = favorite ? sidebarString("Favorite") : nil
        let details = [marker?.description, kind, favoriteLabel].compactMap { $0 }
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
        indicator.setAccessibilityElement(false)
        indicator.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        let content = NSStackView(views: [labels, indicator])
        content.spacing = 4
        content.alignment = .centerY
        indicator.setContentCompressionResistancePriority(.required, for: .horizontal)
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
        switch folder ? .modified : status {
        case .modified:
            description = folder ? sidebarString("containsChanges") : localized("comparison.modified")
            symbol = "circle.fill"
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
