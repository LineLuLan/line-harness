#!/usr/bin/env node
'use strict';
/* Intent: print a bounded, module-specific facts block without consulting Git.
 * Status: local CLI. Next: measure packet recall separately. Blockers: none.
 * Confidence: isolated CLI tests for path selection, limits and missing data. */
const { parseArgs } = require('node:util');
const { defaultDir, jsonPath, moduleOf, readJson } = require('./repo-ontology');

function facts(data, names) {
  const lines = ['REPO FACTS (' + data.repo + ' @ ' + data.ref + ' ' + data.sha.slice(0, 7) + '):'];
  for (const name of names) {
    const m = Object.hasOwn(data.modules, name) && data.modules[name];
    lines.push('[' + name + ']' + (m?.purpose ? ' ' + m.purpose : ''));
    if (!m) continue;
    for (const file of m.keyFiles.slice(0, 5)) lines.push('  File: ' + file);
    for (const table of m.tables.slice(0, 5)) {
      const columns = data.tables[table].columns.slice(0, 8);
      lines.push('  Table: ' + table + ' (' + columns.join(', ') + ')');
    }
    const guards = new Set(m.guards.map(guard => guard.args));
    for (const args of [...guards].slice(0, 5)) lines.push('  requireRole(' + args + ')');
    for (const rule of m.rules.slice(0, 8)) lines.push('  Rule: ' + rule.text + ' (' + rule.at + ')');
  }
  return lines;
}

function main() {
  const { values } = parseArgs({ options: {
    repo: { type: 'string' }, module: { type: 'string' }, paths: { type: 'string' },
    dir: { type: 'string', default: defaultDir }, 'max-lines': { type: 'string', default: '40' },
  } });
  const max = Number(values['max-lines']);
  if (!Number.isSafeInteger(max) || max < 1) throw new Error('expected a positive --max-lines');
  if (Boolean(values.module) === Boolean(values.paths)) throw new Error('expected either --module or --paths');
  const file = jsonPath(values.dir, values.repo);
  const data = readJson(file);
  if (!data || data.repo !== values.repo) return console.log('REPO FACTS: none (missing repo JSON)');
  const names = values.module ? [values.module] : new Set(values.paths.split(',').map(p =>
    moduleOf(p.trim().replaceAll('\\', '/').replace(/^\.\//, ''))));
  const lines = facts(data, names);
  if (lines.length > max) {
    const omitted = lines.length - max + 1;
    lines.length = max - 1;
    lines.push('... ' + omitted + ' more in ' + file);
  }
  console.log(lines.join('\n'));
}

try { main(); }
catch (error) { console.error('repo-facts:', error.message); process.exitCode = 1; }
