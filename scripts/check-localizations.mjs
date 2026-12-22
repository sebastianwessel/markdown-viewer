// The two app editions, Quick Look and App Intents all consume these tables.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

const languages = ['en', 'de', 'fr', 'es', 'it', 'el', 'ar', 'ja', 'zh-Hans'];
const tables = directory => fs.readdirSync(directory).filter(name => name.endsWith('.strings')).sort();

function read(file) {
  const values = new Map();
  for (const [index, raw] of fs.readFileSync(file, 'utf8').split(/\r?\n/).entries()) {
    const line = raw.trim();
    if (!line || line.startsWith('//') || (line.startsWith('/*') && line.endsWith('*/'))) continue;
    const match = /^("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*");$/.exec(line);
    assert(match, `${file}:${index+1} expected a quoted key/value pair`);
    const key = JSON.parse(match[1]);
    const value = JSON.parse(match[2]);
    assert(!values.has(key) && value.trim(), `${file}:${index+1} duplicate or empty entry for ${key}`);
    values.set(key, value);
  }
  return values;
}

function tokens(text) {
  // Format arguments are positional by order. Also guard instructions that
  // produce machine-readable citations, and commands users are asked to run.
  return text.match(/%ld|%d|%@|%|\[\[cite:|brew upgrade --cask sebastianwessel\/tap\/markdown-viewer|gh auth login|git fetch origin/g) ?? [];
}

let keys = 0;
for (const target of ['ReaderApp', 'ReaderRendering']) {
  const root = path.join('Sources', target, 'Resources');
  const source = path.join(root, 'en.lproj');
  const files = tables(source);
  assert.deepEqual(fs.readdirSync(root).filter(n => n.endsWith('.lproj')).sort(),
    languages.map(l => l + '.lproj').sort(), root);
  for (const locale of languages.slice(1)) {
    const directory = path.join(root, locale + '.lproj');
    assert.deepEqual(tables(directory), files, directory);
  }
  for (const file of files) {
    const reference = read(path.join(source, file));
    keys += reference.size;
    for (const locale of languages.slice(1)) {
      const current = path.join(root, locale + '.lproj', file);
      const values = read(current);
      assert.deepEqual([...values.keys()].sort(), [...reference.keys()].sort(), current);
      for (const [key, text] of values) {
        assert.deepEqual(tokens(text), tokens(reference.get(key)), current + ' · ' + key);
        // The assistant parser uses these literal labels in every locale.
        if (file === 'AssistantOverview.strings' && key === 'instructions') {
          for (const tag of ['[risk]', '[conflict]', '[task]', '[decision]', '[question]', '[diagram]', '[fact]', '=>']) {
            assert(text.includes(tag), current + ' missing ' + tag);
          }
        }
        if (file === 'AssistantReply.strings' && key === 'propose') {
          for (const field of ['summary', 'changes', 'file', 'before', 'after', 'reason']) {
            assert(text.includes(field), current + ' missing ' + field);
          }
        }
      }
    }
  }
}
console.log(`Localization checks passed for ${keys} entries in ${languages.length} languages.`);
