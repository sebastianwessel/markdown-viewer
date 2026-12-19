#!/usr/bin/env python3
"""Require swift-format on added or changed Swift lines in a pull request.

Legacy formatting remains visible without forcing a whole-repository rewrite.
The base must be fetched before running this script.
"""
import re
import subprocess
import sys

if len(sys.argv) != 2:
    sys.exit('usage: lint-changed-swift.py BASE_COMMIT')
base = sys.argv[1]
diff = subprocess.run(
    ['git', 'diff', '--unified=0', '--no-ext-diff', f'{base}...HEAD', '--', '*.swift'],
    check=True, text=True, capture_output=True,
).stdout
changed = {}
path = None
for line in diff.splitlines():
    if line.startswith('+++ b/'):
        path = line[6:]
    elif line.startswith('+++ /dev/null'):
        path = None
    elif path:
        match = re.match(r'^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@', line)
        if match:
            start = int(match.group(1))
            count = int(match.group(2) or 1)
            if count:
                changed.setdefault(path, []).append((start, start + count - 1))

failed = False
for path, ranges in changed.items():
    args = ['xcrun', 'swift-format', 'lint', '--no-color-diagnostics']
    # Xcode 26 ships swift-format without --lines. Use UTF-8 byte offsets
    # supported by both generations, including for non-ASCII UI strings.
    offsets = [0]
    with open(path, 'rb') as source:
        for line in source:
            offsets.append(offsets[-1] + len(line))
    for first, last in ranges:
        args += ['--offsets', f'{offsets[first - 1]}:{offsets[last]}']
    result = subprocess.run(args + [path], text=True, capture_output=True)
    if result.returncode:
        sys.stderr.write(result.stderr)
        failed = True
        continue
    for diagnostic in result.stderr.splitlines():
        match = re.match(r'^(.+?):(\d+):(\d+): (?:warning|error):', diagnostic)
        if not match or any(a <= int(match.group(2)) <= b for a, b in ranges):
            print(diagnostic, file=sys.stderr)
            failed = True
if failed:
    sys.exit('Format the affected lines with swift-format before merging.')
print(f'Swift formatting passed for changed lines in {len(changed)} files.')
