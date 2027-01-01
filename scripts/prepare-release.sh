#!/bin/bash
# Prepare the same files locally and in CI. Publication remains in the release workflow.
set -euo pipefail
cd "$(dirname "$0")/.."
archive=MarkdownViewer-macOS-arm64.zip
# Installed readers reject larger assets in ReleaseDownload.swift.
archive_size="$(stat -f %z "build/$archive")"
if [[ "$archive_size" -gt 67108864 ]]; then
    echo "The ZIP exceeds the reader updater’s 64 MiB download limit." >&2
    exit 1
fi
unzip -tq "build/$archive"
case "${1-}" in
    --check-input) app='build/Markdown Viewer.app' ;;
    "")
        # Inspect the actual download, even if a different app exists alongside it.
        work="$(mktemp -d)"
        trap 'rm -r -- "$work"' EXIT
        ditto -x -k "build/$archive" "$work"
        app="$work/Markdown Viewer.app"
        ;;
    *) echo 'Usage: prepare-release.sh [--check-input]' >&2; exit 1 ;;
esac
# Only an ad hoc input from this build is eligible to enter the signing job.
if [[ "${1-}" == --check-input ]]; then
    ./scripts/check-bundle.py "$app" AdHoc --arch arm64
    exit 0
fi
export MD_RELEASE_SIGNING="${MD_RELEASE_SIGNING-AdHoc}"
./scripts/check-bundle.py "$app" "$MD_RELEASE_SIGNING" --arch arm64
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
notes="docs/releases/v$version.md"
test -s "$notes"
case "$MD_RELEASE_SIGNING" in
    AdHoc)
        notice='**Unsigned — Apple has not verified this app.** macOS may block it on first launch, including after a Homebrew installation. The app is locally signed without an Apple Developer ID and has not been notarized. [Read Apple’s guidance](https://support.apple.com/en-us/102445) before deciding whether to open it. Do not open it if macOS reports damage or malware.'
        ;;
    Signed)
        notice='**Signed with an Apple Developer ID and notarized by Apple.**'
        ;;
    *) echo 'Invalid release signing mode' >&2; exit 1 ;;
esac
node scripts/update-cask.mjs "$version" "build/$archive" > build/markdown-viewer.rb
ruby -c build/markdown-viewer.rb
printf '%s\n\n' "$notice" > build/release-highlights.md
cat "$notes" >> build/release-highlights.md
(cd build && shasum -a 256 "$archive" > SHA256SUMS.txt)
