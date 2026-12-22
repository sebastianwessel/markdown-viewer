#!/bin/bash
# SwiftPM links the intent types into ReaderApp. This hand-built macOS bundle
# also needs the metadata Xcode normally generates for application targets.
set -euo pipefail

app="${1:?Pass the staged app bundle}"
binary="$app/Contents/MacOS/ReaderApp"
resources="$app/Contents/Resources"
info="$app/Contents/Info.plist"
identifier="$(plutil -extract CFBundleIdentifier raw "$info")"
minimum="$(plutil -extract LSMinimumSystemVersion raw "$info")"
architectures="$(lipo -archs "$binary")"
target="${architectures%% *}-apple-macosx$minimum"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
compiler="$(xcrun --sdk macosx --find swiftc)"
source="$PWD/Sources/ReaderApp/ReaderShortcuts.swift"
work="$(mktemp -d "$PWD/build/shortcuts.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Keep the intents in one self-contained file. Gathering its constants avoids
# depending on SwiftPM's private output paths, which vary with Xcode versions.
printf '["AppIntent"]\n' > "$work/protocols.json"
printf '%s\n' "$source" > "$work/sources"
printf '%s\n' "$work/ReaderShortcuts.swiftconstvalues" > "$work/constants"
"$compiler" -sdk "$sdk" -target "$target" -module-name ReaderApp -parse-as-library \
    -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$PWD/.build/module-cache}" \
    -Xfrontend -const-gather-protocols-file -Xfrontend "$work/protocols.json" \
    -emit-const-values-path "$work/ReaderShortcuts.swiftconstvalues" \
    -emit-object -o "$work/ReaderShortcuts.o" "$source"
xcrun appintentsmetadataprocessor \
    --toolchain-dir "${compiler%/usr/bin/swiftc}" --module-name ReaderApp --sdk-root "$sdk" \
    --xcode-version "$(xcodebuild -version | awk '/^Build version/{print $3}')" \
    --platform-family macOS --deployment-target "$minimum" --target-triple "$target" \
    --bundle-identifier "$identifier" --binary-file "$binary" --output "$resources" \
    --source-file-list "$work/sources" --swift-const-vals-list "$work/constants" \
    --compile-time-extraction --force

# The processor can exit successfully after skipping an extraction.
metadata="$resources/Metadata.appintents/extract.actionsdata"
titles=()
for intent in AskAboutDocumentIntent SummarizeDocumentIntent ShowOutlineIntent; do
    if [[ "$(plutil -extract "actions.$intent.identifier" raw "$metadata")" != "$intent" ]]; then
        echo "Missing Shortcuts action: $intent" >&2
        exit 1
    fi
    titles+=("$(plutil -extract "actions.$intent.title.key" raw "$metadata")")
done
for language in en de; do
    strings="$resources/$language.lproj/ReaderShortcuts.strings"
    plutil -lint "$strings"
    for title in "${titles[@]}"; do
        plutil -extract "$title" raw "$strings" >/dev/null
    done
done
