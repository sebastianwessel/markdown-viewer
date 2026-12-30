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
    var decision: SuggestionDecision?
}

/// The selected pair is a local reading choice, independent of checkmarks and Assistant scope.
struct EvidencePages: View {
    let source: RelatedPassage
    let related: [RelatedPassage]
    var citations: [AssistantComparison.Citation] = []
    var path: (RelatedPassage) -> String = { $0.url.lastPathComponent }
    var focus: NSRange?
    var revision: String?
    var launcherOnly = false
    // The match to focus on opening. Without one, show all the pages.
    var initialIndex: Int?
    var suppliesDefinition = false
    var fix: KnowledgeFix?
    var onReview: (() -> Void)?
    var next: EvidenceAction?
    var widget = false
    var embedded = false
    var openDraft: (() -> Void)?
    var fixAction: EvidenceAction?
    var presentCanvas: ((EvidencePages) -> Bool)?
    var returnTitle: String?
    var onNavigation: (() -> Void)?
    var stageDecision: ((EvidenceAction) -> Void)?
    var closeCanvas: (() -> Void)?
    let onOpen: (RelatedPassage) -> Void

    @State private var index = 0
    private let lens = EvidenceLens()
    @State private var proposalHeight: CGFloat = 0
    @State private var textSize = ReaderTextSize.large
    @Environment(\.colorScheme) private var appearance

    var title: String { evidenceString(related.isEmpty ? "context" : "compare") }
    var backTitle: String {
        [localized("Back"), lens.inspection != nil ? title : returnTitle].compactMap { $0 }.joined(separator: " · ")
    }

    func goBack() {
        if lens.inspection != nil { lens.inspection = nil } else { closeCanvas?() }
    }

    private var selected: Int { min(index, max(0, related.count - 1)) }

