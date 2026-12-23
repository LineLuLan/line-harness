'use strict';
/* Intent: exercise both CLIs against committed fixtures in an isolated Git repo.
 * Status: complete. Next: extend for new source formats. Blockers: none. Confidence: CLI assertions. */
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const access = 'src/modules/access/docs/SPEC.md';
const route = 'src/modules/access/access.controller.ts';
const orders = 'src/modules/orders/docs/SPEC.md';
const schema = 'src/modules/orders/orders.schema.ts';
const config = 'drizzle.business.config.ts';

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'repo ontology-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const repo = path.join(root, 'repo'), dir = path.join(root, 'out');
  const settings = path.join(root, 'config.json'), file = path.join(dir, 'fixture.json');
  fs.cpSync(path.join(__dirname, 'fixtures/repo-ontology'), repo, { recursive: true });
  const env = { ...process.env, HOME: root, USERPROFILE: root, GIT_CONFIG_NOSYSTEM: '1',
    GIT_CONFIG_GLOBAL: path.join(root, 'gitconfig'), GIT_ALLOW_PROTOCOL: 'file' };
  function run(command, args) {
    const r = spawnSync(command, args, { cwd: repo, encoding: 'utf8', env });
    assert.equal(r.status, 0, String(r.error || '') + r.stderr + r.stdout);
    return r.stdout.trimEnd();
  }
  const git = (...args) => run('git', args);
  function commit() {
    git('add', '-A');
    git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'fixture');
    return git('rev-parse', 'HEAD');
  }
  git('init', '-q', '-b', 'staging');
  const sha = commit();
  const configure = options => fs.writeFileSync(settings, JSON.stringify({
    repos: [{ name: 'fixture', gitDir: repo, ref: 'HEAD', ...options }],
  }));
  configure();
  const cli = (name, ...args) => run(process.execPath, [path.resolve(__dirname, '../bin', name + '.js'), ...args]);
  const generate = (...args) => cli('repo-ontology', '--config', settings, '--out-dir', dir, ...args);
  const facts = (...args) => cli('repo-facts', '--dir', dir, ...args);
  const read = () => JSON.parse(fs.readFileSync(file, 'utf8'));
  function edit(name, before, after) {
    const target = path.join(repo, name);
    const source = fs.readFileSync(target, 'utf8');
    assert.ok(source.includes(before));
    fs.writeFileSync(target, source.replace(before, after));
  }
  return { file, dir, repo, sha, read, edit, generate, facts, commit, configure, git };
}

test('full snapshot reads only the commit, with exact sources and top-level columns', t => {
  const f = fixture(t);
  f.edit(access, 'Control store access.', 'Uncommitted edit.');
  f.edit(schema, 'tenantPk:', 'uncommitted:');
  f.edit(route, 'admin', 'uncommitted');
  f.generate('--repo', 'fixture', '--no-fetch');
  const data = f.read();
  assert.equal(new Date(data.generatedUtc).toISOString(), data.generatedUtc);
  assert.deepEqual(data, {
    version: 1, repo: 'fixture', ref: 'HEAD', sha: f.sha, generatedUtc: data.generatedUtc,
    modules: {
      access: {
        purpose: 'Control store access.', spec: access, keyFiles: [route],
        rules: [{ text: 'A store has one owner.', at: access + ':10' }, { text: 'Refunds need admin.', at: access + ':12' }],
        tables: [], guards: [{ args: "'store_owner', 'admin'", at: route + ':2' },
          { args: "resolveRole('staff)')", at: route + ':3' }],
      },
      orders: {
        purpose: 'Track orders and their receipts.', spec: orders, keyFiles: [schema],
        rules: [{ text: 'Orders belong to a tenant.', at: orders + ':13' },
          { text: 'Receipts reference orders.', at: orders + ':15' }],
        tables: ['orders', 'order_receipts'], guards: [],
      },
    },
    tables: {
      orders: { module: 'orders', at: schema + ':2', columns: ['id', 'tenantPk', 'orderId', 'meta'] },
      order_receipts: { module: 'orders', at: schema + ':14', columns: ['id', 'orderId'] },
    },
  });
});

test('same SHA leaves the file untouched, unreadable JSON triggers a full run', t => {
  const f = fixture(t);
  f.generate();
  const before = f.read();
  fs.utimesSync(f.file, 1, 1);
  assert.equal(f.generate('--if-stale', '--no-fetch'), 'repo-ontology: fixture current ' + f.sha.slice(0, 7));
  assert.equal(fs.statSync(f.file).mtimeMs, 1000);
  fs.writeFileSync(f.file, '{');
  f.generate('--if-stale');
  assert.deepEqual(f.read().modules, before.modules);
});

test('limits extracted text and skips guards that do not close on the same line', t => {
  const f = fixture(t), long = 'x'.repeat(250);
  f.edit(access, 'Control store access.', long);
  f.edit(access, 'Refunds need admin.', long);
  f.edit(route, "'store_owner', 'admin'", long);
  fs.appendFileSync(path.join(f.repo, route), "\nrequireRole(\n  'staff'\n);\n");
  f.commit();
  f.generate('--if-stale', '--no-fetch');
  const m = f.read().modules.access;
  assert.equal(m.purpose, long.slice(0, 200));
  assert.equal(m.rules[1].text, long.slice(0, 200));
  assert.equal(m.guards[0].args, long.slice(0, 120));
  assert.equal(m.guards.length, 2);
});

