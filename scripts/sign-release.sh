#!/bin/bash
# Only run in the main-only release-signing environment on a fresh macOS runner.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
: "${DEVELOPER_ID_P12_BASE64:?Missing Developer ID certificate and private key}"
: "${DEVELOPER_ID_PASSWORD:?Missing certificate password}"
: "${APPLE_TEAM_ID:?Missing Apple team}"
: "${NOTARY_KEY_BASE64:?Missing App Store Connect team key}"
: "${NOTARY_KEY_ID:?Missing App Store Connect key ID}"
: "${NOTARY_ISSUER_ID:?Missing App Store Connect issuer ID}"
[[ "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || exit 1
work="$(mktemp -d "${RUNNER_TEMP:?}/signing.XXXXXXXX")"
keychain="$work/release.keychain-db"
cleanup() {
    security delete-keychain "$keychain" >/dev/null 2>&1 || true
    rm -r -- "$work"
}
trap cleanup EXIT
password="$(openssl rand -hex 32)"
printf '%s' "$DEVELOPER_ID_P12_BASE64" | base64 -D > "$work/certificate.p12"
printf '%s' "$NOTARY_KEY_BASE64" | base64 -D > "$work/key.p8"
unset DEVELOPER_ID_P12_BASE64 NOTARY_KEY_BASE64
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$work/certificate.p12" -k "$keychain" -P "$DEVELOPER_ID_PASSWORD" -T /usr/bin/codesign
unset DEVELOPER_ID_PASSWORD
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
unset password
identity="$(security find-identity -v -p codesigning "$keychain" |
    awk -v team="($APPLE_TEAM_ID)" '/"Developer ID Application: / && index($0, team) { print $2 }')"
if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
    echo 'Expected exactly one valid Developer ID Application identity for this team.' >&2
    exit 1
fi
app="build/Markdown Viewer.app"
archive="build/MarkdownViewer-macOS-arm64.zip"
extension="$app/Contents/PlugIns/Markdown Preview.appex"
sign=(codesign --force --options runtime --timestamp --keychain "$keychain" --sign "$identity")
"${sign[@]}" "$app/Contents/MacOS/md-viewer"
"${sign[@]}" --entitlements Packaging/Preview.entitlements "$extension"
"${sign[@]}" "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --keepParent "$app" "$work/submission.zip"
auth=(--key "$work/key.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
xcrun notarytool submit "$work/submission.zip" --output-format json "${auth[@]}" > "$work/submission.json"
submission="$(jq -r '.id | strings' "$work/submission.json")"
if [[ ! "$submission" =~ ^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$ ]]; then
    echo 'Notarization did not return a valid submission ID.' >&2
    exit 1
fi
# Keep a reference for timeouts and rejections. Never upload the full log or credentials.
echo "Notarization submission $submission"
wait_status=0
xcrun notarytool wait "$submission" --timeout 30m --output-format json "${auth[@]}" > "$work/result.json" || wait_status=$?
jq -c '{id,status}' "$work/result.json"
if xcrun notarytool log "$submission" "$work/log.json" "${auth[@]}"; then
    jq -c '.issues[]? | {severity,code,architecture,path,message}' "$work/log.json"
    jq -e 'all(.issues[]?; .severity != "error")' "$work/log.json" >/dev/null
else
    echo "Could not retrieve Apple's log for $submission." >&2
    exit 1
fi
test "$wait_status" = 0
jq -e '.status == "Accepted"' "$work/result.json" >/dev/null
xcrun stapler staple "$app"
ditto -c -k --keepParent "$app" "$work/release.zip"
ditto -x -k "$work/release.zip" "$work/unpacked"
./scripts/check-bundle.py "$work/unpacked/Markdown Viewer.app" Signed --arch arm64
mv "$work/release.zip" "$archive"
printf '%s\n' "$submission" > build/notarization-id.txt
