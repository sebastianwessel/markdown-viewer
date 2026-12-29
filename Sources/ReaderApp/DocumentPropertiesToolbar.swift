import AppKit
import ReaderRendering
import SwiftUI

@MainActor
final class DocumentPropertiesToolbar {
    private let popover: NSPopover
    weak var hostWindow: NSWindow?

    var hasProperties: Bool { properties != nil || comparesVersions }
    private var properties: ReaderDocumentProperties?
    private var baseline: ReaderDocumentProperties?
    private var comparesVersions = false
    private var showsBefore = false

    init(popover: NSPopover? = nil) {
        self.popover = popover ?? NSPopover()
        self.popover.behavior = .transient
    }

    func update(
        _ properties: ReaderDocumentProperties?, baseline: ReaderDocumentProperties? = nil,
        comparesVersions: Bool = false, showsBefore: Bool = false
    ) {
        popover.close()
        self.properties = properties
        self.baseline = baseline
        self.comparesVersions = comparesVersions
        self.showsBefore = comparesVersions && showsBefore
    }

    func show() {
        guard !popover.isShown, let window = hostWindow, window.isVisible, window.attachedSheet == nil,
            hasProperties, let content = window.contentView
        else { return }
        let maxWidth = max(240, min(390, content.bounds.width - 2 * ReaderChrome.inset))
        let controller = NSHostingController(
            rootView: DocumentPropertiesPopover(
                properties: properties, baseline: baseline, comparesVersions: comparesVersions,
                width: maxWidth, showsBefore: showsBefore
            ))
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller
        if let more = DocumentActionToolbar.moreItem(in: window) {
            // AppKit follows the item when it moves into the overflow menu.
            popover.show(relativeTo: more)
            return
        }
        // The View menu also works with a hidden toolbar.
        let layout = content.convert(window.contentLayoutRect, from: nil)
        let y = content.isFlipped ? layout.minY + ReaderChrome.gap : layout.maxY - ReaderChrome.gap
        let anchor = NSRect(x: layout.maxX - maxWidth / 2 - ReaderChrome.inset, y: y, width: 1, height: 1)
        popover.show(relativeTo: anchor, of: content, preferredEdge: content.isFlipped ? .maxY : .minY)
    }

    func toggle() {
        if popover.isShown { popover.performClose(nil) } else { show() }
    }
}

private struct DocumentPropertiesPopover: View {
    private enum Page { case changes, previous, current }

    let properties: ReaderDocumentProperties?
    let baseline: ReaderDocumentProperties?
    let comparesVersions: Bool
    let width: CGFloat
    let changes: [DocumentPropertyChange]
    @State private var page: Page

    init(
        properties: ReaderDocumentProperties?, baseline: ReaderDocumentProperties?, comparesVersions: Bool,
        width: CGFloat, showsBefore: Bool
    ) {
        self.properties = properties
        self.baseline = baseline
        self.comparesVersions = comparesVersions
        self.width = width
        changes = comparesVersions ? DocumentPropertyChange.compare(baseline, properties) : []
        let version: Page = showsBefore || (properties == nil && comparesVersions) ? .previous : .current
        _page = State(initialValue: changes.isEmpty ? version : .changes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            Text(localized("Document properties"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if comparesVersions {
                Picker(localized("Document properties"), selection: $page) {
                    if !changes.isEmpty { Text(localized("changes.inline")).tag(Page.changes) }
                    Text(localized("changes.before")).tag(Page.previous)
                    Text(localized("changes.current")).tag(Page.current)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Divider()
            ReaderPopoverScroll(limit: 240, reserveHeight: comparesVersions) {
                VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                    if page == .changes {
                        ForEach(changes) { change in
                            if change.id != changes.first?.id { Divider() }
                            changeView(change)
                        }
                    } else if let shown = page == .previous ? baseline : properties {
                        if let items = shown.items {
                            DocumentPropertyRows(items: items)
                            Divider().padding(.vertical, 4)
                            DisclosureGroup(localized("properties.yamlSource")) {
                                yaml(shown.rawYAML)
                            }
                        } else {
                            yaml(shown.rawYAML)
                        }
                    } else {
                        Text(localized("properties.empty")).foregroundStyle(.secondary)
                    }
                }
                .textSelection(.enabled)
            }
            .id(page)
        }
        .padding(ReaderChrome.inset)
        .frame(width: width)
    }

    private func yaml(_ source: String) -> some View {
        Text(verbatim: source)
            .font(.system(.body, design: .monospaced))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func changeView(_ change: DocumentPropertyChange) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: change.path.joined(separator: " › "))
                .fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: ReaderChrome.inset, verticalSpacing: 4) {
                if let previous = change.previous {
                    versionRow(previous, label: change.current == nil ? "comparison.removed" : "changes.before")
                }
                if let current = change.current {
                    versionRow(current, label: change.previous == nil ? "comparison.added" : "changes.current")
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func versionRow(_ value: String, label: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(localized(label)).foregroundStyle(.secondary)
            Text(verbatim: value).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Each mapping has its own column alignment. Multiline values and branches
/// use the full row so a long field cannot squeeze its siblings.
private struct DocumentPropertyRows: View {
    typealias Item = ReaderDocumentProperties.Item
    let items: [Item]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: ReaderChrome.inset, verticalSpacing: ReaderChrome.gap) {
            ForEach(items) { item in
                if !item.children.isEmpty {
                    DisclosureGroup {
                        DocumentPropertyRows(items: item.children)
                            .padding(.top, 5)
                    } label: {
                        Text(verbatim: item.key ?? localized(item.kind == .sequence ? "List" : "Mapping"))
                            .fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                    }
                    .gridCellColumns(2)
                } else if let key = item.key, let value = item.value {
                    if value.contains(where: \.isNewline) {
                        VStack(alignment: .leading, spacing: 4) {
                            name(key)
                            scalar(value, kind: item.kind)
                        }
                        .gridCellColumns(2)
                        .accessibilityElement(children: .combine)
                    } else {
                        GridRow(alignment: .firstTextBaseline) {
                            name(key)
                            scalar(value, kind: item.kind)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } else if let value = item.value {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if item.isSequenceElement { Text(verbatim: "•").accessibilityHidden(true) }
                        scalar(value, kind: item.kind)
                    }.gridCellColumns(2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func name(_ key: String) -> some View {
        Text(verbatim: key).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func scalar(_ value: String, kind: ReaderDocumentProperties.Kind) -> some View {
        let font: Font =
            switch kind {
            case .number, .boolean, .null: .system(.body, design: .monospaced)
            default: .body
            }
        let display = value.isEmpty && kind == .string ? "\"\"" : value
        return Text(verbatim: display).font(font).fixedSize(horizontal: false, vertical: true)
    }
}
