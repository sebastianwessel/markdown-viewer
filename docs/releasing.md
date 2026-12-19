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

## Publish a version

1. Choose a version higher than the latest published version. Use three decimal components with no leading zeroes, for example `v1.2.3`. Confirm that the tag is unused.
2. Update your local branch and compare the displayed commit with the successful Verify run. Replace the example version in both tag commands.

   ```sh
   git switch main
   git pull --ff-only origin main
   git log -1 --oneline
   git tag -a v1.2.3 -m "Markdown Viewer 1.2.3"
   git push origin refs/tags/v1.2.3
   ```

3. Follow **Actions → Release**. The workflow checks that the tag points to a commit on `main`. Verification and packaging use that exact commit. The numeric tag sets the displayed version and the release run number sets the bundle build number.
4. Check the [published release](https://github.com/sebastianwessel/markdown-viewer/releases) for generated notes, `MarkdownViewer-macOS-<architecture>.zip` and `SHA256SUMS.txt`.

Only the publish job receives permission to write repository contents. It downloads the verified package by artifact ID, compares the checksum and confirms that the remote tag still identifies the same object. It runs without a source checkout. Keep release tags protected from updates and deletion.

### Recover from a failed run

First check the Releases page for a published release or a draft. If publication succeeded, verify the existing assets. Avoid overwriting a public release or moving a tag. If a failed upload left a draft, inspect it before deciding whether to discard the draft and retry.

For a transient failure, rerun the failed jobs in Actions. The intermediate archive is retained for seven days. If it has expired, rerun all jobs. For a tag that already contains this workflow, you can start a fresh run with `gh workflow run release.yml --ref v1.2.3` using the existing tag. The workflow rejects branch dispatches. Both verification and packaging check out the triggering revision. No separate tag input can redirect the build. If a fix changes the shipped code, merge it into `main` and publish a new version.

## Verify the update

Download the ZIP and checksum file to the same folder and run `shasum -a 256 -c SHA256SUMS.txt` there. Confirm that GitHub lists the same SHA-256 digest and size for the ZIP. Keep the architecture-specific filename and stay within the 64 MiB download limit.

From an earlier regular release on the same architecture, choose **Check for Updates…**. Confirm that the verified download appears in Finder. Replace the old copy, relaunch it and check **About Markdown Viewer**. The updater compares numeric versions against GitHub’s latest published release.

### Signing

The GitHub build is **ad-hoc signed**. It has no Developer ID signature or Apple notarization. Gatekeeper can block it or require explicit approval. A checksum verifies transfer integrity. It cannot establish the publisher’s identity.

## Publish documentation

In **Settings → Pages → Build and deployment**, set **Source** to **GitHub Actions**. The documentation workflow runs when `site/`, the site validator or the Pages workflow changes on `main`. You can also run **Publish documentation** manually from `main`. The build validates links, assets and JavaScript before handing the artifact to the deployment job. Only deployment receives Pages and identity-token write permissions.

Open the deployment URL, test the guide and download links, and check light and dark screenshots. Keep unreleased functionality clearly identified while the website is ahead of the latest app release.
