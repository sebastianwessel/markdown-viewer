#!/bin/bash
# Prepare the same files locally and in CI. Publication remains in the release workflow.
set -euo pipefail
cd "$(dirname "$0")/.."
app='build/Markdown Viewer.app'
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
build="$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")"
[[ "$version" == "${APP_VERSION:-$version}" && "$build" == "${APP_BUILD_NUMBER:-$build}" ]]
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
codesign --verify --deep --strict "$app"
for bundle in "$app" "$app/Contents/PlugIns/Markdown Preview.appex"; do
    info="$bundle/Contents/Info.plist"
    test "$(plutil -extract CFBundleShortVersionString raw "$info")" = "$version"
    test "$(plutil -extract CFBundleVersion raw "$info")" = "$build"
    test "$(plutil -extract LSMinimumSystemVersion raw "$info")" = 26.0
    executable="$(plutil -extract CFBundleExecutable raw "$info")"
    test "$(lipo -archs "$bundle/Contents/MacOS/$executable")" = arm64
done
test "$(lipo -archs "$app/Contents/MacOS/md-viewer")" = arm64
archive=MarkdownViewer-macOS-arm64.zip
unzip -tq "build/$archive"
test "$(stat -f %z "build/$archive")" -le 67108864
node scripts/update-cask.mjs "$version" "build/$archive" > build/markdown-viewer.rb
ruby -c build/markdown-viewer.rb
notes="docs/releases/v$version.md"
test -s "$notes"
case "${MD_RELEASE_SIGNING:-Signed}" in
    AdHoc)
        printf '%s\n\n' '**This release is ad-hoc signed and has not been notarized by Apple. macOS may block it. Verify the source and review [Apple’s security guidance](https://support.apple.com/en-us/102445) before opening it.**' > build/release-highlights.md
        ;;
    Signed)
        printf '%s\n\n' '**This release is Developer ID signed and notarized by Apple.**' > build/release-highlights.md
        ;;
    *) echo 'Invalid release signing mode' >&2; exit 1 ;;
esac
cat "$notes" >> build/release-highlights.md
(cd build && shasum -a 256 "$archive" > SHA256SUMS.txt)
