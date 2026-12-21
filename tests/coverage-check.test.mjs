import assert from 'node:assert/strict';
import test from 'node:test';
import { summarizeCoverage } from '../scripts/coverage-check.mjs';

test('summarizeCoverage enforces per-file and total budgets', () => {
  const report = {
    source_files: [
      { name: 'a.mbt', coverage: [1, 1, null, 0] },
      { name: 'b.mbt', coverage: [2, 1] },
      { name: 'cmd/main/main.mbt', coverage: [0, 0] },
    ],
  };
  const summary = summarizeCoverage(report, ['a.mbt', 'b.mbt'], {
    max_uncovered: 2,
    files: { 'a.mbt': 1, 'b.mbt': 0 },
  });
  assert.equal(summary.executable, 5);
  assert.equal(summary.covered, 4);
  assert.equal(summary.uncovered, 1);
  assert.equal(summary.percent, 80);

  assert.throws(
    () =>
      summarizeCoverage(report, ['a.mbt', 'b.mbt'], {
        max_uncovered: 1,
        files: { 'a.mbt': 0, 'b.mbt': 0 },
      }),
    /uncovered regression: a\.mbt/,
  );

  assert.throws(
    () =>
      summarizeCoverage(report, ['a.mbt', 'b.mbt'], {
        max_uncovered: 0,
        files: { 'a.mbt': 1, 'b.mbt': 0 },
      }),
    /total uncovered regression/,
  );

  assert.throws(
    () =>
      summarizeCoverage(report, ['a.mbt', 'missing.mbt'], {
        max_uncovered: 5,
        files: { 'a.mbt': 1, 'missing.mbt': 0 },
      }),
    /missing core source: missing\.mbt/,
  );
});
