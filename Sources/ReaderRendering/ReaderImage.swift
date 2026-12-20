import AppKit
import ImageIO

/// Check the image metadata before AppKit expands compressed pixels. A small
/// transfer can still describe a bitmap much larger than the reader can show.
enum ReaderImage {
    private static let maximumPixels = 64_000_000

    static func local(_ path: String, below directory: URL) -> NSImage? {
        guard let file = ReaderFiles.image(path, below: directory),
            let data = try? ReaderFileData.read(file, maximumBytes: 64 * 1024 * 1024)
        else { return nil }
        return decode(data)
    }

    static func decode(_ data: Data) -> NSImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let count = CGImageSourceGetCount(source)
            guard count <= 1_024 else { return nil }
            var remainingPixels = maximumPixels
            for frame in 0..<count {
                guard !Task.isCancelled else { return nil }
                let info = CGImageSourceCopyPropertiesAtIndex(source, frame, nil) as? [CFString: Any]
                if let width = info?[kCGImagePropertyPixelWidth] as? Int,
                    let height = info?[kCGImagePropertyPixelHeight] as? Int
                {
                    guard accepts(width: width, height: height, budget: remainingPixels) else { return nil }
                    remainingPixels -= width * height
                }
            }
        }
        // AppKit supports vector assets without raster metadata, including SVG.
        guard let image = NSImage(data: data), image.size.width.isFinite, image.size.height.isFinite,
            image.size.width > 0, image.size.height > 0
        else { return nil }
        return image
    }

    static func accepts(width: Int, height: Int, budget: Int = maximumPixels) -> Bool {
        (1...32768).contains(width) && (1...32768).contains(height) && width * height <= budget
    }
}
