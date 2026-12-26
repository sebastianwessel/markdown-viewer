import AppKit
import ReaderRendering

/// The relationship view uses the same rows, selection and source actions as
/// the list. Only the leading connector and the labels change presentation.
@MainActor
final class RelatedPassageMap: NSTableCellView {
    private let node = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private let connection = NSTextField(labelWithString: "")
    private let isSource: Bool
    private let endsHere: Bool
    private let inferred: Bool
    private let tone: NSColor

    override var isFlipped: Bool { true }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateAppearance() }
    }

    /// A source without a selected excerpt is a noninteractive header.
    /// A selected source is an ordinary checkable row at index zero.
    init(
        path: String, edge: String, reason: RelatedPassage.Reason, last: Bool, checkbox: NSButton?,
        heading: String? = nil
    ) {
        self.isSource = reason == .selection
        self.endsHere = last
        self.inferred = [.possible, .semantic, .ambiguous].contains(reason)
        let symbol: String
        switch reason {
        case .selection: (tone, symbol) = (.controlAccentColor, "doc.text.fill")
        case .linked: (tone, symbol) = (.systemBlue, "link")
        case .backlink: (tone, symbol) = (.systemTeal, "arrow.uturn.backward")
        case .possible: (tone, symbol) = (.systemIndigo, "text.magnifyingglass")
        case .semantic: (tone, symbol) = (.systemPurple, "point.3.connected.trianglepath.dotted")
        case .ambiguous: (tone, symbol) = (.systemOrange, "questionmark")
        }
        super.init(frame: .zero)
        node.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        node.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        node.setAccessibilityElement(false)
        let location = "⁨" + path + "⁩"
        titleField.stringValue = heading ?? location
        titleField.font = .preferredFont(forTextStyle: .headline)
        titleField.lineBreakMode = .byTruncatingMiddle
        connection.stringValue = heading == nil ? edge : location + " · " + edge
        connection.font = .preferredFont(forTextStyle: .caption1)
        connection.lineBreakMode = .byTruncatingTail
        textField = titleField
        let header = edge.isEmpty
        connection.isHidden = header
        let check = checkbox.flatMap { $0.isHidden ? nil : $0 }
        if let check {
            check.translatesAutoresizingMaskIntoConstraints = false
            addSubview(check)
            NSLayoutConstraint.activate([
                check.widthAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
                check.heightAnchor.constraint(equalToConstant: ReaderChrome.actionSize),
                check.centerYAnchor.constraint(equalTo: centerYAnchor),
                check.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            ])
        }
        for field in [titleField, connection] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.maximumNumberOfLines = 1
            field.setContentHuggingPriority(.init(200), for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: isSource ? 38 : 68),
                field.trailingAnchor.constraint(equalTo: check?.leadingAnchor ?? trailingAnchor, constant: -6),
            ])
        }
        addSubview(node)
        node.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            node.leadingAnchor.constraint(equalTo: leadingAnchor, constant: isSource ? 8 : 38),
            node.centerYAnchor.constraint(equalTo: centerYAnchor),
            node.widthAnchor.constraint(equalToConstant: 16),
            node.heightAnchor.constraint(equalToConstant: 16),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor, constant: header ? 0 : -8),
            connection.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 10),
        ])
        updateAppearance()
        let spoken = [path, heading, edge].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        setAccessibilityLabel(spoken)
        toolTip = spoken
    }

    required init?(coder: NSCoder) { nil }

    private func updateAppearance() {
        let emphasized = backgroundStyle == .emphasized
        node.contentTintColor = emphasized ? .alternateSelectedControlTextColor : tone
        connection.textColor = emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
        titleField.textColor = emphasized ? .alternateSelectedControlTextColor : .labelColor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: rtl ? bounds.maxX - x : bounds.minX + x, y: y)
        }
        let middle = bounds.midY
        let ink = backgroundStyle == .emphasized ? NSColor.alternateSelectedControlTextColor : tone
        let stem = NSBezierPath()
        stem.lineWidth = 1.5
        stem.move(to: point(16, isSource ? middle + 13 : bounds.minY))
        stem.line(to: point(16, endsHere ? middle - 11 : bounds.maxY))
        let trunkColor: NSColor = backgroundStyle == .emphasized ? ink : .tertiaryLabelColor
        trunkColor.setStroke()
        stem.stroke()
        if !isSource {
            let branch = NSBezierPath()
            branch.lineWidth = 1.5
            branch.lineCapStyle = .round
            if inferred { branch.setLineDash([2, 4], count: 2, phase: 0) }
            branch.move(to: point(16, middle - 11))
            branch.curve(to: point(27, middle), controlPoint1: point(16, middle - 4), controlPoint2: point(20, middle))
            branch.line(to: point(33, middle))
            ink.setStroke()
            branch.stroke()
        }
        let center = point(isSource ? 16 : 46, middle)
        let badge = NSBezierPath(ovalIn: NSRect(x: center.x - 13, y: center.y - 13, width: 26, height: 26))
        ink.withAlphaComponent(0.13).setFill()
        badge.fill()
    }
}
