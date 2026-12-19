#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
if [[ -n "${APP_VERSION:-}" || -n "${APP_BUILD_NUMBER:-}" ]]; then
    if [[ ! "${APP_VERSION:-}" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ || ! "${APP_BUILD_NUMBER:-}" =~ ^[0-9]+$ ]]; then
        echo "APP_VERSION (major.minor.patch) and APP_BUILD_NUMBER (integer) must both be set" >&2
        exit 1
    fi
fi
xcrun swift build -c release "$@"
products="$(xcrun swift build -c release "$@" --show-bin-path)"
mkdir -p build
staging="$(mktemp -d "$PWD/build/stage.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

app="$staging/Markdown Viewer.app"
extension="$app/Contents/PlugIns/Markdown Preview.appex"
for bundle in "$app" "$extension"; do
    mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
    cp Sources/ReaderRendering/Resources/emoji-aliases.tsv "$bundle/Contents/Resources/"
    ditto Packaging/Licenses "$bundle/Contents/Resources/Licenses"
done
cp Packaging/App-Info.plist "$app/Contents/Info.plist"
cp Packaging/Preview-Info.plist "$extension/Contents/Info.plist"
if [[ -n "${APP_VERSION:-}" || -n "${APP_BUILD_NUMBER:-}" ]]; then
    for bundle in "$app" "$extension"; do
        plutil -replace CFBundleShortVersionString -string "$APP_VERSION" "$bundle/Contents/Info.plist"
        plutil -replace CFBundleVersion -string "$APP_BUILD_NUMBER" "$bundle/Contents/Info.plist"
    done
fi
cp -R Sources/ReaderApp/Resources/*.lproj "$app/Contents/Resources/"
for strings in Sources/ReaderApp/Resources/*.lproj/Localizable.strings; do
    language=$(basename "$(dirname "$strings")")
    mkdir -p "$extension/Contents/Resources/$language"
    cp "$strings" "$extension/Contents/Resources/$language/"
done
cp Packaging/MarkdownViewer.icns "$app/Contents/Resources/"
for bundle in "$app" "$extension"; do
    executable=$(plutil -extract CFBundleExecutable raw "$bundle/Contents/Info.plist")
    install -m 755 "$products/$executable" "$bundle/Contents/MacOS/$executable"
done

install -m 755 "$products/md-viewer" "$app/Contents/MacOS/md-viewer"
codesign --force --sign - "$app/Contents/MacOS/md-viewer"
codesign --force --sign - --entitlements Packaging/Preview.entitlements "$extension"
codesign --force --sign - "$app"
architecture=$(lipo -archs "$app/Contents/MacOS/ReaderApp")
archive="MarkdownViewer-macOS-${architecture// /-}.zip"
ditto -c -k --keepParent "$app" "$staging/$archive"
ditto -x -k "$staging/$archive" "$staging/unpacked"
codesign --verify --deep --strict "$staging/unpacked/Markdown Viewer.app"

# Replace only this script's generated bundle, after the new copy is verified.
if [[ -e 'build/Markdown Viewer.app' ]]; then
    mv 'build/Markdown Viewer.app' "$staging/previous.app"
fi
mv "$app" build/
mv "$staging/$archive" build/
echo "Built $PWD/build/Markdown Viewer.app"
echo "Archived $PWD/build/$archive"
