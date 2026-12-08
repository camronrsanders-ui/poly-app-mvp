#!/usr/bin/env node
/**
 * Security-rules test gate: DISCOVER and run every rules test in this
 * directory, and fail if any file on disk is not executed.
 *
 * History: package.json used to name each test file by hand. The list
 * drifted — profile_views.rules.test.mjs (who-viewed privacy rules),
 * shared_moments.rules.test.mjs and shared_plans.rules.test.mjs existed
 * on disk but were never run, while CI reported the rules job green.
 * Discovery is now the single source of truth: any *.rules.test.mjs file
 * present in this directory is executed, and the guard below compares
 * the on-disk set against the executed set so a future file can never
 * be silently skipped again.
 */
import { readdirSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const RULES_TEST_FILE = /\.rules\.test\.mjs$/;

// The on-disk truth: every rules test file in this directory.
const discovered = readdirSync(here)
  .filter((name) => RULES_TEST_FILE.test(name))
  .sort();

if (discovered.length === 0) {
  console.error(
    'rules-test gate: discovery found no *.rules.test.mjs files in ' +
      `${here} — refusing to pass an empty gate.`,
  );
  process.exit(1);
}

// What this run will execute. Kept as a separate set from `discovered`
// so the guard below can catch any future change that runs only a
// subset of the files on disk.
const filesToRun = [...discovered];

const executed = [];
const failed = [];
for (const file of filesToRun) {
  console.log(`\n=== ${file} ===`);
  const result = spawnSync(process.execPath, ['--test', file], {
    cwd: here,
    stdio: 'inherit',
  });
  executed.push(file);
  if (result.error || result.status !== 0) {
    failed.push(file);
  }
}

// Guard: every file discovered on disk must have been executed.
const notExecuted = discovered.filter((file) => !executed.includes(file));
if (notExecuted.length > 0) {
  console.error(
    'rules-test gate: files present on disk but NOT executed: ' +
      notExecuted.join(', '),
  );
  process.exit(1);
}

console.log(
  `\nrules-test gate: executed ${executed.length}/${discovered.length} rules test files.`,
);
if (failed.length > 0) {
  console.error(`rules-test gate: failing files: ${failed.join(', ')}`);
  process.exit(1);
}
