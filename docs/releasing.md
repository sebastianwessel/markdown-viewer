# Releasing Markdown Viewer

A stable version tag on a verified commit from `main` publishes a GitHub Release. Pushing `main` runs verification and can update the website. Only the tag starts automatic app publication.

## Check both builds

Let **Verify → Build and test** pass on the commit you plan to release. CI checks the workflows, shell scripts, documentation, website and localization files. It compiles and tests the project, requires at least 80% first-party Swift line coverage and validates both app variants. Pull requests also check formatting on changed Swift lines.

Use a logged-in Mac to test the user journeys that CI cannot cover. Review [the verification checklist](../specs/verification.md), launch the regular build and test opening a document, Finder preview, a comparison and a local comment. Run the following from the repository root.

```sh
node scripts/check-workflow.mjs
xcrun swift test --force-resolved-versions --enable-code-coverage
./scripts/build-app.sh
xcrun swift scripts/check-launch.swift
MDVIEWER_CHANNEL=app-store ./scripts/build-app.sh
./scripts/check-store-build.sh
```

The [App Store variant](app-store.md) is a local packaging check. The Release workflow builds a fresh regular archive for GitHub. It does not submit anything to App Store Connect. To produce another local regular build, rerun `./scripts/build-app.sh` without the channel override.

## Prepare version 1.0

Review the [1.0 release notes](releases/v1.0.0.md) alongside the [user guide](reader-guide.md). Keep the app and Quick Look extension versions aligned in `Packaging/`. Leave the Homebrew cask pinned to the **published** ZIP until a release supplies a new checksum. Check that the release workflow, cask template and guides have reached `main` before tagging. For future releases, you can add `docs/releases/vX.Y.Z.md` before tagging to include user-facing highlights alongside the automatic GitHub notes.

## Publish a version

1. Choose a version higher than the latest published version. Use three decimal components with no leading zeroes, for example `v1.0.0`. Confirm that the tag is unused.
2. Update your local branch and compare the displayed commit with the successful Verify run. The commands below are for 1.0.0. For another version, change both tag commands.

   ```sh
   git switch main
   git pull --ff-only origin main
   git log -1 --oneline
   git tag -a v1.0.0 -m "Markdown Viewer 1.0.0"
   git push origin refs/tags/v1.0.0
   ```

