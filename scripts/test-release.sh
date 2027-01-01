#!/bin/bash
# Exercise the actual dispatch and publish steps with local fixtures only.
set -euo pipefail
cd "$(dirname "$0")/.."
export RELEASE_FIXTURE_ROOT=$PWD
work="$(mktemp -d)"
trap 'rm -r -- "$work"' EXIT
export GH_REPO=sebastianwessel/markdown-viewer GITHUB_REPOSITORY=sebastianwessel/markdown-viewer
export GITHUB_REF=refs/heads/main GITHUB_SHA=verified-commit GITHUB_OUTPUT="$work/output"
# Exercise the version offered by the dispatch form. The actual resolve step
# then checks it against both bundles and the matching release notes.
VERSION="$(ruby -ryaml -e '
  workflow = YAML.safe_load(File.read(".github/workflows/release.yml"))
  puts (workflow["on"] || workflow[true]).dig("workflow_dispatch", "inputs", "version", "default")
')"
export VERSION RELEASE_TAG="v$VERSION"
export DISTRIBUTION="Unsigned — Apple has not verified this app"
export MODE="Test release" APP_VERSION="$VERSION" APP_BUILD_NUMBER=42 GITHUB_RUN_NUMBER=42
step() {
    ruby -ryaml -e '
      steps = YAML.safe_load(File.read(".github/workflows/release.yml")).dig("jobs", ARGV.first, "steps")
      step = ARGV[1] ? steps.find { |item| item["id"] == ARGV[1] } : steps.last
      puts step.fetch("run")
    ' "$@"
}
step resolve > "$work/resolve"
step package receipt > "$work/receipt"
step publish > "$work/publish"
step install | sed "s@'/Applications/Markdown Viewer.app'@'Applications/Markdown Viewer.app'@" > "$work/install"
step signing-preflight > "$work/preflight"
step homebrew downloads > "$work/downloads"
cd "$work"
# Fail on any unrecognized request. Never pass a request through to the real CLI.
mkdir bin
export PATH="$work/bin:$PATH"
cat >bin/gh <<'COMMAND'
#!/bin/bash
set -euo pipefail
if [[ "$1" == release && "$2" == create ]]; then
    [[ "$3" == "$RELEASE_TAG" && "$4" == MarkdownViewer-macOS-arm64.zip && "$5" == SHA256SUMS.txt ]] || exit 1
    [[ "$*" == *" --verify-tag --latest "* && "$*" == *" --notes-file release-highlights.md" ]] || exit 1
    touch published
    exit 0
fi
[[ "$1" == api ]] || exit 1
case "$2" in
    */commits/main|*/commits/feature%2Fpreview) echo "${HEAD_FIXTURE:-$GITHUB_SHA}" ;;
    */contents/Packaging/*) base64 -i "$RELEASE_FIXTURE_ROOT/Packaging/$(basename "${2%%\?*}")" ;;
    */contents/docs/releases/*) wc -c < "$RELEASE_FIXTURE_ROOT/docs/releases/$RELEASE_TAG.md" ;;
    */releases/latest) echo "${LATEST_FIXTURE:-v0.3.0}" ;;
    */git/matching-refs/*) echo "${TAGS_FIXTURE:-[]}" ;;
    */git/refs)
        [[ "$*" == *"ref=refs/tags/$RELEASE_TAG -f sha=$GITHUB_SHA"* ]] || exit 1
        [[ -z "${EXISTING_TAG:-}" ]] ;;
    */git/ref/tags/*) echo "${EXISTING_TAG:?}" ;;
    *) exit 1 ;;
esac
COMMAND
chmod +x bin/gh
cat >bin/curl <<'COMMAND'
#!/bin/bash
set -euo pipefail
url="${!#}"
file="${url##*/}"
case "$url" in
    "https://github.com/$GITHUB_REPOSITORY/releases/download/$RELEASE_TAG/$file" | \
    "https://github.com/$GITHUB_REPOSITORY/releases/latest/download/$file") ;;
    *) exit 1 ;;
esac
if [[ "$url" == *"${STALE_ASSET:-never}" ]]; then
    echo stale
else
    cat "$file"
