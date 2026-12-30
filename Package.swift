// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MarkdownViewer",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "md-viewer", targets: ["ReviewCLI"]),
        .executable(name: "ReaderApp", targets: ["ReaderApp"]),
        .executable(name: "ReaderPreview", targets: ["ReaderPreview"]),
    ],
    dependencies: [
        .package(url: "https://github.com/2389-research/MermaidKit.git", exact: "2.13.0")
    ],
    targets: [
        .target(
            name: "CLibYAML", path: "Vendor/LibYAML", exclude: ["README.md"], publicHeadersPath: "include",
            cSettings: [
                .define("YAML_DECLARE_STATIC"), .define("YAML_VERSION_MAJOR", to: "0"),
                .define("YAML_VERSION_MINOR", to: "2"), .define("YAML_VERSION_PATCH", to: "7"),
                .define("YAML_VERSION_STRING", to: "\"0.2.7\""),
            ]),
        .target(
            name: "ReaderRendering",
            dependencies: [
                "CLibYAML",
                .product(name: "MermaidLayout", package: "MermaidKit"),
                .product(name: "MermaidRender", package: "MermaidKit"),
            ], resources: [.process("Resources")]),
        .target(name: "ReviewTransport", path: "Sources/ReviewCLI/Transport"),
        .executableTarget(name: "ReviewCLI", dependencies: ["ReviewTransport"], exclude: ["Transport"]),
        .executableTarget(
            name: "ReaderApp",
            dependencies: ["ReaderRendering", "ReviewTransport"],
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "ReaderPreview",
            dependencies: ["ReaderRendering"],
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
        ),
        // Keep the system Save panel in a fresh XCTest process. Its AppKit
        // service can time out after the main suite has exercised hundreds of windows.
        .testTarget(name: "ReaderFileMenuTests", dependencies: ["ReaderApp"]),
        .testTarget(name: "ReaderRenderingTests", dependencies: ["ReaderRendering"]),
        .testTarget(name: "ReviewCLITests", dependencies: ["ReviewCLI", "ReviewTransport"]),
        .testTarget(
            name: "ReaderAppTests",
            dependencies: ["ReaderApp", "ReaderPreview", "ReaderRendering", "ReviewTransport"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
