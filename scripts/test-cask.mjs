// Run the same transition as the release job, without credentials or network access.
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const mode = process.env.MD_RELEASE_SIGNING ?? 'AdHoc';
const template = readFileSync('Packaging/Homebrew/markdown-viewer.rb.in', 'utf8');
assert(template.includes('url "https://github.com/sebastianwessel/markdown-viewer/releases/download/v#{version}/MarkdownViewer-macOS-arm64.zip"'));
assert(template.includes('depends_on macos: :tahoe'));
assert(template.includes('depends_on arch: :arm64'));
assert(template.includes('app "Markdown Viewer.app"'));
assert(template.includes('brew upgrade --cask sebastianwessel/tap/markdown-viewer'));
const job = JSON.parse(execFileSync('ruby', ['-ryaml', '-rjson', '-e',
  'puts JSON.generate(YAML.safe_load(File.read(ARGV[0])).fetch("jobs").fetch("homebrew"))',
  '.github/workflows/release.yml'], { encoding: 'utf8' }));
assert.equal(job.environment, 'homebrew');
assert(job.needs.includes('publish'));
const validation = job.steps.find(step => step.id === 'cask').run;
assert.equal(job.steps.at(-1).if, "steps.cask.outputs.changed == 'true'");

const directory = mkdtempSync(join(tmpdir(), 'markdown-viewer-cask-'));
try {
  const plist = 'Markdown Viewer.app/Contents/Info.plist';
  const archive = join(directory, 'MarkdownViewer-macOS-arm64.zip');
  mkdirSync(join(directory, 'Markdown Viewer.app/Contents'), { recursive: true });
  function pack(minimum) {
    writeFileSync(join(directory, plist), `<plist version="1.0"><dict>
      <key>LSMinimumSystemVersion</key><string>${minimum}</string>
      <key>CFBundleShortVersionString</key><string>1.0.0</string>
    </dict></plist>`);
    execFileSync('zip', ['-q', archive, plist], { cwd: directory });
  }
  pack('26.0');
  const sha = createHash('sha256').update(readFileSync(archive)).digest('hex');
  const command = 'scripts/update-cask.mjs';
  const candidate = execFileSync(process.execPath, [command, '1.0.0', archive], { encoding: 'utf8' });
  const warning = '    Unsigned: Apple has not verified this app. macOS may block it on first launch.\n    Before opening it, read https://support.apple.com/en-us/102445\n';
  const expectedTemplate = mode === 'AdHoc'
    ? template.replace('  caveats <<~EOS\n', '  caveats <<~EOS\n' + warning)
    : template;
  assert.equal(candidate, expectedTemplate.replace('@VERSION@', '1.0.0').replace('@SHA256@', sha));
  execFileSync('ruby', ['-c'], { input: candidate });

  const published = join(directory, 'tap/Casks/markdown-viewer.rb');
  const output = join(directory, 'output');
  mkdirSync(join(directory, 'tap/Casks'), { recursive: true });
  function transition(before, proposed, outcome, version = '1.0.0') {
    writeFileSync(published, before);
    writeFileSync(join(directory, 'markdown-viewer.rb'), proposed);
    writeFileSync(output, '');
    const result = spawnSync('bash', ['--noprofile', '--norc', '-c', validation], {
      cwd: directory, encoding: 'utf8',
      env: { PATH: process.env.PATH, RELEASE_TAG: 'v' + version, GITHUB_OUTPUT: output, MD_RELEASE_SIGNING: mode },
    });
    assert.equal(result.status, outcome === 'reject' ? 1 : 0, result.stderr);
    assert.equal(readFileSync(output, 'utf8'), outcome === 'publish' ? 'changed=true\n' : '');
    assert.equal(readFileSync(published, 'utf8'), outcome === 'publish' ? proposed : before);
  }
  const old = candidate.replace(sha, 'a'.repeat(64));
  // Published tap commit ace70b6. Keep the fixture independent of the release template.
  const sonoma = readFileSync('Tests/Homebrew/markdown-viewer-0.3.0.rb', 'utf8');
  transition(sonoma, candidate, 'publish');
  transition(sonoma.replace('0.3.0', '0.9.9').replace(':sonoma', ':tahoe'), candidate, 'publish');
  transition(old.replace('1.0.0', '0.9.9'), candidate, 'publish');
  if (mode === 'AdHoc') {
    transition(old.replace('1.0.0', '0.9.9').replace(warning, ''), candidate, 'publish');
    transition(sonoma, candidate.replace(warning, ''), 'reject');
    transition(sonoma, candidate.replace('https://support.apple.com/en-us/102445', 'https://other.example'), 'reject');
  } else {
    transition(old.replace('1.0.0', '0.9.9').replace('  caveats <<~EOS\n', '  caveats <<~EOS\n' + warning), candidate, 'publish');
    transition(sonoma, candidate.replace('  caveats <<~EOS\n', '  caveats <<~EOS\n' + warning), 'reject');
  }
  transition(candidate, candidate, 'retry');
  transition(old, candidate, 'reject');
  transition(old.replace('1.0.0', '1.0.1'), candidate, 'reject');
  transition(sonoma, old, 'reject');
  transition(sonoma, candidate.replace(':tahoe', ':sonoma'), 'reject');
  transition(sonoma, candidate.replace('github.com', 'other.example'), 'reject');
  transition(sonoma, candidate + 'unexpected\n', 'reject');

  function rejects(version, path, reason) {
    const result = spawnSync(process.execPath, [command, version, path], { encoding: 'utf8' });
    assert.notEqual(result.status, 0);
    assert.equal(result.stdout, '');
    assert.match(result.stderr, reason);
  }
  for (const invalid of ['v1.0.0', '01.0.0', '1.0.0-beta.1', '1.0.0"\n']) {
    rejects(invalid, archive, /major.minor.patch/);
  }
  const invalidMode = spawnSync(process.execPath, [command, '1.0.0', archive], {
    encoding: 'utf8', env: { ...process.env, MD_RELEASE_SIGNING: 'Unknown' },
  });
  assert.notEqual(invalidMode.status, 0);
  assert.equal(invalidMode.stdout, '');
  assert.match(invalidMode.stderr, /Invalid release signing mode/);
  rejects('1.0.1', archive, /archived app version/);
  rejects('1.0.0', 'MarkdownViewer-macOS-x86_64.zip', /MarkdownViewer-macOS-arm64.zip/);
  pack('14.0');
  rejects('1.0.0', archive, /archived app version/);
  writeFileSync(archive, 'invalid ZIP');
  rejects('1.0.0', archive, /unzip/);

  if (process.argv.length > 2) {
    // Rehearse the same restricted edit against the real tap before publication.
    const [current, version, zip, generated] = process.argv.slice(2);
    writeFileSync(archive, readFileSync(zip));
    transition(readFileSync(current, 'utf8'), readFileSync(generated, 'utf8'), 'publish', version);
  }
} finally {
  rmSync(directory, { recursive: true, force: true });
}
console.log('Homebrew cask checks passed.');
