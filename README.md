# Markdown Viewer

**A native macOS home for Markdown documentation and visual Git review.**

Read a document, browse the rest of its repository, and understand what changed—without leaving your place. Markdown Viewer combines a focused three-pane reader with visual comparisons of local changes and branches.

[User guide](docs/reader-guide.md) · [Documentation website](https://sebastianwessel.github.io/markdown-viewer/) · [Releases](https://github.com/sebastianwessel/markdown-viewer/releases) · [Report an issue](https://github.com/sebastianwessel/markdown-viewer/issues/new/choose)

## Designed for reading and review

- **Browse documentation naturally.** Open a file or folder, navigate the Markdown tree, follow relative links, and use the breadcrumb, outline and Back/Forward history.
- **See changes in context.** Compare a working copy with its last commit, or compare the checked-out branch with a local or fetched remote-tracking branch. Side-by-side views connect related additions, removals and replacements; an inline view is also available.
- **Choose how to read.** Switch between rendered content and raw Markdown independently of the comparison layout. Light and dark appearance and text size are adjustable.
- **Read developer documentation.** Syntax-highlighted code blocks have copy controls; task lists, tables, GitHub alerts, footnotes and YAML front matter are supported.
- **Inspect visuals.** Zoom and pan images and supported Mermaid diagrams inline, in a separate window or full screen. Diagrams render locally.
- **Keep notes.** Add comments and highlights to a document, then return to them in the Notes sidebar. Notes are stored next to the file as `*.review.json`.
- **Use macOS features.** Open documents in your preferred editor, share the original, print or save a PDF, and preview Markdown in Finder using Quick Look.

Mermaid support is not complete: unsupported diagrams display their source and some styling or interactive directives are limited. Review snapshots are read-only. Branch comparison uses the common ancestor and the checked-out commit; it does not fetch branches for you. See the [user guide](docs/reader-guide.md) for details and shortcuts.

## Get started

Markdown Viewer requires **macOS 14 or later**. When a release is available, download the archive for your Mac from [Releases](https://github.com/sebastianwessel/markdown-viewer/releases), extract it and copy **Markdown Viewer.app** to Applications. Open the app and choose a Markdown file, or choose **File → Open Folder…** to browse a documentation folder.

The local build is ad-hoc signed, not notarized. macOS Gatekeeper may block it; use an appropriately signed and notarized distribution for a managed deployment. The release page should state its signing and architecture details.

To try the sample document after building locally:

```sh
open -a "$PWD/build/Markdown Viewer.app" "$PWD/Examples/Field-Notes.md"
```

The [reader guide](docs/reader-guide.md) explains navigation, Git review, comments, media controls, printing, sharing and Finder previews.

## Build from source

Requirements: macOS, Xcode with Swift 6.2 or newer, Git, and Node.js for the repository workflow checks. Swift Package Manager downloads the pinned MermaidKit dependency on the first build.

```sh
git clone https://github.com/sebastianwessel/markdown-viewer.git
cd markdown-viewer
./scripts/build-app.sh
```

The build script creates an ad-hoc-signed app and an architecture-specific ZIP in `build/`. It verifies the archive's embedded app signature. For example, an Apple Silicon build produces `build/MarkdownViewer-macOS-arm64.zip`.

## Develop and verify

```sh
node scripts/check-workflow.mjs
xcrun swift test
./scripts/build-app.sh
```

From a logged-in macOS desktop session, you can also run `xcrun swift scripts/check-launch.swift` to launch a separate instance with a sample document and verify that it presents a window. Some system integrations require manual testing; see [verification evidence](specs/verification.md).

| Directory | Contents |
| --- | --- |
| `Sources/` | AppKit application, shared rendering and Finder preview |
| `Tests/` | Rendering and application tests |
| `Examples/` | Sample Markdown and media |
| `docs/` | End-user documentation |
| `specs/` | Product requirements, design and verification |
| `scripts/` | Build and verification scripts |

See [CONTRIBUTING.md](CONTRIBUTING.md) for development and pull request guidance, [SECURITY.md](SECURITY.md) for reporting security issues, and [AGENTS.md](AGENTS.md) for project-specific engineering instructions.

## License

Licensed under the [Apache License 2.0](LICENSE). Third-party notices used by the app are included in `Packaging/Licenses/`.
