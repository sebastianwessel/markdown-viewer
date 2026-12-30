import AppKit
import ReaderRendering
import SwiftUI

struct FolderReviewPane: InspectorAppearance {
    func setDark(_ dark: Bool) {
        if model.dark != dark { model.dark = dark }
    }
    private let ink = Color.primary
    private let detail = Color.secondary
    @ObservedObject var model: FolderReview
    @State private var scrollID: String?
    @FocusState private var filtering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.checking || model.checkingPassage {
                let count = model.checked > 0 && model.checking ? " · " + knowledgeString("checked", model.checked) : ""
                ReviewActivityLine(relatedString("localProgress") + count, cancel: model.stop)
            } else if let notice = model.notice {
                if model.needsAttention {
                    ReviewWarning(message: notice)
                } else {
                    Text(verbatim: notice).foregroundStyle(detail)
                }
            }
            if let snapshot = model.snapshot {
                if let index = model.issues.firstIndex(where: { $0.id == model.selection }) {
                    FolderReviewDetail(model: model, item: model.issues[index], index: index)
                } else {
                    overview(snapshot)
                }
            } else {
                Spacer()
                Text(verbatim: knowledgeString("purpose")).foregroundStyle(detail)
                    .frame(maxWidth: .infinity).multilineTextAlignment(.center)
                if !model.checking, model.authorized {
                    Button(model.notice == nil ? knowledgeString("check") : passageString("refresh")) {
                        model.refresh()
                    }.frame(maxWidth: .infinity)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 20).padding(.top, 16)
        .frame(maxWidth: 1180, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, model.dark ? .dark : .light)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onExitCommand(perform: model.exitCurrentLevel)
        .sheet(item: $model.questionDraft) { draft in
            FolderQuestionSheet(model: model, draft: draft)
        }
    }

