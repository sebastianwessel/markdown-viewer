#!/usr/bin/env python3
"""Verify the assembled reader and its nested code at each distribution boundary."""

import argparse
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

PACKAGING = Path(__file__).resolve().parents[1] / "Packaging"
IDENTIFIER = "dev.sebastianwessel.MarkdownViewer"
LOCALES = ("en", "de", "fr", "es", "it", "el", "ar", "ja", "zh-Hans")
PREVIEW_PERMISSIONS = {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.files.user-selected.read-only": True,
}


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def output(*args):
    return subprocess.check_output(args, stderr=subprocess.STDOUT).decode()


def signature(target, mode, team, permissions):
    details = output("codesign", "-dvvv", target)
    require(re.search(r"^CodeDirectory .*flags=.*\bruntime\b", details, re.M),
            f"Missing hardened runtime in {target}")
    entitlements = subprocess.check_output(
        ["codesign", "-d", "--xml", "--entitlements", "-", target], stderr=subprocess.DEVNULL)
    require((plistlib.loads(entitlements) if entitlements else {}) == permissions,
            f"Unexpected entitlements in {target}")
    if mode == "AdHoc":
        require("Signature=adhoc" in details.splitlines() and "TeamIdentifier=not set" in details.splitlines(),
                f"Expected an ad hoc signature on {target}")
        return None

    actual = re.search(r"^TeamIdentifier=([A-Z0-9]{10})$", details, re.M)
    require(actual and (team is None or actual[1] == team), f"Wrong Developer ID team for {target}")
    require(re.search(r"^Timestamp=.+$", details, re.M), f"Missing secure timestamp on {target}")
    # Require a genuine Developer ID Application certificate, including on the nested CLI.
    rule = ('anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists '
            'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists '
            f'and certificate leaf[subject.OU] = "{actual[1]}"')
    subprocess.run(["codesign", "--verify", "--strict", "-R=" + rule, target], check=True)
    return actual[1]


def verify_resources(bundle, preview):
    resources = bundle / "Contents/Resources"
    privacy = plistlib.loads((resources / "PrivacyInfo.xcprivacy").read_bytes())
    manifest = PACKAGING / ("PreviewPrivacyInfo.xcprivacy" if preview else "PrivacyInfo.xcprivacy")
    require(privacy == plistlib.loads(manifest.read_bytes()) and privacy["NSPrivacyTracking"] is False
            and not privacy["NSPrivacyTrackingDomains"] and not privacy["NSPrivacyCollectedDataTypes"],
            f"Unexpected privacy manifest in {bundle}")
    reasons = {item["NSPrivacyAccessedAPIType"]: set(item["NSPrivacyAccessedAPITypeReasons"])
               for item in privacy["NSPrivacyAccessedAPITypes"]}
    required = {"NSPrivacyAccessedAPICategoryFileTimestamp": {"3B52.1"}}
    if not preview:
        required["NSPrivacyAccessedAPICategoryFileTimestamp"].add("C617.1")
        required["NSPrivacyAccessedAPICategoryUserDefaults"] = {"CA92.1"}
    require(reasons == required, f"Unexpected required-reason API declarations in {bundle}")
    for license_path in (PACKAGING / "Licenses").iterdir():
        require((resources / "Licenses" / license_path.name).read_bytes() == license_path.read_bytes(),
                f"Incorrect {license_path.name} in {bundle}")
    tables = ["Localizable", "Mermaid"]
    if not preview:
        tables.extend(["ReaderShortcuts", "ProblemReporter", "OpenCode", "Update", "ReleaseDownload"])
        require((resources / "Metadata.appintents/extract.actionsdata").is_file(), "Missing Shortcuts metadata")
    for language in LOCALES:
        for table in tables:
            path = resources / (language + ".lproj") / (table + ".strings")
            require(path.is_file(), f"Missing localization {path}")