test('incremental change replaces just the affected module and preserves its table links', t => {
  const f = fixture(t);
  f.generate();
  const old = f.read();
  old.modules.access.purpose = 'Cached marker';
  fs.writeFileSync(f.file, JSON.stringify(old));
  f.edit(orders, 'Track orders', 'List orders');
  const sha = f.commit();
  f.generate('--if-stale');
  const next = f.read();
  assert.equal(next.sha, sha);
  assert.deepEqual(next.modules.access, old.modules.access);
  assert.deepEqual(next.modules.orders, { ...old.modules.orders, purpose: 'List orders and their receipts.' });
  assert.deepEqual(next.tables, old.tables);
});

test('schema and config changes refresh tables, including moves to shared and module removal', t => {
  const f = fixture(t);
  f.generate();
  f.edit(schema, 'tenantPk:', 'tenantId:');
  f.commit();
  f.generate('--if-stale');
  assert.equal(f.read().tables.orders.columns[1], 'tenantId');
  fs.copyFileSync(path.join(f.repo, schema), path.join(f.repo, 'src/shared.ts'));
  f.git('rm', '-qr', 'src/modules/access');
  f.commit();
  f.generate('--if-stale');
  assert.equal(f.read().modules.access, undefined);
  assert.equal(f.read().tables.orders.module, 'orders');
  fs.writeFileSync(path.join(f.repo, config), "export default defineConfig({ schema: './src/shared.ts' });\n");
  f.commit();
  f.generate('--if-stale');
  const data = f.read();
  assert.deepEqual(data.modules.orders.tables, []);
  assert.deepEqual(data.modules.shared.tables, ['orders', 'order_receipts']);
  assert.equal(data.tables.orders.module, 'shared');
  f.generate();
  assert.deepEqual(f.read().modules, data.modules);
});

test('fetch uses only a local remote, respects flags, and observes successful fetch age', t => {
  const f = fixture(t);
  f.git('remote', 'add', 'origin', f.repo);
  f.configure({ fetch: { remote: 'origin', branch: 'staging', minHours: 6 } });
  const state = path.join(f.dir, 'fixture.state.json');
  f.generate();
  f.generate('--if-stale', '--no-fetch');
  assert.equal(fs.existsSync(state), false);
  f.generate('--if-stale');
  assert.equal(f.git('rev-parse', 'origin/staging'), f.sha);
  assert.ok(fs.existsSync(state));
  f.edit(access, 'Control', 'Limit');
  const next = f.commit();
  f.generate('--if-stale');
  assert.equal(f.git('rev-parse', 'origin/staging'), f.sha);
  fs.writeFileSync(state, JSON.stringify({ lastFetchUtc: new Date(Date.now() - 7 * 3600000).toISOString() }));
  f.generate('--if-stale', '--no-fetch');
  assert.equal(f.git('rev-parse', 'origin/staging'), f.sha);
  f.generate('--if-stale');
  assert.equal(f.git('rev-parse', 'origin/staging'), next);
});

test('facts select distinct paths, cap lines with the omitted count and tolerate missing JSON', t => {
  const f = fixture(t);
  assert.match(f.facts('--repo', 'absent', '--module', 'orders'), /^REPO FACTS: none \(.+\)$/);
  f.generate();
  const print = (...args) => f.facts('--repo', 'fixture', ...args);
  const args = ['--paths', route + ',' + access + ',' + schema + ',src/index.ts'];
  const block = print(...args);
  assert.equal(block.split('\n')[0], 'REPO FACTS (fixture @ HEAD ' + f.sha.slice(0, 7) + '):');
  assert.equal(block.split('Control store access.').length, 2);
  for (const fact of ['shared', route, 'store_owner', 'Refunds need admin.', 'tenantPk']) assert.ok(block.includes(fact), fact);
  const lines = print(...args, '--max-lines', '4').split('\n');
  assert.equal(lines.length, 4);
  assert.equal(lines[3], '... ' + (block.split('\n').length - 3) + ' more in ' + f.file);
  assert.doesNotMatch(print('--module', 'orders'), /store_owner/);
});

test('facts limit each section and de-duplicate guards before truncating', t => {
  const f = fixture(t);
  f.generate();
  const data = f.read(), m = data.modules.orders;
  const names = Array.from({ length: 10 }, (_, i) => String(i + 1));
  m.keyFiles = names.map(n => 'file' + n + '.ts');
  m.rules = names.map(n => ({ text: 'rule-' + n, at: orders + ':' + n }));
  m.guards = ['1', ...names].map(n => ({ args: 'role-' + n, at: route + ':' + n }));
  m.tables = names.map(n => 'table-' + n);
  for (const key of m.tables) data.tables[key] = { columns: names.map(n => 'column-' + n), module: 'orders' };
  fs.writeFileSync(f.file, JSON.stringify(data));
  const block = f.facts('--repo', 'fixture', '--module', 'orders');
  assert.match(block, /file5\.ts/);
  assert.match(block, /role-5/);
  assert.match(block, /table-5/);
  assert.match(block, /column-8/);
  assert.match(block, /rule-8/);
  assert.doesNotMatch(block, /file6\.ts|role-6|table-6|column-9|rule-9/);
  assert.equal(block.match(/role-1\b/g).length, 1);
});
