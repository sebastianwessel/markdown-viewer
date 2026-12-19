# Security policy

## Reporting a vulnerability

Please do not publish security-sensitive details in a public issue. If private vulnerability reporting is enabled, use the repository's **Security → Advisories → Report a vulnerability** flow. Otherwise, contact the repository owner privately through a trusted channel before sharing details.

Include the affected version or commit, macOS version, a minimal reproduction, the security impact, and any relevant logs with personal information removed. The maintainer can coordinate investigation and disclosure with you. No response-time or support guarantee is currently defined.

## Supported versions

Security fixes target the current main branch and latest release. Older releases may not receive fixes.

## Data and distribution

Review the [privacy policy](https://sebastianwessel.github.io/markdown-viewer/privacy.html) before sharing documents. The GitHub builds can load linked HTTPS images even in Finder preview. Avoid opening untrusted documents online if the origin must remain private. Exported reviews can include excerpts. Local checkpoints can contain full file contents.

The GitHub ZIP uses an ad-hoc signature. A matching release digest checks the download but cannot authenticate the publisher. Use an independently verified, signed build for managed deployments. The [App Store rehearsal](docs/app-store.md) has different file and network permissions.
