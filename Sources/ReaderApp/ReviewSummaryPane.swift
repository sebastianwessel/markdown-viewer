import AppKit
import SwiftUI

func summaryString(_ key: String) -> String {
    let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
    return bundle.localizedString(forKey: key, value: nil, table: "ReviewSummary")
}

/// One immutable pair of Markdown blobs, independent of wrapping and display mode.
struct SummaryInput: Sendable {
    let id: UUID
    let snapshot: GitSnapshot

    func analyze() -> ReviewBrief {
        ReviewBrief(
            before: String(decoding: snapshot.old ?? Data(), as: UTF8.self),
            current: String(decoding: snapshot.new ?? Data(), as: UTF8.self),
            path: snapshot.change.path, oldPath: snapshot.change.oldPath)
    }
}

/// Keep progress while switching between Outline and Summary or changing rendering.
/// Progress is local to this snapshot. Checking an excerpt never submits a review.
@MainActor
final class ReviewSummaryModel: ObservableObject {
    @Published private(set) var brief: ReviewBrief?
    @Published var checked = Set<Int>()
    @Published var selected: Int?
    @Published var dark = false
    @Published var available = true
    @Published var canAsk = true
    var onShow: ((UUID, ReviewBrief.Item, Bool) -> Bool)?
    var onAsk: (() -> Void)?
    private var worker: Task<ReviewBrief, Never>?
    private(set) var input: SummaryInput?

    deinit { worker?.cancel() }

    func update(_ next: SummaryInput?) {
        guard input?.id != next?.id else { return }
        worker?.cancel()
        worker = nil
        input = next
        brief = nil
        selected = nil
        checked = []
    }

    func load() {
        guard let input, worker == nil, brief == nil else { return }
        let task = Task.detached(priority: .userInitiated) { input.analyze() }
        worker = task
        Task { [weak self] in
            let result = await task.value
            guard let self, self.input?.id == input.id, !task.isCancelled else { return }
            self.worker = nil
            self.brief = result
        }
    }

    func show(_ index: Int, comment: Bool) {
        guard available, let input, let items = brief?.items, items.indices.contains(index),
            onShow?(input.id, items[index], comment) == true
        else { return }
        selected = index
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
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(brief.items.indices, id: \.self) { i in
                                card(i, item: brief.items[i])
                                Divider()
                            }
                        }
                    }.id(model.input?.id)
                }
            } else {
                ProgressView(summaryString("loading")).controlSize(.small).padding()
                Spacer()
            }
            if model.canAsk {
                Divider()
                Button(action: { model.onAsk?() }) {
                    Label(assistantString("Ask Assistant…"), systemImage: "bubble.left.and.text.bubble.right")
                        .frame(maxWidth: .infinity)
                }.padding(9)
            }
        }.disabled(!model.available)
            .environment(\.colorScheme, model.dark ? .dark : .light)
    }

    private func card(_ index: Int, item: ReviewBrief.Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(item.priority.title, systemImage: item.priority == .high ? "flag.fill" : "text.alignleft")
                    .font(.caption.bold()).foregroundStyle(item.priority == .high ? Color.accentColor : detail)
                Spacer(minLength: 0)
                Toggle(
                    isOn: Binding(
                        get: { model.checked.contains(index) },
                        set: { value in
                            if value { model.checked.insert(index) } else { model.checked.remove(index) }
                        })
                ) { Text(summaryString("checked")) }
                .toggleStyle(.checkbox).labelsHidden().help(summaryString("checked"))
            }.controlSize(.small)
            Text(verbatim: item.section).font(.caption).lineLimit(2).foregroundStyle(detail)
            Text(verbatim: item.title).font(.headline).foregroundStyle(ink)
            if let old = item.before { excerpt(old, added: false) }
            if let new = item.current { excerpt(new, added: true) }
            Text(verbatim: item.rationale).font(.callout).foregroundStyle(detail).fixedSize(
                horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button(summaryString("show")) { model.show(index, comment: false) }
                Button(reviewString("Comment")) { model.show(index, comment: true) }
                    .help(summaryString("comment"))
            }.controlSize(.small).padding(.top, 2)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(model.selected == index ? Color.accentColor.opacity(0.10) : .clear)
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
