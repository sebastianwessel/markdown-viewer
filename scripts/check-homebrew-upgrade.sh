#!/bin/bash
# Exercise the published cask and the as-yet unpublished ZIP with real Homebrew.
# Keep the Caskroom, application destination, trust store and cache disposable.
set -euo pipefail
cd "$(dirname "$0")/.."
previous="${1:?Supply the current published cask}"
archive=build/MarkdownViewer-macOS-arm64.zip
candidate=build/markdown-viewer.rb
version="$(plutil -extract CFBundleShortVersionString raw 'build/Markdown Viewer.app/Contents/Info.plist')"
node scripts/update-cask.mjs "$version" "$archive" | cmp - "$candidate"
node scripts/test-cask.mjs "$previous" "$version" "$archive" "$candidate"

prefix="$(mktemp -d "$PWD/build/brew.XXXXXXXX")"
trap 'rm -r -- "$prefix"' EXIT
prefix="$(cd "$prefix" && pwd -P)"
cask=sebastianwessel/tap/markdown-viewer
tap="$prefix/Library/Taps/sebastianwessel/homebrew-tap/Casks"
installed="$prefix/Applications/Markdown Viewer.app"
mkdir -p "$prefix"/{bin,Cellar,Caskroom,Applications} "$tap"
# Homebrew locates its prefix relative to the launcher. Reuse its installed
# library without linking the user's prefix, tap directory or application data.
repo="$(brew --repository)"
cp "$repo/bin/brew" "$prefix/bin/brew"
ln -s "$repo/Library/Homebrew" "$prefix/Library/Homebrew"
export PATH="$prefix/bin:$PATH" HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1
export HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1
export XDG_CONFIG_HOME="$prefix/config" HOMEBREW_CACHE="$prefix/cache" HOMEBREW_LOGS="$prefix/logs"
test "$(brew --prefix)" = "$prefix"
test "$(brew --repository)" = "$prefix"
test "$(brew --caskroom)" = "$prefix/Caskroom"
test "$(brew --cache)" = "$prefix/cache"

# Only load the validated casks. The first release transition also changes
# the minimum OS and adjusts the signing notice for the selected mode.
old="$(awk -F'"' '/^  version "/ {print $2}' "$previous")"
if [[ "$old" == 0.3.0 ]]; then
    cmp Tests/Homebrew/markdown-viewer-0.3.0.rb "$previous"
fi
cp "$previous" "$tap/markdown-viewer.rb"
if brew help trust >/dev/null 2>&1; then
    brew trust --cask "$cask"
fi
check_install() {
    test "$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")" = "$1"
    if [[ "$1" == "$version" ]]; then
        ./scripts/check-bundle.py "$installed" "${MD_RELEASE_SIGNING-AdHoc}" --arch arm64
        diff -qr "$prefix/verified/Markdown Viewer.app" "$installed"
    else
        codesign --verify --deep --strict "$installed"
    fi
    brew info --json=v2 --cask "$cask" | jq -e --arg version "$1" \
        '.casks[0] | .installed == $version and .version == $version and .outdated == false' >/dev/null
}
brew install --cask --appdir="$prefix/Applications" "$cask" </dev/null
check_install "$old"
cp "$candidate" "$tap/markdown-viewer.rb"
brew info --json=v2 --cask "$cask" | jq -e --arg old "$old" --arg new "$version" \
    '.casks[0] | .installed == $old and .version == $new and .outdated == true' >/dev/null
# Supply the exact candidate bytes at the cache path Homebrew computed from
# the future GitHub URL. Homebrew still verifies the cask SHA-256 on install.
cache="$(brew --cache --cask "$cask")"
[[ "$cache" == "$prefix/cache/downloads/"* && ! -e "$cache" ]] || exit 1
cp "$archive" "$cache"
ditto -x -k "$archive" "$prefix/verified"
brew upgrade --cask --appdir="$prefix/Applications" "$cask" </dev/null
check_install "$version"
brew uninstall --cask "$cask" </dev/null
test ! -e "$installed"
brew install --cask --appdir="$prefix/Applications" "$cask" </dev/null
check_install "$version"
echo "Homebrew upgrade $old to $version and fresh installation passed."
