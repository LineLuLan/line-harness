'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { once } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const { Store } = require('../collector/db');
const { DatabaseSync } = require('node:sqlite');
const { pages, range } = require('../server/queries');
const { start } = require('../server/server');

const NOW = new Date(2026, 11, 2, 12).getTime() / 1000;
const week = range(7, NOW);
const cwd = 'private-cwd-marker', branch = 'private-branch-marker';
const sid = label => `private-session-${label}`;
const zero = { input: 0, output: 0, cache_read: 0, cache_write: 0, total: 0 };
const emptyDays = r => r.list.map(day => ({ day, claude: zero, codex: zero }));

function addRun(store, run_id, started, day, extra = {}) {
  store.insert('runs', { run_id, project: store.intern('project', 'inel'), started, day,
    model: store.intern('model', 'worker'), is_resume: 0, sandbox_failure: 0, ...extra });
}

function seed(store, r) {
  const project = store.intern('project', 'inel'), other = store.intern('project', 'other');
  const model = store.intern('model', 'worker'), branchId = store.intern('branch', branch);
  const yesterday = r.list.at(-2), today = r.today;
  store.insert('ingest_state', { path: cwd, size: 1, mtime_ms: 1, offset: 0, session_id: sid('S1') });
  const message = (label, day, input, output = 0, cache_read = 0, cache_write = 0) =>
    store.insert('claude_messages', { message_id: `${label}-${day}`, session_id: sid(label), ts: r.now,
      day, model, input, output, cache_read, cache_write, reasoning: 0 });
  for (const [label, id] of [['S1', project], ['other', other], ['outside', project]])
    store.insert('claude_sessions', { session_id: sid(label), project: id, branch: branchId });
  message('S1', yesterday, 100, 50, 10, 5);
  message('S1', today, 1, 1);
  message('other', today, 1000);
  message('outside', '2000-01-01', 1000);
  message('outside', '2099-01-01', 1000);
  for (const [label, id, tokens] of [['C1', project, 1000], ['C2', project, 10], ['C0', project, 0], ['C-other', other, 1000]])
    store.insert('codex_sessions', { session_id: sid(label), project: id, model, day: today, total_tokens: tokens, branch: branchId });
  const codexDay = (label, day, input, output, read) =>
    store.run('INSERT INTO codex_days VALUES (?,?,?,?,?,0,0,?)', sid(label), day, input, output, read, input + output);
  codexDay('C1', today, 900, 100, 400);
  codexDay('C1', r.startDay, 0, 0, 0);
  codexDay('C2', today, 10, 0, 50);
  codexDay('C-other', today, 1000, 0, 0);
  codexDay('C0', '2000-01-01', 1000, 0, 0);
  codexDay('C0', '2099-01-01', 1000, 0, 0);
  addRun(store, 'R1', r.now, today, { ended: r.now + 3, exit_code: 0, effort: store.intern('effort', 'high'),
    codex_session_id: sid('C1'), claude_session_id: sid('S1') });
  addRun(store, 'R2', r.now - 1, today, { is_resume: 1 });
  addRun(store, 'R3', r.now - 2, today, { ended: r.now - 3, exit_code: 1, codex_session_id: sid('missing') });
  addRun(store, 'R4', r.now - 3, today, { ended: r.now - 3, exit_code: 0, codex_session_id: sid('C0') });
  addRun(store, 'excluded-other', r.now, today, { project: other });
  addRun(store, 'excluded-old', r.now, '2000-01-01');
  addRun(store, 'excluded-future', r.now, '2099-01-01');
}