fi
COMMAND
chmod +x bin/curl
if ! command -v sha256sum >/dev/null; then
    printf '%s\n' '#!/bin/bash' 'exec shasum -a 256 "$@"' >bin/sha256sum
    chmod +x bin/sha256sum
fi
run() {
    bash -eu -o pipefail "$1" > log 2>&1 || { cat log >&2; return 1; }
}
reject() {
    if bash -eu -o pipefail "$1" > log 2>&1 || [[ -f published ]]; then
        echo "Expected $1 to reject this release" >&2
        exit 1
    fi
}
(
    export DEVELOPER_ID_P12_BASE64=test DEVELOPER_ID_PASSWORD=test APPLE_TEAM_ID=test
    export NOTARY_KEY_BASE64=test NOTARY_KEY_ID=test NOTARY_ISSUER_ID=test
    run preflight
    for name in DEVELOPER_ID_P12_BASE64 DEVELOPER_ID_PASSWORD APPLE_TEAM_ID NOTARY_KEY_BASE64 NOTARY_KEY_ID NOTARY_ISSUER_ID; do
        unset "$name"
        reject preflight
        export "$name=test"
    done
)
run resolve
grep -qx "tag=$RELEASE_TAG" output
: > output
MODE="Publish release" run resolve
grep -qx "tag=$RELEASE_TAG" output
grep -qx 'signing=AdHoc' output
: > output
DISTRIBUTION="Signed — requires Apple Developer ID" MODE="Publish release" run resolve
grep -qx 'signing=Signed' output
DISTRIBUTION=AdHoc reject resolve
DISTRIBUTION='' reject resolve
MODE=Publish reject resolve
GITHUB_REPOSITORY=other/project reject resolve
GITHUB_REF=refs/heads/feature/preview run resolve
GITHUB_REF=refs/heads/feature/preview HEAD_FIXTURE=changed reject resolve
GITHUB_REF=refs/heads/feature/preview MODE="Publish release" reject resolve
GITHUB_REF=refs/heads/feature/preview DISTRIBUTION="Signed — requires Apple Developer ID" reject resolve
GITHUB_REF=refs/tags/preview reject resolve
VERSION=0.4.0-beta reject resolve
VERSION=0.4.99 reject resolve
HEAD_FIXTURE=changed reject resolve
LATEST_FIXTURE="$RELEASE_TAG" reject resolve
TAGS_FIXTURE="[{\"ref\":\"refs/tags/$RELEASE_TAG\"}]" reject resolve
# Make a candidate, then test promotion against the receipt passed as a job output.
mkdir build
printf 'local test' > build/MarkdownViewer-macOS-arm64.zip
(cd build && shasum -a 256 MarkdownViewer-macOS-arm64.zip > SHA256SUMS.txt)
cp build/SHA256SUMS.txt build/unsigned-sha256.txt
make_candidate() {
    : > output
    run receipt
    EXPECTED_RECEIPT="$(sed -n 's/^sha256=//p' output)"
    export EXPECTED_RECEIPT
    cp build/{MarkdownViewer-macOS-arm64.zip,SHA256SUMS.txt,release-highlights.md,markdown-viewer.rb,candidate.json} .
}

export MD_RELEASE_SIGNING=AdHoc
echo 'notes without warning' > build/release-highlights.md
echo 'Unsigned: Apple has not verified this app.' > build/markdown-viewer.rb
reject receipt
echo 'Unsigned — Apple has not verified this app.' > build/release-highlights.md
echo stale > build/unsigned-sha256.txt
reject receipt
cp build/SHA256SUMS.txt build/unsigned-sha256.txt
echo missing-warning > build/markdown-viewer.rb
reject receipt
echo 'Unsigned: Apple has not verified this app.' > build/markdown-viewer.rb
MD_RELEASE_SIGNING=Unknown reject receipt
make_candidate
jq -e '.signing == "AdHoc" and .notarization == null' candidate.json >/dev/null
MD_RELEASE_SIGNING=Signed reject publish
run publish
mv published unsigned
EXISTING_TAG="$GITHUB_SHA" run publish
mv published unsigned-retried