    private var action: EvidenceAction? {
        if fixAction?.decision?.declined == true { return nil }
        if fix != nil, let fixAction { return fixAction }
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
            } else if widget, embedded, let fix, fixAction?.decision != nil {
                Button {
                    expand()
                } label: {
                    HStack(spacing: 6) {
                        Label(title, systemImage: "rectangle.split.2x1")
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward").font(.caption)
                    }
                    .frame(minHeight: ReaderChrome.actionSize).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle((appearance == .dark ? Color.white : Color.black).opacity(0.82))
                .reviewHover()
                .accessibilityIdentifier("EvidenceExpand")
                .help(path(fix.source) + " · " + path(fix.evidence))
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
        .disabled(closeCanvas == nil && presentCanvas == nil)
    }

    // Give the main pane its own viewport and SwiftUI state. Source changes
    // in the inspector must never move a paper the reader is inspecting.
    func canvas(
        returningTo destination: String? = nil, onNavigation: (() -> Void)? = nil,
        close: @escaping () -> Void, open: @escaping (RelatedPassage) -> Void
    ) -> Self {
        Self(
            source: source, related: related, citations: citations, path: path, focus: focus, revision: revision,
            initialIndex: initialIndex, suppliesDefinition: suppliesDefinition, fix: fix, onReview: onReview,
            next: next, openDraft: openDraft, fixAction: fixAction, returnTitle: destination,
            onNavigation: onNavigation, stageDecision: stageDecision,
            closeCanvas: close, onOpen: open)
    }

    private func expand() {
        guard let presentCanvas else { return }
        var pages = self
        if !launcherOnly && !widget { pages.initialIndex = selected > 0 ? selected : nil }
        if !presentCanvas(pages) { NSSound.beep() }
    }

    private var workspace: some View {
        let papers = lens.papers(source: source, related: related, focus: focus, revision: revision)
        let reading = lens.inspection?.board == papers.id ? lens.inspection?.id : nil
        let current = min(lens.activeID, papers.items.count - 1)
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let reading, let page = papers.pages.first(where: { $0.contains(reading) }) {
                    let back = ReviewBackButton(title: title, action: goBack)
                        .help(backTitle).keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("EvidenceBack")
                    let location = documentHeader(papers, id: reading)
                    let marks = Group {
                        if page.count > 1, let position = page.firstIndex(of: reading) {
                            movement(position, count: page.count) { lens.inspection = (papers.id, page[$0]) }
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            back.fixedSize()
                            location.fixedSize()
                            Spacer(minLength: 0)
                            marks
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                back
                                Spacer(minLength: 0)
                                marks
                            }
                            location
                        }
                    }
                } else {
                    ReviewBackButton(title: returnTitle ?? localized("Back"), action: goBack)
                        .help(backTitle).keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("EvidenceReturn")
                    Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                    Spacer(minLength: 0)
                    if papers.items.count > 1 {
                        movement(current, count: papers.items.count, move: focusPage)
                    }
                }
            }.padding(ReaderChrome.inset)
                .background(.bar)
            Divider()
            ZStack {
                VStack(spacing: 0) {
                    EvidenceCanvas(
                        lens: lens, reading: reading != nil, activeID: current,
                        count: papers.items.count, value: description(papers, id: current),
                        valid: papers.excerpts[current] != nil, select: focusPage, open: openPage,
                        read: { id in
                            guard papers.excerpts.indices.contains(id), papers.excerpts[id] != nil else { return }
                            lens.activeID = id
                            lens.inspection = (papers.id, id)
                        }
                    ) {
                        graph(papers).environment(\.colorScheme, appearance).fixedSize()
                    }
                    .id(papers.id)
                    // The controls have their own unscaled space. Nothing on a
                    // zoomed or panned page can disappear behind the buttons.
                    if reading == nil { zoomControls.padding(.bottom, ReaderChrome.inset) }
                }
                .disabled(reading != nil)
                .opacity(reading == nil ? 1 : 0)
                .allowsHitTesting(reading == nil)
                .accessibilityHidden(reading != nil)
                if let reading, let document = papers.document(at: reading) {
                    EvidenceDocumentView(document: document, size: textSize, back: goBack) { delta in
                        guard let page = papers.pages.first(where: { $0.contains(reading) }),
                            let position = page.firstIndex(of: reading), page.indices.contains(position + delta)
                        else { return }
                        lens.inspection = (papers.id, page[position + delta])
                    }
                    .padding(.horizontal, 8).padding(.top, 22).padding(.bottom, 8)
                    .background(EvidencePaper(dark: appearance == .dark))
                    .frame(maxWidth: 880)
                    .padding(12)
                }
            }
            .background(EvidenceDesk(dark: appearance == .dark))
            .frame(minHeight: 200)
            if let action, reading == nil {
                Divider()
                decision(action)
            }
        }
        .environment(\.colorScheme, appearance)
        .onChange(of: reading != nil) { onNavigation?() }
        .onAppear {
            if let initialIndex, related.indices.contains(initialIndex) { focusPage(initialIndex + 1) }
        }
    }

    private func description(_ papers: EvidencePapers, id: Int) -> String {
        let position = String.localizedStringWithFormat(evidenceString("position"), id + 1, papers.items.count)
        guard let excerpt = papers.excerpts[id] else { return position + ", " + passageString("changed") }
        return [
            position, name(papers.items[id], id: id), location(id, line: excerpt.line),
            String(excerpt.marked.characters),
        ].joined(separator: ", ")
    }

    private func name(_ item: RelatedPassage, id: Int) -> String {
        "⁨" + (citations.indices.contains(id) ? citations[id].name : path(item)) + "⁩"
    }

    private func location(_ id: Int, line: Int) -> String {
        if citations.indices.contains(id) { return citations[id].location }
        let label =
            id == 0
            ? revision ?? evidenceString("review") : evidenceString(suppliesDefinition ? "definition" : "related")
        return label + " · " + proposalReviewString("line", line)
    }

    private func readsSnapshot(_ id: Int) -> Bool {
        if citations.indices.contains(id) { return citations[id].kind != .file }
        return id == 0 && revision != nil
    }

    private func documentHeader(_ papers: EvidencePapers, id: Int) -> some View {
        let name = name(papers.items[id], id: id)
        let location = location(id, line: papers.excerpts[id]?.line ?? 1)
        let snapshot = readsSnapshot(id)
        return HStack(spacing: 6) {
            let heading = VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(verbatim: name).font(.headline).lineLimit(1).truncationMode(.middle)
                    if !snapshot { Image(systemName: "arrow.up.forward").font(.caption) }
                }
                Text(verbatim: location).font(.callout).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            }
            .frame(minHeight: ReaderChrome.actionSize).contentShape(Rectangle())
            if snapshot {
                heading.help(name + " · " + location)
            } else {
                Button {
                    openPage(id)
                } label: {
                    heading
                }
                .buttonStyle(.link)
                .help(name + " · " + location)
                .accessibilityLabel([passageString("open"), name, location].joined(separator: ", "))
                .layoutPriority(1)
            }
            Menu {
                Picker(localized("Text Size"), selection: $textSize) {
                    ForEach(ReaderTextSize.allCases, id: \.rawValue) { size in
                        Text(verbatim: String(format: localized("%d pt"), size.rawValue)).tag(size)
                    }
                }
            } label: {
                Image(systemName: "textformat.size")
            }
            .menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(localized("Text Size")).help(localized("Text Size"))
        }
    }

    /// The small form uses one focusable button. Only the expanded version
    /// creates a scroll view, formats the full excerpts and measures the links.
    private var preview: some View {
        // The folder and analysis cards already show the proposed wording.
        // Show it here only when this preview stands alone in a conversation.
        let suggestion = embedded || next != nil ? nil : fix?.replacement
        var seen = Set<URL>()
        let files = ([source] + related).filter { seen.insert($0.url).inserted }
        let names = Dictionary(grouping: files, by: { $0.url.lastPathComponent.lowercased() })
        let detail =
            suggestion
            ?? files.map { file in
                let name = file.url.lastPathComponent
                return "⁨" + (names[name.lowercased()]?.count == 1 ? name : path(file)) + "⁩"
            }.joined(separator: " · ")
        let full = files.map { "⁨" + path($0) + "⁩" }.joined(separator: " · ")
        let description = [suggestion, full].compactMap { $0 }.joined(separator: "\n")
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
        .help(title + "\n" + description)
        .accessibilityLabel(title + ", " + description)
        .accessibilityIdentifier("EvidenceExpand")
    }

    private func decision(_ action: EvidenceAction) -> some View {
        let button = EvidenceButton(action: action, isFix: fix != nil) {
            stageDecision?(action)
            closeCanvas?()
            if stageDecision == nil { DispatchQueue.main.async { action.perform() } }
        }.fixedSize()
        return Group {
            if let fix, fixAction != nil || openDraft != nil || onReview != nil {
                // Keep the action with the wording it affects. If a translation
                // or a longer passage needs the width, wrap the action below.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: ReaderChrome.inset) {
                        proposal(fix).fixedSize(horizontal: true, vertical: false)
                        button
                    }
                    VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                        proposal(fix)
                        button
                    }
                }
            } else {
                button
            }
        }
        .frame(maxWidth: .infinity)
        .padding(ReaderChrome.inset)
        .background(.bar)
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

    private var zoomControls: some View {
        HStack(spacing: 4) {
            ReviewIconButton(title: localized("Zoom Out"), symbol: "minus") { lens.viewport?.zoom(by: 0.8) }
                .keyboardShortcut("-")
            ReviewIconButton(title: localized("Zoom to Fit"), symbol: "arrow.up.left.and.arrow.down.right") {
                lens.viewport?.fit()
            }.keyboardShortcut("0")
            ReviewIconButton(title: localized("Zoom In"), symbol: "plus") { lens.viewport?.zoom(by: 1.25) }
                .keyboardShortcut("+")
        }
        .foregroundStyle(appearance == .dark ? Color.white : Color.black)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .glassEffect(.regular, in: .capsule)
    }

    private func graph(_ papers: EvidencePapers) -> some View {
        let sides = papers.pages.indices.dropFirst()
        return HStack(alignment: .center, spacing: 104) {
            if sides.count > 1 {
                VStack(spacing: 52) {
                    ForEach(sides.filter { $0.isMultiple(of: 2) }, id: \.self) { i in
                        sheetPage(papers, ids: papers.pages[i])
                    }
                }
            }
            sheetPage(papers, ids: papers.pages[0])
            if !sides.isEmpty {
                VStack(spacing: 52) {
                    ForEach(sides.filter { !$0.isMultiple(of: 2) }, id: \.self) { i in
                        sheetPage(papers, ids: papers.pages[i])
                    }
                }
            }
        }
        .padding(38)
        .coordinateSpace(name: "paperDesk")
        .overlayPreferenceValue(EvidenceMarks.self) { marks in
            GeometryReader { proxy in
                if let home = marks[0] {
                    ForEach(papers.items.indices.dropFirst(), id: \.self) { id in
                        if let end = marks[id] {
                            let shared = papers.pages[0].contains(id)
                            let edge = proxy[home].maxX + 20
                            EvidenceConnector.path(
                                from: proxy[home], to: proxy[end], wide: !shared,
                                width: shared ? edge : proxy.size.width, suppliesDefinition: suppliesDefinition,
                                samePage: shared
                            )
                            .stroke(
                                appearance == .dark ? Color.white.opacity(0.78) : Color(white: 0.33),
                                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                            )
                            // Anchor coordinates already include the mirrored page order.
                            // Reflecting just the stroke again reverses the evidence.
                            .environment(\.layoutDirection, .leftToRight)
                        }
                    }
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private func focusPage(_ id: Int) {
        guard id == 0 || related.indices.contains(id - 1) else { return }
        lens.activeID = id
        lens.viewport?.focus(id)
    }

    private func openPage(_ id: Int) {
        guard id == 0 || related.indices.contains(id - 1) else { return }
        if readsSnapshot(id) {
            lens.viewport?.read(id)
            return
        }
        let passage = id == 0 ? source : related[id - 1]
        onOpen(passage)
    }

    private func sheetPage(_ papers: EvidencePapers, ids: [Int]) -> some View {
        VStack(spacing: 0) {
            ForEach(ids, id: \.self) { id in
                if id != ids.first { Divider().padding(.horizontal, 25) }
                let other = id == 0 ? (related.count == 1 ? papers.excerpts[1] : nil) : papers.excerpts[0]
                page(
                    papers.items[id], excerpt: papers.excerpts[id], other: other, expanded: true, id: id,
                    grouped: ids.count > 1, showsMetadata: id == ids.last
                )
                .frame(width: 368)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named("paperDesk"))
                } action: { frame in
                    lens.viewport?.pageFrames[id] = frame
                }
                .contentShape(Rectangle())
                .modifier(EvidenceSelection(lens: lens, id: id))
                .accessibilityAction(named: Text(verbatim: localized("Zoom In"))) { focusPage(id) }
            }
        }
        .background(EvidencePaper(dark: appearance == .dark))
    }

    private var expandButton: some View {
        let showsPage = !launcherOnly && related.isEmpty
        let label = showsPage ? evidenceString("expand") : title
        let symbol =
            showsPage
            ? "arrow.up.left.and.arrow.down.right"
            : related.isEmpty ? "doc.text.magnifyingglass" : "rectangle.split.2x1"
        return Button {
            expand()
        } label: {
            Label(label, systemImage: symbol)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: launcherOnly ? .infinity : nil, minHeight: ReaderChrome.actionSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(appearance == .dark ? Color(red: 0.42, green: 0.74, blue: 1) : Color(nsColor: .linkColor))
        .help(label)
        .accessibilityIdentifier("EvidenceExpand")
    }

    @ViewBuilder private var navigation: some View {
        if related.count > 1 {
            movement(selected, count: related.count) { index = $0 }
        }
    }

    private func movement(_ position: Int, count: Int, move: @escaping (Int) -> Void) -> some View {
        HStack(spacing: ReaderChrome.gap) {
            Text(verbatim: String.localizedStringWithFormat(overviewString("position"), position + 1, count))
                .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                .accessibilityLabel(
                    String.localizedStringWithFormat(evidenceString("position"), position + 1, count))
            HStack(spacing: 0) {
                ReviewIconButton(title: evidenceString("previous"), symbol: "chevron.backward") { move(position - 1) }
                    .disabled(position == 0)
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                    .accessibilityIdentifier("EvidencePrevious")
                ReviewIconButton(title: evidenceString("next"), symbol: "chevron.forward") { move(position + 1) }
                    .disabled(position + 1 >= count)
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                    .accessibilityIdentifier("EvidenceNextMark")
            }.glassEffect(.regular, in: .capsule)
        }.fixedSize()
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
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
                    )
                    .environment(\.layoutDirection, .leftToRight)
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
        .padding(.horizontal, 3).padding(.bottom, 6)
    }

    @ViewBuilder
    private func page(
        _ passage: RelatedPassage, excerpt: EvidenceExcerpt?, other: EvidenceExcerpt?, expanded: Bool, id: Int,
        grouped: Bool = false, showsMetadata: Bool = true
    ) -> some View {
        if let excerpt {
            let name = name(passage, id: id)
            let location = location(id, line: excerpt.line)
            let snapshot = expanded && readsSnapshot(id)
            let read =
                citations.indices.contains(id) && citations[id].kind == .excerpt
                ? passageString("excerpt") : evidenceString("read")
            let heading = passage.heading?.trimmingCharacters(in: .whitespacesAndNewlines)
            let dark = appearance == .dark
            let ink = dark ? Color.white.opacity(0.94) : Color.black.opacity(0.92)
            let quiet = dark ? Color.white.opacity(0.76) : Color.black.opacity(0.66)
            let inset: CGFloat = expanded ? 25 : 12
            VStack(alignment: .leading, spacing: expanded ? 12 : 7) {
                Button {
                    if expanded { openPage(id) } else { onOpen(passage) }
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.text")
                            Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Image(systemName: snapshot ? "book" : "arrow.up.forward").font(.caption)
                        }.font(.system(size: 15, weight: .medium))
                        Text(verbatim: location)
                            .font(.body).foregroundStyle(quiet)
                    }
                    .frame(maxWidth: .infinity, minHeight: ReaderChrome.actionSize, alignment: .leading)
                    .padding(.vertical, expanded ? 5 : 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.link)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named("paperDesk"))
                } action: { frame in
                    if expanded { lens.viewport?.linkFrames[id] = frame }
                }
                .accessibilityLabel([snapshot ? read : passageString("open"), name, location].joined(separator: ", "))
                .help(name + " · " + location)
                Rectangle().fill(quiet.opacity(0.22)).frame(height: 1)
                VStack(alignment: .leading, spacing: expanded ? 12 : 7) {
                    if let heading, !heading.isEmpty, heading != String(excerpt.marked.characters) {
                        Text(verbatim: heading).font(.system(size: expanded ? 19 : 16, weight: .semibold))
                            .lineLimit(expanded ? nil : 2)
                    }
                    if !excerpt.before.characters.isEmpty {
                        Text(excerpt.before).foregroundStyle(quiet)
                    }
                    // Label the group, leaving the selectable text's native
                    // accessibility value and selection range intact.
                    VStack(alignment: .leading) {
                        Text(excerpt.highlight(comparedWith: other, dark: dark)).fontWeight(.medium)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(passageString("excerpt"))
                    .frame(maxWidth: grouped || !expanded ? .infinity : nil, alignment: .leading)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named("paperDesk"))
                    } action: { frame in
                        if expanded { lens.viewport?.markFrames[id] = frame }
                    }
                    .anchorPreference(key: EvidenceMarks.self, value: .bounds) { [id: $0] }
                    if !excerpt.after.characters.isEmpty {
                        Text(excerpt.after).foregroundStyle(quiet)
                    }
                }
                .font(.system(size: expanded ? 17 : 15)).lineSpacing(expanded ? 4 : 3)
                .foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
                if expanded {
                    Spacer(minLength: 0)
                    Button {
                        lens.viewport?.read(id)
                    } label: {
                        Label(read, systemImage: "book")
                            .frame(maxWidth: .infinity, minHeight: ReaderChrome.actionSize, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.link)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named("paperDesk"))
                    } action: { frame in
                        lens.viewport?.readFrames[id] = frame
                    }
                    .accessibilityLabel([read, name, location].joined(separator: ", "))
                }
                if showsMetadata, !passage.metadata.isEmpty {
                    Rectangle().fill(quiet.opacity(0.22)).frame(height: 1)
                    Text(verbatim: passage.metadata).font(.body).foregroundStyle(quiet)
                        .lineLimit(expanded ? nil : 2).help(passage.metadata)
                }
            }
            .padding(inset)
            .frame(maxWidth: .infinity, minHeight: expanded && !grouped ? 442 : nil, alignment: .topLeading)
            .background {
                if !expanded {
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

/// Only this decoration observes selection inside the otherwise static hosting
/// view. Stepping through passages does not rebuild or recenter the papers.
private struct EvidenceSelection: ViewModifier {
    let lens: EvidenceLens
    let id: Int
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let selected = lens.activeID == id
        content
            .accessibilityAddTraits(selected ? .isSelected : [])
            .overlay(alignment: .topLeading) {
                if selected {
                    // A marker beside the heading leaves both the fold and
                    // the connectors at the edges of the excerpt unobstructed.
                    Capsule().fill(Color.accentColor)
                        .frame(width: contrast == .increased ? 7 : 5, height: 48)
                        .padding(.leading, 10).padding(.top, 26)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

struct EvidenceButton: NSViewRepresentable {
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
        button.setAccessibilityLabel(action.title)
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
        from first: CGRect, to second: CGRect, wide: Bool, width: CGFloat, suppliesDefinition: Bool = false,
        samePage: Bool = false
    ) -> Path {
        let mirrored = wide ? first.midX > second.midX : !samePage && first.midX > width / 2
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
