#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
if [[ -n "${APP_BUILD_NUMBER:-}" && ! "$APP_BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]]; then
    echo "APP_BUILD_NUMBER must be a positive integer" >&2
    exit 1
fi
# Some SwiftPM versions pass the deployment floor as the SDK to ld. AppKit
# selects its linked-on-or-after behavior using the SDK in LC_BUILD_VERSION.
sdk="$(xcrun --sdk macosx --show-sdk-version)"
minimum="$(plutil -extract LSMinimumSystemVersion raw Packaging/App-Info.plist)"
[[ "$(plutil -extract LSMinimumSystemVersion raw Packaging/Preview-Info.plist)" == "$minimum" ]]
set -- "$@" -Xlinker -platform_version -Xlinker macos -Xlinker "$minimum" -Xlinker "$sdk"
xcrun swift build --force-resolved-versions -c release "$@"
products="$(xcrun swift build --force-resolved-versions -c release "$@" --show-bin-path)"
mkdir -p build
staging="$(mktemp -d "$PWD/build/stage.XXXXXX")"
trap 'rm -r "$staging"' EXIT

app="$staging/Markdown Viewer.app"
extension="$app/Contents/PlugIns/Markdown Preview.appex"
for bundle in "$app" "$extension"; do
    mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
    ditto Sources/ReaderRendering/Resources "$bundle/Contents/Resources"
    ditto Packaging/Licenses "$bundle/Contents/Resources/Licenses"
done
cp Packaging/App-Info.plist "$app/Contents/Info.plist"
cp Packaging/Preview-Info.plist "$extension/Contents/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw Packaging/App-Info.plist)"
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
for bundle in "$app" "$extension"; do
    [[ "$(plutil -extract CFBundleShortVersionString raw "$bundle/Contents/Info.plist")" == "$version" ]]
    if [[ -n "${APP_BUILD_NUMBER:-}" ]]; then
        plutil -replace CFBundleVersion -string "$APP_BUILD_NUMBER" "$bundle/Contents/Info.plist"
    fi
done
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

cp Packaging/PrivacyInfo.xcprivacy "$app/Contents/Resources/"
cp Packaging/PreviewPrivacyInfo.xcprivacy "$extension/Contents/Resources/PrivacyInfo.xcprivacy"

# Generate the actions against the final bundle identity before signing.
./scripts/package-shortcuts.sh "$app"

# Retain the original symbols in the build products and during App Intents extraction.
install -m 755 "$products/md-viewer" "$app/Contents/MacOS/md-viewer"
for binary in "$app"/Contents/MacOS/* "$extension"/Contents/MacOS/*; do
    codesign --remove-signature "$binary"
    xcrun strip -S -x "$binary"
done
codesign --force --options runtime --sign - "$app/Contents/MacOS/md-viewer"
codesign --force --options runtime --sign - --entitlements Packaging/Preview.entitlements "$extension"
codesign --force --options runtime --sign - "$app"
codesign --verify --deep --strict "$app"
architecture=$(lipo -archs "$app/Contents/MacOS/ReaderApp")
archive="MarkdownViewer-macOS-${architecture// /-}.zip"
ditto -c -k --keepParent "$app" "$staging/$archive"
ditto -x -k "$staging/$archive" "$staging/unpacked"
./scripts/check-bundle.py "$staging/unpacked/Markdown Viewer.app" AdHoc --arch "$architecture" --sdk "$sdk"

# Keep the previous local build available until the new archive passes verification.
if [[ -e "build/Markdown Viewer.app" ]]; then
    mv "build/Markdown Viewer.app" "$staging/previous.app"
fi
mv "$app" "$staging/$archive" build/
echo "Built $PWD/build/Markdown Viewer.app"
echo "Archived $PWD/build/$archive"
