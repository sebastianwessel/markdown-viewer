import AppKit
import CryptoKit
import ReaderRendering
import SwiftUI

func summaryString(_ key: String) -> String {
    localized(key, table: "ReviewSummary")
}

/// One immutable pair of Markdown blobs, independent of wrapping and display mode.
struct SummaryInput: Sendable {
    let id: UUID
    let snapshot: GitSnapshot
    var hasPatch: Bool { snapshot.diff.contains("\n@@ ") }

    func analyze() -> ReviewBrief {
        ReviewBrief(
            before: String(decoding: snapshot.old ?? Data(), as: UTF8.self),
            current: String(decoding: snapshot.new ?? Data(), as: UTF8.self),
            path: snapshot.change.path, oldPath: snapshot.change.oldPath)
    }
}

/// Only private review progress is retained. The immutable inputs
/// get hashed off the main thread, so visiting another file never retains a blob.
private struct SummaryKey: Equatable, Sendable {
    let path: String
    let oldPath: String?
    let base: String?
    let head: String?
    let before: SHA256.Digest?
    let current: SHA256.Digest?

    init(_ snapshot: GitSnapshot) {
        path = snapshot.change.url.path
        oldPath = snapshot.change.oldPath
        base = snapshot.baseCommit
        head = snapshot.currentCommit
        before = snapshot.old.map { SHA256.hash(data: $0) }
        current = snapshot.new.map { SHA256.hash(data: $0) }
    }
}

/// Keep progress while switching between Outline and Assistant or changing rendering.
/// Progress is local to this snapshot. Checking an excerpt never submits a review.
@MainActor
final class ReviewSummaryModel: ObservableObject {
    @Published private(set) var brief: ReviewBrief? { didSet { updateProgress() } }
    @Published var checked = Set<Int>() { didSet { updateProgress() } }
    @Published private(set) var dismissed = Set<Int>() { didSet { updateProgress() } }
    @Published private(set) var progressText = ""
    @Published private(set) var expanded = false
    @Published private(set) var selected: Int?
    @Published private(set) var failed: Int?
    private struct Progress {
        let key: SummaryKey
        let checked: Set<Int>
        let dismissed: Set<Int>
        let expanded: Bool
        let selected: Int?
    }
    private var recent = [Progress]()
    private var key: SummaryKey?
    @Published var dark = false
    @Published var available = true
    var onShow: ((UUID, ReviewBrief.Item, Bool) -> Bool)?
    var onOpenChange: ((UUID, URL) -> Void)?
    @Published var pullNumber: Int?
    let overview = BranchOverview()
    @Published var showsOverview = false
    private var worker: Task<(SummaryKey, ReviewBrief), Never>?
    private(set) var input: SummaryInput?

    deinit { worker?.cancel() }

    func update(_ next: SummaryInput?) {
        guard input?.id != next?.id else { return }
        showsOverview = false
        overview.stop()
        if let next { overview.update(next.snapshot) }
        worker?.cancel()
        worker = nil
        if let key {
            recent.removeAll { $0.key == key }
            if selected != nil || !checked.isEmpty || !dismissed.isEmpty || expanded {
                recent.append(
                    Progress(key: key, checked: checked, dismissed: dismissed, expanded: expanded, selected: selected))
                if recent.count > 128 { recent.removeFirst() }
            }
        }
        key = nil
        failed = nil
        input = next
        brief = nil
        selected = nil
        checked = []
        dismissed = []
        expanded = false
    }

    func load() {
        guard let input, worker == nil, brief == nil else { return }
        let task = Task.detached(priority: .userInitiated) {
            (SummaryKey(input.snapshot), input.analyze())
        }
        worker = task
        Task { [weak self] in
            let (key, result) = await task.value
            guard let self, self.input?.id == input.id, !task.isCancelled else { return }
            self.worker = nil
            self.key = key
            if let progress = recent.first(where: { $0.key == key }) {
                self.checked = progress.checked.filter { result.items.indices.contains($0) }
                self.dismissed = progress.dismissed.filter { result.items.indices.contains($0) }
                self.expanded = progress.expanded
                self.selected = progress.selected.flatMap { result.items.indices.contains($0) ? $0 : nil }
            }
            self.brief = result
        }
    }

