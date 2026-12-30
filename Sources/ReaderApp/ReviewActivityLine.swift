import ReaderRendering
import SwiftUI

/// Keep the operation visible even in a narrow inspector. Only offer Stop
/// while the operation can actually be cancelled.
struct ReviewActivityLine: View {
    let title: String
    let cancel: (() -> Void)?

    init(_ title: String, cancel: (() -> Void)? = nil) {
        self.title = title
        self.cancel = cancel
    }

    var body: some View {
        HStack(spacing: ReaderChrome.gap) {
            ProgressView().controlSize(.regular).accessibilityHidden(true)
            Text(verbatim: title).font(.callout).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let cancel {
                Button(action: cancel) {
                    Image(systemName: "stop.circle")
                        .frame(minWidth: ReaderChrome.actionSize, minHeight: ReaderChrome.actionSize)
                        .contentShape(Rectangle())
                }.buttonStyle(.borderless)
                    .help(assistantString("Stop"))
                    .accessibilityLabel(assistantString("Stop") + " · " + title)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
