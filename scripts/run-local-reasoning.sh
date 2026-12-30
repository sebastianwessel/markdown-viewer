#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun swiftc -parse-as-library Sources/ReaderApp/{LocalEvidenceReasoner,LocalEvidenceRecovery,PassageFacts}.swift \
    scripts/benchmark-local-reasoning.swift -o "$work/study"
if [[ ${1:-} == --check || ${1:-} == --export ]]; then
    "$work/study" "$1"
    exit 0
fi
root="$PWD"
if [[ -e .git ]]; then
    root="$PWD/build"
    mkdir -p "$root"
fi
out=$(mktemp -d "$root/Apple-Results.XXXXXX")
mkdir "$out/answers"
{
    sw_vers -productVersion
    sysctl -n machdep.cpu.brand_string
    sysctl -n hw.memsize
    xcrun --sdk macosx --show-sdk-version
    xcrun swiftc -version
    "$work/study" "$out/answers"
} | tee "$out/run.txt"
(cd "$out" && zip -qrX "$out.zip" answers run.txt)
echo "Saved locally in $out.zip"
