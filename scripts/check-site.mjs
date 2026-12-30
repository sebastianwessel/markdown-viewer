// Validate the project-relative URLs used by GitHub Pages, without fetching the network.
import assert from 'node:assert/strict';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

const base = new URL('https://sebastianwessel.github.io/markdown-viewer/');
// Check the intrinsic size reserved while each screenshot loads.
function screenshotSize(source) {
  const bytes = readFileSync(join('site', source));
  assert.equal(bytes.toString('ascii', 8, 12), 'WEBP', source);
  switch (bytes.toString('ascii', 12, 16)) {
    case 'VP8X':
      return [bytes.readUIntLE(24, 3) + 1, bytes.readUIntLE(27, 3) + 1];
    case 'VP8 ':
      return [bytes.readUInt16LE(26) & 0x3fff, bytes.readUInt16LE(28) & 0x3fff];
    case 'VP8L': {
      const size = bytes.readUInt32LE(21);
      return [(size & 0x3fff) + 1, ((size >>> 14) & 0x3fff) + 1];
    }
    default: assert.fail('Unexpected WebP format in ' + source);
  }
}

const pages = new Map();
for (const name of readdirSync('site').filter(name => name.endsWith('.html'))) {
  const html = readFileSync(join('site', name), 'utf8');
  const ids = [...html.matchAll(/\bid="([^"]+)"/g)].map(match => match[1]);
  assert.equal(new Set(ids).size, ids.length, name + ' has duplicate IDs');
  pages.set(name, { html, ids });
}

function check(ref) {
  const url = new URL(ref, base);
  if (url.origin === 'https://github.com') {
    // These pages and release notes are shipped alongside the linked examples.
    const project = url.pathname.match(/^\/sebastianwessel\/markdown-viewer\/(blob|tree)\/(?:main|v\d+\.\d+\.\d+)\/(.+)$/);
    if (project) {
      const file = statSync(decodeURIComponent(project[2]));
      assert(project[1] === 'tree' ? file.isDirectory() : file.isFile(), 'Missing GitHub target: ' + ref);
    }
  }
  if (url.origin !== base.origin) return;
  assert(url.pathname.startsWith(base.pathname), 'Outside the Pages project: ' + ref);
  const name = decodeURIComponent(url.pathname.slice(base.pathname.length)) || 'index.html';
  const file = statSync(join('site', name));
  assert(file.isFile() && file.size > 0, 'Missing content: ' + ref);
  if (url.hash) assert(pages.get(name)?.ids.includes(url.hash.slice(1)), 'Missing section: ' + ref);
}

const notes = readdirSync('docs/releases').filter(file => file.endsWith('.md')).map(file => join('docs/releases', file));
for (const file of ['README.md', 'docs/reader-guide.md', 'docs/releasing.md', ...notes]) {
  const markdown = readFileSync(file, 'utf8');
  for (const [, ref] of markdown.matchAll(/\]\((https:\/\/[^)\s]+)\)/g)) check(ref);
}