    @ViewBuilder private func overview(_ snapshot: KnowledgeIndex) -> some View {
        let groups = model.results.sections
        HStack(spacing: ReaderChrome.gap) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: model.title)
                    .font(.title.bold()).lineLimit(1).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                coverage(snapshot)
            }
            Spacer(minLength: 0)
            if !model.checking && !model.checkingPassage && model.authorized {
                ReviewIconButton(title: passageString("refresh"), symbol: "arrow.clockwise") { model.refresh() }
                    .glassEffect(.regular, in: .circle)
            }
        }
        controls
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if snapshot.coverage.moreFiles || snapshot.coverage.earlierFiles > 0 {
                    ReviewCardActions {
                        if snapshot.coverage.moreFiles {
                            Button(maintenanceString("more")) { model.refresh(action: .more) }
                        }
                        if snapshot.coverage.earlierFiles > 0 {
                            Button(maintenanceString("restart")) { model.refresh(action: .restart) }
                        }
                    }.disabled(model.checking || model.checkingPassage)
                }
                if model.filter == .integrity, let focus = model.checkedChanges {
                    integritySummary(focus)
                }
                if model.filter == .all && model.query.isEmpty {
                    summary(groups)
                }
                if model.canReset && model.filter != .integrity {
                    Button(knowledgeString("reset"), systemImage: "eye") { model.reset() }
                        .buttonStyle(.borderless)
                }
                ForEach(FolderReview.Group.allCases, id: \.self) { group in
                    if let items = groups[group] {
                        section(
                            group, items,
                            expandable: groups.count > 1 && model.query.isEmpty && model.filter != .integrity)
                    }
                }
                if groups.isEmpty, model.filter == .integrity && model.query.isEmpty {
                    if !model.checking, model.checkedChanges == nil {
                        Text(passageString("updated")).foregroundStyle(detail)
                    }
                } else if groups.isEmpty {
                    Text(verbatim: knowledgeString(model.query.isEmpty && model.filter == .all ? "empty" : "noMatch"))
                        .foregroundStyle(detail).frame(maxWidth: .infinity).multilineTextAlignment(.center).padding()
                    if !model.query.isEmpty || model.filter != .all {
                        Button(knowledgeString("all"), action: model.showAllResults).frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.horizontal, 3).padding(.bottom, 18)
            .scrollTargetLayout()
        }
        .scrollPosition(id: $scrollID, anchor: .top)
        .onAppear { scrollID = model.position }
        .onChange(of: model.filter) { _, _ in scrollID = model.position }
        .onChange(of: scrollID) { _, value in model.position = value }
    }

    @ViewBuilder private func summary(_ groups: [FolderReview.Group: [KnowledgeIndex.Issue]]) -> some View {
        Text(verbatim: knowledgeString("purpose")).foregroundStyle(detail)
            .fixedSize(horizontal: false, vertical: true)
        // The group headings and filter already provide these actions. In
        // a single column a second vertical list pushes the work off screen.
        let tile: CGFloat = 164
        let gap: CGFloat = 10
        ViewThatFits(in: .horizontal) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: tile), spacing: gap)], alignment: .leading, spacing: gap) {
                if let focus = model.checkedChanges, !focus.issues.isEmpty {
                    category(.integrity, count: focus.issues.count, symbol: "text.badge.checkmark", color: .orange)
                }
                ForEach(FolderReview.Group.allCases, id: \.self) { group in
                    if let items = groups[group], let first = items.first {
                        category(group.filter, count: items.count, symbol: group.symbol, color: first.kind.tint)
                    }
                }
            }.padding(.vertical, 4).frame(minWidth: 2 * tile + gap)
            Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
        }
    }

    private func category(_ filter: FolderReview.Filter, count: Int, symbol: String, color: Color) -> some View {
        let title = model.title(for: filter)
        return Button {
            model.filter = filter
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
                    Text(count, format: .number).font(.title2.bold())
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                }
                Text(verbatim: title).font(.callout.weight(.medium)).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .reviewCard(selected: false).contentShape(Rectangle())
        }
        .buttonStyle(.plain).reviewHover(radius: 14)
        .accessibilityLabel(title).accessibilityValue(Text(count, format: .number))
    }

    @ViewBuilder private func coverage(_ snapshot: KnowledgeIndex) -> some View {
        let summary = Text(verbatim: snapshot.coverage.summary).font(.callout)
            .foregroundStyle(detail).fixedSize(horizontal: false, vertical: true)
        if model.authorized && (!snapshot.skippedFiles.isEmpty || !snapshot.partialFiles.isEmpty) {
            DisclosureGroup {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        paths(snapshot.skippedFiles, label: "skipped")
                        paths(snapshot.partialFiles, label: "partial")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 130)
                .textSelection(.enabled)
            } label: {
                summary
            }
        } else {
            summary
        }
    }

    @ViewBuilder private func paths(_ files: [String], label: String) -> some View {
        if !files.isEmpty {
            Text(maintenanceString(label)).font(.callout.weight(.medium)).foregroundStyle(ink)
            ForEach(files, id: \.self) { path in
                Text(verbatim: path).font(.callout).foregroundStyle(detail).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func integritySummary(_ focus: FolderIntegrity) -> some View {
        let report = focus.report
        let files = report.unchecked.filter { $0.isWithin(model.root) }
            .map { $0.path(below: model.root) }
        if focus.needsOutgoingRefresh {
            Label(knowledgeString("reviewOutgoingAgain"), systemImage: "arrow.clockwise")
                .foregroundStyle(detail).fixedSize(horizontal: false, vertical: true)
        } else if !focus.issues.isEmpty {
            Text(knowledgeString("checkEdits")).foregroundStyle(detail).fixedSize(horizontal: false, vertical: true)
        } else if !report.partial {
            Label(knowledgeString("noNewFindings"), systemImage: "checkmark.circle")
                .foregroundStyle(ink).fixedSize(horizontal: false, vertical: true)
        }
        if report.partial {
            if files.isEmpty {
                Label(knowledgeString("partialCheck"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(detail).fixedSize(horizontal: false, vertical: true)
            } else {
                DisclosureGroup(knowledgeString("partialCheck")) {
                    paths(files, label: "partial")
                }
            }
        }
    }

    @ViewBuilder private func section(
        _ group: FolderReview.Group, _ items: [KnowledgeIndex.Issue], expandable: Bool
    ) -> some View {
        let caption = knowledgeString(group.rawValue)
        let open = !expandable || model.expandedGroups.contains(group)
        let heading = HStack {
            if expandable {
                Image(systemName: open ? "chevron.down" : "chevron.forward")
                    .foregroundStyle(detail).font(.caption.bold()).frame(width: 17)
            }
            Text(verbatim: caption).font(.headline).foregroundStyle(ink)
            Text(verbatim: String(items.count)).foregroundStyle(detail).monospacedDigit()
            Spacer()
        }.padding(.vertical, 7).contentShape(Rectangle())
        if expandable {
            Button {
                if open {
                    model.expandedGroups.remove(group)
                } else {
                    model.expandedGroups.insert(group)
                }
            } label: {
                heading
            }
            .buttonStyle(.plain)
            .reviewHover()
            .accessibilityValue(knowledgeString(open ? "expanded" : "collapsed"))
            .padding(.top, 4)
        } else {
            heading.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        }
        if open {
            ForEach(items) { issue in
                row(issue, status: model.inlineStatus(for: issue))
            }
        }
    }

    private var controls: some View {
        HStack {
            TextField(knowledgeString("filter"), text: $model.query, prompt: Text(localized("Find…")))
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 140)
                .help(knowledgeString("filter"))
                .accessibilityLabel(knowledgeString("filter"))
                .focused($filtering)
                .onAppear { filtering = true }
                .onSubmit {
                    guard !model.checking, !model.checkingPassage else { return }
                    if let first = model.issues.first {
                        model.selection = first.id
                        scrollID = first.id
                    }
                }
            let filters = Menu {
                Picker(knowledgeString("filter"), selection: $model.filter) {
                    ForEach(FolderReview.Filter.allCases, id: \.self) { filter in
                        if model.filter == filter
                            || (filter != .changes || !model.changed.isEmpty)
                                && (filter != .integrity || model.checkedChanges != nil)
                                && (filter != .clarification || model.snapshot?.fixes.isEmpty == false)
                        {
                            Text(verbatim: model.title(for: filter)).tag(filter)
                        }
                    }
                }
            } label: {
                Label(
                    model.filterTitle,
                    systemImage: model.filter == .all
                        ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
                )
                .lineLimit(1)
            }
            .help(model.filterTitle)
            .accessibilityLabel(knowledgeString("filter"))
            .accessibilityValue(model.filterTitle)
            ViewThatFits(in: .horizontal) {
                filters.fixedSize()
                filters.labelStyle(.titleOnly).fixedSize()
                filters.labelStyle(.iconOnly).fixedSize()
            }
        }
    }

    private func row(_ issue: KnowledgeIndex.Issue, status: String?) -> some View {
        Button {
            model.selection = issue.id
        } label: {
            HStack(spacing: ReaderChrome.inset) {
                statement(issue, status: status)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .reviewCard(selected: false).contentShape(Rectangle())
        }
        .buttonStyle(.plain).reviewHover(radius: 14)
        .accessibilityIdentifier("ReviewResult." + issue.kind.rawValue)
        .disabled(model.checking || model.checkingPassage)
    }

    private func statement(_ issue: KnowledgeIndex.Issue, status: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            let conflict = model.conflict(for: issue)
            Image(systemName: conflict ? "exclamationmark.triangle.fill" : issue.kind.symbol)
                .foregroundStyle(conflict ? Color.orange : issue.kind.tint).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                if let fix = model.correction(for: issue) {
                    ComparedInstructions(fix: fix).equatable().lineLimit(3)
                    caption(subtitle(issue, status: status))
                } else if issue.kind == .changedCopy, let other = issue.related.first {
                    if conflict {
                        Text(verbatim: overviewString("conflict") + " · " + issue.reviewTitle)
                            .font(.headline).lineLimit(2)
                    }
                    ComparedInstructions(
                        firstLabel: location(issue.source), first: issue.source.quote,
                        secondLabel: location(other), second: other.quote
                    ).equatable().lineLimit(3)
                    if let status { caption(status) }
                } else {
                    Text(verbatim: issue.title).fontWeight(.medium).lineLimit(3)
                    caption(subtitle(issue, status: status))
                }
            }
            .foregroundStyle(ink)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func caption(_ title: String) -> some View {
        Text(verbatim: title).font(.callout).foregroundStyle(detail)
            .lineLimit(1).truncationMode(.middle).help(title)
    }

    private func location(_ passage: RelatedPassage) -> String {
        let path = model.path(passage)
        guard let line = passage.sourceLine else { return path }
        return path + " · " + proposalReviewString("line", line)
    }

    private func subtitle(_ issue: KnowledgeIndex.Issue, status: String?) -> String {
        let caption = status ?? knowledgeString(issue.kind.rawValue)
        let path = model.path(issue.source)
        if caption == knowledgeString(issue.group?.rawValue ?? issue.kind.rawValue) { return path }
        return caption + " · " + path
    }

}

extension FolderReview.Group {
    fileprivate var filter: FolderReview.Filter {
        switch self {
        case .ready: .clarification
        case .decisions: .decisions
        case .links: .links
        case .task: .task
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .ready: "pencil.line"
        case .decisions: "questionmark.bubble"
        case .links: "link"
        case .task: "checklist"
        }
    }
}

/// A proposed correction has a direction. Two sources in disagreement do not.
extension ComparedInstructions {
    init(fix: KnowledgeFix) {
        self.init(
            firstLabel: suggestionString("before"), first: fix.source.quote,
            secondLabel: suggestionString("after"), second: fix.replacement
        )
    }
}

extension KnowledgeIndex.Issue {
    /// A disagreement has no winner yet. When there is no section title,
    /// avoid presenting one of the disputed statements as the answer.
    var reviewTitle: String {
        guard title == source.quote else { return title }
        if kind == .clarification { return source.heading ?? title }
        guard kind == .changedCopy else { return title }
        if let heading = source.heading { return heading }
        if let values = conflictingValues {
            return maintenanceString("whichValue", values.source, values.peer)
        }
        return knowledgeString("which")
    }

    var group: FolderReview.Group? {
        switch kind {
        case .clarification: .ready
        case .changedCopy, .gap: .decisions
        case .ambiguous, .missingLink, .missingHeading: .links
        case .task: .task
        case .topic, .repeated: nil
        }
    }

    var primaryAction: String {
        switch kind {
        case .clarification: "fix"
        case .task: "openTask"
        case .missingLink, .missingHeading: "openSource"
        default: "ask"
        }
    }
}

extension KnowledgeIndex.Kind {
    var isBroken: Bool { self == .missingHeading || self == .missingLink }
    var tint: Color {
        switch self {
        case .missingLink, .missingHeading, .changedCopy, .ambiguous, .gap: .orange
        case .task, .clarification: .accentColor
        default: .secondary
        }
    }
    var symbol: String {
        switch self {
        case .clarification: "pencil.line"
        case .missingLink, .missingHeading: "exclamationmark.triangle"
        case .ambiguous: "questionmark.circle"
        case .gap: "text.badge.xmark"
        case .changedCopy: "arrow.left.arrow.right"
        case .repeated: "doc.on.doc"
        case .task: "checklist"
        case .topic: "point.3.connected.trianglepath.dotted"
        }
    }
}

private struct FolderQuestionSheet: View {
    @ObservedObject var model: FolderReview
    let draft: FolderReview.QuestionDraft
    @State private var text: String
    @State private var composing = false
    @State private var focused = true
    @State private var saving = false
    @State private var failed = false

    init(model: FolderReview, draft: FolderReview.QuestionDraft) {
        self.model = model
        self.draft = draft
        _text = State(initialValue: draft.question.suggestedQuestion(for: draft.issue) ?? "")
    }

    var body: some View {
        let current = model.isSelected(draft.issue)
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 12) {
            Label(maintenanceString("privateHint", model.path(draft.issue.source)), systemImage: "lock")
                .lineLimit(2).truncationMode(.middle).foregroundStyle(.secondary)
            MarkdownComposer(text: $text, label: reviewString("Question"), focused: $focused, composing: $composing)
                .frame(minHeight: 150).disabled(saving)
            if saving {
                ReviewActivityLine(maintenanceString("savingPrivate"))
            } else if model.checking {
                ReviewActivityLine(relatedString("localProgress"))
            } else if failed || !current {
                ReviewWarning(message: passageString("changed"))
            }
            HStack {
                Spacer()
                Button(reviewString("Cancel")) { model.questionDraft = nil }
                    .keyboardShortcut(.cancelAction).disabled(saving)
                Button(maintenanceString("savePrivate")) {
                    saving = true
                    Task { [text] in
                        failed = !(await model.saveQuestion(draft, text: text))
                        saving = false
                    }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                .disabled(saving || composing || model.checking || !current || empty)
            }
        }
        .padding(18)
        .frame(minWidth: 380, idealWidth: 490, idealHeight: 310)
        .interactiveDismissDisabled(saving)
    }
}
