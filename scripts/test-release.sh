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
export DISTRIBUTION="Unsigned — Apple has not verified this app" MODE="Test release"
step() {
    ruby -ryaml -e 'puts YAML.safe_load(File.read(".github/workflows/release.yml")).fetch("jobs").fetch(ARGV.first).fetch("steps").last.fetch("run")' "$1"
}
step resolve > "$work/resolve"
step publish > "$work/publish"
step install | sed "s@'/Applications/Markdown Viewer.app'@'Applications/Markdown Viewer.app'@" > "$work/install"
step signing-preflight > "$work/preflight"
ruby -ryaml -e '
  puts YAML.safe_load(File.read(".github/workflows/verify.yml")).dig("jobs", "verify", "steps", 0, "run")
' > "$work/gate"
ruby -ryaml -e '
  steps = YAML.safe_load(File.read(".github/workflows/release.yml")).dig("jobs", "homebrew", "steps")
  puts steps.find { |step| step["id"] == "downloads" }.fetch("run")
' > "$work/downloads"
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
    */commits/main) echo "${HEAD_FIXTURE:-$GITHUB_SHA}" ;;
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
DIRECT_RESULT=success STORE_RESULT=skipped STORE_ENABLED=false run gate
DIRECT_RESULT=success STORE_RESULT=success STORE_ENABLED=true run gate
DIRECT_RESULT=failure STORE_RESULT=skipped STORE_ENABLED=false reject gate
DIRECT_RESULT=success STORE_RESULT=skipped STORE_ENABLED=true reject gate
DIRECT_RESULT=success STORE_RESULT=failure STORE_ENABLED=true reject gate
DIRECT_RESULT=success STORE_RESULT=cancelled STORE_ENABLED=false reject gate
run resolve
grep -qx "tag=$RELEASE_TAG" output
grep -qx 'signing=AdHoc' output
: > output
DISTRIBUTION="Signed — requires Apple Developer ID" MODE="Publish release" run resolve
grep -qx 'signing=Signed' output
MODE=Publish reject resolve
DISTRIBUTION=AdHoc reject resolve
DISTRIBUTION='' reject resolve
GITHUB_REF=refs/heads/feature reject resolve
VERSION=0.4.0-beta reject resolve
VERSION=0.4.99 reject resolve
HEAD_FIXTURE=changed reject resolve
LATEST_FIXTURE="$RELEASE_TAG" reject resolve
TAGS_FIXTURE="[{\"ref\":\"refs/tags/$RELEASE_TAG\"}]" reject resolve
printf 'local test' > MarkdownViewer-macOS-arm64.zip
shasum -a 256 MarkdownViewer-macOS-arm64.zip > SHA256SUMS.txt
reject publish
cp "$RELEASE_FIXTURE_ROOT/docs/releases/$RELEASE_TAG.md" release-highlights.md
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
printf 'changed' >> MarkdownViewer-macOS-arm64.zip
reject publish
# Exercise the post-publication step with a disposable tap and bundle.
# Real Homebrew runs against the candidate in check-homebrew-upgrade.sh.
export EXPECTED_VERSION="$VERSION" GITHUB_STEP_SUMMARY="$work/summary"
mkdir -p tap/Casks 'Applications' 'source/Markdown Viewer.app/Contents'
cp "$RELEASE_FIXTURE_ROOT/Packaging/App-Info.plist" 'source/Markdown Viewer.app/Contents/Info.plist'
echo candidate > markdown-viewer.rb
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
cat >bin/codesign <<'COMMAND'
#!/bin/bash
[[ "$*" == '--verify --deep --strict Applications/Markdown Viewer.app' ]]
COMMAND
chmod +x bin/{brew,ditto,codesign}
run install
grep -Fq "Homebrew installed Markdown Viewer $VERSION" summary
reject install # Already installed
rm -r 'Applications/Markdown Viewer.app'
EXPECTED_VERSION=0.0.0 reject install
rm -r 'Applications/Markdown Viewer.app'
CHANGED_APP=yes reject install
rm -r 'Applications/Markdown Viewer.app'
echo stale > tap/Casks/markdown-viewer.rb
reject install
test ! -e 'Applications/Markdown Viewer.app'
echo 'Release, same-commit retry, public downloads and post-publication install checks passed.'
