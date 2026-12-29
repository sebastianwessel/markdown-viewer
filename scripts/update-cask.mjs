// The release job verifies the app's signature and architecture first.
// Print a candidate for review, leaving the published tap untouched.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { basename, resolve } from 'node:path';

const [, , version, archive] = process.argv;
assert(process.argv.length === 4, 'Usage: node scripts/update-cask.mjs VERSION build/MarkdownViewer-macOS-arm64.zip');
assert.equal(basename(archive), 'MarkdownViewer-macOS-arm64.zip');

assert.match(version, /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/, 'Expected major.minor.patch');
const template = readFileSync(new URL('../Packaging/Homebrew/markdown-viewer.rb.in', import.meta.url), 'utf8');

// Check the version inside the ZIP, even if a stale build had the expected filename.
const plist = execFileSync('unzip', ['-p', resolve(archive), 'Markdown Viewer.app/Contents/Info.plist']);
const embedded = execFileSync('python3', ['-c',
  'import plistlib, sys; info = plistlib.loads(sys.stdin.buffer.read()); print(info["CFBundleShortVersionString"], info["LSMinimumSystemVersion"])',
], { input: plist, encoding: 'utf8' });
assert.equal(embedded.trim(), version + " 26.0", 'The archived app version does not match the release');
const digest = createHash('sha256').update(readFileSync(archive)).digest('hex');
const mode = process.env.MD_RELEASE_SIGNING ?? 'AdHoc';
assert(['Signed', 'AdHoc'].includes(mode), 'Invalid release signing mode');
const warning = '    Unsigned: Apple has not verified this app. macOS may block it on first launch.\n    Before opening it, read https://support.apple.com/en-us/102445\n';
const cask = mode === 'AdHoc' ? template.replace('  caveats <<~EOS\n', '  caveats <<~EOS\n' + warning) : template;
process.stdout.write(cask.replace('@VERSION@', version).replace('@SHA256@', digest));
