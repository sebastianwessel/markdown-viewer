# Security policy

## Reporting a vulnerability

Use GitHub’s [private vulnerability report form](https://github.com/sebastianwessel/markdown-viewer/security/advisories/new). The public issue templates and **Help → Report a Problem…** are for ordinary bugs. Keep security details out of both.

Include the affected version or commit, macOS version, a minimal reproduction, the security impact, and any relevant logs with personal information removed. The maintainer can coordinate investigation and disclosure with you. No response-time or support guarantee is currently defined.

## Supported versions

Security fixes target the current main branch and latest release. Older releases may not receive fixes.

## Data and distribution

Review the [privacy policy](https://sebastianwessel.github.io/markdown-viewer/privacy.html) before sharing documents. Version 0.5.1 can load linked HTTPS images even in Finder preview. In 0.5.2 Quick Look stays offline. Choosing Load Remote Images in the reader discloses the image URLs and your IP address to their hosts. Exported reviews can include excerpts. Local checkpoints can contain full file contents.

Markdown Viewer checks remote image hosts on the initial request and after redirects. It blocks literal IPs, embedded credentials and common local names. DNS resolution can still lead to a private address. Generated chat answers cannot initiate image downloads or open arbitrary links. Treat generated summaries as suggestions and verify them against the revisions.

Markdown, imported companions and individual checkpoint source files have a 32 MiB read limit. Local images and private note records have a 64 MiB limit. Checkpoint JSON is limited to 128 MiB and review decisions to 4 MiB. Oversized saved records can become unreadable. Keep a backup before reducing or moving any record. The reader does not automatically delete them.

An **Unsigned** release is locally signed without an Apple Developer ID and has not been notarized by Apple. macOS may block it. Check the [release notes](https://github.com/sebastianwessel/markdown-viewer/releases/latest) for the version you download. Homebrew and GitHub distribute the same ZIP. The [release workflow](docs/releasing.md) checks the selected distribution. Unsigned releases require a first-launch warning in release notes and the cask. Signed releases require Developer ID signing, notarization, a stapled ticket and successful Gatekeeper assessment. If signing fails, publication stops. A matching checksum confirms the transfer but cannot authenticate the publisher. Follow [Apple’s guidance for opening downloaded apps](https://support.apple.com/en-us/102445) if macOS displays a warning.
