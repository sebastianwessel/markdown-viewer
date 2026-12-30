#!/bin/bash
# Runs only the synthetic local study. No account, provider CLI or checkout required.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -m) != arm64 || $(sw_vers -productVersion | cut -d. -f1) -lt 27 ]]; then
    echo "Use an Apple silicon Mac running macOS 27 or later."
    exit 1
fi
if ! sdk=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null) || [[ ${sdk%%.*} -lt 27 ]]; then
    echo "This study needs the macOS 27 SDK. Install the matching Command Line Tools or Xcode and try again."
    exit 1
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
echo "Compiling the local study…"
xcrun swiftc -parse-as-library scripts/probe-apple-evidence.swift -o "$work/study"
if [[ ${1:-} == --check ]]; then
    PROBE_CHECK_ONLY=1 "$work/study" "$work"
    exit 0
fi
unset PROBE_CHECK_ONLY PROBE_REPLAY PROBE_INSTALLED_TRANSLATIONS
if [[ -f study-order.json ]]; then export PROBE_REPLAY="$PWD/study-order.json"; fi
if [[ ${1:-} == --translate ]]; then export PROBE_INSTALLED_TRANSLATIONS=1; fi
base=$PWD
if [[ -e .git ]]; then
    base=$PWD/build
    mkdir -p "$base"
fi
out=$(mktemp -d "$base/Apple-Results.XXXXXX")
mkdir "$out/answers"
{
    sw_vers -productVersion
    sysctl -n machdep.cpu.brand_string
    sysctl -n hw.memsize
    echo "SDK $sdk"
    xcrun swiftc -version
    "$work/study" "$out/answers"
} | tee "$out/run.txt"
(cd "$out" && zip -qrX "$out.zip" answers run.txt)
echo "Saved locally in $out.zip"
