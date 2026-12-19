#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
app="build/app-store/Markdown Viewer.app"
extension="$app/Contents/PlugIns/Markdown Preview.appex"
codesign --verify --deep --strict "$app"
python3 - "$app" "$extension" <<'PY'
from pathlib import Path
import plistlib
import subprocess
import sys

app, preview = map(Path, sys.argv[1:])

def check(condition, message):
    if not condition:
        raise SystemExit(message)

def plist(path):
    return plistlib.loads(path.read_bytes())

for bundle, suffix, exe, permission, manifest in [
    (app, "", "ReaderApp", "read-write", "PrivacyInfo"),
    (preview, ".Preview", "ReaderPreview", "read-only", "PreviewPrivacyInfo"),
]:
    contents = bundle / "Contents"
    info = plist(contents / "Info.plist")
    check(info["CFBundleIdentifier"] == "dev.sebastianwessel.MarkdownViewer.Store" + suffix,
          f"Wrong bundle identifier in {bundle}")
    for key in ["CFBundleShortVersionString", "CFBundleVersion", "LSMinimumSystemVersion"]:
        check(info[key] == plist(app / "Contents/Info.plist")[key], f"Inconsistent {key}")
    check(info["CFBundleExecutable"] == exe and [item.name for item in (contents / "MacOS").iterdir()] == [exe],
          f"Unexpected executables in {bundle}")
    signed = subprocess.check_output(["codesign", "-d", "--xml", "--entitlements", "-", str(bundle)],
                                     stderr=subprocess.DEVNULL)
    check(plistlib.loads(signed) == {"com.apple.security.app-sandbox": True,
          "com.apple.security.files.user-selected." + permission: True}, f"Unexpected entitlements in {bundle}")
    resources = contents / "Resources"
    privacy = plist(resources / "PrivacyInfo.xcprivacy")
    check(privacy == plist(Path("Packaging") / (manifest + ".xcprivacy")) and privacy["NSPrivacyTracking"] is False,
          f"Wrong privacy manifest in {bundle}")
    for lang in ["en", "de"]:
        check((resources / (lang + ".lproj") / "Localizable.strings").is_file(), f"Missing {lang} in {bundle}")
binary = (app / "Contents/MacOS/ReaderApp").read_bytes()
for marker in [b"AutomaticallyCheckForUpdates", b"/releases/latest", b"/opt/homebrew/bin/gh", b"--no-session-persistence", b"--ignore-user-config", b"CodexCLI.app"]:
    check(marker not in binary, f"Direct distribution code in sandboxed app: {marker!r}")
check(b"/privacy.html" in binary, "Missing Help menu privacy policy")
print("Verified sandboxed app and Quick Look extension, identities, sandbox permissions, manifests and channel boundaries.")
PY
