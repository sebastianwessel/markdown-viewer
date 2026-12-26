# Contributing to Markdown Viewer

Check the [development worklist](specs/worklist.md) for active changes and open questions. Report [a bug or feature idea](https://github.com/sebastianwessel/markdown-viewer/issues/new/choose) so the discussion stays with the request.

Start with a small public example that shows the problem. For substantial changes, open a feature request to discuss the workflow. For a security concern, use the [security policy](SECURITY.md).

## Local setup

The app runs on macOS 26 and later. To build it, use a Mac that supports [Xcode with Swift 6.2 or newer](https://developer.apple.com/xcode/system-requirements/). For example, Xcode 26.2 needs macOS 15.6 or later. Repository checks use Node.js, Python 3 and Ruby with its standard YAML library. CI runs on macOS 26. The first Swift build needs access to the packages in `Package.resolved`.

Run these checks from the repository root.

```sh
node scripts/check-workflow.mjs
xcrun swift test --force-resolved-versions --enable-code-coverage
./scripts/build-app.sh
```

The workflow check validates the site, documentation links, specifications, GitHub YAML, action pins and issue form fields. If you edit GitHub Actions, also run `actionlint .github/workflows/*.yml`. CI installs a pinned version of actionlint. Keep actions pinned to the full upstream release commit with the version in a comment.

For changes to Swift files, fetch the base branch and run the same changed-line check as a pull request.

```sh
git fetch origin main
python3 scripts/lint-changed-swift.py origin/main
```

## Keep dependencies current

Dependabot checks Swift packages and GitHub Actions weekly. Routine Actions updates share a pull request. Security updates remain separate. Verify action release notes, Node runtime requirements and pinned commit IDs before merging a group. Check the Pages upload and deployment actions together.

For Swift dependencies, update the exact version in `Package.swift` and run `xcrun swift package resolve`. Inspect the revision in `Package.resolved` and commit both files. Run `xcrun swift test --force-resolved-versions` and test the two packages. CI verifies that the resolved MermaidKit license matches the notice bundled with the app and Quick Look. Check rendering and printing with a complete diagram and confirm incomplete diagrams still show their source.

Review vendored LibYAML, emoji data, Inter and the standalone actionlint binary separately. Their sources and license notices are in [the reader specification](specs/reader.md#yaml-front-matter), [Vendor/LibYAML](Vendor/LibYAML/README.md), [Packaging/Licenses](Packaging/Licenses) and [site/assets](site/assets). Update the release URL and verified SHA-256 together for actionlint.

## Verify the experience

Test the behavior a reader relies on. For instance, check that a destination is visible after a jump and a cancelled command has stopped. When a number matters, name the source of the limit or link to a reproducible baseline. Keep elapsed times and aggregate coverage in the report. CI fails if coverage data is missing, invalid or shows no production execution. A percentage alone cannot establish that a workflow works.

The build script creates an ad-hoc-signed app and archive in `build/`. Run `xcrun swift scripts/check-launch.swift` in a logged-in desktop session. If your change affects packaging or channel-specific behavior, follow the [release checks](docs/releasing.md#check-both-builds). See [manual verification](specs/verification.md) for Finder, keyboard navigation, appearance and printing.

Follow [AGENTS.md](AGENTS.md) for behavior changes. Add focused regression tests and update the [reader guide](docs/reader-guide.md) when behavior changes. Use mock services for network tests. Never submit a review, send a prompt or publish a release as part of routine verification.

### Optional live Codex check

Only run this check with permission to send the synthetic sample through a signed-in Codex account. Provider charges and retention rules may apply. CI uses local fixtures.

1. Use a test copy of the direct app with isolated preferences. Open a clean copy of [Atlas.md](Examples/Atlas.md). Choose **Codex** and **Document**, confirm the lock menu shows **Ask** and follow the [two questions in the guide](docs/reader-guide.md#ask-an-assistant).
2. Inspect the preview. Cancel the first confirmation and verify the draft stays available. Send it again and confirm sharing with OpenAI. Expect a rollback above 2% errors for five minutes.
3. Send the second question with Return. The answer should recall **Amber**, a name absent from the sample, and list only the two unchecked tasks. Check that the reply displays a heading and bullets and the preview preserves the original text.
4. For a numbered reply, check the first matching passage is visible and marked. Click another number and verify the active underline follows it. Switch to Outline and back. Marks should disappear and return without editing the document.
5. In **Sharing with Codex**, choose **Always Allow**. Open a second copy of the sample at a different path and check that the setting follows Codex. Choose **Never Allow** in one window and verify that both windows disable sending. Restore **Ask** and cancel the next confirmation. Leave the test copy on **Ask**.
6. Start a new chat and reopen the assistant. Check that Codex remains selected, the transcript is empty and the file is unchanged. Record the result without private paths, credentials or provider logs.

## Pull requests

Push a topic branch and open a pull request against `main`. Keep the branch up to date. Wait for **Build and test**, GitHub’s CodeQL and quality checks, and an independent approving review. The repository uses GitHub’s CodeQL default setup, so its status appears separately from the Verify workflow. A green local run alone doesn’t satisfy the branch rules.

Explain the problem and how someone can verify the fix. Include the checks you ran, their outcomes and any checks that still need a Mac desktop. Add screenshots for visual changes using sample content. Keep private documents, credentials, local paths and generated build products out of the pull request.

Contributions are made under the [Apache License 2.0](LICENSE). Only submit work you have the right to contribute under those terms.