// Link preview crawlers read the original head without running site.js.
const previews = new Set();
const canonical = new Set();
function checkPreview(name, html) {
  const head = html.split('</head>')[0];
  const url = new URL(name === 'index.html' ? './' : name, base).href;
  assert.deepEqual([...head.matchAll(/<link rel="canonical" href="([^"]+)"/g)].map(m => m[1]), [url], name + ' canonical URL');
  canonical.add(url);
  assert.match(head, /<meta name="robots" content="index, follow, max-image-preview:large">/);
  assert.match(head, /<link rel="sitemap" type="application\/xml" href="\.\/sitemap.xml">/);
  const meta = new Map();
  for (const [, attribute, key, content] of head.matchAll(/<meta (property|name)="((?:og|twitter):[^"]+)" content="([^"]*)"/g)) {
    assert.equal(attribute, key.startsWith('og:') ? 'property' : 'name', name + ' ' + key);
    assert(!meta.has(key) && content.trim(), name + ' has duplicate or empty ' + key);
    meta.set(key, content);
  }
  assert.equal(meta.get('og:url'), url);
  assert.equal(meta.get('og:type'), 'website');
  assert.equal(meta.get('og:site_name'), 'Markdown Viewer');
  assert.equal(meta.get('og:locale'), 'en_US');
  assert.equal(meta.get('og:title'), head.match(/<title>([^<]+)<\/title>/)?.[1]);
  assert.equal(meta.get('og:description'), head.match(/<meta name="description" content="([^"]+)"/)?.[1]);
  assert.equal(meta.get('twitter:card'), 'summary_large_image');
  for (const key of ['title', 'description', 'image', 'image:alt']) {
    assert(meta.has('og:' + key), name + ' needs og:' + key);
    assert.equal(meta.get('twitter:' + key), meta.get('og:' + key), name + ' inconsistent ' + key);
  }
  const image = meta.get('og:image');
  assert.equal(meta.get('og:image:secure_url'), image);
  const page = JSON.parse(head.match(/<script type="application\/ld\+json">([\s\S]+?)<\/script>/)?.[1]);
  assert.equal(page['@context'], 'https://schema.org');
  assert.equal(page['@type'], 'WebPage');
  assert.equal(page.url, url);
  assert.equal(page.name, meta.get('og:title'));
  assert.equal(page.description, meta.get('og:description'));
  assert.equal(page.isPartOf.url, base.href);
  assert.equal(page.primaryImageOfPage.url, image);
  assert.equal(page.primaryImageOfPage.caption, meta.get('og:image:alt'));
  assert.equal(page.primaryImageOfPage.width, 1200);
  assert.equal(page.primaryImageOfPage.height, 630);
  if (name === 'index.html') {
    const app = page.mainEntity;
    assert.equal(app['@type'], 'SoftwareApplication');
    assert.equal(app.name, meta.get('og:site_name'));
    assert.equal(app.offers.price, 0);
    assert.equal(app.isAccessibleForFree, true);
    assert.equal(app.image, image);
    assert(html.includes('href="' + app.downloadUrl + '"'), 'Structured data must describe the visible download');
    for (const ref of [app.screenshot, app.installUrl, app.softwareHelp.url]) check(ref);
  }
  const asset = image.slice(base.href.length);
  assert(image.startsWith(base.href) && /^assets\/[\w-]+\.jpg$/.test(asset), name + ' needs a hosted JPEG');
  assert(!previews.has(image), name + ' needs its own preview image');
  previews.add(image);
  assert.equal(meta.get('og:image:type'), 'image/jpeg');
  assert.equal(meta.get('og:image:width'), '1200');
  assert.equal(meta.get('og:image:height'), '630');
  const bytes = readFileSync(join('site', asset));
  assert(bytes.readUInt16BE(0) === 0xffd8 && bytes.readUInt16BE(bytes.length - 2) === 0xffd9,
    'Missing JPEG start or end marker: ' + image);
  // A baseline JPEG frame stores the height and width as big-endian integers.
  const frame = bytes.indexOf(Buffer.from([0xff, 0xc0]));
  assert(frame > 0 && bytes.readUInt16BE(frame + 5) === 630 && bytes.readUInt16BE(frame + 7) === 1200,
    'Expected a 1200 × 630 baseline JPEG: ' + image);
}

for (const [name, {html}] of pages) {
  checkPreview(name, html);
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
    const dimensions = ['width', 'height'].map(key => Number(tag.match(new RegExp(key + '="([0-9]+)"'))?.[1]));
    assert.deepEqual(dimensions, screenshotSize(source), name + ' needs current dimensions for ' + source);
    assert.match(tag, /\balt="[^"]+"/, source + ' needs descriptive alt text');
    const start = html.slice(0, match.index).trimEnd();
    assert.match(start, /(?:<button\b(?=[^>]*\bdata-zoom\b)(?=[^>]*\bdisabled\b)[^>]*>|<details class="variant">\s*<summary>[^<]+<\/summary>)$/,
      name + ' must keep ' + source + ' inline with a screenshot button or dark preview');
  }
}
const sitemap = readFileSync('site/sitemap.xml', 'utf8');
assert.match(sitemap, /<urlset xmlns="http:\/\/www.sitemaps.org\/schemas\/sitemap\/0.9">/);
const locations = [...sitemap.matchAll(/<loc>([^<]+)<\/loc>/g)].map(m => m[1]);
assert.deepEqual(locations.sort(), [...canonical].sort(), 'List each canonical page once in the sitemap');
const release = 'https://github.com/sebastianwessel/markdown-viewer/releases/latest';
const landing = pages.get('index.html').html;
const guide = pages.get('guide.html').html;
const cask = 'sebastianwessel/tap/markdown-viewer';
for (const page of [landing, guide]) {
  assert(page.includes('<code>brew install --cask ' + cask + '</code>'), 'Offer the single-command Homebrew install');
  assert(!page.includes('sebastianwessel/markdown-viewer/markdown-viewer'), 'Remove the old project tap');
}
assert(guide.includes('<code>brew update\nbrew upgrade --cask ' + cask + '</code>'), 'Show the dedicated tap upgrade');
const editor = landing.match(/<section id="write"[\s\S]*?<\/section>/)?.[0];
assert(editor, 'Show the editor on the landing page');
assert.deepEqual([...editor.matchAll(/<button data-view="([^"]+)"[^>]*>([^<]+)<\/button>/g)]
  .map(([, image, label]) => [image, label]), [['editor', 'Live'], ['source', 'Source']],
  'Match the two editing modes in the app');