function expected(r) {
  const days = emptyDays(r);
  days.at(-2).claude = { input: 100, output: 50, cache_read: 10, cache_write: 5, total: 165 };
  days.at(-1).claude = { input: 1, output: 1, cache_read: 0, cache_write: 0, total: 2 };
  days.at(-1).codex = { input: 500, output: 100, cache_read: 450, cache_write: 0, total: 1050 };
  const run = { model: 'worker', effort: null, is_resume: 0 };
  return { repo: 'inel', days, totals: { claude: 167, codex: 1050 }, sessions: { claude: 1, codex: 2 }, runs: [
    { ...run, run_id: 'R1', started: r.now, ended: r.now + 3, exit_code: 0, effort: 'high', secs: 3, tokens: 1000 },
    { ...run, run_id: 'R2', started: r.now - 1, ended: null, exit_code: null, is_resume: 1, secs: null, tokens: null },
    { ...run, run_id: 'R3', started: r.now - 2, ended: r.now - 3, exit_code: 1, secs: null, tokens: null },
    { ...run, run_id: 'R4', started: r.now - 3, ended: r.now - 3, exit_code: 0, secs: 0, tokens: 0 }
  ] };
}

function fixture(t) {
  const store = new Store(':memory:');
  t.after(() => store.close());
  seed(store, week);
  return store;
}

test('worked example includes zero days, distinct active sessions and linked run totals', t => {
  const store = fixture(t);
  const result = pages.repo(store.db, week, 'inel');
  assert.deepEqual(JSON.parse(JSON.stringify(result)), expected(week));
  assert.deepEqual(pages.repo(store.db, range(1, week.startTs), 'inel').sessions, { claude: 0, codex: 1 });
});

test('repo keeps counts and daily totals on one snapshot across a concurrent commit', t => {
  const base = path.resolve(__dirname, '../.tmp');
  fs.mkdirSync(base, { recursive: true });
  const root = fs.mkdtempSync(path.join(base, 'repo-snapshot-')), db = path.join(root, 'hub.db');
  const writer = new Store(db);
  writer.exec('PRAGMA journal_mode=WAL');
  const reader = new DatabaseSync(db, { readOnly: true });
  t.after(() => { reader.close(); writer.close(); fs.rmSync(root, { recursive: true, force: true }); });
  seed(writer, week);
  let committed = false;
  const handle = { prepare(sql) {
    const statement = reader.prepare(sql);
    if (committed || !sql.startsWith('SELECT COUNT(DISTINCT')) return statement;
    return { get(...params) {
      const count = statement.get(...params);
      writer.begin();
      writer.insert('claude_sessions', { session_id: sid('new'), project: writer.intern('project', 'inel') });
      writer.insert('claude_messages', { message_id: 'new-message', session_id: sid('new'), ts: NOW, day: week.today,
        model: writer.intern('model', 'worker'), input: 10, output: 0, cache_read: 0, cache_write: 0, reasoning: 0 });
      writer.commit();
      committed = true;
      return count;
    } };
  } };

  const first = pages.repo(handle, week, 'inel');
  assert.equal(committed, true);
  assert.deepEqual([first.sessions.claude, first.days.at(-1).claude.total, first.totals.claude], [1, 2, 167]);
  const next = pages.repo(reader, week, 'inel');
  assert.deepEqual([next.sessions.claude, next.days.at(-1).claude.total, next.totals.claude], [2, 12, 177]);
});

test('a failed repo read rolls back and rethrows on the same handle', t => {
  const store = fixture(t);
  const failure = new Error('interrupted run lookup');
  const statements = [];
  const handle = { prepare(sql) {
    statements.push(sql);
    if (sql.startsWith('SELECT run.run_id')) throw failure;
    return store.db.prepare(sql);
  } };
  assert.throws(() => pages.repo(handle, week, 'inel'), error => error === failure);
  assert.equal(statements[0], 'BEGIN');
  assert.equal(statements.at(-1), 'ROLLBACK');
  assert.equal(pages.repo(store.db, week, 'inel').totals.claude, 167);
});

test('unknown and case-mismatched projects return a zero-filled range', t => {
  const store = fixture(t);
  for (const repo of ['unknown', 'INEL', 'worker']) {
    assert.deepEqual(pages.repo(store.db, week, repo), { repo, days: emptyDays(week), totals: { claude: 0, codex: 0 },
      runs: [], sessions: { claude: 0, codex: 0 } });
  }
});

