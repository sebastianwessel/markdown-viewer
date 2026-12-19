// Run from the repository root. Reuse the pinned upstream Markdown parser and checks.
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { markdownLinks, markdownAnchors } from '../skills/spec-driven-workflow/scripts/lib/markdown.mjs';
import { scenarioRows } from '../skills/spec-driven-workflow/scripts/lib/slice.mjs';

const root = process.cwd();
const check = (...args) => execFileSync(process.execPath, args, { stdio: 'inherit' });
check('--check', 'site/site.js');
check('scripts/check-site.mjs');
check('skills/spec-driven-workflow/scripts/check_specs.mjs', 'specs');
check('skills/agent-skill-architect/scripts/check_skill.mjs', 'skills/readerview-change');

const scenarios = scenarioRows(path.resolve('specs'));
if (scenarios.size === 0) throw new Error('Missing acceptance scenarios in specs/acceptance.yaml');

for (const page of ['README.md', 'AGENTS.md', 'docs/reader-guide.md', 'skills/UPSTREAM.md']) {
  for (const { target } of markdownLinks(fs.readFileSync(page, 'utf8'))) {
    const [file, fragment] = target.split('#').map(decodeURIComponent);
    const resolved = file ? path.resolve(path.dirname(page), file) : path.resolve(page);
    if (!resolved.startsWith(root + path.sep) || !fs.existsSync(resolved)) {
      throw new Error(`${page}: missing or external project path ${target}`);
    }
    if (fragment && resolved.endsWith('.md') && markdownAnchors(fs.readFileSync(resolved, 'utf8')).get(fragment) !== 1) {
      throw new Error(`${page}: missing or ambiguous heading ${target}`);
    }
  }
}
console.log('Reader workflow checks passed.');
