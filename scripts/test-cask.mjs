// Test the release command offline without installing a tap or modifying the app.
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const source = readFileSync('Casks/markdown-viewer.rb', 'utf8');
const current = source.match(/^  version "([^"]+)"$/m)[1];
const major = BigInt(current.split('.')[0]) + 1n;
const next = `${major}.0.0`;
assert(source.includes('url "https://github.com/sebastianwessel/markdown-viewer/releases/download/v#{version}/MarkdownViewer-macOS-arm64.zip"'));
assert.match(source, /depends_on macos: :(sonoma|tahoe)/);
assert(source.includes('depends_on arch: :arm64'));
assert(source.includes('app "Markdown Viewer.app"'));

const directory = mkdtempSync(join(tmpdir(), 'markdown-viewer-cask-'));
try {
  const plist = 'Markdown Viewer.app/Contents/Info.plist';
  const archive = join(directory, 'MarkdownViewer-macOS-arm64.zip');
  mkdirSync(join(directory, 'Markdown Viewer.app/Contents'), { recursive: true });
  writeFileSync(join(directory, plist), `<plist version="1.0"><dict>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>CFBundleShortVersionString</key><string>${next}</string>
  </dict></plist>`);
  execFileSync('zip', ['-q', archive, plist], { cwd: directory });
  const sha = createHash('sha256').update(readFileSync(archive)).digest('hex');
  const command = 'scripts/update-cask.mjs';
  const candidate = execFileSync(process.execPath, [command, next, archive], { encoding: 'utf8' });
  assert.equal(candidate, source.replace(`version "${current}"`, `version "${next}"`)
    .replace(':sonoma', ':tahoe')
    .replace(/sha256 "[0-9a-f]{64}"/, `sha256 "${sha}"`));
  execFileSync('ruby', ['-c'], { input: candidate });

  function rejects(version, path, reason) {
    const result = spawnSync(process.execPath, [command, version, path], { encoding: 'utf8' });
    assert.notEqual(result.status, 0);
    assert.equal(result.stdout, '');
    assert.match(result.stderr, reason);
  }
  for (const invalid of ['v1.0.0', '01.0.0', '1.0.0-beta.1', '1.0.0"\n']) {
    rejects(invalid, archive, /major.minor.patch/);
  }
  for (const stale of ['0.0.0', current]) rejects(stale, archive, /must be newer/);
  rejects(`${major}.0.1`, archive, /archived app version/);
  rejects(next, 'MarkdownViewer-macOS-x86_64.zip', /MarkdownViewer-macOS-arm64.zip/);
  writeFileSync(archive, 'invalid ZIP');
  rejects(next, archive, /unzip/);
} finally {
  rmSync(directory, { recursive: true, force: true });
}
console.log('Homebrew cask checks passed.');
