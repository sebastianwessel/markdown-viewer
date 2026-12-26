#!/usr/bin/env python3
"""Check line coverage of all first-party Swift sources in LLVM's merged profile.

Usage: check-coverage.py PROFILE TEST_BINARY [ADDITIONAL_BINARY ...]
Include every XCTest executable plus the app, CLI and preview binaries so that
unexecuted production targets appear in the denominator.
"""
import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources"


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
    return check_report(report)


def check_report(report: dict) -> int:
    files = {}
    for data in report.get("data", []):
        for item in data.get("files", []):
            path = Path(item["filename"]).resolve()
            if path.is_relative_to(SOURCES) and path.suffix == ".swift":
                lines = item["summary"]["lines"]
                count, covered = lines.get("count"), lines.get("covered")
                if (type(count) is not int or type(covered) is not int
                        or not 0 <= covered <= count or not path.is_file()):
                    print(f"Invalid production coverage mapping: {path}", file=sys.stderr)
                    return 2
                if path in files and files[path] != lines:
                    print(f"Conflicting production coverage mappings: {path}", file=sys.stderr)
                    return 2
                files[path] = lines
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
    if not covered:
        print("No executed production Swift lines in the merged profile", file=sys.stderr)
        return 2
    percent = 100.0 * covered / count
    for path, summary in sorted(files.items()):
        hits, lines = summary["covered"], summary["count"]
        fraction = f"{100 * hits / lines:6.2f}%" if lines else "    n/a"
        print(f"{hits:5d}/{lines:<5d} {fraction}  {path.relative_to(ROOT)}")
    result = f"First-party Swift line coverage: {covered}/{count} = {percent:.2f}% ({count - covered} uncovered)"
    print(result)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as output:
            print(result, file=output)
    return 0


if __name__ == "__main__":
    sys.exit(main())
