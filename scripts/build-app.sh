#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
if [[ -n "${APP_BUILD_NUMBER:-}" && ! "$APP_BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]]; then
    echo "APP_BUILD_NUMBER must be a positive integer" >&2
    exit 1
fi
channel="${MDVIEWER_CHANNEL:-direct}"
output=build
case "$channel" in
    direct) ;;
    app-store)
        output=build/app-store
        set -- "$@" -Xswiftc -DAPP_STORE
        ;;
    *) echo "Unknown MDVIEWER_CHANNEL: $channel (expected direct or app-store)" >&2; exit 1 ;;
esac
# Some SwiftPM versions pass the deployment floor as the SDK to ld. AppKit
# selects its linked-on-or-after behavior using the SDK in LC_BUILD_VERSION.
sdk="$(xcrun --sdk macosx --show-sdk-version)"
minimum="$(plutil -extract LSMinimumSystemVersion raw Packaging/App-Info.plist)"
[[ "$(plutil -extract LSMinimumSystemVersion raw Packaging/Preview-Info.plist)" == "$minimum" ]]
set -- "$@" -Xlinker -platform_version -Xlinker macos -Xlinker "$minimum" -Xlinker "$sdk"
verify_linkage() {
    local binary="$1"
    xcrun vtool -show-build "$binary" | awk -v sdk="$sdk" -v floor="$minimum" '
        $1 == "platform" { platforms++; if ($2 != "MACOS") bad=1 }
        $1 == "minos" { targets++; if ($2 != floor) bad=1 }
        $1 == "sdk" { sdks++; if ($2 != sdk) bad=1 }
        END { exit (bad || !platforms || targets != platforms || sdks != platforms) }
    ' || {
        echo "Expected macOS $minimum with SDK $sdk in $binary" >&2
        xcrun vtool -show-build "$binary" >&2
        return 1
    }
}
xcrun swift build --force-resolved-versions -c release "$@"
products="$(xcrun swift build --force-resolved-versions -c release "$@" --show-bin-path)"
mkdir -p "$output"
staging="$(mktemp -d "$PWD/build/stage.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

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
    verify_linkage "$products/$executable"
    install -m 755 "$products/$executable" "$bundle/Contents/MacOS/$executable"
done

cp Packaging/PrivacyInfo.xcprivacy "$app/Contents/Resources/"
cp Packaging/PreviewPrivacyInfo.xcprivacy "$extension/Contents/Resources/PrivacyInfo.xcprivacy"

if [[ "$channel" == app-store ]]; then
    # Deliberately separate container, preferences and extension identity.
    identifier=dev.sebastianwessel.MarkdownViewer.Store
    plutil -replace CFBundleIdentifier -string "$identifier" "$app/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string "$identifier.Preview" "$extension/Contents/Info.plist"
    rm "$app"/Contents/Resources/*.lproj/{Update,ReleaseDownload,OpenCode}.strings
fi

# Generate the actions against the final bundle identity before signing.
./scripts/package-shortcuts.sh "$app"

# Retain the original symbols in the build products and during App Intents extraction.
if [[ "$channel" == direct ]]; then
    install -m 755 "$products/md-viewer" "$app/Contents/MacOS/md-viewer"
fi
for binary in "$app"/Contents/MacOS/* "$extension"/Contents/MacOS/*; do
    codesign --remove-signature "$binary"
    xcrun strip -S -x "$binary"
    verify_linkage "$binary"
done
# Keep the example project in the repository only, including for the sandbox build.
atlas_files="$(find "$app" -iname 'Atlas*' -print)"
if [[ -n "$atlas_files" ]]; then
    echo "Unexpected Atlas resources in $channel app: $atlas_files" >&2
    exit 1
fi
if [[ "$channel" == app-store ]]; then
    codesign --force --options runtime --sign - --entitlements Packaging/StorePreview.entitlements "$extension"
    codesign --force --options runtime --sign - --entitlements Packaging/Store.entitlements "$app"
    codesign --verify --deep --strict "$app"
else
    codesign --force --options runtime --sign - "$app/Contents/MacOS/md-viewer"
    codesign --force --options runtime --sign - --entitlements Packaging/Preview.entitlements "$extension"
    codesign --force --options runtime --sign - "$app"
    architecture=$(lipo -archs "$app/Contents/MacOS/ReaderApp")
    archive="MarkdownViewer-macOS-${architecture// /-}.zip"
    ditto -c -k --keepParent "$app" "$staging/$archive"
    ditto -x -k "$staging/$archive" "$staging/unpacked"
    codesign --verify --deep --strict "$staging/unpacked/Markdown Viewer.app"
    verify_linkage "$staging/unpacked/Markdown Viewer.app/Contents/MacOS/ReaderApp"
fi

# Replace only this channel’s generated bundle after verification.
if [[ -e "$output/Markdown Viewer.app" ]]; then
    mv "$output/Markdown Viewer.app" "$staging/previous.app"
fi
mv "$app" "$output/"
echo "Built $PWD/$output/Markdown Viewer.app"
if [[ "$channel" == direct ]]; then
    mv "$staging/$archive" "$output/"
    echo "Archived $PWD/$output/$archive"
else
    echo "Sandbox rehearsal only. This ad-hoc app cannot be submitted."
fi
