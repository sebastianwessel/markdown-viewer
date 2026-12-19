import AppKit
import Quartz
import ReaderRendering

@objc(ReaderPreviewController)
final class PreviewViewController: NSViewController, QLPreviewingController {
    private let reader = ReaderView()

    override func loadView() {
        reader.allowsMediaInspection = false
        reader.allowsCodeCopy = false
        view = reader
    }

    func preparePreviewOfFile(at url: URL) async throws {
        loadViewIfNeeded()
        try Task.checkCancellation()
        try reader.openDocument(at: url)
    }
}
