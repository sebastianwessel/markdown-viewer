import AppKit
import CryptoKit
import SwiftUI

func summaryString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "ReviewSummary")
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

/// Only private checkmarks and a position are retained. The immutable inputs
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

/// Keep progress while switching between Outline and Summary or changing rendering.
/// Progress is local to this snapshot. Checking an excerpt never submits a review.
@MainActor
final class ReviewSummaryModel: ObservableObject {
    @Published private(set) var brief: ReviewBrief?
    @Published var checked = Set<Int>()
    @Published private(set) var selected: Int?
    @Published private(set) var failed: Int?
    private struct Progress {
        let key: SummaryKey
        let checked: Set<Int>
        let selected: Int?
    }
    private var recent = [Progress]()
    private var key: SummaryKey?
    @Published var dark = false
    @Published var available = true
    @Published var canAsk = true
    var onShow: ((UUID, ReviewBrief.Item, Bool) -> Bool)?
    var onAsk: ((UUID) -> Void)?
    var onOpenChange: ((UUID, URL) -> Void)?
    var pullNumber: Int?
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
            recent.removeAll { $0.key.path == key.path }
            if selected != nil || !checked.isEmpty {
                recent.append(Progress(key: key, checked: checked, selected: selected))
                if recent.count > 128 { recent.removeFirst() }
            }
        }
        key = nil
        failed = nil
        input = next
        brief = nil
        selected = nil
        checked = []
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
                self.selected = progress.selected.flatMap { result.items.indices.contains($0) ? $0 : nil }
            }
            self.brief = result
        }
    }

    func show(_ index: Int, comment: Bool, snapshot: UUID? = nil) {
        guard available, let input, snapshot == nil || snapshot == input.id,
            let items = brief?.items, items.indices.contains(index)
        else { return }
        let shown = onShow?(input.id, items[index], comment) == true
        guard self.input?.id == input.id else { return }
        failed = shown ? nil : index
        if shown { selected = index }
    }
}

struct ReviewSummaryPane: View {
    @ObservedObject var model: ReviewSummaryModel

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
                VStack(alignment: .leading, spacing: 5) {
                    Text(String(format: summaryString("progress"), model.checked.count, count))
                        .font(.headline).monospacedDigit().foregroundStyle(ink)
                    ProgressView(value: Double(model.checked.count), total: Double(count))
                        .accessibilityLabel(summaryString("checked"))
                    Text(summaryString("scope")).foregroundStyle(detail).font(.caption)
                    if brief.omittedCount > 0 {
                        Text(String(format: summaryString("more"), brief.omittedCount)).font(.caption)
                            .foregroundStyle(detail)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(brief.items.indices, id: \.self) { i in
                                card(i, item: brief.items[i], snapshot: model.input?.id).id(i)
                                Divider()
                            }
                        }
                    }.onAppear {
                        if let selected = model.selected { proxy.scrollTo(selected, anchor: .top) }
                    }
                }.id(model.input?.id)
            }
        } else {
            ProgressView(summaryString("loading")).controlSize(.small).padding()
            Spacer()
        }
        if model.canAsk, let input = model.input, input.hasPatch {
            Divider()
            Button(action: { model.onAsk?(input.id) }) {
                Label(summaryString("summarize"), systemImage: "sparkles")
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity)
            }.help(summaryString("summarizeHelp")).padding(9)
        }
    }

    private func card(_ index: Int, item: ReviewBrief.Item, snapshot: UUID?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(item.priority.title, systemImage: item.priority == .high ? "flag.fill" : "text.alignleft")
                    .font(.caption.bold()).foregroundStyle(item.priority == .high ? Color.accentColor : detail)
                Spacer(minLength: 0)
                Toggle(
                    isOn: Binding(
                        get: { model.checked.contains(index) },
                        set: { value in
                            guard model.input?.id == snapshot else { return }
                            if value { model.checked.insert(index) } else { model.checked.remove(index) }
                        })
                ) { Text(summaryString("checked")) }
                .toggleStyle(.checkbox).labelsHidden().help(summaryString("checked"))
                .accessibilityLabel(Text(summaryString("checked") + " · " + item.section + " · " + item.title))
            }.controlSize(.small)
            Text(verbatim: item.section).font(.caption).lineLimit(2).foregroundStyle(detail)
            Text(verbatim: item.transition ?? item.title).font(.headline).foregroundStyle(ink)
            if let old = item.before { excerpt(old, added: false) }
            if let new = item.current { excerpt(new, added: true) }
            Text(verbatim: item.rationale).font(.callout).foregroundStyle(detail).fixedSize(
                horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { actions(index, snapshot: snapshot) }.fixedSize()
                VStack(alignment: .leading, spacing: 6) { actions(index, snapshot: snapshot) }
            }.controlSize(.small).padding(.top, 2)
            if model.failed == index {
                Label(summaryString("unavailable"), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(detail).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(model.selected == index ? Color.accentColor.opacity(0.10) : .clear)
    }

    @ViewBuilder private func actions(_ index: Int, snapshot: UUID?) -> some View {
        Button(summaryString("show")) { model.show(index, comment: false, snapshot: snapshot) }
        Button(reviewString("Comment")) { model.show(index, comment: true, snapshot: snapshot) }
            .help(summaryString("comment"))
    }

    private func excerpt(_ text: String, added: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(added ? "+" : "−").font(.system(.body, design: .monospaced).bold())
                .foregroundStyle(ink)
            Text(verbatim: text).font(.callout).lineLimit(4).foregroundStyle(ink)
        }.padding(5).frame(maxWidth: .infinity, alignment: .leading)
            .background((added ? Color.green : Color.red).opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text((summaryString(added ? "after" : "before")) + " " + text))
            .help(text)
    }
}

/// Match the inspector's effective appearance, including per-window overrides.
@MainActor
final class SummaryHost: NSHostingView<ReviewSummaryPane> {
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
        if rootView.model.dark != dark { rootView.model.dark = dark }
    }
}
