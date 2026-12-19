# Releasing Markdown Viewer

Releases are built by GitHub Actions from a version tag that points to a commit on `main`. The release workflow first runs the verification workflow on that exact commit, then creates the app archive, checks its signature and ZIP integrity, calculates a SHA-256 checksum, and publishes a GitHub Release with generated notes.

1. Merge the changes you want to release into `main` and wait for verification to pass.
2. Choose a new version such as `1.2.3`, then create and push its tag:

   ```sh
   git checkout main
   git pull --ff-only
   git tag v1.2.3
   git push origin v1.2.3
   ```

3. Monitor **Actions → Release**. The resulting release contains `MarkdownViewer-macOS-<architecture>.zip` and `SHA256SUMS.txt`. The tag also determines the app's displayed version. The GitHub Actions run number is used as the bundle build number.

A failed run can be retried from Actions or started manually with an existing version tag. The release step does not overwrite an existing published release; resolve an existing release explicitly before retrying publication.

## Update discovery

Choose a stable three-part tag with no leading zeroes, such as `v0.2.1`. Its version must be higher than the installed app’s version. A push to main alone does not publish an update. The app checks GitHub’s latest published release, compares numeric components and only offers a download for its own architecture. Keep the ZIP filename produced by the build script. GitHub’s asset metadata must include its SHA-256 digest and size. The app limits the download to 64 MiB.

After publishing, compare the GitHub asset digest with the archive checksum, then test **Check for Updates…** from the previous release. Confirm the verified download appears in Finder and relaunch the replacement to check **About Markdown Viewer**. A digest verifies transfer integrity. It cannot establish the publisher’s identity.

## Signing and distribution

The current build is **ad-hoc signed**, not signed with an Apple Developer ID or notarized. Gatekeeper can block the downloaded application or require the user to explicitly approve it. Do not describe the current artifact as notarized. Production distribution without that friction requires an Apple Developer membership, a Developer ID Application certificate, secure CI credentials and a notarization workflow, followed by verification of the signed and notarized archive.

## Documentation site

The documentation workflow deploys `site/` to GitHub Pages when `main` changes. In repository settings, configure **Pages → Build and deployment → Source** to **GitHub Actions**. The Pages environment may require repository-owner configuration. Documentation deployment is independent of application release tags.

## Quality checks

The Verify workflow runs tests, enforces at least 80% first-party Swift line coverage, validates workflow and localization files and shell syntax, and builds and verifies the app archive. Pull requests also check formatting on changed Swift lines. Existing formatting outside modified lines is not yet a strict project-wide formatting gate. Tests requiring a logged-in macOS desktop and actual Finder or external-service interactions need separate manual verification.