const writingGuide = guide.match(/<section id="write"[\s\S]*?<\/section>/)?.[0];
assert.match(writingGuide, /<strong>Save<\/strong>.*?<kbd>⌘S<\/kbd>/);
assert.doesNotMatch(writingGuide, /⇧⌘P/, 'The pull request shortcut does not preview an edit');
const download = release + '/download/MarkdownViewer-macOS-arm64.zip';
assert(landing.includes('href="' + download + '"'), 'Offer a direct download of the latest Apple silicon ZIP');
for (const [name, {html}] of pages) {
  assert.doesNotMatch(html, /\b(?:source preview|pre-?release|v\d+\.\d+|(?:Markdown Viewer|version|in|the|build) \d+\.\d+|\d+\.\d+ (?:features|preview))\b|\/releases\/(?:tag|download)\//i,
    name + ' should describe the current app without pinning a release');
}
for (const id of ['quick-start', 'install', 'homebrew', 'atlas', 'analysis', 'github-review', 'pull-requests', 'checkout', 'update-pull', 'create-pull', 'propose-file', 'assistant', 'write']) {
  assert(landing.includes('href="./guide.html#' + id + '"'), 'Missing landing page guide link for ' + id);
}
for (const asset of ['MarkdownViewer-macOS-arm64.zip', 'SHA256SUMS.txt']) {
  const url = release + '/download/' + asset;
  assert(guide.includes('href="' + url + '"'), 'Missing latest release asset link: ' + asset);
}
const sections = guide.match(/<aside class="guide-nav">([\s\S]*?)<\/aside>/)?.[1];
assert(sections, 'Missing guide navigation');
for (const [, id] of sections.matchAll(/href="#([^"]+)"/g)) {
  assert(guide.includes('<section id="' + id + '"'), 'Guide search needs a section for ' + id);
}
const movie = landing.match(/<dialog id="tour"[\s\S]*?<\/dialog>/)?.[0];
assert(movie, 'Missing the product film');
const title = movie.match(/id="tour-title">([^<]+)</)?.[1];
const duration = landing.match(/id="watch"[^>]*>.*?<span>(\d+:\d\d)<\/span>/)?.[1];
assert(title && duration && guide.includes(title + ' (' + duration + ')'),
  'Match the film title and running time to the guide transcript');
assert.match(movie, /<video\b[^>]*\bcontrols\b[^>]*\bplaysinline\b[^>]*preload="none"/);
assert.doesNotMatch(movie, /\bautoplay\b/);
const film = movie.match(/<source src="\.\/(assets\/[^"]+\.mp4)" type="video\/mp4"/)?.[1];
const trigger = landing.match(/<a\b(?=[^>]*\bid="watch")[^>]*>/)?.[0];
assert(film && trigger?.includes('href="./' + film + '"'),
  'The no-script link must match the film');
