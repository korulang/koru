#!/usr/bin/env node

/**
 * Generate docs/store-capability.md — a pure projection of the store's
 * acceptance pins.
 *
 * Model (tests ARE the spec):
 *   - Every pin under tests/regression/600_STDLIB/690_STORE/ is one
 *     canonical capability (`run`) or one canonical refusal (`refuse`,
 *     declared by MUST_ERROR).
 *   - A pin's status is decided by the marker vocabulary the harness
 *     itself uses, with the harness's precedence (scripts/save-snapshot.js):
 *         BENCHMARK > TODO > SKIP > BROKEN > SUCCESS+FAILURE > SUCCESS > FAILURE
 *     so this doc cannot disagree with the run — a `broken` pin here is a
 *     `broken` test there.
 *   - Why a pin is not green is read from the marker that decided it
 *     (BROKEN/TODO/SKIP reason line). `NEEDS_RULING` rides alongside and is
 *     a queue, never a status — it cannot flatter the pass rate.
 *   - The module map is mechanical: part name = filename stem.
 *
 * The output is regenerated from the tree, never authored. If a claim
 * about what the store can hold is not visible here, it is not pinned —
 * and prose in a code header is not evidence.
 *
 *   node scripts/generate-store-capability.mjs
 *
 * Deliberately .mjs: this repo has no package.json "type": "module".
 */

import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '..');
const CLUSTER = path.join(ROOT, 'tests/regression/600_STDLIB/690_STORE');
const MODULE_DIR = path.join(ROOT, 'koru_std');
const OUTPUT = path.join(ROOT, 'docs/store-capability.md');

const PIN_RE = /^690_(\d+)_(.+)$/;

// Marker files the harness honors (scripts/save-snapshot.js). Their presence
// is the only status signal; their first line is the reason.
const MARKERS = ['BENCHMARK', 'TODO', 'SKIP', 'BROKEN', 'MUST_ERROR', 'MUST_RUN', 'SUCCESS', 'FAILURE', 'NEEDS_RULING'];

function markerText(dir, name) {
  const file = path.join(dir, name);
  if (!fs.existsSync(file)) return null;
  try {
    return (fs.readFileSync(file, 'utf8').split(/\r?\n/, 1)[0] ?? '').trim();
  } catch {
    return '';
  }
}

// The harness's precedence, verbatim — see save-snapshot.js.
function pinStatus(has) {
  if (has('BENCHMARK')) return 'benchmark';
  if (has('TODO')) return 'todo';
  if (has('SKIP')) return 'skipped';
  if (has('BROKEN')) return 'broken';
  if (has('SUCCESS') && has('FAILURE')) return 'unknown';
  if (has('SUCCESS')) return 'success';
  if (has('FAILURE')) return 'failure';
  return 'untested';
}

