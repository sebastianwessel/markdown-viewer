# Contributing to Markdown Viewer

Start with a small public example that shows the problem. For substantial changes, open a feature request to discuss the workflow. For a security concern, use the [security policy](SECURITY.md).

## Local setup

Use macOS 14 or later and Xcode with Swift 6.2 or newer. The repository checks use Node.js and Ruby with its standard YAML library. CI runs on macOS 26. The first Swift build needs access to the packages in `Package.resolved`.

Run these checks from the repository root.

```sh
node scripts/check-workflow.mjs
xcrun swift test --enable-code-coverage
./scripts/build-app.sh
```

The workflow check validates the site, documentation links, specifications, GitHub YAML, action pins and issue form fields. If you edit GitHub Actions, also run `actionlint .github/workflows/*.yml`. CI installs a pinned version of actionlint. Keep actions pinned to the full upstream release commit with the version in a comment.

For changes to Swift files, fetch the base branch and run the same changed-line check as a pull request.

```sh
git fetch origin main
python3 scripts/lint-changed-swift.py origin/main
```

## Verify the experience

The build script creates an ad-hoc-signed app and archive in `build/`. Run `xcrun swift scripts/check-launch.swift` in a logged-in desktop session. If your change affects packaging or channel-specific behavior, follow the [release checks](docs/releasing.md#check-both-builds). See [manual verification](specs/verification.md) for Finder, keyboard navigation, appearance and printing.

Follow [AGENTS.md](AGENTS.md) for behavior changes. Add focused regression tests and update the [reader guide](docs/reader-guide.md) when behavior changes. Use mock services for network tests. Never submit a review, send a prompt or publish a release as part of routine verification.

## Pull requests

Push a topic branch and open a pull request against `main`. Keep the branch up to date. Wait for **Build and test**, GitHub’s CodeQL and quality checks, and an independent approving review. The repository uses GitHub’s CodeQL default setup, so its status appears separately from the Verify workflow. A green local run alone doesn’t satisfy the branch rules.

Explain the problem and how someone can verify the fix. Include the checks you ran, their outcomes and any checks that still need a Mac desktop. Add screenshots for visual changes using sample content. Keep private documents, credentials, local paths and generated build products out of the pull request.

Contributions are made under the [Apache License 2.0](LICENSE). Only submit work you have the right to contribute under those terms.