const media = readFileSync(join('site', film));
assert.equal(media.toString('ascii', 4, 8), 'ftyp', 'Expected an MP4 file');
assert(media.indexOf('moov') > 0 && media.indexOf('moov') < media.indexOf('mdat'),
  'Put playback metadata before the video so it can start promptly');
// Read the MP4 movie header so changing both labels cannot mask a stale film.
const header = media.indexOf('mvhd');
assert(header > 0 && header < media.indexOf('mdat'), 'Missing movie header');
const wide = media[header + 4] === 1;
const timescale = media.readUInt32BE(header + (wide ? 24 : 16));
const ticks = wide ? Number(media.readBigUInt64BE(header + 28)) : media.readUInt32BE(header + 20);
const seconds = ticks / timescale;
const [minutes, remainder] = duration.split(':').map(Number);
assert.equal(Math.round(seconds), 60 * minutes + remainder, 'Update the running time to match the video');
assert(movie.includes('<span>' + duration + '</span>'), 'Update the player header as well as the tour link');
const captions = movie.match(/<track kind="captions"[^>]+src="\.\/(assets\/[^"]+\.vtt)"/)?.[1];
assert(captions && readFileSync(join('site', captions), 'utf8').startsWith('WEBVTT\n'),
  'Provide English captions for the film');
assert(movie.includes('href="./guide.html#tour-transcript"'), 'Link to the film transcript');
const walkthrough = guide.match(/<video\b[\s\S]*?<\/video>/)?.[0];
assert(walkthrough?.includes('src="./' + film + '"') && walkthrough.includes('src="./' + captions + '"'),
  'Use the same film and caption track in the guide');
const poster = movie.match(/poster="\.\/(assets\/[^"]+\.webp)"/)?.[1];
assert(poster && walkthrough.includes('poster="./' + poster + '"'), 'Use the same poster in both players');
assert.deepEqual(screenshotSize(poster), [1920, 1080], 'Match the poster to the video frame');
const narration = guide.match(/<details id="tour-transcript">([\s\S]*?)<\/details>/)?.[1];
const words = text => text.replace(/\s+/g, ' ').trim();
const cues = readFileSync(join('site', captions), 'utf8').trim().split(/\n\n+/).slice(1);
const time = value => value.split(':').reduce((total, part) => total * 60 + Number(part), 0);
let lastEnd = 0;
const captionsByTime = cues.map(cue => {
  const [timing, ...lines] = cue.split('\n');
  const [start, end] = timing.split(' --> ').map(value => time(value.split(' ')[0]));
  const text = words(lines.join(' '));
  assert(text && start >= lastEnd && end > start && end <= seconds, 'Invalid caption at ' + timing);
  lastEnd = end;
  return {start, end, text};
});
const chapters = [...narration.matchAll(/<time datetime="PT([\d.]+)S">(\d+:\d\d)<\/time>.*?<br>(.*?)<\/p>/g)]
  .map(([, offset, label, paragraph]) => ({start: Number(offset), label, text: words(paragraph)}));
assert.equal(chapters[0]?.start, 0, 'Start the tour with a chapter at zero');
assert.equal(chapters.length, narration.match(/<br>/g)?.length, 'Give every transcript paragraph a timestamp');
for (const [index, chapter] of chapters.entries()) {
  const end = chapters[index + 1]?.start ?? seconds;
  assert.equal(time(chapter.label), Math.round(chapter.start), 'Chapter label does not match its position');
  const lines = captionsByTime.filter(cue => chapter.start <= cue.start && cue.start < end);
  assert(lines.length && lines.at(-1).end <= end, 'Empty chapter or cut-off speech at ' + chapter.label);
  assert.equal(lines.map(line => line.text).join(' '), chapter.text, 'Check chapter and captions at ' + chapter.label);
}
const css = readFileSync('site/product.css', 'utf8');
for (const [, ref] of css.matchAll(/url\(([^)]+)\)/g)) check(ref);
console.log('Website links and preview assets passed.');
