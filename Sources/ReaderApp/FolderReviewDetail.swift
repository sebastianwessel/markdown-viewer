import ReaderRendering
import SwiftUI

/// The review stays open while a choice, its exact edits and the passages that
/// informed it are inspected. Moving between results never approves a draft.
struct FolderReviewDetail: View {
    @ObservedObject var model: FolderReview
    let item: KnowledgeIndex.Issue
    let index: Int
    let status: String?
    @FocusState private var reading: Bool

    private var fix: KnowledgeFix? {
        guard status == nil, !model.isRepairCandidate(item) else { return nil }
        return model.correction(for: item)
    }

    private var amendment: FolderAmendment? {
        guard status == nil, item.kind == .gap || item.kind == .task else { return nil }
        return model.amendment(for: item)
    }

    var body: some View {
        navigation
        GeometryReader { available in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    introduction
                    let columns = available.size.width >= 780
                    let layout =
                        columns
                        ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                    layout {
                        decision.frame(maxWidth: .infinity, alignment: .leading)
                        sources.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(model.checking || model.checkingPassage)
                }
                .padding(.horizontal, 4).padding(.bottom, 24)
            }
            .focusable().focusEffectDisabled().focused($reading)
            .onAppear { reading = true }
            .task(id: model.repairID(for: item)) {
                await model.prepareRepair(for: item)
            }
            .id(item.fingerprint)
        }
    }

    private var navigation: some View {
        HStack(spacing: ReaderChrome.gap) {
            ReviewBackButton(title: workspaceString("Overview"), action: model.returnToResults)
                .accessibilityIdentifier("ReviewOverview")
                .help(model.filterTitle)
                .fixedSize()
            let section =
                model.filter == .all
                ? knowledgeString(item.group?.rawValue ?? item.kind.rawValue) : model.filterTitle
            if section != knowledgeString(item.kind.rawValue) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.forward").font(.caption).accessibilityHidden(true)
                        Text(verbatim: section)
                    }.fixedSize().foregroundStyle(.secondary)
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            Spacer(minLength: 0)
            if model.issues.count > 1 {
                Text(
                    verbatim: String.localizedStringWithFormat(
                        overviewString("position"), index + 1, model.issues.count)
                )
                .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                HStack(spacing: 0) {
                    ReviewIconButton(title: knowledgeString("previous"), symbol: "chevron.up") {
                        model.advance(from: item, forward: false)
                    }.disabled(index == 0)
                    ReviewIconButton(title: knowledgeString("next"), symbol: "chevron.down") {
                        model.advance(from: item, forward: true)
                    }.disabled(index + 1 == model.issues.count)
                }.fixedSize().glassEffect(.regular, in: .capsule)
            }
            if model.filter != .integrity {
                Menu(overviewString("actions"), systemImage: "ellipsis.circle") {
                    Button(knowledgeString("hide"), systemImage: "eye.slash") { model.hide(item) }
                }
                .labelStyle(.iconOnly).menuIndicator(.hidden).menuStyle(.borderlessButton)
                .fixedSize().help(overviewString("actions"))
            }
        }
        .disabled(model.checking || model.checkingPassage)
    }

    private var introduction: some View {
        let conflict = model.conflict(for: item)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(
                    conflict ? overviewString("conflict") : knowledgeString(item.kind.rawValue),
                    systemImage: conflict ? "exclamationmark.triangle.fill" : item.kind.symbol
                ).font(.headline).foregroundStyle(conflict ? Color.orange : item.kind.tint)
                if let status { Text(verbatim: status).foregroundStyle(.secondary) }
            }
            Text(verbatim: item.reviewTitle).font(.title.bold()).accessibilityAddTraits(.isHeader)
            if let summary = model.decisionSummary(for: item) {
                Text(verbatim: summary).font(.title3)
            } else if item.kind == .changedCopy {
                Text(maintenanceString("checkScope"))
            } else if item.kind == .clarification {
                Text(knowledgeString("unit"))
            } else if item.kind == .gap && amendment == nil {
                Text(knowledgeString("gapQuestion", item.source.quote))
            }
        }
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    private var decision: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.preparingOptions(item) {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(integrityAction("checking")).foregroundStyle(.secondary)
                }
            } else if let choice = model.decision(for: item) {
                IntegrityRepairChoices(model: choice, review: model).reviewCard(selected: false)
            } else if let fix {
                FolderCorrectionActions(model: model, item: item, fix: fix, input: model.input(for: item))
            } else if let amendment {
                FolderAmendmentActions(model: model, amendment: amendment, input: model.input(for: item))
            }
            ReviewCardActions {
                if status == nil && (item.kind == .task || item.kind.isBroken) && !model.isRepairCandidate(item) {
                    let open = Button(knowledgeString(item.primaryAction), systemImage: "arrow.up.forward") {
                        model.act(on: item)
                    }
                    if amendment == nil { open.buttonStyle(.borderedProminent) } else { open }
                }
                if status != nil || item.kind != .task {
                    Button(knowledgeString(status == nil ? "ask" : "discussion"), systemImage: "bubble.left") {
                        model.act(on: item, ask: true)
                    }.tint(askIsPrimary ? Color.accentColor : nil)
                }
                if ReaderView.isMarkdownFile(item.source.url) {
                    Button(passageString("related"), systemImage: "safari") {
                        model.visit(item, passage: item.source, explore: true)
                    }
                }
            }
        }
    }

    private var askIsPrimary: Bool {
        !model.preparingOptions(item) && model.decision(for: item) == nil && fix == nil && amendment == nil
            && !item.kind.isBroken
    }

    private var correctionAction: (() -> Void)? {
        guard fix != nil, model.canOpenDraft, model.input(for: item).mode == .initial else { return nil }
        return {
            guard model.input(for: item).mode == .initial else { return }
            model.act(on: item)
        }
    }

    var sources: EvidencePages {
        EvidencePages(
            source: item.source, related: item.related, path: model.path,
            suppliesDefinition: fix != nil, fix: fix,
            openDraft: correctionAction,
            presentCanvas: model.presentCanvas
        ) { passage in
            model.visit(item, passage: passage, explore: false)
        }
    }
}