def verify_layout(app, preview, host, cli, renderer):
    require(app.is_dir() and not app.is_symlink(), f"Expected an app directory at {app}")
    for folder, expected in [(host.parent, {host, cli}), (renderer.parent, {renderer}), (preview.parent, {preview})]:
        require(set(folder.iterdir()) == expected, f"Unexpected contents of {folder}")
    executables = set()
    for path in app.rglob("*"):
        require(not path.is_symlink(), f"Unexpected symlink in app: {path}")
        require(not path.name.lower().startswith("atlas"), f"Unexpected example resource: {path}")
        if path.is_file() and path.stat().st_mode & 0o111:
            executables.add(path)
    require(executables == {host, renderer, cli}, f"Unexpected executable set in {app}: {executables}")


def verify_metadata(app, preview, host, renderer):
    version = plistlib.loads((PACKAGING / "App-Info.plist").read_bytes())["CFBundleShortVersionString"]
    require(re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", version)
            and os.getenv("APP_VERSION", version) == version, "Unexpected release version")
    build = os.getenv("APP_BUILD_NUMBER")
    for bundle, identifier, main in [(app, IDENTIFIER, host), (preview, IDENTIFIER + ".Preview", renderer)]:
        info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        build = build or info["CFBundleVersion"]
        require(info["CFBundleIdentifier"] == identifier and info["CFBundleExecutable"] == main.name,
                f"Unexpected bundle identity in {bundle}")
        require(isinstance(build, str) and re.fullmatch(r"[1-9][0-9]*", build)
                and info["CFBundleShortVersionString"] == version and info["CFBundleVersion"] == build
                and info["LSMinimumSystemVersion"] == "26.0", f"Unexpected version in {bundle}")
        verify_resources(bundle, bundle == preview)
    return version, build


def verify_linkage(host, renderer, cli, arch, sdk):
    arch = arch or output("lipo", "-archs", host).strip()
    for binary in (host, renderer, cli):
        require(output("lipo", "-archs", binary).strip() == arch, f"Expected {arch} in {binary}")
        load = output("xcrun", "vtool", "-show-build", binary)
        if not sdk:
            match = re.search(r"^\s*sdk\s+(\S+)", load, re.M)
            require(match, f"Missing SDK in {binary}")
            sdk = match[1]
        for field, value in [("platform", "MACOS"), ("minos", "26.0"), ("sdk", sdk)]:
            require(re.findall(rf"^\s*{field}\s+(\S+)", load, re.M) == [value] * len(arch.split()),
                    f"Expected {field} {value} in {binary}")
    imports = output("xcrun", "nm", "-u", renderer)
    require("NSTask" not in imports and "_posix_spawn" not in imports, "Tool invocation in Finder preview")
    require(b"/privacy.html" in host.read_bytes(), "Missing Help menu privacy policy")


def verify(args):
    app = args.bundle
    preview = app / "Contents/PlugIns/Markdown Preview.appex"
    cli = app / "Contents/MacOS/md-viewer"
    host = app / "Contents/MacOS/ReaderApp"
    renderer = preview / "Contents/MacOS/ReaderPreview"
    verify_layout(app, preview, host, cli, renderer)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    team = signature(app, args.mode, os.getenv("APPLE_TEAM_ID"), {})
    signature(preview, args.mode, team, PREVIEW_PERMISSIONS)
    signature(cli, args.mode, team, {})
    version, build = verify_metadata(app, preview, host, renderer)
    verify_linkage(host, renderer, cli, args.arch, args.sdk)
    if args.mode == "Signed":
        subprocess.run(["xcrun", "stapler", "validate", app], check=True)
        subprocess.run(["spctl", "--assess", "--type", "execute", "--verbose=2", app], check=True)
        subprocess.run(["syspolicy_check", "distribution", app], check=True)
    print(f"Verified {args.mode} Markdown Viewer {version} ({build}), CLI and sandboxed Quick Look extension.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path)
    parser.add_argument("mode", choices=["AdHoc", "Signed"])
    parser.add_argument("--arch", help="Require a particular architecture for release downloads")
    parser.add_argument("--sdk", help="Check all deployment targets and SDK versions against the build runner")
    try:
        verify(parser.parse_args())
    except subprocess.CalledProcessError as error:
        if error.output:
            sys.stderr.buffer.write(error.output)
        sys.exit(f"Verification failed: {error.cmd[0]}")
    except (OSError, KeyError, plistlib.InvalidFileException) as error:
        sys.exit(f"Invalid app bundle: {error}")
