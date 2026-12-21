import AppKit

func timelineString(_ key: String) -> String {
    localized(key, table: "TimelineBar")
}

@MainActor
final class TimelineBar: NSView {
    struct Item {
        let date: Date
        let title: String
        let author: String
        let commit: String?
    }

    var onSelect: ((Int) -> Void)?
    var onClose: (() -> Void)?
    var onFocus: ((Bool) -> Void)?

    private let host = NSView()
    private let ruler = TimelineRuler()
    private let older = NSButton()
    private let newer = NSButton()
    private let last = NSButton()
    private let details = NSButton()
    private let close = NSButton()
    private let position = NSTextField(labelWithString: "")
    private let date = NSTextField(labelWithString: "")
    private let subject = NSTextField(labelWithString: "")
    private let metadata = NSTextField(labelWithString: "")
    private let scopePicker = NSSegmentedControl()
    private var selected = 0
    private var partial = false
    private var expanded = false
    private var hasScope = false
    private var focused = false
    var reading = false {
        didSet {
            guard reading != oldValue else { return }
            setExpanded(false)
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }
    private var slim: Bool { reading && !expanded }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: expanded ? 112 : slim ? 42 : 60)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let background: NSView
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 20
            glass.contentView = host
            background = glass
        } else {
            let material = NSVisualEffectView()
            material.material = .popover
            material.blendingMode = .withinWindow
            material.wantsLayer = true
            material.layer?.cornerRadius = 16
            material.layer?.masksToBounds = true
            material.addSubview(host)
            host.autoresizingMask = [.width, .height]
            background = material
        }
        background.frame = bounds
        background.autoresizingMask = [.width, .height]
        addSubview(background)
        button(older, "chevron.left", "older", #selector(step(_:)))
        button(newer, "chevron.right", "newer", #selector(step(_:)))
        button(last, "clock.arrow.circlepath", "last", #selector(step(_:)))
        button(details, "chevron.up", "expand", #selector(toggleDetails))
        button(close, "xmark", "close", #selector(closeTimeline))
        for label in [subject, metadata, position, date] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            host.addSubview(label)
        }
        subject.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        position.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        for label in [metadata, date] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
        }
        position.alignment = .center
        date.alignment = .center
        scopePicker.segmentCount = 2
        scopePicker.setLabel(timelineString("file"), forSegment: 0)
        scopePicker.setAccessibilityLabel(timelineString("scope"))
        scopePicker.target = self
        scopePicker.action = #selector(changeScope)
        host.addSubview(scopePicker)
        ruler.isContinuous = true
        ruler.target = self
        ruler.action = #selector(scrub)
        ruler.setAccessibilityLabel(timelineString("slider"))
        ruler.toolTip = timelineString("scrub")
        host.addSubview(ruler)
        update(items: [], selected: 0, scope: nil, focused: false, partial: false)
    }

    required init?(coder: NSCoder) { nil }

    private func button(_ button: NSButton, _ symbol: String, _ key: String, _ action: Selector) {
        button.isBordered = false
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.title = timelineString(key)
        button.imagePosition = .imageOnly
        button.toolTip = button.title
        button.setAccessibilityLabel(button.title)
        button.target = self
        button.action = action
        if button.superview == nil { host.addSubview(button) }
    }

    func update(items: [Item], selected: Int, scope: String?, focused: Bool, partial: Bool) {
        self.partial = partial
        self.focused = focused
        hasScope = scope != nil
        scopePicker.setLabel(scope ?? "", forSegment: 1)
        scopePicker.selectedSegment = scope != nil && focused ? 1 : 0
        ruler.items = items
        ruler.maxValue = Double(max(1, items.count - 1))
        ruler.isEnabled = items.count > 1
        display(min(max(0, selected), max(0, items.count - 1)))
    }

    private func display(_ index: Int) {
        selected = index
        let items = ruler.items
        ruler.integerValue = index
        older.isEnabled = index > 0
        newer.isEnabled = index + 1 < items.count
        last.isEnabled = newer.isEnabled
        if reading {
            button(last, "arrow.right.to.line", "latest", #selector(step(_:)))
        } else {
            button(last, "clock.arrow.circlepath", "last", #selector(step(_:)))
        }
        let item = items.isEmpty ? nil : items[index]
        let ordinal = items.isEmpty ? 0 : index + 1
        let count = String(format: timelineString("position"), ordinal, items.count)
        position.stringValue = "\(ordinal) / \(items.count)"
        position.setAccessibilityValue(count)
        date.stringValue = partial ? timelineString("partialLabel") : ruler.dateLabel(index)
        date.textColor = partial ? .labelColor : .secondaryLabelColor
        subject.stringValue = item?.title ?? ""
        let working = localized("workingCopy", table: "ComparisonFooter")
        let revision = item?.commit.map { String($0.prefix(8)) } ?? (subject.stringValue == working ? "" : working)
        metadata.stringValue =
            item.map {
                [$0.date.formatted(date: .abbreviated, time: .shortened), revision, $0.author]
                    .filter { !$0.isEmpty }.joined(separator: "  ·  ")
            } ?? ""
        subject.toolTip = subject.stringValue
        metadata.toolTip = metadata.stringValue
        let summary = [count, partial ? timelineString("partial") : "", subject.stringValue, metadata.stringValue]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        ruler.setAccessibilityValueDescription(summary)
        position.toolTip = summary
        date.toolTip = summary
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        ruler.slim = slim
        if slim {
            layoutRead(width)
            return
        }
        position.stringValue = "\(selected + 1) / \(ruler.items.count)"
        let compact = width < 560
        last.imagePosition = compact ? .imageOnly : .imageLeading
        let lastWidth = compact ? 32 : ceil(last.intrinsicContentSize.width) + 10
        // Keep the ruler stationary as the selected date and ordinal change.
        let digits = String(ruler.items.count).count
        let positionWidth: CGFloat = max(64, CGFloat(digits * 16 + 18))
        close.frame = NSRect(x: width - 40, y: 14, width: 32, height: 32)
        details.frame = close.frame.offsetBy(dx: -32, dy: 0)
        last.frame = NSRect(x: details.frame.minX - lastWidth, y: 14, width: lastWidth, height: 32)
        position.frame = NSRect(x: last.frame.minX - positionWidth - 4, y: 31, width: positionWidth, height: 18)
        date.frame = NSRect(x: position.frame.minX, y: 13, width: positionWidth, height: 16)
        older.frame = NSRect(x: 8, y: 14, width: 32, height: 32)
        newer.frame = NSRect(x: position.frame.minX - 36, y: 14, width: 32, height: 32)
        ruler.frame = NSRect(x: 40, y: 6, width: max(0, newer.frame.minX - 40), height: 48)
        subject.isHidden = !expanded
        metadata.isHidden = !expanded
        scopePicker.isHidden = !expanded || !hasScope
        let picker = scopePicker.isHidden ? NSSize.zero : scopePicker.intrinsicContentSize
        scopePicker.frame = NSRect(
            x: width - picker.width - 14, y: 91 - picker.height / 2, width: picker.width, height: picker.height)
        let textWidth = max(0, width - 32 - picker.width)
        subject.frame = NSRect(x: 14, y: 84, width: textWidth, height: 18)
        metadata.frame = NSRect(x: 14, y: 58, width: max(0, width - 28), height: 16)
    }

    /// Keep a full-size pointer target even when the reader has little vertical space.
    private func layoutRead(_ width: CGFloat) {
        subject.isHidden = true
        metadata.isHidden = true
        close.frame = NSRect(x: width - 36, y: 5, width: 32, height: 32)
        details.frame = close.frame.offsetBy(dx: -32, dy: 0)
        last.imagePosition = .imageOnly
        last.frame = details.frame.offsetBy(dx: -32, dy: 0)
        position.frame = NSRect(x: last.frame.minX - 60, y: 21, width: 60, height: 17)
        date.frame = NSRect(x: position.frame.minX, y: 5, width: 60, height: 16)
        scopePicker.isHidden = !hasScope || width < 490
        let picker = scopePicker.isHidden ? NSSize.zero : scopePicker.intrinsicContentSize
        scopePicker.frame = NSRect(x: 10, y: 21 - picker.height / 2, width: picker.width, height: picker.height)
        older.frame = NSRect(x: 4 + (scopePicker.isHidden ? 0 : picker.width + 12), y: 5, width: 32, height: 32)
        newer.frame = NSRect(x: position.frame.minX - 32, y: 5, width: 32, height: 32)
        ruler.frame = NSRect(x: older.frame.maxX, y: 1, width: max(0, newer.frame.minX - older.frame.maxX), height: 40)
        let narrowScope = hasScope && scopePicker.isHidden
        if narrowScope {
            position.stringValue = scopePicker.label(forSegment: focused ? 1 : 0) ?? ""
        } else {
            position.stringValue = "\(selected + 1) / \(ruler.items.count)"
        }
    }

    @objc private func changeScope() { onFocus?(scopePicker.selectedSegment == 1) }
    @objc private func closeTimeline() { onClose?() }

    @objc private func toggleDetails() { setExpanded(!expanded) }

    func setExpanded(_ value: Bool) {
        guard expanded != value else { return }
        expanded = value
        button(
            details, expanded ? "chevron.down" : "chevron.up", expanded ? "collapse" : "expand",
            #selector(toggleDetails))
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    @objc private func step(_ sender: NSButton) {
        select(sender === last ? ruler.items.count - 1 : selected + (sender === older ? -1 : 1))
    }

    @objc private func scrub() { select(Int(ruler.doubleValue.rounded())) }

    private func select(_ index: Int) {
        guard ruler.items.indices.contains(index), index != selected else {
            ruler.integerValue = selected
            return
        }
        display(index)
        onSelect?(index)
    }
}

/// Keep native slider focus and accessibility. Draw and track the same ruler,
/// limiting the density of ticks for long histories without skipping changes.
@MainActor
private final class TimelineRuler: NSSlider {
    var items: [TimelineBar.Item] = [] { didSet { needsDisplay = true } }
    var slim = false { didSet { if oldValue != slim { needsDisplay = true } } }
    private var travel: CGFloat = 0
    private var lastScroll: TimeInterval = 0

    func dateLabel(_ index: Int) -> String {
        guard items.indices.contains(index) else { return "" }
        let item = items[index]
        guard item.commit != nil else { return timelineString("now") }
        if items.count > 1, let first = items.first, let last = items.last,
            Calendar.current.isDate(first.date, inSameDayAs: last.date)
        {
            return item.date.formatted(date: .omitted, time: .shortened)
        }
        return item.date.formatted(.dateTime.month(.abbreviated).day())
    }

    private var length: CGFloat { max(1, bounds.width - 24) }

    override func draw(_ dirtyRect: NSRect) {
        guard !items.isEmpty else { return }
        let steps = max(1, items.count - 1)
        let majors = min(steps, max(1, Int(length / 10)))
        let subdivisions = max(1, min(8, Int(length / CGFloat(majors) / 5)))
        let center = bounds.midY - (slim ? 0 : 7)
        func tick(_ fraction: CGFloat, width: CGFloat, height: CGFloat, color: NSColor) {
            let x = 12 + length * fraction
            let rect = NSRect(x: x - width / 2, y: center - height / 2, width: width, height: height)
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
        }
        if items.count > 1 {
            for i in 0...(majors * subdivisions) {
                let major = i.isMultiple(of: subdivisions)
                tick(
                    CGFloat(i) / CGFloat(majors * subdivisions), width: major ? 2 : 1, height: major ? 18 : 8,
                    color: major ? .secondaryLabelColor : .tertiaryLabelColor)
            }
        }
        let current = items.count > 1 ? doubleValue / Double(steps) : 0.5
        tick(current, width: 12, height: 34, color: .controlAccentColor.withAlphaComponent(0.15))
        tick(current, width: 4, height: 28, color: .controlAccentColor)
        guard !slim else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let spans = min(items.count - 1, max(1, Int(length / 85)))
        var right: CGFloat = 0
        var previous = ""
        for i in 0...spans {
            let index = spans > 0 ? Int((CGFloat(steps * i) / CGFloat(spans)).rounded()) : 0
            let label = dateLabel(index)
            let width = label.size(withAttributes: attributes).width
            let x = items.count == 1 ? bounds.midX : 12 + length * CGFloat(index) / CGFloat(steps)
            let start = min(max(0, x - width / 2), bounds.width - width)
            guard start >= right, label != previous else { continue }
            label.draw(at: NSPoint(x: start, y: bounds.maxY - 15), withAttributes: attributes)
            right = start + width + 6
            previous = label
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        mouseDragged(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        let fraction = min(1, max(0, (x - 12) / length))
        move(Int((fraction * maxValue).rounded()) - integerValue)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 125: move(-1)
        case 124, 126: move(1)
        case 115: move(-integerValue)
        case 119: move(items.count - 1 - integerValue)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformIncrement() -> Bool { move(1) }
    override func accessibilityPerformDecrement() -> Bool { move(-1) }

    @discardableResult
    private func move(_ step: Int) -> Bool {
        guard isEnabled, step != 0, items.indices.contains(integerValue + step) else { return false }
        integerValue += step
        return sendAction(action, to: target)
    }

    override func scrollWheel(with event: NSEvent) {
        guard isEnabled, event.modifierFlags.intersection([.control, .command]).isEmpty else {
            return super.scrollWheel(with: event)
        }
        guard event.momentumPhase.isEmpty else { return }
        let x = event.scrollingDeltaX
        let y = event.scrollingDeltaY
        let delta = abs(x) > abs(y) ? -x : y
        if event.timestamp - lastScroll > 0.21 || travel.sign != delta.sign { travel = 0 }
        lastScroll = event.timestamp
        travel += delta
        if delta != 0 && (!event.hasPreciseScrollingDeltas || abs(travel) >= 40) {
            move(delta > 0 ? 1 : -1)
            travel = 0
        }
    }
}
