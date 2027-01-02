#!/usr/bin/env node
// Run a Python script with the platform's Python launcher.
//
//   node tools/run-python.mjs <script> [args...]
//
// macOS and Linux try python3 first and fall back to python; Windows tries
// python first and falls back to python3. The first candidate that answers
// `--version` runs the script with inherited stdio and its exit code.

import { spawnSync } from 'node:child_process';
import process from 'node:process';

const isWindows = process.platform === 'win32';

function quoteWindows(arg) {
  return `"${String(arg).replace(/"/g, '\\"')}"`;
}

function run(candidate, args, options) {
  if (!isWindows) return spawnSync(candidate, args, options);
  const line = [candidate, ...args].map(quoteWindows).join(' ');
  return spawnSync(line, { ...options, shell: true });
}

function findPython() {
  const candidates = isWindows ? ['python', 'python3'] : ['python3', 'python'];
  for (const candidate of candidates) {
    if (run(candidate, ['--version'], { stdio: 'ignore' }).status === 0) return candidate;
  }
  return null;
}

const args = process.argv.slice(2);
if (args.length === 0) {
  console.error('Usage: node tools/run-python.mjs <script> [args...]');
  process.exit(2);
}

const python = findPython();
if (!python) {
  const candidates = isWindows ? 'python or python3' : 'python3 or python';
  console.error(`No Python interpreter found on PATH (tried ${candidates}); install Python 3 and re-run.`);
  process.exit(1);
}

const result = run(python, args, { stdio: 'inherit' });
if (result.error) {
  console.error(`Failed to run ${python}: ${result.error.message}`);
  process.exit(1);
}
process.exit(result.status ?? 1);
