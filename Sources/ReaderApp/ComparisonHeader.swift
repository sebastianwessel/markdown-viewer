import AppKit
import ReaderRendering

/// The comparison bar shares the breadcrumb's row when the reading pane is
/// wide enough. Narrow windows retain a complete clickable path on its own row.
@MainActor
final class ComparisonHeader: NSView {
    private let path: NSView?
    private let controls: NSView
    private let glassGroup = NSView()
    private var fileBar: DocumentFileBar?
    private var leadingRevision: NSLayoutConstraint?

    private enum Layout: Equatable {
        case reading(Bool)
        case shared(CGFloat)
        case stacked
        case accessory(split: Bool, wrap: Bool, shared: Bool)
    }
    @MainActor private struct Revision {
        let surface: NSView
        let label: NSTextField
        let preferredWidth: NSLayoutConstraint

        static func width(for label: NSTextField) -> CGFloat {
            12 + 6 + 2 * ReaderChrome.actionSize + 5 + ceil(label.intrinsicContentSize.width)
        }
    }

    private var revisions: [Revision] = []
    private let revisionGap: CGFloat = 6
    private var layoutMode: Layout?
    private var modeConstraints: [NSLayoutConstraint] = []

    init(path: NSView?, controls content: NSView) {
        self.path = path
        controls = ReaderChrome.glass(around: content, radius: 16)
        super.init(frame: .zero)
        // Give revision and navigation controls a single glass sampling pass.
        // Leave the default spacing at zero so neighboring actions never fuse.
        let container = NSGlassEffectContainerView()
        container.contentView = glassGroup
        container.translatesAutoresizingMaskIntoConstraints = false
        addSubview(container)
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: leadingAnchor),
            container.trailingAnchor.constraint(equalTo: trailingAnchor),
            container.topAnchor.constraint(equalTo: topAnchor),
            container.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        controls.translatesAutoresizingMaskIntoConstraints = false
        if let path {
            path.translatesAutoresizingMaskIntoConstraints = false
            addSubview(path)
            path.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true
            path.topAnchor.constraint(equalTo: topAnchor).isActive = true
        }
        guard path != nil else {
            showControls(false)
            return
        }
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)
        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
        ])
        showControls(false)
    }

    required init?(coder: NSCoder) { nil }

    func installFileBar(_ bar: DocumentFileBar) {
        fileBar = bar
        bar.translatesAutoresizingMaskIntoConstraints = false
        glassGroup.addSubview(bar)
        bar.onVisibilityChange = { [weak self] in
            guard let self else { return }
            updateLayout(for: bounds.width, split: revisions.first?.surface.isHidden == false)
        }
    }

    func installRevisions(
        _ left: NSTextField, _ first: NSSegmentedControl, _ right: NSTextField, _ second: NSSegmentedControl
    ) {
        // A split accessory sits over two different scroll views. The
        // system's window edge alone can leave lines sharp between groups.
        // Fade the in-window material to clear before the first visible line.
        let fade = NSVisualEffectView()
        fade.material = .contentBackground
        fade.blendingMode = .withinWindow
        fade.state = .active
        fade.maskImage = NSImage(size: NSSize(width: 2, height: 44), flipped: false) { rect in
            NSGradient(colors: [.clear, .black.withAlphaComponent(0.7), .black])?.draw(in: rect, angle: 90)
            return true
        }
        fade.translatesAutoresizingMaskIntoConstraints = false
        addSubview(fade, positioned: .below, relativeTo: nil)
        NSLayoutConstraint.activate([
            fade.leadingAnchor.constraint(equalTo: leadingAnchor),
            fade.trailingAnchor.constraint(equalTo: trailingAnchor),
            fade.topAnchor.constraint(equalTo: topAnchor),
            fade.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        for (label, choice) in [(left, first), (right, second)] {
            let width = Revision.width(for: label)
            let group = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 32))
            label.textColor = .labelColor
            group.addSubview(label)
            group.addSubview(choice)
            let surface = ReaderChrome.glass(around: group, radius: 16)
            surface.translatesAutoresizingMaskIntoConstraints = false
            surface.isHidden = true
            glassGroup.addSubview(surface)
            // AppKit can measure the segmented control as zero while the
            // accessory is hidden. Reserve both hit targets before showing it.
            let preferredWidth = surface.widthAnchor.constraint(equalToConstant: width)
            // Let the host reach its new width before deciding whether the
            // controls need a second row. Only the segment hit areas are fixed.
            preferredWidth.priority = .defaultLow
            revisions.append(Revision(surface: surface, label: label, preferredWidth: preferredWidth))
            NSLayoutConstraint.activate([
                preferredWidth,
                choice.widthAnchor.constraint(equalToConstant: 2 * ReaderChrome.actionSize),
                surface.heightAnchor.constraint(equalToConstant: 32),
                label.leadingAnchor.constraint(equalTo: group.leadingAnchor, constant: 12),
                label.centerYAnchor.constraint(equalTo: group.centerYAnchor),
                choice.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6),
                choice.centerYAnchor.constraint(equalTo: group.centerYAnchor),
                choice.trailingAnchor.constraint(equalTo: group.trailingAnchor, constant: -5),
            ])
        }
        leadingRevision = revisions[0].surface.leadingAnchor.constraint(
            equalTo: leadingAnchor, constant: ReaderChrome.gap)
        leadingRevision?.isActive = true
        NSLayoutConstraint.activate([
            revisions[1].surface.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ReaderChrome.gap),
            revisions[0].surface.centerYAnchor.constraint(equalTo: revisions[1].surface.centerYAnchor),
            revisions[0].surface.trailingAnchor.constraint(
                lessThanOrEqualTo: revisions[1].surface.leadingAnchor, constant: -revisionGap),
        ])
    }

    /// Draft and checkpoint comparisons can replace both revision titles.
    func updateRevisionSizes() {
        for revision in revisions {
            let width = Revision.width(for: revision.label)
            if revision.preferredWidth.constant != width { revision.preferredWidth.constant = width }
        }
    }

    func showControls(_ show: Bool, split: Bool = false) {
        // Unmount the glass and its content together. Inactive controls
        // must never draw, accept keys or reserve a row in Read or Edit.
        if show && controls.superview == nil {
            glassGroup.addSubview(controls)
            if path != nil { controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8).isActive = true }
        } else if !show {
            controls.removeFromSuperview()
        }
        updateLayout(for: bounds.width, split: split)
    }

    func updateLayout(for width: CGFloat, split: Bool) {
        // The split layout moves a segmented control to each pane. Return
        // that space to the breadcrumb before wrapping onto a second row.
        let controlsWidth: CGFloat = split ? 228 : 304
        let share = path != nil && width >= 304 + controlsWidth
        let bar = fileBar.flatMap { $0.isHidden ? nil : $0 }
        let modeSpace = (bar?.modeWidth ?? 0) + 2 * ReaderChrome.gap
        let mode: Layout
        if controls.superview == nil {
            mode = .reading(bar != nil)
        } else if !revisions.isEmpty {
            // The navigation controls stay centered over the gutter. Let
            // either translated revision label move the pair to its own row.
            let sideSpace = (width - controlsWidth) / 2
            let revisionWidth = max(revisions[0].preferredWidth.constant, revisions[1].preferredWidth.constant)
            let side = split ? ReaderChrome.gap + revisionWidth + revisionGap : 0
            mode = .accessory(split: split, wrap: sideSpace < side, shared: bar != nil && sideSpace >= side + modeSpace)
        } else {
            mode = share ? .shared(controlsWidth) : .stacked
        }
        guard layoutMode != mode else { return }
        layoutMode = mode
        for revision in revisions { revision.surface.isHidden = !split || controls.superview == nil }
        NSLayoutConstraint.deactivate(modeConstraints)
        let pathBottom = path?.bottomAnchor ?? topAnchor
        var barWidth: CGFloat?
        if case .accessory(let paired, let wrap, let shared) = mode {
            // Reserve the first slot for the tab switch, keeping the change
            // navigator centered on the gutter even as translations grow.
            let extra: CGFloat = shared || bar == nil ? 0 : 38
            leadingRevision?.constant = ReaderChrome.gap + (shared ? modeSpace : 0)
            if shared { barWidth = modeSpace }
            modeConstraints = [
                heightAnchor.constraint(equalToConstant: (wrap ? 76 : 44) + extra),
                controls.centerXAnchor.constraint(equalTo: centerXAnchor),
                controls.centerYAnchor.constraint(equalTo: topAnchor, constant: 22 + extra),
                controls.heightAnchor.constraint(equalToConstant: 32),
                controls.widthAnchor.constraint(equalToConstant: controlsWidth),
                revisions[0].surface.centerYAnchor.constraint(equalTo: bottomAnchor, constant: wrap ? -18 : -22),
            ]
            if paired && !wrap {
                modeConstraints += [
                    revisions[0].surface.trailingAnchor.constraint(
                        lessThanOrEqualTo: controls.leadingAnchor, constant: -revisionGap),
                    revisions[1].surface.leadingAnchor.constraint(
                        greaterThanOrEqualTo: controls.trailingAnchor, constant: revisionGap),
                ]
            }
        } else if case .shared(let width) = mode, let path {
            modeConstraints = [
                path.trailingAnchor.constraint(equalTo: controls.leadingAnchor),
                controls.widthAnchor.constraint(equalToConstant: width),
                controls.centerYAnchor.constraint(equalTo: centerYAnchor),
                controls.heightAnchor.constraint(equalToConstant: 32),
                bottomAnchor.constraint(equalTo: pathBottom),
            ]
        } else if case .reading(let hasBar) = mode {
            modeConstraints = [bottomAnchor.constraint(equalTo: pathBottom, constant: hasBar ? 44 : 0)]
            if let path { modeConstraints.append(path.trailingAnchor.constraint(equalTo: trailingAnchor)) }
        } else {
            modeConstraints = [
                controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                controls.topAnchor.constraint(equalTo: pathBottom),
                controls.heightAnchor.constraint(equalToConstant: 32),
                bottomAnchor.constraint(equalTo: controls.bottomAnchor, constant: 4),
            ]
            if let path { modeConstraints.append(path.trailingAnchor.constraint(equalTo: trailingAnchor)) }
        }
        if let bar {
            modeConstraints += [
                bar.leadingAnchor.constraint(equalTo: leadingAnchor),
                bar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
                bar.heightAnchor.constraint(equalToConstant: 32),
                barWidth.map { bar.widthAnchor.constraint(equalToConstant: $0) }
                    ?? bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            ]
        }
        NSLayoutConstraint.activate(modeConstraints)
    }
}