export MD_RELEASE_SIGNING=Signed
echo 'Signed with an Apple Developer ID and notarized by Apple.' > build/release-highlights.md
echo candidate > build/markdown-viewer.rb
reject receipt
echo invalid > build/notarization-id.txt
reject receipt
echo '00000000-1111-2222-3333-444444444444' > build/notarization-id.txt
make_candidate
jq -e '.signing == "Signed" and .notarization == "00000000-1111-2222-3333-444444444444"' candidate.json >/dev/null
MD_RELEASE_SIGNING=AdHoc reject publish
EXPECTED_RECEIPT='' reject publish
GITHUB_RUN_NUMBER=43 reject publish
GITHUB_SHA=other-commit reject publish
RELEASE_TAG=v9.9.9 reject publish
for file in candidate.json SHA256SUMS.txt release-highlights.md markdown-viewer.rb; do
    echo stale >> "$file"
    reject publish
    cp "build/$file" .
done
echo changed >> MarkdownViewer-macOS-arm64.zip
shasum -a 256 MarkdownViewer-macOS-arm64.zip > SHA256SUMS.txt
reject publish
cp build/{MarkdownViewer-macOS-arm64.zip,SHA256SUMS.txt} .
HEAD_FIXTURE=changed reject publish
LATEST_FIXTURE=v100.0.0 reject publish
EXISTING_TAG=other reject publish
run publish
mv published first
EXISTING_TAG="$GITHUB_SHA" run publish
mv published retried
run downloads
for route in "download/$RELEASE_TAG" latest/download; do
    STALE_ASSET="$route/MarkdownViewer-macOS-arm64.zip" reject downloads
    STALE_ASSET="$route/SHA256SUMS.txt" reject downloads
done
# Exercise the post-publication step with a disposable tap and bundle.
# Real Homebrew runs against the candidate in check-homebrew-upgrade.sh.
export EXPECTED_VERSION="$VERSION" GITHUB_STEP_SUMMARY="$work/summary"
mkdir -p scripts tap/Casks 'Applications' 'source/Markdown Viewer.app/Contents'
cp "$RELEASE_FIXTURE_ROOT/Packaging/App-Info.plist" 'source/Markdown Viewer.app/Contents/Info.plist'
cp markdown-viewer.rb tap/Casks/
cat >bin/brew <<'COMMAND'
#!/bin/bash
set -eu
case "$*" in
    'tap sebastianwessel/tap') ;;
    '--repository sebastianwessel/tap') echo "$PWD/tap" ;;
    'install --cask sebastianwessel/tap/markdown-viewer')
        cp -R 'source/Markdown Viewer.app' Applications/
        if [[ -n "${CHANGED_APP:-}" ]]; then touch 'Applications/Markdown Viewer.app/extra'; fi ;;
    *) exit 1 ;;
esac
COMMAND
cat >bin/ditto <<'COMMAND'
#!/bin/bash
[[ "$*" == '-x -k MarkdownViewer-macOS-arm64.zip verified' ]] || exit 1
mkdir -p verified
cp -R 'source/Markdown Viewer.app' verified/
COMMAND
cat >scripts/check-bundle.py <<'COMMAND'
#!/bin/bash
[[ "$*" == "Applications/Markdown Viewer.app $MD_RELEASE_SIGNING --arch arm64" && -z "${INVALID_BUNDLE:-}" ]]
COMMAND
chmod +x bin/{brew,ditto} scripts/check-bundle.py
run install
grep -Fq "Homebrew installed Markdown Viewer $VERSION" summary
reject install # Already installed
rm -r 'Applications/Markdown Viewer.app'
MD_RELEASE_SIGNING=AdHoc run install
rm -r 'Applications/Markdown Viewer.app'
EXPECTED_VERSION=0.0.0 reject install
rm -r 'Applications/Markdown Viewer.app'
INVALID_BUNDLE=yes reject install
rm -r 'Applications/Markdown Viewer.app'
CHANGED_APP=yes reject install
rm -r 'Applications/Markdown Viewer.app'
echo stale > tap/Casks/markdown-viewer.rb
reject install
test ! -e 'Applications/Markdown Viewer.app'
echo 'Unsigned and signed candidates, same-commit retry, public downloads and post-publication install checks passed.'
