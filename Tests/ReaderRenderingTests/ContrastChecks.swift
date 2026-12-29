import AppKit
import XCTest

@MainActor
func assertContrast(_ ink: NSColor, on surface: NSColor, file: StaticString = #filePath, line: UInt = #line) throws {
    func luminance(_ color: NSColor) -> CGFloat {
        guard let rgb = color.usingColorSpace(.sRGB) else { return .nan }
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722
            * linear(rgb.blueComponent)
    }
    for name in [NSAppearance.Name.aqua, .darkAqua] {
        try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
            let foreground = luminance(ink)
            let background = luminance(surface)
            let ratio = (max(foreground, background) + 0.05) / (min(foreground, background) + 0.05)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, name.rawValue, file: file, line: line)
        }
    }
}
