#!/usr/bin/env node
'use strict';
/* Intent: collect packet facts from one immutable commit, reusing untouched modules.
 * Status: local CLI. Next: measure FILES recall separately. Blockers: none.
 * Confidence: fixture commits exercise snapshot isolation and incremental refresh. */
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { parseArgs } = require('node:util');

const defaultDir = path.join(os.homedir(), '.claude', 'ontology', 'repos');
const envPath = /(?:^|[\\/])\.env/i;
const drizzle = /^drizzle(?:\.[^/]+)?\.config\.ts$/;
const moduleOf = file => /^src\/modules\/([^/]+)\//.exec(file)?.[1] || 'shared';

function jsonPath(dir, name) {
  if (!/^[\w-][\w.-]*$/.test(name)) throw new Error('invalid repository name');
  const file = path.resolve(dir, name + '.json');
  if (envPath.test(file)) throw new Error('refusing .env path');
  return file;
}

function readJson(file) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')); }
  catch (error) {
    if (error.code === 'ENOENT' || error instanceof SyntaxError) return null;
    throw error;
  }
}

function writeJson(file, data) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = file + '.' + process.pid + '.tmp';
  try {
    fs.writeFileSync(tmp, JSON.stringify(data, null, 2) + '\n');
    fs.renameSync(tmp, file);
  } finally {
    fs.rmSync(tmp, { force: true });
  }
}

function gitAt(cwd) {
  return (...args) => {
    const result = spawnSync('git', args, {
      cwd, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024,
      // GCM_INTERACTIVE=0: a background fetch fails instead of opening a sign-in dialog (GCM docs, context7 2026-12-23).
      env: { ...process.env, GIT_NO_LAZY_FETCH: '1', GIT_TERMINAL_PROMPT: '0', GCM_INTERACTIVE: '0' },
    });
    if (result.error) throw result.error;
    if (args[0] === 'grep' && result.status === 1) return '';
    if (result.status !== 0) throw new Error(result.stderr.trim() || 'git ' + args[0] + ' failed');
    return result.stdout;
  };
}

function fetchIfDue(git, state, { remote, branch, minHours }) {
  const last = Date.parse(readJson(state)?.lastFetchUtc);
  if (Date.now() - last <= minHours * 3600000) return;
  git('fetch', '--', remote, branch);
  writeJson(state, { lastFetchUtc: new Date().toISOString() });
}

function parseSpec(spec, source) {
  const keyFiles = new Set(), rules = [], paragraph = [];
  let section = '';
  for (const [i, line] of source.split(/\r?\n/).entries()) {
    const heading = /^#{1,2}\s+(.+)$/.exec(line);
    if (heading) {
      section = heading[1].trim();
    } else if (section === 'Purpose') {
      if (line.trim()) paragraph.push(line.trim());
      else if (paragraph.length) section = '';
    } else if (section === 'Business Rules') {
      const item = /^(?:[-*+]|\d+[.)])\s+(.+)/.exec(line);
      if (item) rules.push({ text: item[1].trim().slice(0, 200), at: spec + ':' + (i + 1) });
    } else if (section === 'Key Files') {
      // The backend also uses Markdown tables. Only the file cell names key files.
      const cell = /^\s*\|([^|]+)\|/.exec(line)?.[1];
      if (!cell && !/^\s*(?:[-*+]|\d+[.)])\s+/.test(line)) continue;
      for (const [, file] of (cell || line).matchAll(/\x60([^\x60]+)\x60/g)) {
        if (!envPath.test(file) && /[\\/]|\.\w+$/.test(file)) keyFiles.add(file);
      }
    }
  }
  return { purpose: paragraph.join(' ').slice(0, 200), spec, keyFiles: [...keyFiles], rules, tables: [], guards: [] };
}

// Keep quoted literals whole so punctuation in SQL defaults and role names is inert.
function tokens(source) {
  const pattern = /\/\/[^\n]*|\/\*[\s\S]*?\*\/|'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"|\x60(?:\\.|[^\x60\\])*\x60|[\w$]+|[^\s]/g;
  return [...source.matchAll(pattern)].filter(([s]) => !s.startsWith('//') && !s.startsWith('/*'));
}

