// Validate the project-relative URLs used by GitHub Pages, without fetching the network.
import assert from 'node:assert/strict';
import { readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

const base = new URL('https://example.invalid/markdown-viewer/');
const pages = new Map();
for (const name of ['index.html', 'guide.html']) {
  const html = readFileSync(join('site', name), 'utf8');
  const ids = [...html.matchAll(/\bid="([^"]+)"/g)].map(match => match[1]);
  assert.equal(new Set(ids).size, ids.length, name + ' has duplicate IDs');
  pages.set(name, { html, ids });
}

function check(ref) {
  const url = new URL(ref, base);
  if (url.origin !== base.origin) return;
  assert(url.pathname.startsWith(base.pathname), 'Outside the Pages project: ' + ref);
  const name = decodeURIComponent(url.pathname.slice(base.pathname.length)) || 'index.html';
  const file = statSync(join('site', name));
  assert(file.isFile() && file.size > 0, 'Missing content: ' + ref);
  if (url.hash) assert(pages.get(name)?.ids.includes(url.hash.slice(1)), 'Missing section: ' + ref);
}

for (const [name, {html}] of pages) {
  for (const [, ref] of html.matchAll(/\b(?:src|href)="([^"]+)"/g)) {
    check(new URL(ref, new URL(name, base)));
  }
  for (const [, view] of html.matchAll(/data-view="([a-z]+)"/g)) {
    for (const suffix of ['', '-dark']) check('./assets/' + view + suffix + '.webp');
  }
}
const css = readFileSync('site/product.css', 'utf8');
for (const [, ref] of css.matchAll(/url\(([^)]+)\)/g)) check(ref);
console.log('Website links and preview assets passed.');
