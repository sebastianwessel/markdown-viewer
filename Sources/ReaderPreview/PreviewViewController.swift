import AppKit
import Quartz
import ReaderRendering

@objc(ReaderPreviewController)
final class PreviewViewController: NSViewController, QLPreviewingController {
    private let reader = ReaderView()
    private var loading: Task<String, Error>?

    override func loadView() {
        reader.allowsMediaInspection = false
        reader.allowsRemoteImages = false
        reader.allowsCodeCopy = false
        view = reader
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        cancelPreview()
    }

    private func cancelPreview() {
        loading?.cancel()
        loading = nil
        reader.cancelImageLoading()
    }

    func preparePreviewOfFile(at url: URL) async throws {
        try await preparePreview(at: url) {
            try ReaderFileData.text(url.resolvingSymlinksInPath())
        }
    }

    // Finder may switch files during a cloud-backed read. Cancel the worker
    // between chunks, and prevent an already completed read from installing
    // after a newer request has taken its place.
    func preparePreview(at url: URL, read: @escaping @Sendable () async throws -> String) async throws {
        loadViewIfNeeded()
        try Task.checkCancellation()
        cancelPreview()
        reader.isHidden = true
        let request = Task.detached(priority: .userInitiated, operation: read)
        loading = request
        defer { if loading == request { loading = nil } }
        let source = try await withTaskCancellationHandler {
            try await request.value
        } onCancel: {
            request.cancel()
        }
        try Task.checkCancellation()
        guard loading == request else { throw CancellationError() }
        try reader.showDocument(source, at: url)
        reader.isHidden = false
    }
}
