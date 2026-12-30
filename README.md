# Markdown Viewer

### Markdown. Made for Mac.

Preview Markdown with a tap of the space bar. Edit a page in Live or Source. When instructions change, see which other pages need attention and review the fixes with your team.

Private comments last until you quit. Send feedback on a GitHub pull request to keep the conversation, and commit reviewed edits to keep decisions in your documents. [Read the review guide](docs/reader-guide.md).

**Free and open source** · Apple silicon · macOS 26 or later

[Download for Mac](https://github.com/sebastianwessel/markdown-viewer/releases/latest/download/MarkdownViewer-macOS-arm64.zip) · [Watch the film](https://sebastianwessel.github.io/markdown-viewer/assets/rollout-review.mp4) · [Explore the guide](docs/reader-guide.md) · [Visit the website](https://sebastianwessel.github.io/markdown-viewer/)

**Unsigned — Apple has not verified this app.** macOS may block the first launch, even with Homebrew. Read the [installation warning](docs/reader-guide.md#install-markdown-viewer) and [Apple’s advice](https://support.apple.com/en-us/102445) before opening it.

[![Markdown Viewer shows the Atlas project map, linked pages and an outline](site/assets/reader.webp)](https://sebastianwessel.github.io/markdown-viewer/)

## Contents

[Install](#get-started) · [Features and video](#read-write-and-review) · [Updates and support](#updates-and-support) · [Build](#build-from-source) · [Development](#develop-and-verify) · [Release guide](docs/releasing.md) · [License](#license)

## Get started

This version requires **Apple silicon and macOS 26 or later**. The download and Homebrew links point to published builds, which may have different requirements and features. Check the [release notes](https://github.com/sebastianwessel/markdown-viewer/releases) for your version.

The [app interface](docs/reader-guide.md#get-started-without-an-account) supports Arabic, English, French, German, Greek, Italian, Japanese, Simplified Chinese and Spanish.

Install with [Homebrew](docs/reader-guide.md#install-with-homebrew) from the [official project tap](https://github.com/sebastianwessel/homebrew-tap).

```sh
brew install --cask sebastianwessel/tap/markdown-viewer
```

You can also install the same build manually.

1. Open the [latest GitHub release](https://github.com/sebastianwessel/markdown-viewer/releases/latest) and download `MarkdownViewer-macOS-arm64.zip` under **Assets**. You can [verify the ZIP](docs/reader-guide.md#download-from-github) before opening it.
2. Double-click the ZIP in Finder, drag **Markdown Viewer.app** into **Applications** and open it there.
3. Press **⌘O** to open a file or folder from Finder Favorites, or **⌘N** to start a new document.

To make Markdown Viewer your default for `.md` files, select one in Finder, press **⌘I**, choose **Markdown Viewer** under **Open with**, then click **Change All…**. See [opening files](docs/reader-guide.md#open-a-file).

For Homebrew updates, follow the [upgrade instructions](docs/reader-guide.md#homebrew-installations).

## Read, write and review

### A better view of your documentation

Open a file or browse a whole project. Follow links, search, navigate the outline and zoom into images or Mermaid diagrams. Tables, task lists, code highlighting and GitHub alerts make Markdown easy to read. Press Space in Finder for a Quick Look preview.

![Markdown Viewer showing the Atlas documentation and a Mermaid diagram](site/assets/diagram.webp)

[Explore reading](docs/reader-guide.md#reading-a-project-readme) · [Try the Markdown examples](Examples/Rendering/GitHub.md)

### Write without losing your place

Edit in Live or Source and switch between them as you work. Navigate table cells with Tab, edit links with ⌘K and add GitHub alerts with `/note` or `/warning`. Undo, save and return to reading in the same window.

[Explore editing](docs/reader-guide.md#write-markdown) · [Write GitHub alerts](docs/reader-guide.md#write-github-alerts)

### Keep a knowledge base consistent

“Set the request timeout to 30.” Seconds or milliseconds? Choose **Review documents** in the sidebar. If a linked definition supplies the unit, review the exact wording beside the source. Accept, adjust or decline. You can also answer a missing prerequisite or finish a task right there. Changes open as drafts.

![A proposed correction beside the two Atlas passages that explain it](site/assets/folder-decision.webp)

[Check a folder](docs/reader-guide.md#check-a-folder) · [See what a save affects](docs/reader-guide.md#check-what-a-save-affects)

### Ask about a passage

Select a passage and choose **Explore** for an explanation. With a folder open, use the toolbar compass to [compare related passages](docs/reader-guide.md#follow-a-decision-across-files) before asking. Search works locally without an account. Check the original wording behind each citation.

**On This Mac** is the first choice for new chats when Apple Intelligence is ready. Markdown Viewer remembers your choice. The direct download also offers [Codex, Claude Code and OpenCode Console](docs/reader-guide.md#manage-providers-and-sharing). External requests share text and may cost money.

[Explore Assistant](docs/reader-guide.md#ask-an-assistant) · [Choose a model](docs/reader-guide.md#choose-a-model) · [Privacy](https://sebastianwessel.github.io/markdown-viewer/privacy.html)

### Review changes with your team

Trace a paragraph through Git history, compare branches or [check two changes together](docs/reader-guide.md#check-two-changes-together). Collect questions in [Comments](docs/reader-guide.md#work-through-comments). Turn a decision into editable drafts across files, review the differences and choose what to include in a pull request.

![A rendered Markdown comparison showing changes alongside the source](site/assets/mixed-dark.webp)

[Explore comparisons](docs/reader-guide.md#review-git-changes) · [Review a pull request](docs/reader-guide.md#review-a-specific-pull-request) · [Resolve competing edits](docs/reader-guide.md#resolve-a-conflict-in-a-pull-request)

### Try it with Atlas

[Atlas](Examples/Atlas/README.md) is a fictional library project in this repository. The app doesn’t install it. [Watch the film (1:43)](https://sebastianwessel.github.io/markdown-viewer/guide.html#atlas) or [follow the steps](docs/reader-guide.md#try-atlas) with a local copy. Revisit **Help → Getting Started** or [check optional tools](docs/reader-guide.md#optional-tools) at any time.

## Updates and support

The GitHub build checks for stable releases daily while in use. Choose **Markdown Viewer → Check for Updates…** for a manual check. Turn off automatic checks in **Settings… → Updates** (⌘,). See [how to upgrade](docs/reader-guide.md#check-for-updates) and [all release notes](https://github.com/sebastianwessel/markdown-viewer/releases).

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

The build script creates the app, its `md-viewer` helper and an architecture-specific ZIP in `build/`. It signs the app locally without an Apple Developer ID. It verifies the archive's embedded app signature. For example, an Apple Silicon build produces `build/MarkdownViewer-macOS-arm64.zip`.

## Develop and verify

```sh
node scripts/check-workflow.mjs
xcrun swift test --force-resolved-versions --enable-code-coverage
./scripts/build-app.sh
./scripts/prepare-release.sh
```

CI verifies the direct app and Finder extension. The [App Store sandbox checks](docs/app-store.md) are optional and run when the repository variable `VERIFY_APP_STORE` is set to `true`.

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
