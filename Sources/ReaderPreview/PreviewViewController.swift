import AppKit
import Quartz
import ReaderRendering

@objc(ReaderPreviewController)
final class PreviewViewController: NSViewController, QLPreviewingController {
    private let reader = ReaderView()
    private var latestRequest: UUID?

    override func loadView() {
        reader.allowsMediaInspection = false
        reader.allowsCodeCopy = false
        view = reader
    }

    func preparePreviewOfFile(at url: URL) async throws {
        loadViewIfNeeded()
        try Task.checkCancellation()
        let request = UUID()
        latestRequest = request
        reader.cancelImageLoading()
        reader.isHidden = true
        let source = try await Self.readMarkdown(at: url)
        try Task.checkCancellation()
        guard latestRequest == request else { throw CancellationError() }
        try reader.showDocument(source, at: url)
        reader.isHidden = false
    }

    // Finder may switch files while a cloud-backed document is still loading.
    // Keep file I/O off the UI actor and only install the most recent request.
    nonisolated private static func readMarkdown(at url: URL) async throws -> String {
        try ReaderFileData.text(url.resolvingSymlinksInPath())
    }
}