3. Follow **Actions → Release**. The workflow checks that the tag points to a commit on `main`. Verification and packaging use that exact commit. The numeric part of the tag sets the displayed version and the release run number sets the bundle build number.
4. Check the [published release](https://github.com/sebastianwessel/markdown-viewer/releases) for generated notes, `MarkdownViewer-macOS-<architecture>.zip` and `SHA256SUMS.txt`.

Only the publication job receives write access to the application repository. Neither publication nor Homebrew checks out the application source. Publication downloads the verified package by artifact ID, compares the checksum, checks the latest version and confirms the remote tag still identifies the same object. Keep release tags protected from updates and deletion.

### Update Homebrew

The [dedicated tap](https://github.com/sebastianwessel/homebrew-tap) contains the live cask at `Casks/markdown-viewer.rb`. The app repository keeps the [release template](../Packaging/Homebrew/markdown-viewer.rb.in). Version 0.3.0 remains installable on Apple silicon from macOS 14. The next release requires macOS 26.

The package job verifies the version and minimum OS in the ZIP and generates a candidate using its SHA-256. After publication the Homebrew job checks the latest stable release and its asset digest. It compares the candidate against the live cask, permitting only the version, checksum and the one-time transition from Sonoma to Tahoe. It pushes one fast-forward commit to the tap’s `main`. A matching retry is a no-op. Downgrades, same-version replacements and unrelated Ruby changes fail. If the cask wording needs to change, coordinate the template and tap separately and update the transition tests.

The app repository’s `homebrew` GitHub environment allows version tags matching `v*.*.*`. The resolver checks the exact tag format and verifies ancestry on `main`. Keep release tags protected. The environment secret `HOMEBREW_TAP_DEPLOY_KEY` holds an SSH key with write access to the tap alone. Only the push step receives it. When rotating, register the new public deploy key on the tap, replace the environment secret, verify a dry-run push, then revoke the old key. Verify any change to GitHub’s pinned [SSH host key](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints) independently.

On a test Mac, follow the [installation](reader-guide.md#install-with-homebrew) and [upgrade](reader-guide.md#homebrew-installations) instructions. Confirm the app opens, **About Markdown Viewer** reports the expected version and Quick Look works. Use a separate installation from your direct-download test.

### Recover from a failed run

First check the Releases page for a published release or a draft. If publication succeeded, verify the existing assets. Avoid overwriting a public release or moving a tag. If a failed upload left a draft, inspect it before deciding whether to discard the draft and retry.

After publication, rerun only a failed Homebrew job. Inspect the latest release, its checksums and the tap first. If another release superseded this one, check the newer release instead. If the artifact expired, download the **published** ZIP and checksum, verify both as described below and generate the candidate from the matching app tag.

```sh
mkdir -p build
node scripts/update-cask.mjs 1.0.0 /path/to/MarkdownViewer-macOS-arm64.zip > build/markdown-viewer.rb
ruby -c build/markdown-viewer.rb
```

Use the published version. Compare the candidate with the dedicated tap’s cask, check the expected version, minimum OS and digest, and submit the update to the tap. Never use a local rebuild for the checksum.

For a transient failure before publication, rerun the failed jobs in Actions. The intermediate archive is retained for seven days. If it has expired, rerun all jobs. For a tag that already contains this workflow, you can start a fresh run with `gh workflow run release.yml --ref v1.0.0` using the existing tag. The workflow rejects branch dispatches. Both verification and packaging check out the triggering revision. No separate tag input can redirect the build. If a fix changes the shipped code, merge it into `main` and publish a new version.

## Verify the update

Download the ZIP and checksum file to the same folder and run `shasum -a 256 -c SHA256SUMS.txt` there. Confirm that GitHub lists the same SHA-256 digest and size for the ZIP. Keep the architecture-specific filename and stay within the 64 MiB download limit.

From an earlier regular release on the same architecture, choose **Check for Updates…**. Confirm that the verified download appears in Finder. Replace the old copy, relaunch it and check **About Markdown Viewer**. The updater compares numeric versions against GitHub’s latest published release.

### Signing

The GitHub build is **ad-hoc signed**. It has no Developer ID signature or Apple notarization. Gatekeeper can block it or require explicit approval. A checksum verifies transfer integrity. It cannot establish the publisher’s identity.

For a future [Developer ID distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), use a separate restricted signing environment. Prepare an encrypted PKCS#12 export of the Developer ID Application certificate **with its private key**, its export password, and the intended team ID. For notarization, use an App Store Connect team API private key, key ID and issuer ID. Store credentials in protected secrets. Keep them out of source, logs, chat and build artifacts.

A signed release must sign the CLI, Quick Look extension and app in that order with hardened runtime and secure timestamps. Submit with `notarytool`, staple and validate the ticket, verify Gatekeeper, then create the final ZIP before computing checksums. Update the ad-hoc signing notices in the app, release notes, site, guides, tap and template together once the notarized build is available.

## Publish documentation

In **Settings → Pages → Build and deployment**, set **Source** to **GitHub Actions**. The documentation workflow runs when `site/`, the site validator or the Pages workflow changes on `main`. You can also run **Publish documentation** manually from `main`. The build validates links, assets and JavaScript before handing the artifact to the deployment job. Only deployment receives Pages and identity-token write permissions.

Open the deployment URL, test the guide and download links, and check light and dark screenshots. Keep unreleased functionality clearly identified while the website is ahead of the latest app release.
