import AppKit
import ImageIO

/// Check the image metadata before AppKit expands compressed pixels. A small
/// transfer can still describe a bitmap much larger than the reader can show.
enum ReaderImage {
    static func local(_ path: String, below directory: URL) -> NSImage? {
        guard let file = ReaderFiles.image(path, below: directory),
            (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
            let data = try? Data(contentsOf: file, options: .mappedIfSafe)
        else { return nil }
        return decode(data)
    }

    static func decode(_ data: Data) -> NSImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            for frame in 0..<CGImageSourceGetCount(source) {
                let info = CGImageSourceCopyPropertiesAtIndex(source, frame, nil) as? [CFString: Any]
                if let width = info?[kCGImagePropertyPixelWidth] as? Int,
                    let height = info?[kCGImagePropertyPixelHeight] as? Int,
                    !accepts(width: width, height: height)
                {
                    return nil
                }
            }
        }
        // AppKit supports vector assets without raster metadata, including SVG.
        guard let image = NSImage(data: data), image.size.width.isFinite, image.size.height.isFinite,
            image.size.width > 0, image.size.height > 0
        else { return nil }
        return image
    }

    static func accepts(width: Int, height: Int) -> Bool {
        (1...32768).contains(width) && (1...32768).contains(height) && width * height <= 64_000_000
    }
}
