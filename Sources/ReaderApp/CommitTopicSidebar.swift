import ReaderRendering
import SwiftUI

@MainActor
final class TopicSelection: ObservableObject {
    @Published var value: CommitTopics
    @Published var frozen = false
    @Published var details = false
    var changed: (_ inspect: Bool) -> Void = { _ in }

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
        changed(true)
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
        changed(true)
    }

    func move(_ part: CommitTopics.Part, to group: UUID?) {
        guard !details, !frozen else { return }
        value.move(part.id, to: group)
        value.updateTitles(from: draft)
        changed(true)
    }

    func rename(_ id: UUID, _ text: String) {
        guard !details, !frozen, let index = value.groups.firstIndex(where: { $0.id == id }) else { return }
        value.groups[index].automatic = false
        value.groups[index].title = text
        changed(false)
    }

    func caption(_ edit: PullUpdateEdit) -> String {
        let removal = edit.replacement.isEmpty
        let source = removal ? edit.original : edit.replacement
        // A new document can be several megabytes. Keep its sidebar label
        // bounded even for a generated file without any line breaks.
        let first = String(source.prefix(240).drop(while: \.isNewline).prefix(while: { !$0.isNewline }))
        let text = (try? AttributedString(markdown: first)).map { String($0.characters) } ?? first
        let kind: String
        if removal {
            kind = localized("comparison.removed")
        } else if edit.original.isEmpty {
            let added = draft.files.contains { $0.original == nil && $0.path.utf8.elementsEqual(edit.path.utf8) }
            kind = added ? pullUpdateString("new") : localized("comparison.added")
        } else {
            return text
        }
        return text.isEmpty ? kind : kind + " · " + text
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
            .onAppear { if let id = model.value.focused { reader.scrollTo(id) } }
            .onChange(of: model.value.groups.map(\.id)) { _, _ in
                if let id = model.value.focused { reader.scrollTo(id) }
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
                Text("\(checked)/\(parts.count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .font(.headline).lineLimit(2).help(model.details || model.frozen ? group.title : group.name)
        if !model.details && !model.frozen {
            VStack(alignment: .leading, spacing: 3) {
                Text(commitTopicString("title")).font(.caption).foregroundStyle(.secondary)
                TextField(
                    commitTopicString("title"),
                    text: Binding(
                        get: {
                            model.value.groups.first(where: { $0.id == group.id })?.title ?? ""
                        }, set: { model.rename(group.id, $0) })
                )
                .accessibilityLabel(commitTopicString("title") + " · " + group.name)
                .focused($editing, equals: group.id)
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func change(_ part: CommitTopics.Part) -> some View {
        let label = part.edit.path
        let text = model.caption(part.edit)
        let active = !model.details && model.value.focused == part.id
        let row = VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: label).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            if !text.isEmpty { Text(verbatim: text).font(.callout).lineLimit(2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, minHeight: ReaderChrome.actionSize, alignment: .leading)
        .contentShape(Rectangle())
        .help(label)
        return HStack(spacing: 6) {
            if !model.details && !model.frozen {
                Toggle(
                    String(format: commitTopicString("include"), label + " · " + text),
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
                .buttonStyle(.plain)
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
                    .accessibilityLabel(commitTopicString("move") + " · " + label)
                    .fixedSize().help(commitTopicString("move"))
            }
        }
        .padding(6)
        .background(active ? Color.accentColor.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
    }
}
