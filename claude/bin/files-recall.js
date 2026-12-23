#!/usr/bin/env node
'use strict';
/* Intent: measure packet FILES recall against completed run logs, read-only.
 * Status: local collector. Next: compare the baseline with the trial window.
 * Blockers: none. Confidence: fixtures with hand-calculated recalls. */
const { parseArgs } = require('node:util');
const fs = require('node:fs');
const path = require('node:path');

function normalize(text) {
  return text.replaceAll('\\', '/').toLowerCase();
}

function filesSection(text) {
  const lines = text.split(/\r?\n/);
  const start = lines.findIndex(line => line.startsWith('FILES:'));
  if (start === -1) return null;
  let end = start + 1;
  while (end < lines.length && !/^[A-Z][A-Z /-]+:/.test(lines[end])) end++;
  return normalize(lines.slice(start, end).join('\n'));
}

function changedPaths(text) {
  return new Set(Array.from(text.matchAll(/^diff --git a\/(.+?) b\/.+$/gm), match => normalize(match[1])));
}

function isHit(files, changedPath) {
  if (files.includes(changedPath)) return true;
  const tokens = files.match(/[a-z0-9_.@/-]+/g) || [];
  return tokens.some(token => token.endsWith('/') && token.slice(0, -1).includes('/') && changedPath.startsWith(token));
}

function isNonTest(file) {
  return !/\/__tests__\/|\.test\.|\.spec\.|\/tests?\//.test(file);
}

function measure(runId, changed, hits) {
  return { runId, changed: changed.length, hits: hits.length, recall: changed.length ? hits.length / changed.length : null };
}

function aggregate(runs) {
  const eligible = runs.filter(run => run.changed > 0);
  const changed = eligible.reduce((sum, run) => sum + run.changed, 0);
  const hits = eligible.reduce((sum, run) => sum + run.hits, 0);
  const recall = eligible.reduce((sum, run) => sum + run.recall, 0);
  return {
    microRecall: changed ? hits / changed : null,
    macroRecall: eligible.length ? recall / eligible.length : null,
  };
}

function summarize(inputs) {
  const runs = [], noTests = [];
  for (const { runId, files, paths } of inputs) {
    const changed = [...paths];
    const hits = changed.filter(file => isHit(files, file));
    runs.push(measure(runId, changed, hits));
    noTests.push(measure(runId, changed.filter(isNonTest), hits.filter(isNonTest)));
  }
  const filtered = aggregate(noTests);
  return {
    runs,
    total: {
      runs: runs.length, ...aggregate(runs),
      microRecallNoTests: filtered.microRecall, macroRecallNoTests: filtered.macroRecall,
    },
  };
}

function readOptional(file) {
  try { return fs.readFileSync(file, 'utf8'); }
  catch (error) {
    if (error.code === 'ENOENT') return null;
    throw error;
  }
}

function collect(dir, repoMatch, since) {
  const runs = [];
  const entries = fs.readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name));
  for (const entry of entries) {
    if (!entry.isDirectory() || (since && entry.name < since)) continue;
    const folder = path.join(dir, entry.name);
    if (!fs.existsSync(path.join(folder, 'exit.txt'))) continue;
    let metadata;
    try { metadata = JSON.parse(readOptional(path.join(folder, 'run.json'))); }
    catch (error) {
      if (error instanceof SyntaxError) continue;
      throw error;
    }
    if (typeof metadata?.dir !== 'string' || !repoMatch.test(metadata.dir)) continue;
    const files = filesSection(readOptional(path.join(folder, 'stdin.txt')) ?? '');
    if (files === null) continue;
    const paths = changedPaths(readOptional(path.join(folder, 'out.log')) ?? '');
    if (paths.size) runs.push({ runId: entry.name, files, paths });
  }
  return summarize(runs);
}

function percent(value) {
  return value === null ? 'n/a' : (value * 100).toFixed(2) + '%';
}

function main() {
  const { values } = parseArgs({ options: {
    'runs-dir': { type: 'string' }, 'repo-match': { type: 'string' },
    since: { type: 'string' }, json: { type: 'boolean' },
  } });
  if (!values['runs-dir']) throw new Error('expected --runs-dir');
  if (values['repo-match'] === undefined) throw new Error('expected --repo-match');
  const repoMatch = new RegExp(values['repo-match'], 'i');
  const since = values.since;
  if (since !== undefined) {
    const iso = `${since.slice(0, 4)}-${since.slice(4, 6)}-${since.slice(6)}`;
    const date = new Date(iso);
    if (!/^\d{8}$/.test(since) || Number.isNaN(date.getTime()) || date.toISOString().slice(0, 10) !== iso) {
      throw new Error('expected a valid --since date in YYYYMMDD format');
    }
  }
  const result = collect(values['runs-dir'], repoMatch, since);
  if (values.json) return console.log(JSON.stringify(result));

  for (const run of result.runs) console.log(`${run.runId} ${run.hits}/${run.changed} (${percent(run.recall)})`);
  const total = result.total;
  console.log('\nSummary');
  console.log('Runs counted:', total.runs);
  console.log('Micro recall:', percent(total.microRecall));
  console.log('Macro recall:', percent(total.macroRecall));
  console.log('Micro recall (without tests):', percent(total.microRecallNoTests));
  console.log('Macro recall (without tests):', percent(total.macroRecallNoTests));
}

if (require.main === module) {
  try { main(); }
  catch (error) { console.error('files-recall:', error.message); process.exitCode = 1; }
}

module.exports = { filesSection, changedPaths, isHit, summarize };
