# Markdown Viewer

Open a Markdown file on your Mac and read it as a formatted page. Browse a folder of docs, write with live formatting or compare revisions side by side. Select a passage to save a private note, ask a question or prepare feedback for the author.

Free and open source under [Apache 2.0](LICENSE).

[Download for Apple silicon](https://github.com/sebastianwessel/markdown-viewer/releases/latest/download/MarkdownViewer-macOS-arm64.zip) · [Latest release](https://github.com/sebastianwessel/markdown-viewer/releases/latest) · [User guide](docs/reader-guide.md) · [Website](https://sebastianwessel.github.io/markdown-viewer/) · [Privacy](https://sebastianwessel.github.io/markdown-viewer/privacy.html) · [Report an issue](https://github.com/sebastianwessel/markdown-viewer/issues/new/choose)

[![Markdown Viewer comparing source and rendered revisions in dark appearance](site/assets/mixed-dark.webp)](https://sebastianwessel.github.io/markdown-viewer/)

## Contents

[Install](#get-started) · [Features and video](#read-write-and-review) · [Updates and support](#updates-and-support) · [Build](#build-from-source) · [Development](#develop-and-verify) · [Release guide](docs/releasing.md) · [License](#license)

## Get started

This version requires **Apple silicon and macOS 26 or later**. The download and Homebrew links point to published builds, which may have different requirements and features. Check the [release notes](https://github.com/sebastianwessel/markdown-viewer/releases) for your version.

Install with [Homebrew](docs/reader-guide.md#install-with-homebrew) from the [official project tap](https://github.com/sebastianwessel/homebrew-tap).

```sh
brew install --cask sebastianwessel/tap/markdown-viewer
```

You can also install the same build manually.

1. Open the [latest GitHub release](https://github.com/sebastianwessel/markdown-viewer/releases/latest) and download `MarkdownViewer-macOS-arm64.zip` under **Assets**. You can [verify the ZIP](docs/reader-guide.md#download-from-github) before opening it.
2. Double-click the ZIP in Finder, drag **Markdown Viewer.app** into **Applications** and open it there.
3. Press **⌘O** to open a file or folder from Finder Favorites, or **⌘N** to start a new document.

The 1.0.0 release workflow requires Developer ID signing and Apple notarization. The earlier 0.3.0 build is ad-hoc signed and macOS may block it. For Homebrew updates, follow the [upgrade instructions](docs/reader-guide.md#homebrew-installations).

## Read, write and review

- **[Read a project](docs/reader-guide.md#reading-a-project-readme).** Click a folder under the filename in the toolbar to reveal it in **Files**. Follow links, jump to a heading and search with ⌘F. Try the [GitHub checklist](Examples/Rendering/GitHub.md) for nested tasks, tables, alerts, footnotes and collapsible sections. Zoom into images and Mermaid diagrams or open them separately. Press Space in Finder for Quick Look.
- **[Write Markdown](docs/reader-guide.md#write-markdown).** Choose **Edit** (⇧⌘E). In **Live**, type `**`, write in bold and press **Tab** to continue in plain text. Move between table cells with **Tab**, edit a link with **⌘K** and check [syntax colors](docs/reader-guide.md#code-colors) in **Live** or **Source**. Switch with **⇧⌘R** without losing your place. Type `/note` or `/warning` to [add a GitHub alert](docs/reader-guide.md#write-github-alerts).
- **[Compare revisions](docs/reader-guide.md#review-git-changes).** Press **⇧⌘D** to see the last change to a file. Choose **Review → Show Change Highlights** to browse the edits offline, or **Analyze Changes** for an explanation. [Browse file or paragraph history](docs/reader-guide.md#trace-a-change-through-time) directly in **Read** or follow a cited question from Assistant. Compare local edits, branches or a pull request side by side or inline. Switch either pane to raw Markdown.
- **[Work with GitHub](docs/reader-guide.md#review-a-specific-pull-request).** With GitHub CLI signed in, [submit a review](docs/reader-guide.md#submit-a-github-review) with line suggestions, check out a PR branch from a comment, [review multiple edits and push selected files together](docs/reader-guide.md#update-an-open-pull-request), reply to feedback or [create a branch and PR from new and modified files](docs/reader-guide.md#create-a-pull-request-from-saved-files).
- **[Keep notes](docs/reader-guide.md#highlight-and-comment).** Save a private highlight, ask a question or request a change. Copy selected feedback as Markdown, export it or return it to a [local agent](docs/agent-review.md). [Check the result](docs/reader-guide.md#check-changes-after-a-review) against a saved snapshot, even outside Git.
- **[Ask about a passage](docs/reader-guide.md#ask-an-assistant).** Opening Assistant sends nothing. Ask a question or choose **Analyze Document** for an overview with citations. Reply to a question, include related files and review the proposed edits before saving. Follow numbered citations back to the page. **On This Mac** uses Apple’s local model when available. Claude Code and Codex use your own accounts and may charge for usage. Review sharing choices in **Settings → Assistant** (⌘,).

![Codex reviewing the Atlas pilot with matching source highlights](site/assets/assistant.webp)

**[Watch Markdown Viewer in action](https://sebastianwessel.github.io/markdown-viewer/assets/rollout-review.mp4) (3:00).** Follow [Atlas](Examples/Atlas/README.md), a fictional library search project, from browsing file history to answering a finding in chat and reviewing a pull request. The [optional walkthrough](docs/reader-guide.md#example-walkthrough-for-a-release-plan) shows how to spot the edit, address comments across files and publish a follow-up guide.

## Updates and support

The GitHub build checks for stable releases daily while in use. Choose **Markdown Viewer → Check for Updates…** for a manual check. Turn off automatic checks in **Settings… → Updates** (⌘,) or, in 0.3.0, in the **Markdown Viewer** menu. See [how to upgrade](docs/reader-guide.md#check-for-updates) and [all release notes](https://github.com/sebastianwessel/markdown-viewer/releases).

The reader and Finder preview can load remote HTTPS images automatically. See [Privacy](https://sebastianwessel.github.io/markdown-viewer/privacy.html) for what leaves your Mac and how to clear local history.

Use **Help → Report a Problem…** to review limited diagnostics and open a draft in GitHub Issues. You decide whether to submit it. Never include private data in a public report.

## Build from source

Building requires Git and Xcode with Swift 6.2 or newer. Check [Apple’s Xcode requirements](https://developer.apple.com/xcode/system-requirements/) for the macOS version your toolchain needs. The repository checks also use Node.js, Python 3 and Ruby. Swift Package Manager downloads the pinned MermaidKit release on the first build. CI and packaged builds use the committed lockfile. See [dependency updates](CONTRIBUTING.md#keep-dependencies-current).

```sh
git clone https://github.com/sebastianwessel/markdown-viewer.git
cd markdown-viewer
```

From the project folder, build and open a sample document.

```sh
./scripts/build-app.sh
open -a "$PWD/build/Markdown Viewer.app" "$PWD/Examples/Field-Notes.md"
```

The build script creates an ad-hoc-signed app with the `md-viewer` helper and an architecture-specific ZIP in `build/`. It verifies the archive's embedded app signature. For example, an Apple Silicon build produces `build/MarkdownViewer-macOS-arm64.zip`.

## Develop and verify

```sh
node scripts/check-workflow.mjs
xcrun swift test --force-resolved-versions --enable-code-coverage
./scripts/build-app.sh
./scripts/prepare-release.sh
```

CI also verifies the [sandboxed build configuration](docs/app-store.md) and the signed permissions of the app and Finder extension.

From a logged-in macOS desktop session, you can also run `xcrun swift scripts/check-launch.swift` to launch a separate instance with a sample document and verify that it presents a window. Some system integrations require manual testing; see [verification evidence](specs/verification.md).

| Directory | Contents |
| --- | --- |
| `Sources/` | AppKit application, shared rendering, review helper and Finder preview |
| `Tests/` | Rendering and application tests |
| `Examples/` | Sample Markdown and media |
| `docs/` | User guide, distribution and release instructions |
| `Packaging/` | App and extension metadata, permissions, notices and Homebrew template |
| `site/` | Website, social previews and captioned film |
| `specs/` | Product requirements, design and verification |
| `scripts/` | Build and verification scripts |

See [CONTRIBUTING.md](CONTRIBUTING.md) for development and pull request guidance, [the release guide](docs/releasing.md) for publishing a version, [SECURITY.md](SECURITY.md) for reporting security issues and [AGENTS.md](AGENTS.md) for project-specific engineering instructions.

## License

Licensed under the [Apache License 2.0](LICENSE). Third-party notices used by the app are included in `Packaging/Licenses/`.
