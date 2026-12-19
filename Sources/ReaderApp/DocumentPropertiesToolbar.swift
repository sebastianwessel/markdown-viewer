import AppKit
import ReaderRendering
import SwiftUI

@MainActor
final class DocumentPropertiesToolbar: NSObject, NSMenuItemValidation {
    private let button = NSButton()
    private let popover = NSPopover()
    private weak var toolbarItem: NSToolbarItem?
    weak var hostWindow: NSWindow?

    var hasProperties: Bool { properties != nil || comparesVersions }
    private var properties: ReaderDocumentProperties?
    private var baseline: ReaderDocumentProperties?
    private var comparesVersions = false
    private var showsBefore = false

    override init() {
        super.init()
        let title = localized("Document properties")
        button.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: title)
        button.imagePosition = .imageOnly
        button.bezelStyle = .automatic
        button.toolTip = localized("properties.unavailable")
        button.setAccessibilityLabel(title)
        button.target = self
        button.action = #selector(toggle(_:))
        button.isEnabled = false
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        popover.behavior = .transient
    }

    func makeItem(identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = localized("Document properties")
        item.paletteLabel = item.label
        item.toolTip = button.toolTip
        item.view = button
        item.target = self
        item.action = #selector(toggle(_:))
        let overflow = NSMenuItem(title: item.label, action: #selector(toggle(_:)), keyEquivalent: "")
        overflow.target = self
        overflow.isEnabled = hasProperties
        item.menuFormRepresentation = overflow
        item.autovalidates = false
        item.isEnabled = hasProperties
        toolbarItem = item
        return item
    }

    func update(_ properties: ReaderDocumentProperties?, baseline: ReaderDocumentProperties? = nil,
                comparesVersions: Bool = false, showsBefore: Bool = false) {
        popover.close()
        self.properties = properties
        self.baseline = baseline
        self.comparesVersions = comparesVersions
        self.showsBefore = comparesVersions && showsBefore
        button.isEnabled = hasProperties
        button.toolTip = localized(hasProperties ? "Document properties" : "properties.unavailable")
        toolbarItem?.isEnabled = hasProperties
        toolbarItem?.toolTip = button.toolTip
        toolbarItem?.menuFormRepresentation?.isEnabled = hasProperties
    }

    func show() {
        guard !popover.isShown, let window = hostWindow, window.isVisible, window.attachedSheet == nil,
              hasProperties, let content = window.contentView else { return }
        let maxWidth = max(240, min(390, window.frame.width - 36))
        popover.contentViewController = NSHostingController(rootView: DocumentPropertiesPopover(
            properties: properties, baseline: baseline, comparesVersions: comparesVersions,
            width: maxWidth, showsBefore: showsBefore
        ))
        if let toolbarItem, window.toolbar?.visibleItems?.contains(where: { $0 === toolbarItem }) == true,
           button.window === window {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        } else {
            // The menu and change list work even when Properties is in overflow.
            let y = content.isFlipped ? content.bounds.minY + 10 : content.bounds.maxY - 10
            let anchor = NSRect(x: content.bounds.maxX - 18, y: y, width: 1, height: 1)
            popover.show(relativeTo: anchor, of: content, preferredEdge: content.isFlipped ? .maxY : .minY)
        }
    }

    @objc func toggle(_ sender: Any?) {
        if popover.isShown { popover.performClose(nil) }
        else { show() }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        hasProperties && hostWindow?.attachedSheet == nil
    }
}

private struct DocumentPropertiesPopover: View {
    let properties: ReaderDocumentProperties?
    let baseline: ReaderDocumentProperties?
    let comparesVersions: Bool
    let width: CGFloat
    @State private var showsBefore: Bool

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
        VStack(alignment: .leading, spacing: 10) {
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
                VStack(alignment: .leading, spacing: 6) {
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
            }
        }
        .padding(16)
        .frame(width: width, height: comparesVersions ? 348 : 304)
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
                if value.contains(where: \.isNewline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: key).foregroundStyle(.secondary)
                        scalar(value)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(verbatim: key).foregroundStyle(.secondary)
                            .frame(width: 92, alignment: .leading)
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
