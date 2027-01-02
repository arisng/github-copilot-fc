#!/usr/bin/env node
// Lint every imported OpenPencil document with the accessibility preset.
//
// The documents are derived artifacts (.openpencil/ is gitignored), so this
// script only reports: it never edits a .fig. A finding is fixed in the
// prototype sources, then recaptured and re-imported.
//
// OpenPencil is an optional checkpoint, so the script reports by default and
// never fails the run for findings. Pass --strict to make any accessibility
// error exit 1 (for a deliberate gate).
//
// Exit 0 when all documents are clean or when findings were only reported,
// 1 with --strict when any document has an accessibility error, and 2 when
// there is nothing to lint (no documents imported yet).

import { spawnSync } from 'node:child_process';
import { existsSync, readdirSync } from 'node:fs';
import path from 'node:path';
import process from 'node:process';
import { fileURLToPath } from 'node:url';

const isWindows = process.platform === 'win32';
const protoDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const strict = process.argv.slice(2).includes('--strict');

function quoteWindows(arg) {
  return `"${String(arg).replace(/"/g, '\\"')}"`;
}

function runOpenpencil(args) {
  if (isWindows) {
    const line = ['openpencil', ...args].map(quoteWindows).join(' ');
    return spawnSync(line, { encoding: 'utf8', shell: true });
  }
  return spawnSync('openpencil', args, { encoding: 'utf8' });
}

function describeFailure(result) {
  if (result.error) return result.error.message;
  const detail = `${result.stderr || result.stdout || ''}`.trim().split(/\r?\n/)[0];
  return detail || `openpencil exited ${result.status}`;
}

const openpencilDir = path.join(protoDir, '.openpencil');
const docs = existsSync(openpencilDir)
  ? readdirSync(openpencilDir, { withFileTypes: true })
      .filter((entry) => entry.isFile() && entry.name.toLowerCase().endsWith('.fig'))
      .map((entry) => entry.name)
      .sort((a, b) => a.localeCompare(b))
  : [];

if (docs.length === 0) {
  console.log('No OpenPencil documents in .openpencil/. Capture and import first (see proto:capture).');
  process.exit(2);
}

let total = 0;
for (const name of docs) {
  const docPath = path.join(openpencilDir, name);
  const result = runOpenpencil(['lint', docPath, '--preset', 'accessibility', '--json']);
  let report;
  try {
    report = JSON.parse(result.stdout || '');
  } catch {
    console.error(`openpencil lint failed for ${name}: ${describeFailure(result)}`);
    process.exit(1);
  }

  const errorCount = Number(report.errorCount) || 0;
  total += errorCount;
  const baseName = path.basename(name).replace(/\.[^.]+$/, '');
  console.log(`${baseName.padEnd(28)} errors=${errorCount}`);

  const groups = new Map();
  for (const item of Array.isArray(report.messages) ? report.messages : []) {
    if (!item || item.severity !== 'error') continue;
    const tail = Array.isArray(item.nodePath) ? item.nodePath.slice(-2).join('/') : '';
    const key = `${item.ruleId} :: ${tail}`;
    const group = groups.get(key) || { count: 0, message: item.message || '' };
    group.count += 1;
    groups.set(key, group);
  }
  const sorted = [...groups.entries()].sort(
    (a, b) => b[1].count - a[1].count || a[0].localeCompare(b[0]),
  );
  for (const [key, group] of sorted) {
    console.log(`    ${group.count}x ${key} | ${group.message}`);
  }
}

console.log('');
console.log(`TOTAL accessibility errors: ${total}`);
if (total > 0 && strict) process.exit(1);