test('50-run cap breaks a boundary tie by ascending run id', t => {
  const store = new Store(':memory:');
  t.after(() => store.close());
  const ids = Array.from({ length: 51 }, (_, i) => `tie-${String(i).padStart(2, '0')}`);
  for (const id of ids.toReversed()) addRun(store, id, NOW, week.startDay);
  addRun(store, 'newest', NOW + 1, week.today);
  assert.deepEqual(pages.repo(store.db, week, 'inel').runs.map(row => row.run_id), ['newest', ...ids.slice(0, 49)]);
});

test('without codex_days only Codex daily usage and active sessions are zero', t => {
  const store = fixture(t);
  store.exec('DROP TABLE codex_days');
  const want = expected(week);
  for (const d of want.days) d.codex = zero;
  want.totals.codex = want.sessions.codex = 0;
  assert.deepEqual(JSON.parse(JSON.stringify(pages.repo(store.db, week, 'inel'))), want);
});

async function repoServer(t) {
  const base = path.resolve(__dirname, '../.tmp');
  fs.mkdirSync(base, { recursive: true });
  const root = fs.mkdtempSync(path.join(base, 'h1-repo-')), db = path.join(root, 'hub.db');
  const server = start({ port: 0, db });
  t.after(() => { server.stop(); fs.rmSync(root, { recursive: true, force: true }); });
  await once(server, 'listening');
  const url = `http://127.0.0.1:${server.address().port}/api/repo`;
  return { url, db };
}

test('HTTP validates names before opening the DB', async t => {
  const { url } = await repoServer(t);
  for (const name of [null, '', '.', '..', 'a/b', 'a b', 'a'.repeat(101)]) {
    const res = await fetch(name === null ? url : `${url}?name=${encodeURIComponent(name)}`);
    assert.equal(res.status, 400);
    assert.deepEqual(await res.json(), { error: 'name' });
    for (const [header, value] of Object.entries({ 'x-line-hub': '1', 'cross-origin-resource-policy': 'same-origin',
      'x-content-type-options': 'nosniff', 'referrer-policy': 'no-referrer', 'x-frame-options': 'DENY' }))
      assert.equal(res.headers.get(header), value);
    assert.match(res.headers.get('content-security-policy'), /default-src 'self'/);
  }
  const head = await fetch(`${url}?name=..`, { method: 'HEAD' });
  assert.equal(head.status, 400); assert.equal(await head.text(), '');
  assert.equal((await fetch(`${url}?name=${'A._-'.repeat(25)}`)).status, 503);
});

async function requestWeek(t, r) {
  const { url, db } = await repoServer(t);
  const store = new Store(db);
  try { seed(store, r); } finally { store.close(); }
  const res = await fetch(`${url}?name=inel&days=7`);
  assert.equal(res.status, 200);
  const body = await res.text();
  return { body, result: JSON.parse(body) };
}

for (const crossMidnight of [false, true]) {
  test(`HTTP returns only the public repo fields ${crossMidnight ? 'across local midnight' : 'for the current week'}`, async t => {
    let r = range(7);
    if (crossMidnight) {
      const nextMidnight = new Date(r.now * 1000);
      nextMidnight.setHours(24, 0, 0, 0);
      t.mock.method(Date, 'now', () => nextMidnight.getTime());
    }
    let { body, result } = await requestWeek(t, r);
    if (result.range.today !== r.today) {
      r = range(7, result.now);
      ({ body, result } = await requestWeek(t, r));
    }
    assert.deepEqual(Object.keys(result).sort(), ['collected', 'data', 'now', 'range']);
    assert.deepEqual(result.range, { days: 7, start: r.startDay, today: r.today });
    assert.deepEqual(result.data, expected(r));
    for (const marker of ['private-session-', cwd, branch]) assert.ok(!body.includes(marker), marker);
  });
}
