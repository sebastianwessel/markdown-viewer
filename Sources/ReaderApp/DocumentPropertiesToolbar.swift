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

    func update(_ properties: ReaderDocumentProperties?, baseline: ReaderDocumentProperties? = nil,
                comparesVersions: Bool = false, showsBefore: Bool = false) {
        popover.close()
        self.properties = properties
        self.baseline = baseline
        self.comparesVersions = comparesVersions
        self.showsBefore = comparesVersions && showsBefore
    }

    func show() {
        guard !popover.isShown, let window = hostWindow, window.isVisible, window.attachedSheet == nil,
              hasProperties, let content = window.contentView else { return }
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
        if popover.isShown { popover.performClose(nil) }
        else { show() }
    }
}

private struct DocumentPropertiesPopover: View {
    let properties: ReaderDocumentProperties?
    let baseline: ReaderDocumentProperties?
    let comparesVersions: Bool
    let width: CGFloat
    @State private var showsBefore: Bool
    @State private var measuredHeight: CGFloat?

    init(properties: ReaderDocumentProperties?, baseline: ReaderDocumentProperties?, comparesVersions: Bool,
         width: CGFloat, showsBefore: Bool) {
        self.properties = properties
        self.baseline = baseline
        self.comparesVersions = comparesVersions
        self.width = width
        _showsBefore = State(initialValue: showsBefore)
    }

    private func yaml(_ source: String) -> some View {
        Text(verbatim: source)
            .font(.system(.body, design: .monospaced))
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ReaderChrome.gap) {
            Text(localized("Document properties"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if comparesVersions {
                Picker(localized("Document properties"), selection: $showsBefore) {
                    Text(localized("changes.before")).tag(true)
                    Text(localized("changes.current")).tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: ReaderChrome.gap) {
                    if let shown = showsBefore ? baseline : properties {
                        if let items = shown.items {
                            ForEach(items) { item in
                                DocumentPropertyRow(item: item)
                            }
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
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) {
                    ceil($0.size.height)
                } action: {
                    measuredHeight = $0
                }
            }
            .id(showsBefore)
            .frame(height: comparesVersions ? 240 : min(240, measuredHeight ?? 240))
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(ReaderChrome.inset)
        .frame(width: width)
    }
}

private struct DocumentPropertyRow: View {
    let item: ReaderDocumentProperties.Item

    private var valueFont: Font {
        switch item.kind {
        case .number, .boolean, .null: .system(.body, design: .monospaced)
        default: .body
        }
    }

    var body: some View {
        if item.children.isEmpty {
            if let key = item.key, let value = item.value {
                ViewThatFits(in: .horizontal) {
                    if !value.contains(where: \.isNewline) {
                        HStack(alignment: .firstTextBaseline, spacing: ReaderChrome.inset) {
                            Text(verbatim: key).foregroundStyle(.secondary)
                                .fixedSize()
                                .frame(minWidth: 92, alignment: .leading)
                            scalar(value)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: key).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        scalar(value)
                    }
                }
            } else if let value = item.value {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if item.isSequenceElement { Text(verbatim: "•").accessibilityHidden(true) }
                    scalar(value)
                }
            } else if let key = item.key {
                Text(verbatim: key).foregroundStyle(.secondary)
            }
        } else {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(item.children) { child in
                        DocumentPropertyRow(item: child)
                            .padding(.leading, 5)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 5)
            } label: {
                Text(verbatim: item.key ?? localized(item.kind == .sequence ? "List" : "Mapping")).fontWeight(.semibold)
            }
        }
    }
    private func scalar(_ value: String) -> some View {
        Text(verbatim: value).font(valueFont).fixedSize(horizontal: false, vertical: true)
    }

}
