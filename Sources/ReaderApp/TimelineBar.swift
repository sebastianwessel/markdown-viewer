import AppKit
import ReaderRendering
import SwiftUI

func timelineString(_ key: String) -> String {
    localized(key, table: "TimelineBar")
}

@MainActor
final class TimelineBar: NSView {
    struct Item: Equatable {
        let date: Date
        let title: String
        let author: String
        let commit: String?
    }

    var onSelect: ((Int) -> Void)?
    var onVisit: (() -> Void)? {
        didSet {
            if onVisit != nil {
                button(visit, "clock.badge.checkmark", "sinceVisit", #selector(compareVisit))
                visit.imagePosition = .imageOnly
                visit.contentTintColor = .controlAccentColor
            } else {
                visit.removeFromSuperview()
            }
            needsLayout = true
        }
    }
    private let visit = ReaderActionButton()
    @objc private func compareVisit() {
        if visit.isEnabled { onVisit?() }
    }

    var onWillExpand: (() -> Void)?
    var onFocus: ((Bool) -> Void)?

    private let host = NSView()
    private lazy var background = ReaderChrome.glass(around: host, radius: 16)
    private let ruler = TimelineRuler()
    private let older = ReaderActionButton()
    private let newer = ReaderActionButton()
    private let last = ReaderActionButton()
    private let details = ReaderActionButton()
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
            button(
                last, reading ? "arrow.right.to.line" : "clock.arrow.circlepath",
                reading ? "latest" : "last", #selector(step(_:)))
            setExpanded(false)
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }
    private var slim: Bool { reading && !expanded }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: expanded ? 96 : slim ? 32 : 48)
    }

    init(
        frame: NSRect = .zero,
        increasedContrast: @escaping @MainActor (NSView) -> Bool = ReaderChrome.increasedContrast(in:)
    ) {
        super.init(frame: frame)
        ruler.increasedContrast = increasedContrast
        background.frame = bounds
        background.autoresizingMask = [.width, .height]
        addSubview(background)
        button(older, "chevron.left", "older", #selector(step(_:)))
        button(newer, "chevron.right", "newer", #selector(step(_:)))
        button(last, "clock.arrow.circlepath", "last", #selector(step(_:)))
        button(details, "chevron.up", "expand", #selector(toggleDetails))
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
        // Time runs from oldest on the left to latest on the right, matching
        // the physical arrow keys and the drawn stops in either UI language.
        ruler.userInterfaceLayoutDirection = .leftToRight
        ruler.focusRingType = .exterior
        ruler.isContinuous = true
        ruler.target = self
        ruler.action = #selector(scrub)
        ruler.setAccessibilityLabel(timelineString("slider"))
        ruler.setAccessibilityHelp(timelineString("scrub"))
        host.addSubview(ruler)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        update(items: [], selected: 0, scope: nil, focused: false, partial: false)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func displayOptionsChanged(_ notification: Notification) {
        ruler.needsDisplay = true
    }

    private func button(_ button: NSButton, _ symbol: String, _ key: String, _ action: Selector) {
        button.title = timelineString(key)
        ReaderChrome.configureAction(button, title: button.title, symbol: symbol)
        button.target = self
        button.action = action
        if button.superview == nil { host.addSubview(button) }
    }

    func update(items: [Item], selected: Int, scope: String?, focused: Bool, partial: Bool) {
        self.partial = partial
        if self.focused != focused { ruler.endInteraction() }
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
        visit.isEnabled = ruler.isEnabled && !newer.isEnabled
        details.isEnabled = ruler.isEnabled || hasScope
        let item = items.isEmpty ? nil : items[index]
        let ordinal = items.isEmpty ? 0 : index + 1
        let count = String(format: timelineString("position"), ordinal, items.count)
        position.stringValue = String(format: localized("changes.position"), ordinal, items.count)
        position.setAccessibilityValue(count)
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
        let scope = hasScope ? scopePicker.label(forSegment: focused ? 1 : 0) ?? "" : ""
        let summary = [
            count, scope, partial ? timelineString("partial") : "", subject.stringValue, metadata.stringValue,
        ]
        .filter { !$0.isEmpty }.joined(separator: ", ")
        ruler.setAccessibilityValueDescription(summary)
        position.toolTip = summary
        date.toolTip = summary
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // Limit the floating material without constraining the split divider.
        let width = min(680, bounds.width)
        background.frame = NSRect(x: (bounds.width - width) / 2, y: 0, width: width, height: bounds.height)
        ruler.slim = slim
        position.font = .monospacedDigitSystemFont(
            ofSize: slim ? NSFont.smallSystemFontSize : NSFont.systemFontSize, weight: .medium)
        // Expanded metadata already includes the full revision timestamp.
        date.isHidden = expanded && !partial
        ruler.showsCurrentDate = !expanded && !partial && !slim
        date.stringValue = partial ? timelineString("partialLabel") : ruler.dateLabel(selected)
        if slim {
            layoutRead(width)
            return
        }
        let narrow = width < 350
        let size: CGFloat = narrow ? ReaderChrome.actionSize : 32
        let edge: CGFloat = narrow ? 4 : 8
        let gap: CGFloat = narrow ? 0 : 4
        let y = 24 - size / 2
        let compact = width < 560
        last.imagePosition = compact ? .imageOnly : .imageLeading
        let lastWidth = compact ? size : ceil(last.intrinsicContentSize.width) + 10
        details.frame = NSRect(x: width - edge - size, y: y, width: size, height: size)
        last.frame = NSRect(x: details.frame.minX - lastWidth, y: y, width: lastWidth, height: size)
        visit.isHidden = width < 325
        visit.frame = last.frame.offsetBy(dx: -size - gap, dy: 0)
        visit.frame.size.width = size
        let end = onVisit == nil || visit.isHidden ? last.frame.minX : visit.frame.minX
        layoutPosition(endingAt: end - gap, center: 24, width: max(narrow ? 58 : 64, counterWidth))
        layoutRuler(start: edge, end: position.frame.minX - gap, height: 48, size: size)
        subject.isHidden = !expanded
        metadata.isHidden = !expanded
        scopePicker.isHidden = !expanded || !hasScope
        let picker = scopePicker.isHidden ? NSSize.zero : scopePicker.intrinsicContentSize
        scopePicker.frame = NSRect(
            x: width - picker.width - 14, y: 80 - picker.height / 2, width: picker.width, height: picker.height)
        let textWidth = max(0, width - 32 - picker.width)
        subject.frame = NSRect(x: 14, y: 69, width: textWidth, height: 18)
        metadata.frame = NSRect(x: 14, y: 49, width: max(0, width - 28), height: 15)
    }

    /// Keep a full-size pointer target even when the reader has little vertical space.
    private func layoutRead(_ width: CGFloat) {
        subject.isHidden = true
        metadata.isHidden = true
        let size = ReaderChrome.actionSize
        details.frame = NSRect(x: width - size - 4, y: 2, width: size, height: size)
        last.imagePosition = .imageOnly
        last.frame = details.frame.offsetBy(dx: -size, dy: 0)
        visit.frame = last.frame.offsetBy(dx: -size, dy: 0)
        visit.isHidden = width < 325
        let end = onVisit == nil || visit.isHidden ? last.frame.minX : visit.frame.minX

        // The ruler stays put as dates, digit counts and the selected change
        // vary. Extended metadata remains available by expansion and VoiceOver.
        let picker = scopePicker.intrinsicContentSize
        let countWidth = max(52, counterWidth)
        // Fit the scope next to the ruler when both arrows and a draggable
        // track still fit. Reserve the same date column at every stop.
        let trackRoom = end - countWidth - 58 - picker.width - 12 - 2 * size
        scopePicker.isHidden = !hasScope || trackRoom < 2 * size + 2 * TimelineRuler.standardInset
        scopePicker.frame = NSRect(x: 8, y: 16 - picker.height / 2, width: picker.width, height: picker.height)
        let scoped = hasScope && scopePicker.isHidden
        // A scope or coverage warning can replace the date, never the ordinal.
        if scoped && !partial {
            date.stringValue = scopePicker.label(forSegment: focused ? 1 : 0) ?? ""
        }
        let labelWidth = scoped || partial ? max(58, ceil(date.intrinsicContentSize.width)) : 58
        if width < 350 {
            layoutPosition(endingAt: end, center: 16, width: max(labelWidth, countWidth))
        } else {
            let dateWidth: CGFloat = scoped || partial || width >= 400 ? labelWidth : 0
            date.isHidden = dateWidth == 0
            date.frame = NSRect(x: end - dateWidth, y: 8, width: dateWidth, height: 16)
            position.frame = NSRect(x: date.frame.minX - countWidth, y: 8, width: countWidth, height: 16)
        }
        layoutRuler(
            start: scopePicker.isHidden ? 4 : picker.width + 12, end: position.frame.minX, height: 32, size: size)
    }

    // Reserve room for the localized count at the final stop. Crossing a
    // digit boundary while dragging must not move any stop under the pointer.
    private var counterWidth: CGFloat {
        guard let font = position.font else { return position.intrinsicContentSize.width }
        let count = ruler.items.count
        let maximum = String(format: localized("changes.position"), count, count)
        let size = maximum.size(withAttributes: [.font: font])
        return ceil(size.width) + 4
    }

    // Stack the two labels in one column when the document is pinched between
    // sidebars. The slider still needs a distinct stop for all 49 revisions.
    private func layoutPosition(endingAt edge: CGFloat, center: CGFloat, width: CGFloat) {
        let x = edge - width
        if date.isHidden {
            position.frame = NSRect(x: x, y: center - 9, width: width, height: 18)
            return
        }
        let separation: CGFloat = slim ? 0 : 1
        position.frame = NSRect(x: x, y: center + separation, width: width, height: slim ? 16 : 18)
        date.frame = NSRect(x: x, y: center - 16 - separation, width: width, height: 16)
    }

    private func layoutRuler(start: CGFloat, end: CGFloat, height: CGFloat, size: CGFloat) {
        older.frame = NSRect(x: start, y: (height - size) / 2, width: size, height: size)
        newer.frame = NSRect(x: end - size, y: older.frame.minY, width: size, height: size)
        ruler.frame = NSRect(
            x: older.frame.maxX, y: 0, width: max(0, newer.frame.minX - older.frame.maxX), height: height)
    }

    @objc private func changeScope() { onFocus?(scopePicker.selectedSegment == 1) }

    @objc private func toggleDetails() {
        setExpanded(!expanded)
        // Only animate the reader's explicit disclosure. History refresh and
        // restoring another document must leave its scroll geometry stable.
        guard window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        NSAnimationContext.animate(.snappy(duration: 0.24)) {
            superview?.layoutSubtreeIfNeeded()
        }
    }

    func setExpanded(_ value: Bool) {
        guard expanded != value else { return }
        if value { onWillExpand?() }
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

    // Magnify nearby marks without moving their stops. A stationary pointer
    // must resolve to the same change, including with Reduce Motion enabled.
    static func tickHeight(slim: Bool, major: Bool, distance: CGFloat?, reduceMotion: Bool) -> CGFloat {
        let resting: CGFloat = slim ? (major ? 12 : 5) : (major ? 16 : 7)
        guard !reduceMotion, let distance, distance < 32 else { return resting }
        let fraction = distance / 32
        let falloff = 1 - fraction * fraction
        return resting + 6 * falloff * falloff
    }
}

/// Keep native slider focus and accessibility. Draw and track the same ruler,
/// limiting the density of ticks for long histories without skipping changes.
@MainActor
private final class TimelineRuler: NSSlider {
    var increasedContrast: @MainActor (NSView) -> Bool = ReaderChrome.increasedContrast(in:)
    var items: [TimelineBar.Item] = [] {
        didSet {
            guard oldValue != items else { return }
            let sameDay =
                items.count > 1 && Calendar.current.isDate(items[0].date, inSameDayAs: items[items.count - 1].date)
            dateLabels = items.map { item in
                guard item.commit != nil else { return timelineString("now") }
                return sameDay
                    ? item.date.formatted(date: .omitted, time: .shortened)
                    : item.date.formatted(.dateTime.month(.abbreviated).day())
            }
            hasDistinctDates = dateLabels.contains { $0 != dateLabels.first }
            endInteraction()
            toolTip = items.count > 1 ? timelineString("scrub") : nil
            needsDisplay = true
        }
    }
    var slim = false { didSet { if oldValue != slim { needsDisplay = true } } }
    var showsCurrentDate = false { didSet { if oldValue != showsCurrentDate { needsDisplay = true } } }
    private var travel: CGFloat = 0
    private var lastScroll: TimeInterval = 0
    private var tracking: NSTrackingArea?
    private var interaction: PointerInteraction?
    private var hovered: Int?
    private var scrubbing = false {
        didSet {
            guard scrubbing != oldValue else { return }
            needsDisplay = true
            guard let window else { return }
            if scrubbing { NSCursor.closedHand.push() } else { NSCursor.pop() }
            window.invalidateCursorRects(for: self)
        }
    }

    private var dateLabels: [String] = []
    private var hasDistinctDates = false

    func dateLabel(_ index: Int) -> String { dateLabels.indices.contains(index) ? dateLabels[index] : "" }

    static let standardInset: CGFloat = 12
    private var endInset: CGFloat { bounds.width < 120 ? 7 : Self.standardInset }
    private var length: CGFloat { max(1, bounds.width - 2 * endInset) }

    // The system slider's knob is not drawn here. Give keyboard focus to
    // the whole interactive ruler, independent of the selected revision.
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 3, dy: 3) }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 6, yRadius: 6).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let hitArea = bounds.intersection(visibleRect)
        if isEnabled && items.count > 1 && !hitArea.isEmpty {
            addCursorRect(hitArea, cursor: scrubbing ? .closedHand : .openHand)
        }
    }

    // A drag and any unconsumed wheel movement belong to the stops seen
    // when the gesture began, never to the next document or selection.
    func endInteraction() {
        clearHover()
        travel = 0
        lastScroll = 0
        scrubbing = false
        window?.invalidateCursorRects(for: self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        endInteraction()
        interaction = newWindow.map { window in
            PointerInteraction(in: window) { [weak self] in self?.endInteraction() }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func setFrameSize(_ newSize: NSSize) {
        if frame.size != newSize { clearHover() }
        super.setFrameSize(newSize)
    }

    private func stop(at event: NSEvent) -> Int {
        let x = convert(event.locationInWindow, from: nil).x
        let fraction = min(1, max(0, (x - endInset) / length))
        return Int((fraction * maxValue).rounded())
    }

    // Let the reader inspect a stop without replacing the document or
    // invalidating the active comparison and Assistant context.
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        guard visibleRect.contains(convert(event.locationInWindow, from: nil)) else { return clearHover() }
        let index = stop(at: event)
        guard isEnabled, !scrubbing, index != hovered, items.indices.contains(index) else { return }
        hovered = index
        let item = items[index]
        let date = item.date.formatted(date: .abbreviated, time: .shortened)
        let info = [date, item.author].filter { !$0.isEmpty }.joined(separator: " · ")
        toolTip = [item.title, info].filter { !$0.isEmpty }.joined(separator: "\n")
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    private func clearHover() {
        guard hovered != nil else { return }
        hovered = nil
        toolTip = isEnabled ? timelineString("scrub") : nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !items.isEmpty else { return }
        let steps = max(1, items.count - 1)
        let majors = min(steps, max(1, Int(length / 10)))
        let subdivisions = max(1, min(8, Int(length / CGFloat(majors) / 5)))
        let showsDates = !slim && length > 80 && hasDistinctDates
        let center = bounds.midY - (showsDates ? 7 : 0)
        func tick(_ fraction: CGFloat, width: CGFloat, height: CGFloat, color: NSColor) {
            let x = endInset + length * fraction
            let rect = NSRect(x: x - width / 2, y: center - height / 2, width: width, height: height)
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
        }
        let contrast = increasedContrast(self)
        let current = items.count > 1 ? doubleValue / Double(steps) : 0.5
        let focus = scrubbing ? current : hovered.map { CGFloat($0) / CGFloat(steps) }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if items.count > 1 {
            for i in 0...(majors * subdivisions) {
                let major = i.isMultiple(of: subdivisions)
                let fraction = CGFloat(i) / CGFloat(majors * subdivisions)
                let height = TimelineBar.tickHeight(
                    slim: slim, major: major, distance: focus.map { abs(fraction - $0) * length },
                    reduceMotion: reduceMotion)
                tick(
                    fraction, width: major && !slim ? 2 : 1, height: height,
                    color: major
                        ? (contrast ? .labelColor : .secondaryLabelColor)
                        : (contrast ? .secondaryLabelColor : .tertiaryLabelColor))
            }
        }
        if let focus, hovered != integerValue && !scrubbing {
            tick(focus, width: 2, height: slim ? 21 : 26, color: .labelColor)
        }
        let engaged = scrubbing || hovered == integerValue
        let halo: CGFloat = (slim ? 9 : 12) + (engaged ? 4 : 0)
        tick(
            current, width: halo, height: slim ? 24 : 32,
            color: .controlAccentColor.withAlphaComponent(engaged ? 0.3 : 0.15))
        if contrast || NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor {
            // A solid outline separates the selection from the thin hover tick
            // even with a grayscale accent or reduced motion.
            tick(current, width: slim ? 7 : 8, height: slim ? 22 : 30, color: .labelColor)
        }
        tick(current, width: slim ? 3 : 4, height: slim ? 18 : 26, color: .controlAccentColor)
        guard showsDates else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: contrast ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ]
        let spans = min(items.count - 1, max(1, Int(length / 85)))
        var right: CGFloat = 0
        var previous = ""
        for i in 0...spans {
            let index = Int((CGFloat(steps * i) / CGFloat(spans)).rounded())
            // The adjacent status already says “Now” at the working copy.
            if showsCurrentDate, index == steps, index == integerValue, items[index].commit == nil { continue }
            let label = dateLabel(index)
            let width = label.size(withAttributes: attributes).width
            let x = endInset + length * CGFloat(index) / CGFloat(steps)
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
        scrubbing = true
        mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        // The last drag event can precede the final stop. Apply the release
        // position only while this same gesture still owns the track.
        mouseDragged(with: event)
        guard scrubbing else { return }
        scrubbing = false
        mouseMoved(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, scrubbing else { return }
        clearHover()
        move(stop(at: event) - integerValue)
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
        clearHover()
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
