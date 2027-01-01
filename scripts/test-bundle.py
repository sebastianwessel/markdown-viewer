#!/usr/bin/env python3
"""Re-sign disposable variants to test policy beyond a valid code signature."""

import os
from pathlib import Path
import plistlib
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "build/Markdown Viewer.app"
CHECK = ROOT / "scripts/check-bundle.py"


def reject(app, reason, mode="AdHoc", **variables):
    result = subprocess.run([CHECK, app, mode], env={**os.environ, **variables},
                            capture_output=True, text=True)
    if not result.returncode or reason not in result.stderr:
        raise SystemExit(f"Expected rejection for {reason}. Got {result.stdout} {result.stderr}")


def sign(target, *options):
    subprocess.run(["codesign", "--force", "--sign", "-", *options, target], check=True)


subprocess.run([CHECK, SOURCE, "AdHoc"], check=True)
reject(SOURCE, "Wrong Developer ID team", mode="Signed")
reject(SOURCE, "Unexpected release version", APP_VERSION="invalid")
reject(SOURCE, "Unexpected version", APP_BUILD_NUMBER="0")

with TemporaryDirectory() as work:
    app = Path(work) / SOURCE.name
    subprocess.run(["ditto", SOURCE, app], check=True)
    unexpected = app / "Contents/Resources/other-tool"
    unexpected.touch(mode=0o755)
    reject(app, "Unexpected executable set")
    unexpected.unlink()

    cli = app / "Contents/MacOS/md-viewer"
    sign(cli)
    sign(app, "--options", "runtime")
    reject(app, "Missing hardened runtime")
    sign(cli, "--options", "runtime")

    extension = app / "Contents/PlugIns/Markdown Preview.appex"
    permissions = plistlib.loads((ROOT / "Packaging/Preview.entitlements").read_bytes())
    permissions["com.apple.security.network.client"] = True
    altered = Path(work) / "preview.entitlements"
    altered.write_bytes(plistlib.dumps(permissions))
    sign(extension, "--options", "runtime", "--entitlements", altered)
    sign(app, "--options", "runtime")
    reject(app, "Unexpected entitlements")

    sign(extension, "--options", "runtime", "--entitlements", ROOT / "Packaging/Preview.entitlements")
    sign(app, "--options", "runtime", "--entitlements", altered)
    reject(app, "Unexpected entitlements")

print("Bundle integrity regression checks passed.")
