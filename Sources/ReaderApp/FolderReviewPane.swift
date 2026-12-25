import AppKit
import ReaderRendering
import SwiftUI

struct FolderReviewPane: InspectorAppearance {
    func setDark(_ dark: Bool) {
        if model.dark != dark { model.dark = dark }
    }
    private let ink = Color.primary
    private let detail = Color.secondary
    private let linkColor = Color.accentColor
    @ObservedObject var model: FolderReview
    @State private var scrollID: String?
    @FocusState private var filtering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: model.title).foregroundStyle(ink)
                        .font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                        .accessibilityAddTraits(.isHeader)
                    if let snapshot = model.snapshot, !model.checking {
                        coverage(snapshot)
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    if !model.checking && !model.checkingPassage && model.authorized && model.snapshot != nil {
                        ReviewIconButton(title: passageString("refresh"), symbol: "arrow.clockwise") { model.refresh() }
                    }
                    let hide = String(format: localized("Hide %@"), sidebarString("Folder review"))
                    ReviewIconButton(title: hide, symbol: "xmark") { model.onClose?() }
                }
                .glassEffect(.regular, in: .capsule)
            }
            .accessibilityElement(children: .contain)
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
                controls
                if snapshot.coverage.moreFiles || snapshot.coverage.earlierFiles > 0 {
                    HStack {
                        if snapshot.coverage.moreFiles {
                            Button(maintenanceString("more")) { model.refresh(action: .more) }
                        }
                        if snapshot.coverage.earlierFiles > 0 {
                            Button(maintenanceString("restart")) { model.refresh(action: .restart) }
                        }
                    }.disabled(model.checking || model.checkingPassage)
                }
                results(snapshot)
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
        .padding(18)
        .frame(maxWidth: 850, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, model.dark ? .dark : .light)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onExitCommand {
            if model.checking || model.checkingPassage {
                model.stop()
            } else if !model.query.isEmpty {
                model.query = ""
            } else if model.selection != nil {
                model.returnToResults()
            } else if model.filter != .all {
                model.filter = .all
            } else {
                model.onClose?()
            }
        }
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

    @ViewBuilder private func results(_ snapshot: KnowledgeIndex) -> some View {
        let visible = model.issues
        if let index = visible.firstIndex(where: { $0.id == model.selection }) {
            let item = visible[index]
            HStack(spacing: ReaderChrome.gap) {
                Button(action: model.returnToResults) {
                    Label(localized("Back"), systemImage: "chevron.backward")
                        .lineLimit(1).frame(minHeight: ReaderChrome.actionSize)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(linkColor).reviewHover().help(model.filterTitle)
                Spacer(minLength: 4)
                if visible.count > 1 {
                    Text(
                        verbatim: String.localizedStringWithFormat(overviewString("position"), index + 1, visible.count)
                    )
                    .monospacedDigit().foregroundStyle(detail)
                    HStack(spacing: 0) {
                        ReviewIconButton(title: knowledgeString("previous"), symbol: "chevron.up") {
                            model.advance(from: item, forward: false)
                        }.disabled(index == 0)
                        ReviewIconButton(title: knowledgeString("next"), symbol: "chevron.down") {
                            model.advance(from: item, forward: true)
                        }.disabled(index + 1 == visible.count)
                    }
                }
            }
            ScrollView {
                question(item, snapshot: snapshot)
            }.id(item.id)
        } else {
            let groups = model.results.sections
            let questions = model.questions
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if model.filter == .integrity, let focus = model.checkedChanges {
                        integritySummary(focus)
                    }
                    if model.filter == .all && model.query.isEmpty {
                        Text(verbatim: knowledgeString("purpose")).foregroundStyle(detail)
                            .fixedSize(horizontal: false, vertical: true)
                        if let focus = model.checkedChanges, !focus.issues.isEmpty {
                            Button {
                                model.filter = .integrity
                            } label: {
                                Label(
                                    model.integrityTitle + " · " + String(focus.issues.count),
                                    systemImage: "text.badge.checkmark")
                            }.buttonStyle(.borderless).foregroundStyle(linkColor)
                        }
                        if !snapshot.team.isEmpty {
                            Button {
                                model.filter = .team
                            } label: {
                                Label(
                                    maintenanceString("folderQuestions") + " · " + String(snapshot.team.count),
                                    systemImage: "person.2")
                            }.buttonStyle(.borderless).foregroundStyle(linkColor)
                        }
                    }
                    ForEach(FolderReview.Group.allCases, id: \.self) { group in
                        if let items = groups[group] {
                            section(
                                group, items, team: snapshot.team,
                                expandable: groups.count > 1 && model.query.isEmpty
                                    && model.filter != .integrity)
                            Divider()
                        }
                    }
                    if !questions.isEmpty {
                        questionList(questions)
                    } else if visible.isEmpty, model.filter == .integrity && model.query.isEmpty {
                        if !model.checking, model.checkedChanges == nil {
                            Text(passageString("updated")).foregroundStyle(detail)
                        }
                    } else if visible.isEmpty {
                        Text(
                            verbatim: knowledgeString(model.query.isEmpty && model.filter == .all ? "empty" : "noMatch")
                        )
                        .foregroundStyle(detail).frame(maxWidth: .infinity).multilineTextAlignment(.center).padding()
                        if !model.query.isEmpty || model.filter != .all {
                            Button(knowledgeString("all"), action: model.showAllResults).frame(maxWidth: .infinity)
                        } else if model.canReset {
                            Button(knowledgeString("reset")) { model.reset() }.frame(maxWidth: .infinity)
                        }
                    }
                }.scrollTargetLayout()
            }
            .scrollPosition(id: $scrollID, anchor: .top)
            .onAppear { scrollID = model.position }
            .onChange(of: snapshot.generation) { _, _ in
                if model.filter == .team, let position = model.position { scrollID = position }
            }
            .onChange(of: scrollID) { _, value in model.position = value }
        }
    }

    @ViewBuilder private func integritySummary(_ focus: FolderIntegrity) -> some View {
        let report = focus.report
        let files = report.unchecked.filter { $0.pathComponents.starts(with: model.root.pathComponents) }
            .map { $0.pathComponents.dropFirst(model.root.pathComponents.count).joined(separator: "/") }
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
        _ group: FolderReview.Group, _ items: [KnowledgeIndex.Issue], team: TeamQuestions, expandable: Bool
    ) -> some View {
        let caption = group == .decisions ? maintenanceString("worthChecking") : knowledgeString(group.rawValue)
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
                row(issue, status: team.status(for: issue))
            }
        }
    }

    @ViewBuilder private func questionList(_ questions: [TeamQuestion]) -> some View {
        Text(verbatim: maintenanceString("folderQuestions") + " · " + String(questions.count))
            .font(.headline).accessibilityAddTraits(.isHeader)
        Text(verbatim: maintenanceString("saved")).font(.callout).foregroundStyle(detail)
        ForEach(questions) { question in
            TeamQuestionRow(item: question, canShare: model.authorized && !model.checking) {
                model.openQuestion(question)
            }.id(question.id)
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
                    } else if let first = model.questions.first {
                        model.openQuestion(first)
                    }
                }
            let filters = Menu {
                Picker(knowledgeString("filter"), selection: $model.filter) {
                    ForEach(FolderReview.Filter.allCases, id: \.self) { filter in
                        if model.filter == filter
                            || (filter != .changes || !model.changed.isEmpty)
                                && (filter != .integrity || model.checkedChanges != nil)
                                && (filter != .team || model.snapshot?.team.isEmpty == false)
                                && (filter != .clarification || model.snapshot?.fixes.isEmpty == false)
                        {
                            Text(
                                verbatim: filter == .integrity ? model.integrityTitle : knowledgeString(filter.rawValue)
                            )
                            .tag(filter)
                        }
                    }
                }
                if model.canReset && model.filter != .integrity {
                    Divider()
                    Button(knowledgeString("reset")) { model.reset() }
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
        ReviewResultRow(actionInset: ReaderChrome.actionSize) {
            statement(issue, status: status)
        } actions: {
            rowActions(issue, status: status)
        }
        .task(id: model.repairID(for: issue)) { await model.prepareRepair(for: issue) }
    }

    private func statement(_ issue: KnowledgeIndex.Issue, status: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: issue.kind.symbol)
                .foregroundStyle(issue.kind.tint).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                if let fix = model.correction(for: issue) {
                    ComparedInstructions(fix: fix).equatable().lineLimit(3)
                    caption(subtitle(issue, status: status))
                } else if issue.kind == .changedCopy, let other = issue.related.first {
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

    private func rowActions(_ issue: KnowledgeIndex.Issue, status: String?) -> some View {
        Group {
            if status != nil || issue.kind != .topic && issue.kind != .repeated {
                if model.preparingOptions(issue) {
                    ProgressView().controlSize(.small).accessibilityLabel(integrityAction("checking"))
                } else {
                    let action = nextAction(issue, status: status)
                    Button(action.title, systemImage: action.symbol) {
                        model.selection = issue.id
                        action.perform()
                    }
                    .accessibilityLabel(action.title + " · " + issue.title)
                }
            }
            Button {
                model.selection = issue.id
            } label: {
                Label(localized("Details"), systemImage: "info.circle")
                    .padding(.horizontal, 4)
                    .frame(minHeight: ReaderChrome.actionSize).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(linkColor).reviewHover()
            .accessibilityLabel(localized("Details") + " · " + issue.title)
            .accessibilityIdentifier("ReviewResult." + issue.kind.rawValue)
        }
        .disabled(model.checking || model.checkingPassage)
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
        if caption == knowledgeString(issue.group.rawValue) { return path }
        return caption + " · " + path
    }

    private func nextAction(_ item: KnowledgeIndex.Issue, status: String?) -> EvidenceAction {
        if model.offersOptions(item) {
            return EvidenceAction(
                title: knowledgeString(item.kind == .clarification ? "fix" : "reviewOptions"), symbol: "pencil.line"
            ) {
                model.act(on: item)
            }
        }
        if model.isRepairCandidate(item) {
            return EvidenceAction(
                title: knowledgeString(status == nil ? "ask" : "discussion"), symbol: "bubble.left.and.bubble.right"
            ) { model.act(on: item, ask: true) }
        }
        let symbol =
            status != nil || item.primaryAction == "ask"
            ? "bubble.left.and.bubble.right"
            : item.kind == .clarification ? "pencil.line" : "arrow.up.forward"
        return EvidenceAction(
            title: knowledgeString(status == nil ? item.primaryAction : "discussion"),
            symbol: symbol
        ) { model.act(on: item) }
    }

    private func question(_ item: KnowledgeIndex.Issue, snapshot: KnowledgeIndex) -> some View {
        let status = snapshot.team.status(for: item)
        return VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(verbatim: status ?? knowledgeString(item.kind.rawValue)).foregroundStyle(ink)
            } icon: {
                Image(systemName: item.kind.symbol).foregroundStyle(item.kind.tint)
            }.fontWeight(.medium)
            Text(verbatim: item.reviewTitle).font(.title3.bold()).foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
            if item.kind == .changedCopy || item.kind == .clarification {
                Text(verbatim: item.kind == .changedCopy ? maintenanceString("checkScope") : knowledgeString("unit"))
                    .foregroundStyle(detail).fixedSize(horizontal: false, vertical: true)
            }
            let fix = status == nil ? model.correction(for: item) : nil
            if let fix {
                ComparedInstructions(fix: fix).equatable().reviewCard(selected: false)
            }
            ReviewCardActions { actions(item, status: status) }
                .disabled(model.checking || model.checkingPassage)
            EvidencePages(
                source: item.source, related: item.related, path: model.path,
                suppliesDefinition: fix != nil, fix: fix,
                next: model.preparingOptions(item) ? nil : nextAction(item, status: status),
                widget: fix != nil && !model.isRepairCandidate(item),
                openDraft: fix == nil || model.isRepairCandidate(item) ? nil : { model.act(on: item, previewed: true) }
            ) { passage in
                model.visit(item, passage: passage, explore: false)
            }
            if model.filter != .integrity {
                Button {
                    model.hide(item)
                } label: {
                    Label(knowledgeString("hide"), systemImage: "eye.slash")
                        .frame(minHeight: ReaderChrome.actionSize).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(detail).reviewHover()
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 10)
            .task(id: model.repairID(for: item)) {
                await model.prepareRepair(for: item)
            }
    }

    @ViewBuilder private func actions(_ item: KnowledgeIndex.Issue, status: String?) -> some View {
        if model.preparingOptions(item) {
            ProgressView().controlSize(.small).accessibilityLabel(integrityAction("checking"))
        } else if item.kind != .topic && item.kind != .repeated || status != nil {
            let action = nextAction(item, status: status)
            Button(action.title, systemImage: action.symbol, action: action.perform)
                .buttonStyle(.borderedProminent)
        }
        if ReaderView.isMarkdownFile(item.source.url) {
            Button(passageString("related"), systemImage: "safari") {
                model.visit(item, passage: item.source, explore: true)
            }.buttonStyle(.bordered)
        }
        if model.offersOptions(item)
            || !model.isRepairCandidate(item) && status == nil
                && (item.kind == .topic || item.kind == .repeated || item.kind.isBroken)
        {
            Button(knowledgeString(status == nil ? "ask" : "discussion"), systemImage: "bubble.left") {
                model.act(on: item, ask: true)
            }.buttonStyle(.bordered)
        }
    }
}

/// Headings disclose groups. Results are readable, with independent actions
/// immediately below the text even when the report has room to spread out.
struct ReviewResultRow<Statement: View, Actions: View>: View {
    var actionInset: CGFloat = 0
    @ViewBuilder let statement: () -> Statement
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            statement()
            ReviewCardActions { actions() }.padding(.leading, actionInset)
        }.reviewCard(selected: false)
    }
}

