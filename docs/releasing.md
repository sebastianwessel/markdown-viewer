# Releasing Markdown Viewer

GitHub and Homebrew distribute the same Apple silicon ZIP. One build includes the full reader, CLI and Quick Look extension. Choose how to sign that build when starting [Actions → Release](https://github.com/sebastianwessel/markdown-viewer/actions/workflows/release.yml).

| Distribution | Requirements | What people download |
| --- | --- | --- |
| **Unsigned** (default) | No Apple credentials required | The tested ZIP with a local ad hoc signature. Apple has not verified it. macOS may block it on first launch. The release notes and Homebrew cask warn users. |
| **Signed** | Developer ID Application certificate and notarization credentials | The same app signed with Developer ID, notarized by Apple and stapled. If signing or verification fails, the release stops. |

**Test release** is the default action. To publish without a paid Apple membership, choose **Unsigned** and **Publish release**. Both distribution choices run the app tests, updater checks and Homebrew installation tests.

[Signing setup](#signing-setup) · [Local checks](#local-checks) · [Release](#publish-a-version) · [Homebrew](#homebrew) · [Recovery](#recover-from-a-failed-run) · [Website](#publish-documentation)

## Signing setup

Require **Build and test** on pull requests. Restrict the GitHub environments `release-publish` and [`homebrew`](#homebrew) to `main`. Keep `release-unsigned` and `release-publish` free of secrets. Unsigned runs skip the signing environment, certificate checks and submission to Apple.

The manual **Publish release** dispatch authorizes publication once the checks pass. To require a separate decision on the exact ZIP, set [required reviewers](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments) on `release-publish` before dispatch. A sole maintainer who wants to review their own run must allow self-review. Without a reviewer rule there is no second prompt.

### Optional Developer ID setup

Only **Signed** needs the `release-signing` environment. Restrict it to `main`. In **Settings → Environments → release-signing**, configure these six secrets. Keep credentials out of pull requests, artifacts and chat.

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | Base64 of a password-protected Developer ID Application certificate export including its private key |
| `DEVELOPER_ID_PASSWORD` | Password for the PKCS#12 export |
| `APPLE_TEAM_ID` | Ten-character team ID on that certificate |
| `NOTARY_KEY_BASE64` | Base64 of an App Store Connect team API private key from the same team |
| `NOTARY_KEY_ID` | API key ID |
| `NOTARY_ISSUER_ID` | Issuer UUID for the team key |

In Keychain Access, select the Developer ID Application identity under **My Certificates**, expand it to confirm the private key is present, and export an encrypted .p12. In [App Store Connect](https://appstoreconnect.apple.com/access/integrations/api), obtain a team API key authorized for notarization. See [GitHub’s certificate instructions](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications) and [Apple’s notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow/).

From the repository root on a trusted Mac authenticated with GitHub CLI, substitute the two local paths. The other four commands prompt for values. Keep the files outside the checkout.

```sh
base64 -i /path/to/DeveloperID.p12 | gh secret set DEVELOPER_ID_P12_BASE64 --env release-signing
base64 -i /path/to/AuthKey.p8 | gh secret set NOTARY_KEY_BASE64 --env release-signing
gh secret set DEVELOPER_ID_PASSWORD --env release-signing
gh secret set APPLE_TEAM_ID --env release-signing
gh secret set NOTARY_KEY_ID --env release-signing
gh secret set NOTARY_ISSUER_ID --env release-signing
gh secret list --env release-signing
```

Signed runs check for missing secrets before requesting a hosted Mac. Apple validates the credentials during signing and notarization. A failure stops the release. There is no automatic fallback to unsigned publication.

## Local checks

Run in a logged-in Mac session. The build uses a local signature and the cask is for testing only.

```sh
node scripts/check-workflow.mjs
./scripts/test-release.sh
xcrun swift test --force-resolved-versions --enable-code-coverage
./scripts/build-app.sh
./scripts/test-bundle.py
MD_RELEASE_SIGNING=AdHoc ./scripts/prepare-release.sh
MD_RELEASE_VERSION="$(plutil -extract CFBundleShortVersionString raw Packaging/App-Info.plist)" MD_RELEASE_DIRECTORY="$PWD/build" xcrun swift test --skip-build --filter ReleaseDownloadTests
xcrun swift scripts/check-launch.swift
```

For a version **newer** than the public cask, also test the [Homebrew upgrade](#homebrew).

```sh
gh api repos/sebastianwessel/homebrew-tap/contents/Casks/markdown-viewer.rb --jq .content | base64 -D > build/current.rb
MD_RELEASE_SIGNING=AdHoc ./scripts/check-homebrew-upgrade.sh build/current.rb
```

Follow the [verification record](../specs/verification.md) for manual checks. Confirm editing, Finder preview, comparison and a local comment.

## Rehearse before merging

Under **Actions → Release**, choose the pull request branch in this repository, **Unsigned** and **Test release**. Check the version and start the run. The secret-free `release-unsigned` environment must allow this branch. The workflow tests the actual ZIP and an isolated Homebrew upgrade and fresh install. It saves a candidate for inspection without creating a tag, GitHub release or tap commit. Signing and publication require `main`.

## Publish a version

1. Set the same new three-part version in both Info.plists under `Packaging/`. Update the workflow input default and add `docs/releases/vX.Y.Z.md`. Check [past notes](releases/v0.5.2.md) for the format. Confirm the new version exceeds both the latest public release and tap version.
2. Merge the reviewed branch. Confirm **Verify** passes on `main` and check **Publish documentation** if the website changed.
3. Open [Actions → Release](https://github.com/sebastianwessel/markdown-viewer/actions/workflows/release.yml), choose **main** and enter the version without a leading v. Select **Unsigned** or **Signed**, then **Publish release** for a real release. **Test release** is a standalone rehearsal using the selected signing method. It stops before tagging and cannot be promoted in another run.
4. If review is enabled, inspect the **Release candidate** link in this run’s summary. Check the artifact ID, version, commit, build and ZIP hash. For **Unsigned**, confirm the receipt says `AdHoc` and the notes and cask warn about first launch. For **Signed**, match the notarization submission ID against the signing log. Extract the artifact and run `shasum -a 256 -c SHA256SUMS.txt` inside it. Review the cask and notes, then approve **release-publish** in that same run.
5. Check the GitHub release, both download routes, the tap update and **Install from the public Homebrew tap**. This last job installs on a fresh Mac without signing or tap secrets and compares the installed app with the approved archive. A failure here occurs **after** publication.

The workflow checks the head of the selected branch, app and extension versions, release notes, latest release and tag availability. It builds once without a cache and verifies the archive from that run by ID, commit and checksum. **Unsigned** keeps the original ZIP and verifies that the final checksum is unchanged. **Signed** signs the CLI, Quick Look extension and app with hardened runtime and secure timestamps. After notarization and stapling it checks a fresh extraction and retests the updater against the final ZIP. Both paths test a Homebrew upgrade and a fresh install.

The seven-day candidate includes `candidate.json` with the build identity, signing method, optional notarization ID and SHA-256 digests of the ZIP, cask and notes. Publication downloads the same artifact by ID, verifies that receipt against the packaging job output, rechecks the payload and `main`, then creates the tag and publishes the ZIP, checksums and curated notes. There is no rebuild between verification and publication.

### First launch

Use a fresh account on an Apple silicon Mac running macOS 26 or later. Test the [browser download](reader-guide.md#install-markdown-viewer) and Homebrew separately. Open the app from Applications. For **Unsigned**, check the [first-launch guidance](reader-guide.md#install-markdown-viewer). For **Signed**, confirm Gatekeeper verifies the developer. Always stop if macOS reports damage or malware. Confirm **About Markdown Viewer**, the welcome tips, **Skip**, **Help → Getting Started**, **Optional Setup…**, offline reading and Finder preview. Test upgrades separately with existing preferences and a GitHub review. Local notes last only for the current session.

Keep the installation warning for existing unsigned releases until the new signed ZIP is actually the latest public download. Then update the website and installation guide together. Leave past release notes intact.

## Homebrew

When a pull request changes the app version, Verify runs the Homebrew installation check. Before publication, both release modes use Homebrew to install the previous public ZIP, upgrade to the candidate, uninstall it and install it again. The check uses a temporary prefix, Applications folder, cache and trust store. It needs Homebrew and network access. The nonstandard prefix warning is expected. The candidate ZIP goes in the cache under its future download URL. Homebrew checks its digest, and the script verifies the installed version, signature and upgrade status. After publication, separately check that the public URL serves those bytes.

The [tap](https://github.com/sebastianwessel/homebrew-tap) contains the live cask. The [template](../Packaging/Homebrew/markdown-viewer.rb.in) supplies the next release. Before updating the cask, the job checks GitHub’s latest stable tag and asset digest. It also downloads the ZIP and checksum without credentials through both the versioned Homebrew URL and the website’s latest-release URL. Both copies must match the verified release files byte for byte. The transition from 0.3.0 raises the macOS requirement from Sonoma to Tahoe. Unsigned updates include the first-launch warning. Signed updates remove it. Other Ruby changes fail validation. A matching retry is a no-op.

The `homebrew` GitHub environment allows only `main`. Its `HOMEBREW_TAP_DEPLOY_KEY` grants SSH write access to the tap alone. Only the push step receives the key. Rotate by registering a new public deploy key on the tap, replacing the environment secret, verifying a dry run and revoking the old key. Verify any change to GitHub’s pinned [SSH host key](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints) independently.

Check the [install](reader-guide.md#install-with-homebrew) and [upgrade](reader-guide.md#homebrew-installations) commands on a separate Mac. Confirm the version, Gatekeeper, Quick Look and existing settings after the upgrade.

## Recover from a failed run

- **Before tagging**, fix missing credentials or connectivity, then rerun the failed jobs. The verified build is retained for one day. The release candidate is retained for seven days. If the required artifact expired or its digest changed, investigate and start over from verified source. Review the new candidate again.
- **After tagging**, inspect any unpublished draft. If publication failed, retry the failed job in the original run with the same candidate while `main` still points at that commit. A fresh dispatch rejects an existing tag. Never move a published tag or replace public assets. Issue a new version for corrections.
- **After publication**, rerun only the failed Homebrew or install job. The tap update checks the latest public release and accepts an already matching cask. If superseded, verify the newer version instead. If the artifact expired, verify the published ZIP and checksum. From the matching tag run `MD_RELEASE_SIGNING=Signed node scripts/update-cask.mjs X.Y.Z /path/to/MarkdownViewer-macOS-arm64.zip` with the released version. For an unsigned release, use `MD_RELEASE_SIGNING=AdHoc` instead. Review and submit the update to the tap. Never calculate the public checksum from a local rebuild.

## Publish documentation

When the tour changes, update the MP4, poster and English captions in `site/assets/` together. Keep the existing download URL. Match the running time in `site/index.html` to the [guide transcript](../site/guide.html#tour-transcript). Start each chapter just before its first caption. Run `node scripts/check-site.mjs`, then test a late chapter before playing the film from the start. Use a server that supports HTTP range requests so the browser can seek before the whole file downloads.

In **Settings → Pages → Build and deployment**, set **Source** to **GitHub Actions**. The documentation workflow runs when the site, validator or Pages workflow changes on `main`. It also supports manual dispatch. Check all three canonical pages, [sitemap](https://sebastianwessel.github.io/markdown-viewer/sitemap.xml), social cards, video playback and download links after deployment. Use the canonical homepage URL when sharing a link. Search engines and social platforms refresh cached pages on their own schedules.