    private func updateProgress() {
        guard let count = brief?.items.count, count > 0 else {
            progressText = ""
            return
        }
        let status = String(format: summaryString("progress"), checked.count, count)
        progressText =
            dismissed.isEmpty ? status : status + " · " + String(format: summaryString("dismissed"), dismissed.count)
    }

    private static let initialCount = 12
    var visibleCount: Int {
        let total = brief?.items.count ?? 0
        return expanded ? total : min(total, Self.initialCount)
    }

    var position: Int? { failed ?? selected }

    func expand(snapshot: UUID?) {
        guard available, snapshot == input?.id, brief != nil else { return }
        expanded = true
    }

    func toggleDismissed(_ index: Int, snapshot: UUID?) {
        guard available, snapshot == input?.id, brief?.items.indices.contains(index) == true else { return }
        if dismissed.remove(index) == nil {
            checked.remove(index)
            dismissed.insert(index)
        }
    }

    func focus(_ index: Int, snapshot: UUID?) {
        guard available, snapshot == input?.id, brief?.items.indices.contains(index) == true else { return }
        if index >= visibleCount { expanded = true }
        failed = nil
        selected = index
    }

    func show(_ index: Int, comment: Bool, snapshot: UUID? = nil) {
        guard available, let input, snapshot == nil || snapshot == input.id,
            let items = brief?.items, items.indices.contains(index)
        else { return }
        if index >= visibleCount { expanded = true }
        let shown = onShow?(input.id, items[index], comment) == true
        guard self.input?.id == input.id else { return }
        failed = shown ? nil : index
        if shown { selected = index }
    }
}

struct ReviewSummaryPane: View {
    @ObservedObject var model: ReviewSummaryModel
    @State private var details = Set<Int>()

    // Vibrant inspectors may composite a hosted view using a different
    // drawing appearance. Keep the text legible in either window style.
    private var ink: Color { model.dark ? .white : .primary }
    private var detail: Color { model.dark ? .white.opacity(0.78) : .secondary }

    var body: some View {
        VStack(spacing: 0) {
            if let input = model.input, model.overview.revision != nil {
                Button {
                    if model.showsOverview { model.overview.stop() }
                    model.showsOverview.toggle()
                } label: {
                    Label(
                        model.showsOverview
                            ? summaryString("backToFile")
                            : model.pullNumber.map { String(format: summaryString("prOverview"), $0) }
                                ?? summaryString("overview"),
                        systemImage: model.showsOverview ? "chevron.backward" : "doc.on.doc"
                    ).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.link).padding(10)
                Divider()
                if model.showsOverview {
                    BranchOverviewPane(overview: model.overview) { url in
                        guard model.input?.id == input.id else { return }
                        model.overview.stop()
                        model.showsOverview = false
                        model.onOpenChange?(input.id, url)
                    }
                }
            }
            if !model.showsOverview { fileSummary }
        }.disabled(!model.available)
            .onAppear { model.load() }
            .onChange(of: model.input?.id) { _, _ in
                details.removeAll()
                model.load()
            }
            .environment(\.colorScheme, model.dark ? .dark : .light)
    }

