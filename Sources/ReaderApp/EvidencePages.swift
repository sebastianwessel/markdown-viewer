import ReaderRendering
import SwiftUI

func evidenceString(_ key: String) -> String {
    localized(key, table: "Evidence")
}

/// Keep confirmation and document validation in the owning review workflow.
struct EvidenceAction {
    let title: String
    let symbol: String
    let perform: () -> Void
}

/// The selected pair is a local reading choice, independent of checkmarks and Assistant scope.
struct EvidencePages: View {
    let source: RelatedPassage
    let related: [RelatedPassage]
    var path: (RelatedPassage) -> String = { $0.url.lastPathComponent }
    var focus: NSRange?
    var revision: String?
    var launcherOnly = false
    var initialIndex = 0
    var suppliesDefinition = false
    var fix: KnowledgeFix?
    var onReview: (() -> Void)?
    var next: EvidenceAction?
    var widget = false
    var embedded = false
    var openDraft: (() -> Void)?
    var presentCanvas: ((EvidencePages) -> Bool)?
    var closeCanvas: (() -> Void)?
    let onOpen: (RelatedPassage) -> Void

    @State private var index = 0
    @State private var lens = EvidenceLens()
    @State private var expanded = false
    @State private var destination: RelatedPassage?
    @State private var afterDismissal: (() -> Void)?
    @State private var proposalHeight: CGFloat = 0
    @Environment(\.colorScheme) private var appearance

    private var title: String { evidenceString(related.isEmpty ? "context" : "compare") }
    private var selected: Int { min(index, max(0, related.count - 1)) }

    private var action: EvidenceAction? {
        if fix != nil, let openDraft {
            return EvidenceAction(title: proposalReviewString("draft"), symbol: "square.and.pencil", perform: openDraft)
        }
        if fix != nil, let onReview {
            return EvidenceAction(title: knowledgeString("fix"), symbol: "pencil", perform: onReview)
        }
        return next
    }

    var body: some View {
        Group {
            if closeCanvas != nil {
                workspace
            } else if launcherOnly {
                expandButton
            } else if widget {
                preview
            } else {
                VStack(spacing: 8) {
                    HStack {
                        expandButton
                        Spacer(minLength: 0)
                        navigation
                    }
                    compactPages.textSelection(.enabled)
                }
            }
        }
        .sheet(isPresented: $expanded, onDismiss: openAfterDismissal) {
            workspace
                .frame(minWidth: 340, idealWidth: related.isEmpty ? 560 : 990, minHeight: 300, idealHeight: 640)
                .presentationSizing(.fitted)
        }
    }

    // Give the main pane its own viewport and SwiftUI state. Source changes
    // in the inspector must never move a paper the reader is inspecting.
    func canvas(close: @escaping () -> Void, open: @escaping (RelatedPassage) -> Void) -> Self {
        Self(
            source: source, related: related, path: path, focus: focus, revision: revision,
            initialIndex: initialIndex, suppliesDefinition: suppliesDefinition, fix: fix, onReview: onReview,
            next: next, openDraft: openDraft, closeCanvas: close, onOpen: open)
    }

