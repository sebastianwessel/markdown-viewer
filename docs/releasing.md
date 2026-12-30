# Releasing Markdown Viewer

Use [Actions → Release](https://github.com/sebastianwessel/markdown-viewer/actions/workflows/release.yml) on `main`. A push to `main` runs verification and can deploy the website. Only a manual **Publish release** run creates a public app release.

Without an Apple Developer account, select **Unsigned — Apple has not verified this app** and **Test release**. No Apple credentials are needed. This builds and tests the app, including Homebrew installation, without creating a tag, GitHub release or tap commit. Review the results before choosing **Publish release**. Both choices verify the ZIP. macOS may still block an unsigned app on first launch. See the [installation warning](reader-guide.md#install-markdown-viewer).

The signing choice defaults to **Signed — requires Apple Developer ID** to prevent an accidental unsigned release. Missing Apple credentials stop a signed run. The workflow never switches to unsigned on failure.

[Signing setup](#signing-setup) · [Local checks](#check-both-builds) · [Release](#publish-a-version) · [Homebrew](#homebrew) · [Recovery](#recover-from-a-failed-run) · [Website](#publish-documentation)

## Signing setup

The `release-signing` GitHub environment must allow only `main`. Open **Settings → Environments → release-signing**. Only the **Signed** option needs the following environment secrets. Never attach credentials to a pull request, build artifact or chat.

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

When **Signed** is selected, the release checks that all six secrets are present before starting verification and macOS builds. This check does not validate the credentials. The signing step uses a temporary keychain, signs the CLI, Quick Look extension and app with hardened runtime and secure timestamps, submits to Apple, staples the accepted ticket and assesses a fresh extraction with Gatekeeper. Missing credentials or failed verification stop publication. Local builds use a local signature without an Apple Developer ID.

Verification creates a locally signed archive using the release run's build number. The packaging job receives that archive by its artifact ID from the same workflow run and checks the commit, checksum, versions, architecture and signature. It does not restore a build cache. For **Signed**, the workflow signs and notarizes the app, creates a new archive and verifies it again. For **Unsigned**, it checks the local signature and keeps the original archive. The final check extracts the ZIP and validates the selected signature before generating release notes and Homebrew instructions.

The release download tests run during verification. Packaging checks that an unsigned ZIP still has the verified checksum. A signed ZIP has changed, so packaging runs those tests again. Both paths still test the Homebrew upgrade and fresh install before publication. If a hosted Mac is unavailable, retry the failed jobs in the same run to reuse the successful verification and its artifact while it remains available.

## Check both builds

Run these checks in a logged-in Mac session. The local test uses the unsigned build and creates a candidate cask for inspection only. The scripts call this mode `AdHoc`. A signed release gets a new archive during the GitHub workflow.

```sh
node scripts/check-workflow.mjs
./scripts/test-release.sh
xcrun swift test --force-resolved-versions --enable-code-coverage
./scripts/build-app.sh
export MD_RELEASE_SIGNING=AdHoc
./scripts/prepare-release.sh
gh api repos/sebastianwessel/homebrew-tap/contents/Casks/markdown-viewer.rb --jq .content | base64 -D > build/current.rb
./scripts/check-homebrew-upgrade.sh build/current.rb
MD_RELEASE_VERSION="$(plutil -extract CFBundleShortVersionString raw Packaging/App-Info.plist)" MD_RELEASE_DIRECTORY="$PWD/build" xcrun swift test --skip-build --filter ReleaseDownloadTests
xcrun swift scripts/check-launch.swift
MDVIEWER_CHANNEL=app-store ./scripts/build-app.sh
./scripts/check-store-build.sh
```

Use the [verification record](../specs/verification.md) for manual checks. Confirm the document window, Finder preview, a comparison and a local comment. The [App Store variant](app-store.md) is a separate sandbox rehearsal and is never published by this workflow. CI runs its build and tests only when the repository variable `VERIFY_APP_STORE` is set to `true`. Direct distribution checks remain required.

## Publish a version

1. Set the same three-part version in both Info.plists under `Packaging/`. Update the workflow input default, [release notes](releases/v0.5.0.md), setup instructions and system requirements together. Confirm both the app and tap are ready for a version newer than the latest stable release.
2. Merge the reviewed branch. Let **Verify** and **Publish documentation** succeed on `main`. Confirm the site links and the release notes under `docs/releases/vX.Y.Z.md`.
3. Choose **Actions → Release → Run workflow** on **main**, enter **0.5.0** without a leading v and choose **Test release**. Select **Unsigned — Apple has not verified this app** for the current release, or **Signed — requires Apple Developer ID** once credentials are configured. The test checks the chosen signature, tests the Homebrew upgrade and fresh install, then saves a seven-day artifact. It creates no tag, GitHub Release or tap commit.
4. On the same commit choose **Publish release** with the same distribution mode. This runs the checks again. It creates the tag (for example `v0.5.0`) on the tested commit, publishes the curated notes, final ZIP and SHA256SUMS.txt, then updates Homebrew. A moving main branch, existing tag or non-increasing version stops a new run. The final **Install from the public Homebrew tap** job runs on a fresh Mac without signing or tap credentials. It compares the public cask with the approved cask and verifies the installed app’s version, signature and files. If this last check fails the release is already public. Inspect the job and rerun it after fixing the cause.
5. For the real first launch, use an Apple silicon Mac running macOS 26 or later with Homebrew and a macOS account that has never opened Markdown Viewer. After the installation job passes, run the command below and open **Markdown Viewer** from Applications without a document. No manual download or local build is needed.

```sh
brew install --cask sebastianwessel/tap/markdown-viewer
```

Check the [first-open warning](reader-guide.md#install-markdown-viewer) and **About Markdown Viewer**. Confirm that the tips appear, **Optional Setup…** explains missing tools and the reader works without signing in. Check **Skip**, relaunch and **Help → Getting Started**. Test Finder preview and opening a file directly. Test upgrades separately with an existing review and verify the notes and permissions survive.

## Homebrew

When a pull request changes the app version, Verify runs the Homebrew installation check. Before publication, both release modes use Homebrew to install the previous public ZIP, upgrade to the candidate, uninstall it and install it again. The check uses a temporary prefix, Applications folder, cache and trust store. It needs Homebrew and network access. The nonstandard prefix warning is expected. The candidate ZIP goes in the cache under its future download URL. Homebrew checks its digest, and the script verifies the installed version, signature and upgrade status. After publication, separately check that the public URL serves those bytes.

The [tap](https://github.com/sebastianwessel/homebrew-tap) contains the live cask. The [template](../Packaging/Homebrew/markdown-viewer.rb.in) supplies the next release. Before updating the cask, the job checks GitHub’s latest stable tag and asset digest. It also downloads the ZIP and checksum without credentials through both the versioned Homebrew URL and the website’s latest-release URL. Both copies must match the verified release files byte for byte. The transition from 0.3.0 raises the macOS requirement from Sonoma to Tahoe. Unsigned releases include a warning and link to Apple’s instructions, replacing the older one-line warning. Signed releases remove it. Other Ruby changes fail validation. A matching retry is a no-op.

The `homebrew` GitHub environment allows only `main`. Its `HOMEBREW_TAP_DEPLOY_KEY` grants SSH write access to the tap alone. Only the push step receives the key. Rotate by registering a new public deploy key on the tap, replacing the environment secret, verifying a dry run and revoking the old key. Verify any change to GitHub’s pinned [SSH host key](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints) independently.

Check the [install](reader-guide.md#install-with-homebrew) and [upgrade](reader-guide.md#homebrew-installations) commands on a separate Mac. Confirm the version, Gatekeeper, Quick Look and existing notes after the upgrade.

## Recover from a failed run

- Before publication, inspect the failed step. Correct missing credentials or connectivity, then rerun the failed jobs. Check for an existing tag or draft before retrying publication. If tag creation succeeded but publication failed, inspect any unpublished draft and rerun only the failed publish job in the original run while main still points to that commit. A fresh dispatch rejects an existing tag. Never move a published tag or overwrite public assets.
- If the release exists and only Homebrew failed, rerun the failed Homebrew job. If another release superseded this one, check the newer release instead. If the artifact expired, verify the published ZIP and checksum, then generate the candidate from the matching tag with `MD_RELEASE_SIGNING=AdHoc node scripts/update-cask.mjs 0.5.0 /path/to/MarkdownViewer-macOS-arm64.zip` for an unsigned release. Use `MD_RELEASE_SIGNING=Signed` for a notarized release. Review the output against the dedicated tap and submit the update there. Never use a local rebuild for the checksum.

## Publish documentation

When the tour changes, update the MP4, poster and English captions in `site/assets/` together. Keep the existing download URL. Match the running time in `site/index.html` to the [guide transcript](../site/guide.html#tour-transcript). Start each chapter just before its first caption. Run `node scripts/check-site.mjs`, then test a late chapter before playing the film from the start. Use a server that supports HTTP range requests so the browser can seek before the whole file downloads.

In **Settings → Pages → Build and deployment**, set **Source** to **GitHub Actions**. The documentation workflow runs when the site, validator or Pages workflow changes on `main`. It also supports manual dispatch. Check all three canonical pages, [sitemap](https://sebastianwessel.github.io/markdown-viewer/sitemap.xml), social cards, video playback and download links after deployment. Use the canonical homepage URL when sharing a link. Search engines and social platforms refresh cached pages on their own schedules.
