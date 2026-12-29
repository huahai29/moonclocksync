import assert from 'node:assert/strict';
import test from 'node:test';
import { linkSync, mkdtempSync, rmdirSync, unlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { benchmarkArtifact, separateBaseline, readBaseline, regressions, summarize } from '../scripts/benchmark.mjs';

function report() {
  function row(size, checked) {
    return { size, checked, ms: [500, 100, 100, 100, 1], maxRSS_KiB: Array(5).fill(128 * 1024) };
  }
  return {
    schema: 1,
    generator: { name: 'MoonClockSync', version: '0.11.0', source_digest: 'sha256:' + 'a'.repeat(64) },
    environment: {
      mode: 'full', suite: '1'.repeat(64), options: '0'.repeat(64), platform: 'test',
      kernel: 'kernel', arch: 'test', cpu: 'test', cores: 1, node: 'v22', moonc: 'v1.0',
    },
    cases: { calibrate: row(16000, 15999), audit: row(16000, 16000), edges: row(100000, 99999), csv: row(100000, 100000), timeline: row(200000, 200000),
      network: row(128, 128), joint: row(100000, 100000), conflict: row(512, 512) },
  };
}

test('one slow start or high peak cannot trigger a regression, sustained changes can', () => {
  const current = report();
  current.generator.version = '0.12.0';
  current.cases.audit.maxRSS_KiB[2] *= 2;
  current.cases.csv.ms.fill(135);
  assert.deepEqual(regressions(current, report()), []);
  current.cases.csv.ms.fill(136, 2);
  current.cases.audit.maxRSS_KiB.fill(161 * 1024, 2);
  assert.deepEqual(regressions(current, report()), ['audit RSS', 'csv time']);
});

test('absolute margins prevent noise on small workloads; medians come from samples', () => {
  const old = report();
  old.cases.edges.ms.fill(10);
  old.cases.edges.maxRSS_KiB.fill(32 * 1024);
  const next = structuredClone(old);
  next.cases.edges.ms.fill(40);
  next.cases.edges.maxRSS_KiB.fill(48 * 1024);
  old.cases.edges.median = 1;
  assert.deepEqual(regressions(next, old), []);
  assert.equal(summarize(old)[0].ms, 100);
  assert.equal(old.cases.calibrate.ms[0], 500);
});

test('reject stale or malformed reports, partial work and mismatched environments', () => {
  for (const change of [
    r => { r.environment.mode = 'quick'; },
    r => { r.environment.suite = '2'.repeat(64); },
    r => { r.environment.node = 'v23'; },
    r => { r.environment.cores = 2; },
    r => { delete r.cases.csv; },
    r => { delete r.cases.timeline; },
    r => { r.cases.timeline.checked--; },
    r => { r.cases.edges.checked--; },
    r => { r.cases.audit.ms.pop(); },
    r => { r.cases.audit.ms[2] = NaN; },
    r => { r.cases.csv.maxRSS_KiB[0] = 0; },
    r => { r.cases.calibrate.maxRSS_KiB[0] = 513 * 1024; },
    r => { r.generator.source_digest = 'incorrect'; },
  ]) {
    const other = report();
    change(other);
    assert.throws(() => regressions(other, report()));
    assert.throws(() => regressions(report(), other));
  }
});

test('ordered merge detects both time and memory regressions independently of CSV sorting', () => {
  const next = report();
  next.cases.timeline.ms.fill(200);
  next.cases.timeline.maxRSS_KiB.fill(192 * 1024);
  assert.deepEqual(regressions(next, report()), ['timeline time', 'timeline RSS']);
});

test('empty saved data never disables the requested comparison', () => {
  const { environment } = report();
  assert.deepEqual(readBaseline(JSON.stringify(report()), environment), report());
  for (const value of [null, false, 0, '', {}, []]) {
    assert.throws(() => readBaseline(JSON.stringify(value), environment));
  }
});

test('clock network, alignment and fault workloads each enforce their declared size', () => {
  for (const name of ['network', 'joint', 'conflict']) {
    const changed = report();
    changed.cases[name].checked--;
    assert.throws(() => summarize(changed));
    const slow = report();
    slow.cases[name].ms.fill(200);
    assert.deepEqual(regressions(slow, report()), [name + ' time']);
  }
});

test('benchmark chooses exactly one artifact for the requested package', () => {
  const row = pkg => JSON.stringify({ $message_type: 'artifact', package: pkg, path: 'test.js' });
  const log = row('other');
  const valid = row('huahai29/moonclocksync/tests/benchmark');
  assert.equal(benchmarkArtifact([log, valid].join('\r\n')), 'test.js');
  assert.throws(() => benchmarkArtifact(log), /one benchmark artifact/);
  assert.throws(() => benchmarkArtifact([valid, valid].join('\n')), /one benchmark artifact/);
  assert.throws(() => benchmarkArtifact(valid.replace('test.js', '')), /path/);
});

test('baseline cannot alias the live benchmark file through a hard link', () => {
  const dir = mkdtempSync(join(tmpdir(), 'mcs-baseline-'));
  const current = join(dir, 'current.json');
  const alias = join(dir, 'old.json');
  let linked = false;
  try {
    writeFileSync(current, 'prior');
    assert.throws(() => separateBaseline(current, current), /separate filename/);
    separateBaseline(current, alias);
    linkSync(current, alias);
    linked = true;
    assert.throws(() => separateBaseline(alias, current), /separate filename/);
  } finally {
    if (linked) unlinkSync(alias);
    unlinkSync(current);
    rmdirSync(dir);
  }
});
