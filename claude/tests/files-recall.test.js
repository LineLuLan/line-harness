'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { filesSection, changedPaths, isHit, summarize } = require('../bin/files-recall');

const fixtures = path.join(__dirname, 'fixtures/files-recall');
const cli = path.join(__dirname, '../bin/files-recall.js');
const runA = '20261124-100000-aaaa';
const runB = '20261125-100000-bbbb';

function execute(...args) {
  return spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8' });
}

function collect(dir, ...args) {
  const result = execute('--runs-dir', dir, '--repo-match', 'delivery-backend', ...args);
  assert.equal(result.status, 0, result.stderr);
  return result.stdout;
}

function temporaryRuns(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'files-recall-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

function copyRun(dir, runId, source = runB) {
  const target = path.join(dir, runId);
  fs.cpSync(path.join(fixtures, source), target, { recursive: true });
  return target;
}

function input(runId, files, paths) {
  return { runId, files: filesSection(files), paths: changedPaths(paths.map(p => `diff --git a/${p} b/${p}`).join('\n')) };
}

test('FILES text accepts prose, normalizes separators and case, and ends at the next heading', () => {
  assert.equal(filesSection('GOAL: foo\r\nFILES: Src\\Foo.ts\r\n- src\\Modules\\Access\\\r\nKNOWN PITFALLS: docs/index.md'),
    'files: src/foo.ts\n- src/modules/access/');
  assert.equal(filesSection('FILES: src/foo.ts\nNotes: src/bar.ts\nRULES / LIMITS: src/baz.ts'),
    'files: src/foo.ts\nnotes: src/bar.ts');
  assert.equal(filesSection('GOAL: foo\n  FILES: src/foo.ts'), null);
});

test('paths come from anchored diff headers and are normalized and deduplicated', () => {
  assert.deepEqual([...changedPaths([
    'diff --git a/Src\\Foo.ts b/Src\\Renamed.ts',
    'diff --git a/src/foo.ts b/src/foo.ts',
    '  diff --git a/src/ignored.ts b/src/ignored.ts',
    'diff --git a/src/file with spaces.ts b/src/file with spaces.ts',
  ].join('\r\n'))], ['src/foo.ts', 'src/file with spaces.ts']);
});

test('hits require a path substring or an entire eligible directory token', () => {
  const files = filesSection('FILES: src/foo.ts, src/modules/access/ and tests/ ./nested/ @scope/pkg/');
  assert.equal(isHit(files, 'src/foo.ts'), true);
  assert.equal(isHit(files, 'src/modules/access/docs/spec.md'), true);
  assert.equal(isHit(files, '@scope/pkg/file.js'), true);
  assert.equal(isHit(files, 'src/modules/accessory/foo.ts'), false);
  assert.equal(isHit(files, 'tests/foo.ts'), false);
  assert.equal(isHit(files, 'modules/access/foo.ts'), false);
  assert.equal(isHit(filesSection('FILES: src/modules/access/file.ts'), 'src/modules/access/other.ts'), false);
});

test('fixture runs count actual changes once and distinguish micro recall from macro recall', () => {
  const result = JSON.parse(collect(fixtures, '--since', '20261124', '--json'));
  assert.deepEqual(result, {
    runs: [
      { runId: runA, changed: 1, hits: 1, recall: 1 },
      { runId: runB, changed: 3, hits: 2, recall: 2 / 3 },
    ],
    total: {
      runs: 2, microRecall: 3 / 4, macroRecall: (1 + 2 / 3) / 2,
      microRecallNoTests: 3 / 4, macroRecallNoTests: (1 + 2 / 3) / 2,
    },
  });
  const section = filesSection(fs.readFileSync(path.join(fixtures, runB, 'stdin.txt'), 'utf8'));
  assert.equal(isHit(section, 'docs/index.md'), false);
});

const skipRows = [
  ['no run.json', target => fs.unlinkSync(path.join(target, 'run.json'))],
  ['no exit.txt', target => fs.unlinkSync(path.join(target, 'exit.txt'))],
  ['dir mismatch', target => fs.writeFileSync(path.join(target, 'run.json'), '{"dir":"other-repo"}')],
  ['before --since', () => {}, '20261123-235959-cccc'],
  ['no FILES line', target => fs.writeFileSync(path.join(target, 'stdin.txt'), 'GOAL: edit files\nPATTERNS: FILES: src/foo.ts')],
  ['no diff lines', target => fs.writeFileSync(path.join(target, 'out.log'), 'diff --stat\n  diff --git a/src/foo.ts b/src/foo.ts')],
  ['no stdin.txt', target => fs.unlinkSync(path.join(target, 'stdin.txt'))],
  ['no out.log', target => fs.unlinkSync(path.join(target, 'out.log'))],
  ['invalid run.json', target => fs.writeFileSync(path.join(target, 'run.json'), '{')],
];

for (const [reason, mutate, runId = '20261126-100000-cccc'] of skipRows) {
  test(`skips a run with ${reason} while retaining a valid control run`, t => {
    const dir = temporaryRuns(t);
    copyRun(dir, runB);
    mutate(copyRun(dir, runId));
    const result = JSON.parse(collect(dir, '--since', '20261124', '--json'));
    assert.deepEqual(result.runs, [{ runId: runB, changed: 3, hits: 2, recall: 2 / 3 }]);
    assert.equal(result.total.runs, 1);
    assert.equal(result.total.microRecall, 2 / 3);
    assert.equal(fs.existsSync(path.join(dir, runId)), true);
  });
}

test('test filter changes both averages and excludes test-only runs from the filtered macro', () => {
  const runs = [
    input('mixed', 'FILES: src/foo.ts src/foo.test.ts src/foo.spec.ts src/__tests__/helper.js', [
      'src/foo.ts', 'src/bar.ts', 'src/foo.test.ts', 'src/foo.spec.ts', 'src/__tests__/helper.js',
      'src/test/helper.js', 'src/tests/helper.js',
    ]),
    input('non-test', 'FILES: src/bar.ts', ['src/bar.ts']),
    input('test-only', 'FILES: src/only.test.ts', ['src/only.test.ts']),
  ];
  assert.deepEqual(summarize(runs).total, {
    runs: 3, microRecall: 6 / 9, macroRecall: (4 / 7 + 1 + 1) / 3,
    microRecallNoTests: 2 / 3, macroRecallNoTests: (1 / 2 + 1) / 2,
  });
});

test('undefined recall is represented as null in JSON and n/a in text', t => {
  const dir = temporaryRuns(t);
  assert.deepEqual(JSON.parse(collect(dir, '--json')), {
    runs: [], total: { runs: 0, microRecall: null, macroRecall: null, microRecallNoTests: null, macroRecallNoTests: null },
  });
  assert.match(collect(dir), /Micro recall: n\/a/);
  const onlyTests = summarize([input('test-only', 'FILES: src/foo.test.ts', ['src/foo.test.ts'])]);
  assert.equal(onlyTests.total.microRecallNoTests, null);
  assert.equal(onlyTests.total.macroRecallNoTests, null);
});

test('text output includes each run, then both sets of aggregate recall metrics', () => {
  const lines = collect(fixtures).trim().split(/\r?\n/);
  assert.match(lines[0], new RegExp(`^${runA}.*1/1.*100\\.00%`));
  assert.match(lines[1], new RegExp(`^${runB}.*2/3.*66\\.67%`));
  const summary = lines.slice(2).join('\n');
  assert.match(summary, /Runs counted: 2/);
  assert.match(summary, /Micro recall: 75\.00%/);
  assert.match(summary, /Macro recall: 83\.33%/);
  assert.match(summary, /Micro recall \(without tests\): 75\.00%/);
  assert.match(summary, /Macro recall \(without tests\): 83\.33%/);
});

const invalidArguments = [
  ['missing runs-dir argument', ['--repo-match', 'delivery-backend']],
  ['missing repo-match argument', ['--runs-dir', fixtures]],
  ['nonexistent runs directory', ['--runs-dir', path.join(fixtures, 'missing'), '--repo-match', '.']],
  ['runs directory is a file', ['--runs-dir', path.join(fixtures, '.gitignore'), '--repo-match', '.']],
  ['invalid regex', ['--runs-dir', fixtures, '--repo-match', '[']],
  ['invalid since format', ['--runs-dir', fixtures, '--repo-match', '.', '--since', '2026-11-24']],
  ['invalid since date', ['--runs-dir', fixtures, '--repo-match', '.', '--since', '20260230']],
  ['unknown option', ['--runs-dir', fixtures, '--repo-match', '.', '--unknown']],
];

for (const [reason, args] of invalidArguments) {
  test(`reports a CLI error for ${reason}`, () => {
    const result = execute(...args);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /^files-recall: .+/);
    assert.equal(result.stdout, '');
  });
}