/// A proposed correction has a direction. Two sources in disagreement do not.
/// Keep each label alongside its own quote in either reading direction.
private struct ComparedInstructions: View, Equatable {
    let firstLabel: String
    let first: String
    let secondLabel: String
    let second: String

    var body: some View {
        let a = AttributedString(first)
        let b = AttributedString(second)
        let original = passage(firstLabel, emphasizing(a, against: b))
        let counterpart = passage(secondLabel, emphasizing(b, against: a))
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: ReaderChrome.inset) {
                original
                counterpart
            }
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                original
                counterpart
            }
        }
    }

    private func passage(_ title: String, _ quote: AttributedString) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(title)
            Text(quote).fixedSize(horizontal: false, vertical: true)
        }
        .frame(idealWidth: 240, maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func emphasizing(_ line: AttributedString, against other: AttributedString) -> AttributedString {
        guard let span = line.differingSpan(from: other) else { return line }
        var result = line
        result[span].inlinePresentationIntent = .stronglyEmphasized
        return result
    }
}

extension ComparedInstructions {
    fileprivate init(fix: KnowledgeFix) {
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
        if let choices = KnowledgeRule.alternatives(in: ([source] + related).map(\.quote), requireSameFrame: true) {
            return maintenanceString("whichValue", choices[0], choices[1])
        }
        return knowledgeString("which")
    }

    var group: FolderReview.Group {
        switch kind {
        case .clarification: .ready
        case .changedCopy, .gap: .decisions
        case .ambiguous, .missingLink, .missingHeading: .links
        case .task: .task
        case .topic, .repeated: .topic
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
    fileprivate var tint: Color {
        switch self {
        case .missingLink, .missingHeading, .changedCopy, .ambiguous, .gap: .orange
        case .task, .clarification: .accentColor
        default: .secondary
        }
    }
    fileprivate var symbol: String {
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
