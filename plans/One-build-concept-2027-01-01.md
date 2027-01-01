# One Markdown Viewer for Mac

Distribution decision and migration proposal · 1 January 2027 · based on the working tree at `0379b27`

**Build one full-featured app and choose its signing method at release time.** GitHub, the website and Homebrew deliver the same ZIP. Use Unsigned with ad hoc signatures and clear first-launch warnings while paid membership is unavailable. Use Signed with Developer ID and Apple notarization when available. The feature set, bundle identity and preferences stay the same.

The maintainer chose GitHub and Homebrew. A paid Apple membership is optional for distribution. [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) is required for the Signed route. A normal first-open confirmation may remain. The [distribution audit](./Apple-distribution-review-2027-01-01.md) records the original evidence and Apple references.

## Scope of the decision

| Keep | Change |
|---|---|
| One existing product identity and one installation | Retire the separate sandbox rehearsal and its conditional code. |
| The current Git, GitHub and AI integrations | Base actions on availability and explicit user choices. |
| The sandboxed Quick Look extension and bundled command-line helper | Check both as parts of the production app. |
| The existing download URL pattern, Homebrew cask and updater | Verify and approve a single artifact for the selected signing method. Publish its exact bytes. |

**Release rule** — Test release is the default. Only Publish release can publish. Choosing Signed requires valid credentials. A failure never switches the run to Unsigned.

## What changes for a person using the app

A teammate opens a Markdown file in Finder. They can immediately read, edit, compare a draft to its saved version and leave a private comment. With a folder open, they can check related pages. A colleague with no Git or AI account should be able to complete that entire sequence. Nothing asks them to set up a service just to read.

They choose **Analyze Document**. The app shows the chosen destination and scope. On a supported Mac the default is local. If their preferred assistant has disappeared, keep the question, selected passages and finding open. Offer one clear recovery action. Let them choose another available provider or inspect and copy the question and context. Never send it to a different provider automatically.

They review a proposed fix. Accepting creates an editable draft. A save rechecks the affected material locally. If their project is connected, they can group the changes by topic, inspect each change and approve one publication. Should the remote move, retain drafts and offer refresh or conflict review. A failed connection must never turn a retry into a duplicate post.

| Situation | What appears where the person is working | What stays protected |
|---|---|---|
| A loose file or restricted folder | Offer **Open folder** for related pages when needed. | No directory crawl to discover missing permissions. Preserve a draft on access loss. |
| No Git, gh or AI tools | Keep local actions. Show setup only where the person tries a connected action or in Settings. | No setup wizard on first launch. No automatic installation. |
| Git available, GitHub offline or signed out | History and local comparisons stay available. Offer **Reconnect GitHub** at the PR step. | Do not claim remote feedback is current. Revalidate before posting. |
| No local model and no approved provider | Allow a deliberate **Copy question and context** after preview. | Return, an Explore selection or a shortcut never silently copies or submits text. |
| A tool changed, access was revoked, or a request failed | Explain which connection failed. Keep the in-session draft and selection. Offer **Check again** or **Use on this Mac** if appropriate. | Reject invalid signatures and stale context. Rebuild the proposed request before retrying. |
| Team feedback is ready | Preview the target repo, PR, content and identity. Keep **Submit review**, **Push** and **Return Feedback** explicit. | Permission to ask an AI is independent of permission to send work to another person or waiting agent. |

## One code path

Use the existing reader, working-copy, review and Assistant objects. Do not introduce an edition picker, license flags or a second set of screens.

- **Host and extension.** Retain `dev.sebastianwessel.MarkdownViewer`, its `.Preview` extension, the bundled `Contents/MacOS/md-viewer` path and the hardened runtime. Keep Quick Look sandboxed, with read-only file access. The main app remains outside App Sandbox to preserve existing local tool workflows. Keep macOS file permissions and explicit project scope. Do not request Full Disk Access. Removing Store-only code does not mean removing Quick Look’s sandbox.
- **Capability checks.** Replace edition checks with the facts already held by `ReaderWorkspace`, `GitHubAvailability`, `ToolLocation`, `AssistantDestination`, `AssistantInstallation` and `AssistantConsent`. Separate installed, authenticated, permitted and current. Local discovery examines files. An account check can contact a service, so make that distinction visible. Recheck at execution time. A disconnected state should never erase the tab or a prepared reply.
- **AI.** Keep Apple Foundation Models on supported devices, local search and embeddings, optional installed Codex and Claude Code, and the optional OpenCode HTTPS connection. Continue to separate a proposed edit from a user-authorized write. Align the all-chats sharing hint with its actual scope, including unsaved edits, private comments, related files and recent messages. Keep the preview and provider-specific revocation. Never repurpose CLI session tokens as API credentials.
- **Local privacy.** Keep the app useful with all services offline. Avoid an app-wide mode switch. Make automatic network activity independent of model choice. For a privacy-preserving default, offer click-to-load remote images in the reader, and use local images or alt text only in Finder preview. Disclose the automatic update check with its existing opt-out. If supporting a strict no-network option, enforce it at every outbound path including GitHub, providers, future retries, images and updates. A preference is not an OS sandbox. Keep explicit browser and clipboard handoffs understandable.
- **Git and PR integrity.** Preserve Apple Git and the user’s existing gh session. Keep `PullUpdatePush.swift`’s exact old-tip check, absent-branch creation check and single-ref update. Keep the private scratch index, series of topic commits, two-parent merge and uncertain-delivery verification. Replacing these with a web link or sequential API commits changes the behavior. No local branch checkout, unrelated index changes or forced rewrite should be needed to review a PR.

