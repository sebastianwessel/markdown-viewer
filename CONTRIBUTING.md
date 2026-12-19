# Contributing

Thank you for helping improve Markdown Viewer. Before a substantial change, open an issue to describe the problem and proposed behavior. For bugs, include a small Markdown example that reproduces the issue without private information.

## Development

Use macOS 14 or later and Xcode with Swift 6.2 or newer. Node.js is required for the project workflow check. From the repository root:

```sh
node scripts/check-workflow.mjs
xcrun swift test
./scripts/build-app.sh
```

`./scripts/build-app.sh` creates an ad-hoc-signed local application and archive in `build/`. In a logged-in desktop session, run `xcrun swift scripts/check-launch.swift` for a launch check. Finder preview, keyboard navigation, appearance, printing and other system integrations can require manual verification; consult [specs/verification.md](specs/verification.md).

Follow [AGENTS.md](AGENTS.md) and the project specifications for behavior changes. Update the [reader guide](docs/reader-guide.md) when user-visible behavior changes. Add focused tests for regressions and describe the actual tests and any outstanding checks in the pull request.

## Pull requests

Keep changes focused, explain the user-visible problem and solution, and link related issues. Include screenshots or a short recording for visual changes. Do not commit generated build products or private documents.

Contributions are made under the [Apache License 2.0](LICENSE). Only submit work you have the right to contribute under those terms.