// The leading comment block of a pin's input.k — the pin states its own
// intent there, so the doc quotes it rather than inventing a summary.
function pinComment(dir) {
  try {
    const lines = fs.readFileSync(path.join(dir, 'input.k'), 'utf8').split(/\r?\n/);
    const parts = [];
    for (const line of lines) {
      if (/^\s*\/\//.test(line)) parts.push(line.replace(/^\s*\/\/+\s?/, ''));
      else if (parts.length) break;
      else if (line.trim() === '') continue;
      else break;
    }
    return parts.join(' ').replace(/\s+/g, ' ').trim();
  } catch {
    return '';
  }
}

// One sentence, stripped of the pin's own ordinal prefix, escaped for a
// markdown cell. Long pins get their first sentence; the rest stays in the
// pin, where it belongs.
function pinDescription(dir) {
  const text = pinComment(dir).replace(/^690_\d+\s*[—-]\s*/, '');
  if (!text) return '_(no description)_';
  const firstSentence = text.split(/(?<=\.)\s/)[0];
  let s = firstSentence.length <= 150 ? firstSentence : text;
  s = s.length > 150 ? `${s.slice(0, 147)}...` : s;
  return s.replace(/\|/g, '\\|');
}

function classifyPin(name) {
  const dir = path.join(CLUSTER, name);
  const has = (m) => fs.existsSync(path.join(dir, m));
  if (!has('input.k') && !MARKERS.some(has)) return null;
  const status = pinStatus(has);
  // Why this pin is not green, in the harness's own words.
  const reasonMarker = { benchmark: 'BENCHMARK', todo: 'TODO', skipped: 'SKIP', broken: 'BROKEN', failure: 'FAILURE' }[status];
  const reason = reasonMarker ? markerText(dir, reasonMarker) || '' : '';
  const ord = PIN_RE.exec(name)[1];
  return {
    name,
    dir,
    ordinal: Number(ord),
    slug: PIN_RE.exec(name)[2],
    kind: has('MUST_ERROR') ? 'refuse' : 'run',
    status,
    reason,
    ruling: markerText(dir, 'NEEDS_RULING'),
  };
}

function readPins() {
  return fs
    .readdirSync(CLUSTER, { withFileTypes: true })
    .filter((e) => e.isDirectory() && PIN_RE.test(e.name))
    .map((e) => classifyPin(e.name))
    .filter(Boolean)
    .sort((a, b) => a.ordinal - b.ordinal);
}

// The family map is mechanical on purpose: the part name is the filename
// stem (`store.take.kz` → `take`), which cannot drift with header prose.
function readModules() {
  return fs
    .readdirSync(MODULE_DIR)
    .filter((f) => /^store(\.|$)/.test(f) && f.endsWith('.kz'))
    .sort()
    .map((f) => ({
      file: f,
      part: f === 'store.kz' ? '(driver)' : f.replace(/^store\./, '').replace(/\.kz$/, ''),
      bytes: fs.statSync(path.join(MODULE_DIR, f)).size,
    }));
}

function gitSnapshot() {
  try {
    const sha = execFileSync('git', ['rev-parse', '--short', 'HEAD'], { cwd: ROOT }).toString().trim();
    const iso = execFileSync('git', ['log', '-1', '--format=%cI'], { cwd: ROOT }).toString().trim();
    return `${sha} @ ${iso}`;
  } catch {
    return 'unknown';
  }
}

const CELL = {
  success: 'success',
  failure: '**failure**',
  broken: '**broken**',
  todo: 'todo',
  skipped: 'skipped',
  benchmark: 'benchmark',
  unknown: '?',
  untested: 'untested',
};

function render(pins, modules) {
  const count = (s) => pins.filter((p) => p.status === s).length;
  const notGreen = pins.filter((p) => p.status !== 'success');
  const refusals = pins.filter((p) => p.kind === 'refuse');
  const queued = pins.filter((p) => p.ruling);
  const out = [];

  out.push('# Store capability — a projection of the pins');
  out.push('');
  out.push('> **Generated. Do not edit by hand.** Regenerate with');
  out.push('> `node scripts/generate-store-capability.mjs`.');
  out.push('>');
  out.push(`> Snapshot: \`${gitSnapshot()}\``);
  out.push('');
  out.push('Every row is one pin under `tests/regression/600_STDLIB/690_STORE/`.');
  out.push('A pin is either a **capability** (`run` — the store does this and the');
  out.push('output matches) or a **refusal** (`refuse`, a `MUST_ERROR` marker — the');
  out.push('store rejects this at compile time and the refusal matches).');
  out.push('');
  out.push('Status uses the harness\'s own vocabulary and precedence, so this doc');
  out.push('cannot disagree with a run: `BENCHMARK > TODO > SKIP > BROKEN >');
  out.push('SUCCESS+FAILURE > SUCCESS > FAILURE`. `NEEDS_RULING` is not a status —');
  out.push('it is a queue, and a parked question never becomes a pass.');
  out.push('');
  out.push('A pin that is not green is **not evidence that the store cannot do**');
  out.push('something. Read its marker: `broken` pins were retired with a reason,');
  out.push('`todo` pins do not run yet, `failure` is the only verdict that claims a');
  out.push('green was expected and did not happen.');
  out.push('');
  out.push('## Counts');
  out.push('');
  out.push('| pins | success | broken | todo | skipped | failure | untested |');
  out.push('|---:|---:|---:|---:|---:|---:|---:|');
  out.push(
    `| ${pins.length} | ${count('success')} | ${count('broken')} | ${count('todo')} | ${count('skipped')} | ` +
      `${count('failure')} | ${count('untested') + count('unknown') + count('benchmark')} |`,
  );
  out.push('');
  out.push(`Refusal pins: ${refusals.filter((p) => p.status === 'success').length} of ${refusals.length} green.`);
  out.push('');

  if (queued.length) {
    out.push('## Waiting on a ruling');
    out.push('');
    out.push('`NEEDS_RULING` — the verdict is blocked on a decision, not on work.');
    out.push('');
    out.push('| pin | question |');
    out.push('|---|---|');
    for (const p of queued) out.push(`| \`${p.name}\` | ${(p.ruling || '').replace(/\|/g, '\\|')} |`);
    out.push('');
  }

  out.push('## Module family');
  out.push('');
  out.push('The `~part` joins at the foot of `store.kz` pull these in; the part name');
  out.push('is the filename stem, so this table cannot drift from the tree.');
  out.push('');
  out.push('| module | part | KB |');
  out.push('|---|---|---:|');
  for (const m of modules) {
    out.push(`| \`${m.file}\` | ${m.part === '(driver)' ? '(driver)' : `\`${m.part}\``} | ${(m.bytes / 1024).toFixed(0)} |`);
  }
  out.push('');

  if (notGreen.length) {
    out.push('## Not green');
    out.push('');
    out.push('Every pin that is not `success`, with the reason its marker carries.');
    out.push('');
    out.push('| pin | kind | status | reason (marker) | what the pin is |');
    out.push('|---|---|---|---|---|');
    for (const p of notGreen) {
      const reason = p.reason ? p.reason.replace(/\|/g, '\\|') : '—';
      out.push(`| \`${p.name}\` | ${p.kind} | ${CELL[p.status]} | ${reason} | ${pinDescription(p.dir)} |`);
    }
    out.push('');
  }

  out.push('## Pin index');
  out.push('');
  out.push('| # | pin | kind | status | what |');
  out.push('|---:|---|---|---|---|');
  for (const p of pins) {
    out.push(
      `| ${p.ordinal} | \`${p.slug}\` | ${p.kind} | ${CELL[p.status]} | ${pinDescription(p.dir)} |`,
    );
  }
  out.push('');
  return `${out.join('\n')}`;
}

const pins = readPins();
const modules = readModules();
fs.mkdirSync(path.dirname(OUTPUT), { recursive: true });
fs.writeFileSync(OUTPUT, render(pins, modules));

const count = (s) => pins.filter((p) => p.status === s).length;
console.log(
  `wrote ${path.relative(ROOT, OUTPUT)} — ${pins.length} pins: ` +
    `${count('success')} success, ${count('broken')} broken, ${count('todo')} todo, ` +
    `${count('skipped')} skipped, ${count('failure')} failure, ${count('untested')} untested; ` +
    `${modules.length} modules`,
);
