import AppKit

/// A display attribute only. TextKit still owns every character of the source,
/// including a surrounding link or an HTML picture's appearance variants.
@MainActor
package final class WritingIllustration: NSObject {
    package static let key = NSAttributedString.Key("WritingIllustration")
    let reference: URL?
    var resolvedImage: NSImage? { attachment.resolvedImage }
    package let source: String
    package let editable: Bool
    package let title: String
    package private(set) var image: NSImage?
    package private(set) var size = NSSize.zero
    private let attachment: MediaAttachment
    private let standalone: Bool

    init?(
        source: String, directory: URL, editable: Bool, standalone: Bool,
        reference: URL?, label: String, remote: ((URL) -> NSImage?)?, reused: NSImage? = nil
    ) {
        self.reference = reference
        self.source = source
        self.editable = editable
        self.standalone = standalone
        if let reference {
            let name = ReaderHeading.imageTitle(for: reference, alt: label)
            let local = reused ?? ReaderImage.resolve(reference, below: directory)
            attachment = MediaAttachment(image: local ?? remote?(reference), title: name)
        } else {
            // Reuse Read's HTML parser, path policy, SVG rendering and picture selection.
            // Building a document never starts a download. Only reuse pixels already loaded in Read.
            guard let fragment = try? MarkdownDocument(source: source, directory: directory),
                fragment.text.string.trimmingCharacters(in: .whitespacesAndNewlines) == "\u{fffc}",
                let media = fragment.text.attribute(.attachment, at: 0, effectiveRange: nil) as? MediaAttachment
            else { return nil }
            if let url = fragment.downloads.first?.url, let image = remote?(url) { media.install(image) }
            attachment = media
        }
        title = attachment.title
        super.init()
    }

    func fit(width: CGFloat, appearance: NSAppearance) {
        image = attachment.media?.image(for: appearance) ?? attachment.image
        if let image, image !== attachment.resolvedImage, attachment.resolvedImage != nil { attachment.install(image) }
        size = attachment.fittedBounds(nil, width: width, standalone: standalone).size
    }
}

extension ReaderImage {
    static func resolve(_ url: URL, below directory: URL) -> NSImage? {
        guard url.scheme == nil, url.host == nil, !url.path.hasPrefix("/") else { return nil }
        return local(url.path, below: directory)
    }
}
