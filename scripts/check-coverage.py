#!/usr/bin/env python3
"""Check line coverage of all first-party Swift sources in LLVM's merged profile.

Usage: check-coverage.py PROFILE TEST_BINARY [ADDITIONAL_BINARY ...]
Include every XCTest executable plus the app, CLI and preview binaries so that
unexecuted production targets appear in the denominator.
"""
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources"
THRESHOLD = 80.0


def main() -> int:
    if len(sys.argv) < 4:
        print(__doc__, file=sys.stderr)
        return 2
    profile, binary, *objects = sys.argv[1:]
    command = ["xcrun", "llvm-cov", "export", binary, f"-instr-profile={profile}"]
    for obj in objects:
        command.extend(["-object", obj])
    try:
        report = json.loads(subprocess.check_output(command))
    except (subprocess.CalledProcessError, json.JSONDecodeError) as error:
        print(f"Could not read coverage: {error}", file=sys.stderr)
        return 2
    files = {}
    for data in report.get("data", []):
        for item in data.get("files", []):
            path = Path(item["filename"]).resolve()
            if path.is_relative_to(SOURCES) and path.suffix == ".swift":
                files[path] = item["summary"]["lines"]
    missing = []
    for path in SOURCES.rglob("*.swift"):
        # SwiftPM requires a comment-only extension entry-point file. It has no
        # executable lines and cannot have a coverage mapping.
        text = path.read_text(encoding="utf-8")
        if path.resolve() not in files and any(
            line.strip() and not line.strip().startswith("//")
            for line in text.splitlines()
        ):
            missing.append(path.relative_to(ROOT))
    if missing:
        print("Production Swift files missing from the coverage mapping:", file=sys.stderr)
        for path in sorted(missing):
            print(f"  {path}", file=sys.stderr)
        return 2
    covered = sum(item["covered"] for item in files.values())
    count = sum(item["count"] for item in files.values())
    if not count:
        print("No production Swift lines in coverage report", file=sys.stderr)
        return 2
    percent = 100.0 * covered / count
    for path, summary in sorted(files.items()):
        print(f"{summary['covered']:5d}/{summary['count']:<5d} {summary['percent']:6.2f}%  {path.relative_to(ROOT)}")
    print(f"Total first-party Swift line coverage: {covered}/{count} = {percent:.2f}% (required {THRESHOLD:.2f}%)")
    return 0 if percent >= THRESHOLD else 1


if __name__ == "__main__":
    sys.exit(main())