## One release artifact

1. **Verify the source.** Keep one required CI status, **Build and test**. Pull requests and ordinary builds use local signatures and never receive private keys. Release from the verified main commit only. Pin the version, commit and build number.
2. **Prepare the candidate once.** Build the full app, CLI and Quick Look extension together. For Unsigned, retain the ad hoc signatures and include the first-launch warning in release notes and Homebrew. For Signed, sign from inside out with Developer ID, secure timestamps and hardened runtime. Submit for notarization, inspect the log, staple the app, then create the final ZIP. The submission ZIP and local test builds are intermediate artifacts, never public alternatives.
3. **Prove the final artifact.** Extract fresh and check signatures, entitlements, SDK, localized shortcuts, licenses, privacy manifests and exactly the expected executables. Use the same ZIP to test a clean install, upgrade from 0.5.1 and the in-app download. Verify the upgraded and fresh installations. Record commit, artifact ID, SHA-256, version, build and signing mode. Signed also requires a matching team, notary submission ID, ticket and Gatekeeper acceptance. Keep signing keys out of untrusted jobs.
4. **Approve and promote.** Use a protected publish step in the same run. Validate the candidate receipt, tag availability and digest again, then publish the exact verified ZIP. If a candidate expires, changes or fails, return to candidate preparation and require approval again. No manual upload substitution. Updating the tap must use the published digest. A failed tap update retries against the existing release after verifying the bytes. Keep the existing same-commit retry checks.
5. **Confirm delivery.** Re-download the public asset, compare the digest and run the trust checks again. Verify the Homebrew cask fetches the same bytes. Once a signed version is live, change the warning on the site and in installation instructions. Keep the notices attached to past unsigned releases. If a release must be withdrawn, issue a corrected version without replacing tagged bytes.

Keep the ARM64 ZIP and macOS 26 minimum. Each run verifies its own candidate. Within a Publish release run, promote the checked bytes without rebuilding. A separate Test release run never grants publication rights.

## Migration sequence

| Order | Work | Condition to proceed |
|---|---|---|
| 1 · Protect behavior | Agree on the change to the human-owned distribution contract in `specs/reader.md` and `MD-DISTRIBUTION` in `specs/acceptance.yaml`. Inventory behaviors of the offline build. Capture local-only, provider, Git and permission tests in the full app. | Same file renders and saves correctly with no tools or network. A missing provider never causes another to receive content. |
| 2 · Preserve good fallbacks | Move the explicit copy action from `AssistantDestination.swift:132` and `ReviewAssistant.swift:2265` into shared behavior. Keep the user’s selected provider visible if it is unavailable. Decide image defaults and remove ambiguous sharing text. | Test keyboard actions, unavailable Apple Intelligence, consent withdrawal, changed recipients, no GitHub credentials and offline Finder preview. |
| 3 · Remove the product split | Keep the full code paths. Remove the Store-only switches and stubs, `ReaderDistribution`, `MDVIEWER_CHANNEL`, alternate IDs and Store entitlements. Keep the host/extension distinction. Preserve the existing direct bundle and extension IDs and do not automatically import data from a test sandbox. Port integrity checks from `check-store-build.sh` before retiring it. | No edition conditionals remain. Local host and nested extension are both inspected with their own expected permissions. |
| 4 · Simplify CI | Update `verify.yml`, `release.yml`, `scripts/check-github.rb`, `test-release.sh`, packaging and cask tests together. Remove the optional Store job and variable. Preserve the required status name and test failure behavior. | Reject mode mismatches, missing warnings, changed bytes and failed checks. Require credentials, the correct team and a valid ticket for Signed. |
| 5 · Release and explain | Use the one-candidate process above. Align README, SECURITY, reader guide, release guide, Store rehearsal notes, Help, site and cask. Preserve historical notes. | A downloaded installation and Homebrew upgrade have the same digest, bundle identity and behavior, with no edition selector. |

The snapshot contains **176 Swift compile-time Store conditions in 70 source files** and **127 in 82 test files**. This count includes both positive and negative `#if APP_STORE` branches. Most occur in shared UI and behavioral tests. Migrate by workflow, then remove the build option. Simply deleting the packaging flag would leave the abandoned code and lose useful tests.

## Acceptance walkthrough

- Open a file through Finder on a clean Mac. Preview it, edit it and save twice. Open a folder, follow a link, create a file and recover after access is revoked. Confirm Quick Look remains sandboxed. Check that the direct-build upgrade keeps the existing app identity, preferences and agent command path.
- With all optional tools missing, search locally, leave a note and review a draft. With the local model unavailable, inspect and copy only explicitly selected content. No hidden network request or clipboard write may be caused by a shortcut.
- With verified Codex and Claude installations and an optional OpenCode account, test the same fictional selection. Preview data, cancel, send, revoke, retry, remove a tool and switch providers. Preserve in-session work, re-check sources and prevent destination changes without consent.
- With a disposable repository, open a PR, answer feedback, apply two topic fixes touching the same file and resolve a real conflict. Change, rewind or delete the remote branch between approval and upload. Verify safe rejection, no duplicate posts or commits, no lost staged edits and correct recovery after restart.
- With the bundled CLI, open a waiting review and explicitly return feedback. Cancel and quit without returning any content. Verify no orphan helper process or unintended disclosure.
