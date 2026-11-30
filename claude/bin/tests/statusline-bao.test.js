// Intent: baoSuffix shows Bao Codex mode only while the state file is valid and not expired (Line 2026-11-30).
const test = require('node:test');
const assert = require('node:assert');
const { baoSuffix } = require('../../statusline-ultrathink.js');

const now = Date.parse('2026-11-30T20:00:00+07:00');

test('on: shows label and end time', () => {
  const out = baoSuffix(JSON.stringify({ expiresAt: '2026-12-01T18:18:49+07:00' }), now);
  assert.match(out, /overdrive/);
  assert.match(out, /→ \d\d:\d\d \d\d\/\d\d/);
});

test('expired, bad or missing state: no suffix', () => {
  assert.strictEqual(baoSuffix(JSON.stringify({ expiresAt: '2026-11-30T18:00:00+07:00' }), now), '');
  assert.strictEqual(baoSuffix('not json', now), '');
  assert.strictEqual(baoSuffix(null, now), '');
  assert.strictEqual(baoSuffix('{}', now), '');
});
