// Run from anywhere. No network, subprocesses, provider, or implicit transcript reads.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const read = path => readFileSync(new URL(path, import.meta.url), 'utf8');
const atlas = path => read('../../Examples/Atlas/' + path);
const before = read('Before/rollout.md').split('\n');
const after = atlas('operations/rollout.md').split('\n');

const prompt = `Compare the two versions of Atlas rollout. Return one JSON object with the following fields.
Use numbers for timers (seconds), thresholds (percent points), and streaks (minutes).
oldTimer, newTimer, oldThreshold, newThreshold, oldStreak, newStreak, destination (region code),
keepNewIndex (boolean), evidence (array of the four changed lines, exactly as written, without diff prefixes).
Preserve Markdown punctuation in each evidence string. Do not invent missing facts.`;

// Pin the two revisions independently. A newly changed line must not silently
// become the key, even if a model simply repeats it.
const expected = {
  oldTimer: 15, newTimer: 30, oldThreshold: 5, newThreshold: 2,
  oldStreak: 10, newStreak: 5, destination: 'us-east', keepNewIndex: true,
  evidence: [before[19], after[19], before[46], after[46]]
};
assert.deepEqual(before.map((line, i) => line === after[i] ? 0 : i + 1).filter(Boolean), [20, 47]);
assert.equal(before.length, after.length);
assert.deepEqual(expected.evidence, [
  'export ATLAS_TIMEOUT=15', 'export ATLAS_TIMEOUT=30',
  'If the error rate exceeds **5% for ten consecutive minutes**, route traffic back to **us-east**. Keep the new index for diagnosis.',
  'If the error rate exceeds **2% for five consecutive minutes**, route traffic back to **us-east**. Keep the new index for diagnosis.'
]);

for (const [file, old, updated] of [
  ['architecture/indexing.md', before[19], after[19]],
  ['releases/2.4.md', before[46], after[46]]
]) {
  const draft = atlas(file);
  assert.equal(draft.split(old).length, 2);
  assert.equal(read('Fixed/' + file), draft.replace(old, updated));
}

function score(answer) {
  const errors = [];
  let facts = 0;
  let quotes = 0;
  for (const [field, expectedValue] of Object.entries(expected)) {
    if (field === 'evidence') continue;
    if (answer[field] === expectedValue) facts++;
    else errors.push(field);
  }
  for (const field of Object.keys(answer)) {
    if (!Object.hasOwn(expected, field)) errors.push('unexpected field');
  }
  if (Array.isArray(answer.evidence)) {
    const seen = new Set();
    for (const line of answer.evidence) {
      if (!seen.has(line) && expected.evidence.includes(line)) quotes++;
      else errors.push('duplicate or unsupported quote');
      seen.add(line);
    }
  }
  if (quotes < 4) errors.push('missing evidence');
  return { facts, quotes, errors };
}

const input = process.argv[2];
if (input === '--prompt') {
  console.log(prompt);
} else if (input) {
  const result = score(JSON.parse(readFileSync(input, 'utf8')));
  console.log(`Facts ${result.facts}/8 · exact changed lines ${result.quotes}/4`);
  if (result.errors.length) {
    console.error('Review', result.errors.join(', '));
    process.exitCode = 1;
  }
} else {
  assert.deepEqual(score(expected), {facts: 8, quotes: 4, errors: []});
  const wrong = score({ ...expected, newTimer: 800, evidence: [before[19], before[19], 'invented'] });
  assert.equal(wrong.facts, 7);
  assert.equal(wrong.quotes, 1);
  assert.equal(wrong.errors.length, 4);
  assert.equal(score({}).facts, 0);
  console.log('Atlas source revisions, two fixes and scorer controls verified.');
}
