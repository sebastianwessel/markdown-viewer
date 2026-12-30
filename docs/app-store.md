# Mac App Store readiness

The site and GitHub Releases distribute the direct edition. The App Store target is an **offline packaging rehearsal**. It has a separate bundle identifier, a separate local data container and a sandboxed Finder extension. No store listing, purchase, developer identity or login is required to exercise the reader.

## Choose a build

| Capability | GitHub build | App Store rehearsal |
| --- | --- | --- |
| Read Markdown, search, navigate an outline, inspect diagrams and use Quick Look | Yes | Yes, within macOS file grants |
| [Write Markdown](reader-guide.md#write-markdown) in Live or Source | Create and edit local documents | Create and edit files you authorize |
| Browse links, images and other documents | Accessible local files | Choose **File → Open Folder…** for neighboring files |
| Session notes, feedback handoff, review snapshots and checking edits | Yes | Yes, with access to the files involved |
| Ask Assistant | On-device chat on eligible Macs, optional Claude Code, Codex or OpenCode Console | On-device chat on eligible Macs, Copy Question and Context when unavailable |
| Shortcuts and Writing Tools | macOS actions and supported system text commands | Same system integrations |
| Remote image downloads | Automatic HTTPS requests in the reader and Quick Look. Preview in Edit skips downloads. | Offline placeholders with image descriptions |
| Git, GitHub CLI and waiting agents | Optional tools | Unavailable |
| Updates | GitHub release checks | Reserved for the Mac App Store |
| Signing in this repository | Ad hoc | Ad hoc with hardened runtime |

To test both editions on a Mac with the project toolchain, run these commands from the project root.

```sh
./scripts/build-app.sh
MDVIEWER_CHANNEL=app-store ./scripts/build-app.sh
./scripts/check-store-build.sh
xcrun swift test --force-resolved-versions -Xswiftc -DAPP_STORE --filter 'ReaderDistributionTests|ProblemReporterTests|Assistant|ReaderRenderingTests'
```

The second build writes `build/app-store/Markdown Viewer.app` and leaves the GitHub ZIP and app untouched. The channel flag selects Swift compilation conditions, entitlements and packaging together. The check inspects the actual signed app and nested extension, including their executable lists, identifiers, versions, language resources, privacy manifests, entitlements and selected direct-only markers. The GitHub release workflow only publishes the direct archive.

## Distribution decisions

- **File access.** Open and Save panels let the person choose files. The app can save Markdown documents and export reviews and decision records. Quick Look only reads. Neither store target requests a network entitlement, broad disk access or security exceptions. Selecting a file gives no assurance that its parent is accessible. Opening its folder explicitly refreshes the tree. Reopening an inaccessible recent item offers the file picker. Saved paths are navigation hints, never authorization. The current design does not retain persistent security-scoped access across launches.
- **Tools and updates.** Store packaging excludes the CLI, the GitHub updater and the external tool launch paths. AppKit handles user-initiated actions such as opening Help pages in a browser. Adding Git or external provider features to the store edition would require a separate reviewed implementation. Keep the offline path usable without any other software.
- **Apple features.** Both packages use the [on-device model](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel) on supported Macs running macOS 26 or later. Validate availability, offline use with the model installed and recovery when unavailable. Confirm the packaged actions appear in Shortcuts and a saved shortcut brings the reader forward without sending a question. Check that Writing Tools cannot change document text in Read or Compare. macOS controls Siri and Writing Tools separately from local chat.
- **Privacy.** Help links to the [privacy policy](https://sebastianwessel.github.io/markdown-viewer/privacy.html). The app manifest declares own preferences (`CA92.1`), local review metadata (`C617.1`) and metadata checks for user-selected files (`3B52.1`). The Quick Look manifest declares user-granted file metadata checks (`3B52.1`) for the shared file reader. The Store check verifies each bundle’s exact reason set, collection and tracking declarations, license copies and selected imports for external tools or networking. Reassess declarations against the submitted binaries and all bundled dependencies. The policy describes local retention, deletion and optional transfers separately from App Store privacy answers.
- **Interaction.** Use standard menus, keyboard equivalents and semantic labels. Keep folder navigation on the left, the current page in the center and Outline on the right. Keep reader controls available when sidebars are closed. Hide commands that the edition cannot perform. Check the [design guide](../specs/design.md) in all nine languages and both appearances.

## Before submitting

Use the [interaction review](../specs/native-review.md) and [verification record](../specs/verification.md) to distinguish automated evidence from desktop and distribution checks. Test the actual sandboxed archive from a single-file grant and from a folder grant. Verify New Document, Save As, conflict recovery, rename and Finder Put Back in a nested folder, on an external volume and in iCloud Drive. Confirm files outside the grant remain inaccessible. Capture Store screenshots from this edition. The website film shows the direct build.

1. Confirm the current [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) sections 2.1, 2.3, 2.4.5, 4 and 5.1. Check the [current upload requirements](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/) and the [macOS design guidance](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos). A successful CI run cannot establish App Review acceptance.
2. Register the app and nested extension IDs with the intended Apple Developer team. Confirm availability of the proposed identifiers in the build script. Set the version and a new build number. Create a distribution-signed archive and installer with the correct App Store certificates and provisioning profiles using supported Xcode tools. The repository has no production signing credentials or upload automation.
3. Validate that signed archive, including its generated privacy report. Review [required reasons](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons), [App Sandbox](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox) and [App Privacy details](https://developer.apple.com/app-store/app-privacy-details/). Check every third-party component, including licenses and any SDK signature requirements.
4. Test on a clean account on the minimum and current macOS versions. Exercise a single file, folder access, denied access, recents after relaunch, deleting an active review and verifying that private notes and reviews clear on quit, Finder preview, keyboard navigation, VoiceOver, printing, sharing and Help. Confirm offline behavior with a remote-image fixture. Test the signed build through TestFlight.
5. Supply working support and privacy URLs, localized metadata, actual store-edition screenshots, age rating, export compliance and contact details. Explain file access and local storage to App Review with a sample folder and test steps. Omit GitHub-only features from store marketing. Confirm the public policy and support pages are live before submitting.