    private func expand() {
        if presentCanvas?(self) != true { expanded = true }
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(verbatim: title).font(.headline).lineLimit(1)
                    .foregroundStyle(appearance == .dark ? Color.white : Color.black)
                Spacer(minLength: 0)
                navigation
                Button(sidebarString("Done")) {
                    if let closeCanvas { closeCanvas() } else { expanded = false }
                }
                .keyboardShortcut(.cancelAction)
            }.padding(14)
                .background(appearance == .dark ? Color(white: 0.14) : Color(white: 0.97))
            Divider()
            EvidenceCanvas(lens: lens, select: focusPage, open: openPage) {
                graph.environment(\.colorScheme, appearance)
            }
            .id(appearance)
            .background(EvidenceDesk(dark: appearance == .dark))
            .overlay(alignment: .bottom) { zoomControls.padding(.bottom, 14) }
            .frame(minHeight: 200)
            if let action {
                Divider()
                decision(action)
            }
        }
        .environment(\.colorScheme, appearance)
        .onAppear { if closeCanvas != nil { index = initialIndex } }
        .onChange(of: index) { _, _ in lens.viewport?.focus(selected + 1) }
    }

    /// The small form uses one focusable button. Only the expanded version
    /// creates a scroll view, formats the full excerpts and measures the links.
    private var preview: some View {
        // The folder and analysis cards already show the proposed wording.
        // Show it here only when this preview stands alone in a conversation.
        let suggestion = embedded || next != nil ? nil : fix?.replacement
        let detail = suggestion ?? ([source] + related).map { "⁨" + path($0) + "⁩" }.joined(separator: " · ")
        let ink = appearance == .dark ? Color.white : Color.black
        return Button {
            expand()
        } label: {
            let content = HStack(spacing: 10) {
                EvidenceThumbnail(paired: !related.isEmpty, definition: suppliesDefinition)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).font(.system(size: 15, weight: .medium))
                        .lineLimit(embedded ? 2 : 1).foregroundStyle(ink)
                    Text(verbatim: detail).font(.body).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(ink.opacity(0.78))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.caption.weight(.medium)).foregroundStyle(ink.opacity(0.65))
            }
            .contentShape(Rectangle())
            if embedded {
                content.padding(.vertical, 6).contentShape(Rectangle())
            } else {
                content.reviewCard(selected: false)
            }
        }
        .buttonStyle(.plain)
        .reviewHover(radius: 14)
        .help((fix == nil ? title : title + " · " + knowledgeString("fix")) + "\n" + detail)
        .accessibilityLabel(title + ", " + detail)
        .accessibilityHint(fix == nil ? "" : knowledgeString("fix"))
        .accessibilityIdentifier("EvidenceExpand")
    }

    private func decision(_ action: EvidenceAction) -> some View {
        HStack(spacing: 16) {
            if let fix, openDraft != nil || onReview != nil {
                proposal(fix)
            }
            Spacer(minLength: 0)
            EvidenceButton(action: action, isFix: fix != nil) {
                if let closeCanvas {
                    closeCanvas()
                    DispatchQueue.main.async { action.perform() }
                } else {
                    afterDismissal = action.perform
                    expanded = false
                }
            }
            .fixedSize()
        }
        .padding(14)
        .background(appearance == .dark ? Color(white: 0.14) : Color(white: 0.97))
    }

    private func proposal(_ fix: KnowledgeFix) -> some View {
        let content = VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: knowledgeString("unit")).fontWeight(.medium)
            ReviewPassage(text: fix.source.quote, added: false)
            ReviewPassage(text: fix.replacement, added: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        return ScrollView {
            content.onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                proposalHeight = $0
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: proposalHeight > 0 ? min(proposalHeight.rounded(.up), 142) : 142)
    }

    private func zoomButton(_ key: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).reviewHover()
        .help(localized(key)).accessibilityLabel(localized(key))
    }

    private var zoomControls: some View {
        HStack(spacing: 4) {
            zoomButton("Zoom Out", symbol: "minus") { lens.viewport?.zoom(by: 0.8) }
                .keyboardShortcut("-")
            zoomButton("Zoom to Fit", symbol: "arrow.up.left.and.arrow.down.right") {
                lens.viewport?.fit()
            }.keyboardShortcut("0")
            zoomButton("Zoom In", symbol: "plus") { lens.viewport?.zoom(by: 1.25) }
                .keyboardShortcut("+")
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .glassEffect(.regular, in: .capsule)
    }

    private var graph: some View {
        let home = EvidenceExcerpt(source, expanded: true, focus: focus)
        let nodes = related.map { EvidenceExcerpt($0, expanded: true) }
        let sides = related.indices
        return HStack(alignment: .center, spacing: 104) {
            if sides.count > 1 {
                VStack(spacing: 52) {
                    ForEach(sides.filter { !$0.isMultiple(of: 2) }, id: \.self) { i in
                        sheetPage(i + 1, related[i], nodes[i], home)
                    }
                }
            }
            sheetPage(0, source, home, nodes.count == 1 ? nodes[0] : nil)
            if !sides.isEmpty {
                VStack(spacing: 52) {
                    ForEach(sides.filter { $0.isMultiple(of: 2) }, id: \.self) { i in
                        sheetPage(i + 1, related[i], nodes[i], home)
                    }
                }
            }
        }
        .padding(38).padding(.bottom, 44)
        .coordinateSpace(name: "paperDesk")
        .overlayPreferenceValue(EvidenceMarks.self) { marks in
            GeometryReader { proxy in
                if let home = marks[0] {
                    ForEach(sides, id: \.self) { i in
                        if let end = marks[i + 1] {
                            EvidenceConnector.path(
                                from: proxy[home], to: proxy[end], wide: true,
                                width: proxy.size.width, suppliesDefinition: suppliesDefinition
                            )
                            .stroke(
                                appearance == .dark ? Color.white.opacity(0.78) : Color(white: 0.33),
                                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        }
                    }
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private func focusPage(_ id: Int) {
        if id > 0 { index = id - 1 }
        lens.viewport?.focus(id)
    }

    private func openPage(_ id: Int) {
        guard id == 0 || related.indices.contains(id - 1) else { return }
        let passage = id == 0 ? source : related[id - 1]
        if closeCanvas != nil { return onOpen(passage) }
        destination = passage
        expanded = false
    }

    private func sheetPage(_ id: Int, _ passage: RelatedPassage, _ excerpt: EvidenceExcerpt?, _ other: EvidenceExcerpt?)
        -> some View
    {
        page(passage, excerpt: excerpt, other: other, expanded: true, id: id)
            .frame(width: 368)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named("paperDesk"))
            } action: { frame in
                lens.viewport?.pageFrames[id] = frame
            }
            .contentShape(Rectangle())
            .accessibilityAction(named: Text(verbatim: localized("Zoom In"))) { lens.viewport?.focus(id) }
    }

    private func openAfterDismissal() {
        // SwiftUI invokes onDismiss while AppKit still reports an attached sheet.
        // Let it detach before the navigation controller revalidates the original.
        if let destination {
            self.destination = nil
            DispatchQueue.main.async { onOpen(destination) }
        } else if let afterDismissal {
            self.afterDismissal = nil
            DispatchQueue.main.async { afterDismissal() }
        }
    }

    private var expandButton: some View {
        Button {
            if launcherOnly { index = initialIndex }
            expand()
        } label: {
            Label(title, systemImage: related.isEmpty ? "doc.text.magnifyingglass" : "rectangle.split.2x1")
                .lineLimit(1)
                .frame(maxWidth: launcherOnly ? .infinity : nil, minHeight: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(appearance == .dark ? Color(red: 0.42, green: 0.74, blue: 1) : Color(nsColor: .linkColor))
        .help(title)
        .accessibilityIdentifier("EvidenceExpand")
    }

    @ViewBuilder private var navigation: some View {
        if related.count > 1 {
            HStack(spacing: 4) {
                Button(evidenceString("previous"), systemImage: "chevron.backward") { index = selected - 1 }
                    .disabled(selected == 0).help(evidenceString("previous"))
                Text(verbatim: "\(selected + 1) / \(related.count)")
                    .font(.callout.monospacedDigit()).fixedSize()
                    .accessibilityLabel(
                        String.localizedStringWithFormat(evidenceString("position"), selected + 1, related.count))
                Button(evidenceString("next"), systemImage: "chevron.forward") { index = selected + 1 }
                    .disabled(selected + 1 >= related.count).help(evidenceString("next"))
            }.labelStyle(.iconOnly).controlSize(.regular)
        }
    }

    private var compactPages: some View {
        let expanded = false
        let left = EvidenceExcerpt(source, expanded: expanded, focus: focus)
        let match = related.isEmpty ? nil : related[selected]
        let right = match.flatMap { EvidenceExcerpt($0, expanded: expanded) }
        return VStack(spacing: 14) {
            page(source, excerpt: left, other: right, expanded: expanded, id: 0)
            if let match {
                page(match, excerpt: right, other: left, expanded: expanded, id: 1)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.trailing, related.isEmpty ? 0 : 20)
        .overlayPreferenceValue(EvidenceMarks.self) { marks in
            GeometryReader { proxy in
                if let start = marks[0], let end = marks[1] {
                    EvidenceConnector.path(
                        from: proxy[start], to: proxy[end], wide: false, width: proxy.size.width,
                        suppliesDefinition: suppliesDefinition
                    )
                    .stroke(
                        appearance == .dark ? Color.white.opacity(0.75) : Color.black.opacity(0.56),
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
        .padding(.horizontal, 3).padding(.bottom, 6)
    }

    @ViewBuilder
    private func page(
        _ passage: RelatedPassage, excerpt: EvidenceExcerpt?, other: EvidenceExcerpt?, expanded: Bool, id: Int
    ) -> some View {
        if let excerpt {
            let name = "⁨" + path(passage) + "⁩"
            let location = proposalReviewString("line", excerpt.line)
            let label =
                id == 0
                ? revision ?? evidenceString("review") : evidenceString(suppliesDefinition ? "definition" : "related")
            let heading = passage.heading?.trimmingCharacters(in: .whitespacesAndNewlines)
            let dark = appearance == .dark
            let ink = dark ? Color.white.opacity(0.94) : Color.black.opacity(0.92)
            let quiet = dark ? Color.white.opacity(0.76) : Color.black.opacity(0.66)
            let inset: CGFloat = expanded ? 25 : 12
            VStack(alignment: .leading, spacing: expanded ? 12 : 7) {
                Button {
                    if expanded && closeCanvas == nil {
                        destination = passage
                        self.expanded = false
                    } else {
                        onOpen(passage)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text")
                        Text(verbatim: name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.forward").font(.caption)
                    }.font(.system(size: 15, weight: .medium))
                        .frame(minHeight: ReaderChrome.actionSize).contentShape(Rectangle())
                }
                .buttonStyle(.link)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named("paperDesk"))
                } action: { frame in
                    if expanded { lens.viewport?.linkFrames[id] = frame }
                }
                .accessibilityLabel([passageString("open"), name, location].joined(separator: ", "))
                .help(name + " · " + location)
                Text(verbatim: label + " · " + location)
                    .font(.body).foregroundStyle(quiet)
                Rectangle().fill(quiet.opacity(0.22)).frame(height: 1)
                VStack(alignment: .leading, spacing: expanded ? 12 : 7) {
                    if let heading, !heading.isEmpty, heading != String(excerpt.marked.characters) {
                        Text(verbatim: heading).font(.system(size: expanded ? 19 : 16, weight: .semibold))
                            .lineLimit(expanded ? nil : 2)
                    }
                    if !excerpt.before.characters.isEmpty {
                        Text(excerpt.before).foregroundStyle(quiet)
                    }
                    Text(excerpt.highlight(comparedWith: other, dark: dark))
                        .fontWeight(.medium)
                        .accessibilityLabel(passageString("excerpt") + ", " + String(excerpt.marked.characters))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .anchorPreference(key: EvidenceMarks.self, value: .bounds) { [id: $0] }
                    if !excerpt.after.characters.isEmpty {
                        Text(excerpt.after).foregroundStyle(quiet)
                    }
                }
                .font(.system(size: expanded ? 17 : 15)).lineSpacing(expanded ? 4 : 3)
                .foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
                if expanded { Spacer(minLength: 0) }
                if !passage.metadata.isEmpty {
                    Rectangle().fill(quiet.opacity(0.22)).frame(height: 1)
                    Text(verbatim: passage.metadata).font(.body).foregroundStyle(quiet)
                        .lineLimit(expanded ? nil : 2).help(passage.metadata)
                }
            }
            .padding(inset)
            .frame(maxWidth: .infinity, minHeight: expanded ? 442 : nil, alignment: .topLeading)
            .background {
                if expanded {
                    EvidencePaper(dark: dark)
                } else {
                    let paper = RoundedRectangle(cornerRadius: 4)
                    paper.fill(dark ? Color(white: 0.165) : .white)
                        .overlay { paper.strokeBorder(quiet.opacity(0.25), lineWidth: 0.7) }
                        .shadow(color: .black.opacity(dark ? 0.19 : 0.09), radius: 3, y: 2)
                }
            }
            .accessibilityElement(children: .contain)
        } else {
            Text(verbatim: passageString("changed")).foregroundStyle(.secondary)
        }
    }
}

private struct EvidenceButton: NSViewRepresentable {
    let action: EvidenceAction
    let isFix: Bool
    let activate: () -> Void

    final class Button: NSButton {
        var activate: (() -> Void)?
        @objc func pressed() { activate?() }
    }

    func makeNSView(context: Context) -> Button {
        let button = Button()
        button.bezelStyle = .push
        button.target = button
        button.action = #selector(Button.pressed)
        button.imagePosition = .imageLeading
        button.bezelColor = .controlAccentColor
        return button
    }

    func updateNSView(_ button: Button, context: Context) {
        button.title = action.title
        button.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
        button.identifier = .init(isFix ? "EvidenceReviewFix" : "EvidenceNext")
        button.setAccessibilityIdentifier(button.identifier?.rawValue)
        button.activate = activate
    }
}

private struct EvidenceMarks: PreferenceKey {
    static let defaultValue = [Int: Anchor<CGRect>]()
    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Only a verified definition has a direction. Other comparisons point to both passages.
enum EvidenceConnector {
    static func path(
        from first: CGRect, to second: CGRect, wide: Bool, width: CGFloat, suppliesDefinition: Bool = false
    ) -> Path {
        let mirrored = wide ? first.midX > second.midX : first.midX > width / 2
        let sign: CGFloat = mirrored ? -1 : 1
        let start = CGPoint(x: mirrored ? first.minX - 4 : first.maxX + 4, y: first.midY)
        let end = CGPoint(x: mirrored != wide ? second.minX - 4 : second.maxX + 4, y: second.midY)
        var path = Path()
        path.move(to: start)
        if wide {
            let mid = (start.x + end.x) / 2
            path.addCurve(to: end, control1: CGPoint(x: mid, y: start.y), control2: CGPoint(x: mid, y: end.y))
        } else {
            let edge: CGFloat = mirrored ? 4 : width - 4
            path.addLine(to: CGPoint(x: edge - sign * 10, y: start.y))
            path.addQuadCurve(to: CGPoint(x: edge, y: start.y + 10), control: CGPoint(x: edge, y: start.y))
            path.addLine(to: CGPoint(x: edge, y: end.y - 10))
            path.addQuadCurve(to: CGPoint(x: edge - sign * 10, y: end.y), control: CGPoint(x: edge, y: end.y))
            path.addLine(to: end)
        }
        func arrow(at point: CGPoint, direction: CGFloat) {
            path.move(to: CGPoint(x: point.x + direction * 5, y: point.y - 4))
            path.addLine(to: point)
            path.addLine(to: CGPoint(x: point.x + direction * 5, y: point.y + 4))
        }
        arrow(at: start, direction: sign)
        if !suppliesDefinition { arrow(at: end, direction: wide ? -sign : sign) }
        return path
    }
}