    @ViewBuilder private var fileSummary: some View {
        if let brief = model.brief {
            let count = brief.items.count
            if count == 0 {
                Text(
                    summaryString(
                        brief.totalCount > 0
                            ? "spacing" : model.input?.snapshot.change.oldPath == nil ? "empty" : "rename")
                )
                .foregroundStyle(detail).padding(12)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: ReaderChrome.gap) {
                            if brief.omittedCount > 0 {
                                Text(String(format: summaryString("more"), brief.omittedCount))
                                    .font(.caption).foregroundStyle(detail).padding(8)
                            }
                            ForEach(0..<model.visibleCount, id: \.self) { i in
                                card(i, item: brief.items[i], snapshot: model.input?.id).id(i)
                            }
                            if model.visibleCount < count {
                                more(count, snapshot: model.input?.id).padding(10)
                            }
                        }.padding(.vertical, ReaderChrome.gap)
                    }
                    .onAppear {
                        if let index = model.position { proxy.scrollTo(index, anchor: .top) }
                    }
                    .onChange(of: model.position) { _, target in
                        if let target { proxy.scrollTo(target) }
                    }
                }.id(model.input?.id)
            }
        } else {
            ProgressView(summaryString("loading")).controlSize(.small).padding()
            Spacer()
        }
    }

    private func more(_ count: Int, snapshot: UUID?) -> some View {
        Button(String(format: overviewString("more"), count - model.visibleCount)) {
            model.expand(snapshot: snapshot)
        }.buttonStyle(.bordered).frame(maxWidth: .infinity)
    }

    @ViewBuilder private func card(_ index: Int, item: ReviewBrief.Item, snapshot: UUID?) -> some View {
        let checked = model.checked.contains(index)
        let dismissed = model.dismissed.contains(index)
        let selected = (model.position ?? 0) == index
        let expanded = details.contains(index)
        if !selected {
            ReviewCardButton(
                title: Text(verbatim: item.transition == nil ? item.section + " · " + item.title : item.changeTitle),
                context: dismissed
                    ? overviewString("dismissed") : checked ? overviewString("reviewed") : item.rationale,
                symbol: dismissed
                    ? "minus.circle" : checked ? "checkmark.circle" : item.priority == .high ? "flag" : "text.alignleft"
            ) { model.focus(index, snapshot: snapshot) }
        } else {
            VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                HStack(spacing: 4) {
                    if item.priority == .high && !checked && !dismissed {
                        Image(systemName: "flag.fill").font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .help(item.priority.title).accessibilityLabel(item.priority.title)
                    }
                    Text(verbatim: item.section).font(.callout.weight(.medium))
                        .foregroundStyle(detail).lineLimit(1).truncationMode(.middle).help(item.section)
                    Spacer(minLength: 0)
                    ReviewEntryControls(
                        context: item.section + " · " + item.title,
                        checked: Binding(
                            get: { model.checked.contains(index) },
                            set: { value in
                                guard model.input?.id == snapshot, !model.dismissed.contains(index) else { return }
                                if value { model.checked.insert(index) } else { model.checked.remove(index) }
                            }),
                        dismissed: model.dismissed.contains(index),
                        toggleDismissal: { model.toggleDismissed(index, snapshot: snapshot) }
                    ) { EmptyView() }
                }
                let title = item.changeTitle
                if dismissed || checked {
                    Text(verbatim: title).foregroundStyle(detail).lineLimit(1)
                } else {
                    if item.transition != nil {
                        Button {
                            if expanded { details.remove(index) } else { details.insert(index) }
                        } label: {
                            HStack(spacing: 6) {
                                Text(verbatim: title).font(.headline).foregroundStyle(ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                    .font(.caption.weight(.semibold)).foregroundStyle(detail)
                            }.frame(minHeight: 24).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).reviewHover()
                        .help(item.rationale)
                        .accessibilityValue(overviewString(expanded ? "lessDetail" : "moreDetail"))
                    } else {
                        Text(verbatim: item.title).font(.headline).foregroundStyle(ink)
                            .fixedSize(horizontal: false, vertical: true).help(item.rationale)
                    }
                    if expanded || item.transition == nil {
                        VStack(alignment: .leading, spacing: 4) {
                            if let old = item.before { ReviewPassage(text: old, added: false) }
                            if let new = item.current { ReviewPassage(text: new, added: true) }
                        }
                    }
                    ReviewCardActions {
                        Button(summaryString("show"), systemImage: "scope") {
                            model.show(index, comment: false, snapshot: snapshot)
                        }
                        Button(reviewString("Comment"), systemImage: "bubble.left") {
                            model.show(index, comment: true, snapshot: snapshot)
                        }.help(summaryString("comment"))
                    }
                }
                if model.failed == index {
                    Label(summaryString("unavailable"), systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(detail).fixedSize(horizontal: false, vertical: true)
                }
            }.reviewCard(selected: selected && !checked && !dismissed)
        }
    }
}

/// Match the inspector's effective appearance, including per-window overrides.
@MainActor
protocol InspectorAppearance: View {
    func setDark(_ dark: Bool)
}

extension ReviewSummaryPane: InspectorAppearance {
    func setDark(_ dark: Bool) {
        if model.dark != dark { model.dark = dark }
    }
}

typealias SummaryHost = InspectorHost<ReviewSummaryPane>

@MainActor
final class InspectorHost<Content: InspectorAppearance>: NSHostingView<Content> {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        synchronizeAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        synchronizeAppearance()
    }

    private func synchronizeAppearance() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        rootView.setDark(dark)
    }
}
