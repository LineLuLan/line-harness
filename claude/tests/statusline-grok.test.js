const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { test } = require('node:test');

const statusline = require.resolve('../statusline-ultrathink.js');
const { grokEnabled, grokRow } = require(statusline);
const now = Date.parse('2026-11-17T12:00:00Z');
const plain = row => row.replace(/\x1b\[[\d;]*m/g, '');

// Intent: pin Grok account, quota, and secret-safe display states.
// Status: fixture-covered. Next: validate refresh on the host. Blockers: none. Confidence: high.
test('grok row shows logged-out and expired states', () => {
  assert.equal(plain(grokRow({ loggedIn: false, ts: now }, now)), '  ⚡ grok not logged in');
  assert.equal(plain(grokRow({ email: 'a@b.c', expired: true, ts: now }, now)),
    '  ⚡ grok a@b.c · login expired - run grok login');
  assert.equal(grokRow(null, now), '');
});

test('grok row shows weekly quota, pace and reset date', () => {
  const row = grokRow({ email: 'a@b.c', usedPercent: 19, periodType: 'WEEKLY',
    periodEnd: '2026-11-18T01:55:12.408+00:00', ts: now }, now);
  assert.match(plain(row), /^  ⚡ grok a@b\.c · wk ▓▓▓▓▓▓▓▓░░ 81% pace 0\.2x ↻ 18\/11$/);
  // Real API value seen 2026-11-17.
  const live = grokRow({ email: 'a@b.c', usedPercent: 19, periodType: 'USAGE_PERIOD_TYPE_WEEKLY',
    periodEnd: '2026-11-18T01:55:12.408+00:00', ts: now }, now);
  assert.match(plain(live), /wk ▓▓▓▓▓▓▓▓░░ 81% pace 0\.2x ↻ 18\/11$/);
});

test('monthly period has no weekly gauge or pace and stale quota is dimmed', () => {
  const cache = { email: 'a@b.c', usedPercent: 19, periodType: 'monthly',
    periodEnd: '2026-11-18T01:55:12.408+00:00', ts: now };
  assert.equal(plain(grokRow(cache, now)), '  ⚡ grok a@b.c ↻ 18/11');
  const stale = grokRow({ ...cache, periodType: 'weekly', ts: now - 31 * 60_000 }, now);
  assert.match(stale, /\x1b\[2m/);
  assert.match(plain(stale), /wk ▓▓▓▓▓▓▓▓░░ 81%/);
});

test('extra credential-shaped cache fields are never displayed', () => {
  const row = grokRow({ email: 'a@b.c', usedPercent: 19, periodType: 'weekly',
    periodEnd: '2026-11-18T01:55:12.408+00:00', ts: now,
    // Built from parts so the layer-1 secret scan does not flag a fake value.
    key: ['secret', 'key', 'sentinel'].join('-'), token: ['secret', 'token', 'sentinel'].join('-') }, now);
  assert.doesNotMatch(row, /secret-(?:key|token)-sentinel/);
});

test('grokEnabled accepts only enabled with at most one trailing LF or CRLF', t => {
  const state = fs.mkdtempSync(path.join(os.tmpdir(), 'statusline-marker-'));
  t.after(() => fs.rmSync(state, { recursive: true, force: true }));
  const marker = path.join(state, 'grok.enabled');
  assert.equal(grokEnabled(state), false);
  assert.equal(fs.existsSync(marker), false);
  for (const value of ['enabled', 'enabled\n', 'enabled\r\n']) {
    fs.writeFileSync(marker, value);
    assert.equal(grokEnabled(state), true, JSON.stringify(value));
  }
  for (const value of ['', 'Enabled', 'enabled ', ' enabled', 'enabled\r', 'enabled\n\n', 'enabled\r\n\r\n']) {
    fs.writeFileSync(marker, value);
    assert.equal(grokEnabled(state), false, JSON.stringify(value));
  }
  fs.rmSync(marker);
  fs.mkdirSync(marker);
  assert.equal(grokEnabled(state), false);
});

test('refresh writes the logged-out Grok cache only while enabled', t => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'statusline-refresh-'));
  t.after(() => fs.rmSync(temp, { recursive: true, force: true }));
  const state = path.join(temp, '.claude', 'state');
  const env = { ...process.env, USERPROFILE: temp, HOME: temp, TMP: temp, TEMP: temp, TMPDIR: temp,
    CODEX_DO_STATE_DIR: '', CODEX_ACC_MAIN_HOME: path.join(temp, 'codex'), CODEX_ACC_ROOT: path.join(temp, 'accounts'),
    GROK_HOME: path.join(temp, 'grok'), ULTRATHINK_ONTOLOGY: path.join(temp, 'ontology.json') };
  fs.mkdirSync(state, { recursive: true });
  fs.mkdirSync(env.GROK_HOME);
  const refresh = () => {
    const result = spawnSync(process.execPath, [statusline, '--refresh'], { cwd: temp, env, encoding: 'utf8' });
    assert.equal(result.status, 0, result.stderr);
  };
  const cache = path.join(temp, 'ultrathink-status', 'grok-usage.json');
  refresh();
  assert.equal(fs.existsSync(cache), false);
  fs.writeFileSync(path.join(state, 'grok.enabled'), 'enabled');
  refresh();
  assert.equal(JSON.parse(fs.readFileSync(cache, 'utf8')).loggedIn, false);
});
