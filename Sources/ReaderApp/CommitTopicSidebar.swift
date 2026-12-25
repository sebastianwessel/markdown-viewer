import ReaderRendering
import SwiftUI

@MainActor
final class TopicSelection: ObservableObject {
    @Published var value: CommitTopics
    @Published var frozen = false
    @Published var details = false
    enum Change { case focus, edits, title }
    var changed: (Change) -> Void = { _ in }

    private let draft: PullUpdatePreview
    init(_ topics: CommitTopics, draft: PullUpdatePreview) {
        self.draft = draft
        value = topics
    }

    func inspect(_ part: CommitTopics.Part) {
        guard !details, value.focused != part.id,
            let current = value.parts.first(where: { $0.id == part.id }), !frozen || current.included
        else { return }
        value.focused = part.id
        changed(.focus)
    }

    func include(_ ids: Set<UUID>, _ included: Bool) {
        guard !details, !frozen else { return }
        guard value.parts.contains(where: { ids.contains($0.id) && $0.included != included }) else { return }
        var copy = value
        for index in copy.parts.indices where ids.contains(copy.parts[index].id) {
            copy.parts[index].included = included
        }
        if ids.count == 1 { copy.focused = ids.first }
        copy.updateTitles(from: draft)
        value = copy
        changed(.edits)
    }

    func move(_ part: CommitTopics.Part, to group: UUID?) {
        guard !details, !frozen else { return }
        var copy = value
        copy.move(part.id, to: group)
        copy.updateTitles(from: draft)
        value = copy
        changed(.edits)
    }

    func rename(_ id: UUID, _ text: String) {
        guard !details, !frozen, let index = value.groups.firstIndex(where: { $0.id == id }) else { return }
        var group = value.groups[index]
        guard group.title != text else { return }
        group.automatic = false
        group.title = text
        value.groups[index] = group
        changed(.title)
    }

}

/// Same selection for the editable checklist and the read-only confirmation.
/// Inspecting a row never checks it or adds the rest of the file.
struct CommitTopicSidebar: View {
    @ObservedObject var model: TopicSelection
    @FocusState private var editing: UUID?

    var body: some View {
        let sections = Dictionary(grouping: model.value.parts, by: \.topic)
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(model.value.groups) { group in
                        let parts = (sections[group.id] ?? []).filter {
                            (!model.details && !model.frozen) || $0.included
                        }
                        if !parts.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                header(group, parts)
                                ForEach(parts) { item in change(item).id(item.id) }
                            }
                        }
                    }
                }
                .padding(10)
            }
            // A title can wrap and move its selected change below the fold.
            // Keep the insertion point in view until title editing ends.
            .onChange(of: editing == nil ? model.value.groups.map(\.title) : nil, initial: true) { _, titles in
                if titles != nil, let id = model.value.focused { reader.scrollTo(id) }
            }
            .onChange(of: model.value.focused) { _, id in
                if let id { reader.scrollTo(id) }
            }
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel(commitTopicString("topics"))
    }

    @ViewBuilder private func header(_ group: CommitTopics.Topic, _ parts: [CommitTopics.Part]) -> some View {
        let checked = parts.filter(\.included).count
        HStack {
            let name = model.details || model.frozen ? group.title : group.name
            if !model.details && !model.frozen && parts.count > 1 {
                // AppKit draws and announces the mixed state when only some
                // changes are checked. Batch the update for the whole section.
                let ids = Set(parts.map(\.id))
                let states = Set(parts.map(\.included)).map { state in
                    Binding(get: { state }, set: { model.include(ids, $0) })
                }
                Toggle(sources: states, isOn: \.self) { Text(verbatim: name) }
                    .toggleStyle(.checkbox)
            } else {
                Text(verbatim: name)
            }
            Spacer(minLength: 0)
            if !model.details && parts.count > 1 {
                Text(verbatim: String(format: localized("changes.position"), checked, parts.count))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    .accessibilityLabel(String(format: pullUpdateString("selected"), checked, parts.count))
            }
        }
        .font(.headline).fixedSize(horizontal: false, vertical: true)
        .help(model.details || model.frozen ? group.title : group.name)
        if !model.details && !model.frozen {
            let invalid =
                checked > 0
                && !PullUpdatePreview.isValidSummary(group.title.trimmingCharacters(in: .whitespacesAndNewlines))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if invalid {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .accessibilityHidden(true)
                    }
                    Text(commitTopicString("title")).font(.callout).foregroundStyle(.secondary)
                }
                TextField(
                    commitTopicString("title"),
                    text: Binding(
                        get: {
                            model.value.groups.first(where: { $0.id == group.id })?.title ?? ""
                        }, set: { model.rename(group.id, $0) }),
                    axis: .vertical
                )
                .onSubmit { editing = nil }
                .accessibilityLabel(commitTopicString("title") + " · " + group.name)
                .accessibilityHint(invalid ? pullRequestString("invalidSummary") : "")
                .help(invalid ? pullRequestString("invalidSummary") : group.title)
                .focused($editing, equals: group.id)
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func change(_ part: CommitTopics.Part) -> some View {
        let label = part.edit.path
        let text = part.caption
        let description = text.isEmpty ? label : label + " · " + text
        let active = !model.details && model.value.focused == part.id
        let row = VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: label).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            if !text.isEmpty { Text(verbatim: text).font(.callout).lineLimit(2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, minHeight: ReaderChrome.actionSize, alignment: .leading)
        .contentShape(Rectangle())
        .help(description)
        return HStack(spacing: 6) {
            if !model.details && !model.frozen {
                Toggle(
                    String(format: commitTopicString("include"), description),
                    isOn: Binding(
                        get: { part.included }, set: { model.include([part.id], $0) }
                    )
                ).labelsHidden().toggleStyle(.checkbox)
                    .frame(minWidth: ReaderChrome.actionSize, minHeight: ReaderChrome.actionSize)
                    .contentShape(Rectangle())
            }
            if model.details {
                row.textSelection(.enabled)
            } else {
                Button {
                    model.inspect(part)
                } label: {
                    row
                }
                .buttonStyle(.plain).reviewHover()
                .accessibilityAddTraits(active ? .isSelected : [])
            }
            if !model.frozen && !model.details && model.value.parts.count > 1 {
                Menu {
                    ForEach(model.value.groups.filter { $0.id != part.topic }) { group in
                        Button(
                            group.name == commitTopicString("split") && !group.title.isEmpty ? group.title : group.name
                        ) {
                            model.move(part, to: group.id)
                        }
                    }
                    if model.value.parts.contains(where: { $0.id != part.id && $0.topic == part.topic }) {
                        Button(commitTopicString("split"), systemImage: "plus") {
                            model.move(part, to: nil)
                            editing = model.value.focus?.topic
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.medium))
                        .frame(width: ReaderChrome.actionSize, height: ReaderChrome.actionSize)
                        .contentShape(Rectangle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .accessibilityLabel(commitTopicString("move") + " · " + description)
                    .fixedSize().help(commitTopicString("move"))
            }
        }
        .padding(6)
        .background(active ? Color.accentColor.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
    }
}
