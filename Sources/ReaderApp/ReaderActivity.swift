import AppKit
import ReaderRendering
import SwiftUI

/// Transient work that belongs to a tab, before a chat or sheet is visible.
/// A late result may only dismiss its own progress, never a later request.
@MainActor
final class ReaderActivity {
    private struct Operation {
        let id: UUID
        let view: NSView
        let stop: () -> Void
    }

    private var current: Operation?
    var running: Bool { current != nil }

    @discardableResult
    func begin(_ title: String, on pane: NSView, stop: @escaping () -> Void) -> UUID {
        cancel()
        let id = UUID()
        let row = ReviewActivityLine(title) { [weak self] in
            if self?.current?.id == id { self?.cancel() }
        }
        let view = NSHostingView(
            rootView: row.padding(.horizontal, ReaderChrome.inset).padding(.vertical, 4)
                .glassEffect(.regular, in: .capsule))
        view.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(view)
        let guide = pane.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: guide.topAnchor, constant: ReaderChrome.gap),
            view.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -ReaderChrome.inset),
            view.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: ReaderChrome.inset),
        ])
        current = Operation(id: id, view: view, stop: stop)
        return id
    }

    func finish(_ id: UUID) {
        guard let current, current.id == id else { return }
        self.current = nil
        current.view.removeFromSuperview()
    }

    func cancel() {
        guard let current else { return }
        finish(current.id)
        current.stop()
    }

    /// Never leave a spinner running under an approval sheet. A dismissed
    /// check is neither evidence that the file changed nor approval to proceed.
    func check<Value: Sendable>(
        _ title: String, on pane: NSView, perform: @escaping @MainActor () async -> Value
    ) async -> Value? {
        let task = Task { await perform() }
        let id = begin(title, on: pane) { task.cancel() }
        defer { finish(id) }
        let result = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
        return task.isCancelled ? nil : result
    }
}