function literal(token) {
  return /^['"\x60]/.test(token) ? token.slice(1, -1) : null;
}

function schemaPaths(source, config) {
  const parts = tokens(source).map(match => match[0]);
  const start = parts.findIndex((s, i) => s === 'schema' && parts[i + 1] === ':');
  if (start === -1) throw new Error('missing schema in ' + config);
  const array = parts[start + 2] === '[';
  const paths = [];
  for (let i = start + (array ? 3 : 2); i < parts.length; i++) {
    if (array && parts[i] === ']') return paths;
    if (array && parts[i] === ',') continue;
    const file = literal(parts[i]);
    if (!file || envPath.test(file)) throw new Error('invalid schema path in ' + config);
    paths.push(path.posix.normalize(file));
    if (!array) return paths;
  }
  throw new Error('invalid schema in ' + config);
}

function parseTables(file, source, tables) {
  const parts = tokens(source);
  const value = i => parts[i]?.[0];
  for (let i = 0; i < parts.length; i++) {
    if (value(i) !== 'pgTable' && !(value(i) === 'table' && value(i - 1) === '.')) continue;
    const name = literal(value(i + 2));
    if (value(i + 1) !== '(' || !name || value(i + 3) !== ',' || value(i + 4) !== '{') continue;
    const at = file + ':' + source.slice(0, parts[i].index).split('\n').length;
    const columns = [];
    let depth = 1;
    for (i += 5; i < parts.length && depth; i++) {
      const s = value(i);
      if (depth === 1 && ['{', ','].includes(value(i - 1)) && value(i + 1) === ':') {
        columns.push(literal(s) ?? s);
      }
      if ('{[('.includes(s)) depth++;
      if ('}])'.includes(s)) depth--;
    }
    if (depth) throw new Error('unclosed columns at ' + at);
    tables[name] = { module: moduleOf(file), at, columns };
  }
}

function readGuards(git, sha, names, modules) {
  if (!names.length) return;
  const rows = git('grep', '-n', '-z', '-I', '-F', 'requireRole(', sha, '--',
    ...names.map(name => ':(literal)src/modules/' + name + '/'),
    ':(exclude,icase,glob)**/.env*', ':(exclude,icase,glob)**/.env*/**');
  for (const row of rows.split('\n')) {
    if (!row) continue;
    const [file, line, text] = row.slice(sha.length + 1).split('\0');
    for (const call of text.matchAll(/\brequireRole\(/g)) {
      const rest = text.slice(call.index + call[0].length);
      let depth = 1;
      for (const token of tokens(rest)) {
        if (token[0] === '(') depth++;
        if (token[0] === ')' && --depth === 0) {
          const args = rest.slice(0, token.index).trim().slice(0, 120);
          modules[moduleOf(file)].guards.push({ args, at: file + ':' + line });
          break;
        }
      }
    }
  }
}

function snapshot(git, sha, old) {
  const show = file => git('show', sha + ':' + file);
  const files = git('ls-tree', '-r', '-z', '--name-only', sha).split('\0')
    .filter(file => file && !envPath.test(file));
  let changed;
  if (old) {
    // A pruned base commit cannot supply a diff. Include both sides of every rename.
    try {
      changed = git('diff', '--no-renames', '--name-only', '-z', old.sha, sha, '--').split('\0').filter(Boolean);
    } catch {
      old = null;
    }
  }
  const configs = files.filter(file => drizzle.test(file));
  const schemas = new Set(configs.flatMap(file => schemaPaths(show(file), file)));
  const refreshTables = !old || changed.some(file => drizzle.test(file) || schemas.has(file));
  const tables = refreshTables ? Object.create(null) : old.tables;
  if (refreshTables) {
    for (const file of schemas) parseTables(file, show(file), tables);
  }

  const names = new Set(files.filter(file => /^src\/modules\/[^/]+\//.test(file)).map(moduleOf));
  const links = new Map();
  for (const [name, table] of Object.entries(tables)) {
    names.add(table.module);
    if (!links.has(table.module)) links.set(table.module, []);
    links.get(table.module).push(name);
  }
  const touched = new Set(changed?.filter(file => file.startsWith('src/modules/')).map(moduleOf));
  const modules = Object.create(null), scan = [];
  for (const name of [...names].sort()) {
    if (old && !touched.has(name) && Object.hasOwn(old.modules, name)) {
      modules[name] = old.modules[name];
    } else {
      const spec = 'src/modules/' + name + '/docs/SPEC.md';
      modules[name] = files.includes(spec) ? parseSpec(spec, show(spec)) : parseSpec(null, '');
      scan.push(name);
    }
    // A config alone can change table ownership without touching a module.
    modules[name].tables = links.get(name) || [];
  }
  readGuards(git, sha, scan, modules);
  return { modules, tables };
}

function collect({ name, gitDir, ref, fetch }, options) {
  const dir = options['out-dir'];
  const file = jsonPath(dir, name), git = gitAt(gitDir);
  if (options['if-stale'] && !options['no-fetch'] && fetch) {
    fetchIfDue(git, jsonPath(dir, name + '.state'), fetch);
  }
  const sha = git('rev-parse', '--verify', '--end-of-options', ref + '^{commit}').trim();
  const prefix = 'repo-ontology: ' + name;
  const previous = options['if-stale'] && readJson(file);
  const old = previous?.version === 1 && previous.repo === name && previous.ref === ref
    && /^[a-f0-9]{40,64}$/.test(previous.sha) && previous.modules && previous.tables ? previous : null;
  if (old?.sha === sha) {
    console.log(prefix, 'current', sha.slice(0, 7));
    return;
  }
  const { modules, tables } = snapshot(git, sha, old);
  writeJson(file, { version: 1, repo: name, ref, sha, generatedUtc: new Date().toISOString(), modules, tables });
  console.log(prefix, 'wrote', sha.slice(0, 7), Object.keys(modules).length, 'modules,', Object.keys(tables).length, 'tables');
}

function main() {
  const { values } = parseArgs({ options: {
    config: { type: 'string' }, repo: { type: 'string' }, 'out-dir': { type: 'string', default: defaultDir },
    'if-stale': { type: 'boolean' }, 'no-fetch': { type: 'boolean' },
  } });
  if (!values.config || envPath.test(path.resolve(values.config))) throw new Error('expected a valid --config file');
  const config = readJson(values.config);
  if (!Array.isArray(config?.repos)) throw new Error('invalid repo configuration');
  const repos = config.repos.filter(repo => !values.repo || repo.name === values.repo);
  if (!repos.length) throw new Error('unknown repository');
  for (const repo of repos) collect(repo, values);
}

module.exports = { defaultDir, jsonPath, moduleOf, readJson };
if (require.main === module) {
  try { main(); }
  catch (error) { console.error('repo-ontology:', error.message); process.exitCode = 1; }
}
