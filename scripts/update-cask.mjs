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

function components(value) {
  assert.match(value, /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/, 'Expected major.minor.patch');
  return value.split('.').map(BigInt);
}

const cask = readFileSync(new URL('../Casks/markdown-viewer.rb', import.meta.url), 'utf8');
const fields = /^  version "([^"]+)"\n  sha256 "[0-9a-f]{64}"$/m;
const previous = components(cask.match(fields)?.[1]);
const next = components(version);
const change = next.findIndex((component, index) => component !== previous[index]);
assert(change >= 0 && next[change] > previous[change], 'The release must be newer than the published cask');

// Check the version inside the ZIP, even if a stale build had the expected filename.
const plist = execFileSync('unzip', ['-p', resolve(archive), 'Markdown Viewer.app/Contents/Info.plist']);
const embedded = execFileSync('python3', ['-c',
  'import plistlib, sys; info = plistlib.loads(sys.stdin.buffer.read()); print(info["CFBundleShortVersionString"], info["LSMinimumSystemVersion"])',
], { input: plist, encoding: 'utf8' });
assert.equal(embedded.trim(), version + " 26.0", 'The archived app version does not match the release');
const digest = createHash('sha256').update(readFileSync(archive)).digest('hex');
// Advance the cask's OS requirement with the first 26+ release, never ahead of its ZIP.
process.stdout.write(cask.replace('depends_on macos: :sonoma', 'depends_on macos: :tahoe').replace(fields, `  version "${version}"\n  sha256 "${digest}"`));
