// Validate the project-relative URLs used by GitHub Pages, without fetching the network.
import assert from 'node:assert/strict';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

const base = new URL('https://example.invalid/markdown-viewer/');
const pages = new Map();
for (const name of readdirSync('site').filter(name => name.endsWith('.html'))) {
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
  if (name === 'index.html' || name === 'guide.html') {
    assert.match(html, /<footer>[\s\S]*href="\.\/privacy\.html"/, name + ' needs a privacy link in its footer');
  }
  for (const [, ref] of html.matchAll(/\b(?:src|href)="([^"]+)"/g)) {
    check(new URL(ref, new URL(name, base)));
  }
  for (const [, view] of html.matchAll(/data-view="([a-z]+)"/g)) {
    for (const suffix of ['', '-dark']) check('./assets/' + view + suffix + '.webp');
  }
  // Screenshots are never destinations. Keep the unenhanced page usable if JS fails.
  assert.doesNotMatch(html, /<a\b[^>]*\bhref=["'][^"']*\.(?:webp|png|jpe?g)(?:[?#][^"']*)?["']/i,
    name + ' navigates away to an image');
  for (const match of html.matchAll(/<img\b[^>]*\bsrc="([^"]+\.webp)"[^>]*>/g)) {
    const [tag, source] = match;
    assert.match(tag, /\balt="[^"]+"/, source + ' needs descriptive alt text');
    const start = html.slice(0, match.index).trimEnd();
    assert.match(start, /(?:<button\b(?=[^>]*\bdata-zoom\b)(?=[^>]*\bdisabled\b)[^>]*>|<details class="variant">\s*<summary>[^<]+<\/summary>)$/,
      name + ' must keep ' + source + ' inline with a screenshot button or dark preview');
  }
}
const release = 'https://github.com/sebastianwessel/markdown-viewer/releases/latest';
const landing = pages.get('index.html').html;
const guide = pages.get('guide.html').html;
assert(landing.includes('href="' + release + '"'), 'The landing page must link to the current release');
for (const asset of ['MarkdownViewer-macOS-arm64.zip', 'SHA256SUMS.txt']) {
  const url = release + '/download/' + asset;
  assert(guide.includes('href="' + url + '"'), 'Missing latest release asset link: ' + asset);
}
const sections = guide.match(/<aside class="guide-nav">([\s\S]*?)<\/aside>/)?.[1];
assert(sections, 'Missing guide navigation');
for (const [, id] of sections.matchAll(/href="#([^"]+)"/g)) {
  assert(guide.includes('<section id="' + id + '"'), 'Guide search needs a section for ' + id);
}
const script = readFileSync('site/site.js', 'utf8');
const scenes = script.match(/const scenes = \[([\s\S]*?)\n  \];/)?.[1];
assert(scenes, 'Missing screenshot tour');
for (const [, scene] of scenes.matchAll(/\['([a-z-]+)',/g)) check('./assets/' + scene + '.webp');
const css = readFileSync('site/product.css', 'utf8');
for (const [, ref] of css.matchAll(/url\(([^)]+)\)/g)) check(ref);
console.log('Website links and preview assets passed.');
