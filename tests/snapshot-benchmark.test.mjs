import assert from 'node:assert/strict';
import test from 'node:test';
import { comparePair, summarize } from '../scripts/benchmark-snapshot.mjs';

function fixture() {
  const report = {
    status: 'passed', devices: Array(8).fill({ diagnosis: 'direct' }), faults: [],
    events: Array.from({ length: 32 }, (_, i) => ({ id: String(i), latest_s: 1 })),
  };
  const refit = {
    generator: { version: '0.15.0' }, reports: [report], marks: 72, reuse: false, ms: 40, maxRSS_KiB: 4096,
  };
  return { refit, reuse: { ...structuredClone(refit), reuse: true, ms: 50 } };
}

test('paired measurements require identical ordered events, bounds and diagnostics', () => {
  assert.match(comparePair(fixture(), 1, 72), /^[0-9a-f]{64}$/);
  for (const change of [
    r => r.reports[0].events.reverse(),
    r => { r.reports[0].events[0].latest_s += Number.EPSILON; },
    r => { r.reports[0].devices[1].diagnosis = 'disconnected'; },
    r => { r.reports[0].status = 'insufficient'; },
    r => { r.reports.length = 0; },
    r => { r.generator.version = 'stale'; },
    r => { r.marks--; },
    r => { r.reuse = false; },
    r => { r.ms = NaN; },
    r => { r.maxRSS_KiB = 0; },
  ]) {
    const pair = fixture();
    change(pair.reuse);
    assert.throws(() => comparePair(pair, 1, 72));
  }
});

test('speedup uses independent medians, allowing a slower snapshot result', () => {
  const samples = [fixture(), fixture(), fixture()];
  samples[0].reuse.ms = 1000;
  samples[1].refit.ms = 100;
  samples[2].reuse.maxRSS_KiB = 100 * 1024;
  assert.deepEqual(summarize(samples), {
    refit_ms: 40, reuse_ms: 50, speedup: 0.8, refit_MiB: 4, reuse_MiB: 4,
  });
  assert.throws(() => summarize([]));
});
