// Run identical MoonBit workloads in separate Node processes, alternating
// between the public entry points and checking complete reports before saving.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { cpus, release } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

const root = fileURLToPath(new URL('../', import.meta.url));
const suite = ['scripts/benchmark-snapshot.mjs', 'tests/snapshot_bench/main.mbt', 'tests/snapshot_bench/moon.pkg'];
const sha = data => createHash('sha256').update(data).digest('hex');

function run(file, args) {
  const child = spawnSync(file, args, {
    cwd: root, encoding: 'utf8', timeout: 120_000, maxBuffer: 8 * 1024 * 1024,
  });
  if (child.error) throw child.error;
  if (child.status !== 0) throw Error(child.stderr || child.signal || 'Snapshot benchmark failed');
  return child;
}

function build() {
  run(process.execPath, ['scripts/version.mjs']);
  const moon = process.platform === 'win32' ? 'moon.exe' : 'moon';
  const { stdout } = run(moon, [
    'build', '--frozen', '--target', 'js', '--release', '--output-json', 'tests/snapshot_bench',
  ]);
  const artifact = stdout.trim().split('\n').map(line => JSON.parse(line))
    .find(row => row.$message_type === 'artifact' && row.package === 'huahai29/moonclocksync/tests/snapshot_bench');
  assert.ok(artifact?.path, 'missing snapshot benchmark executable');
  return artifact.path;
}

export function comparePair({ refit, reuse }, batches, marks) {
  assert.equal(refit.reuse, false);
  assert.equal(reuse.reuse, true);
  assert.deepEqual(refit.generator, reuse.generator);
  for (const sample of [refit, reuse]) {
    assert.equal(sample.marks, marks);
    assert.equal(sample.reports.length, batches);
    assert.ok(Number.isFinite(sample.ms) && sample.ms > 0);
    assert.ok(Number.isSafeInteger(sample.maxRSS_KiB) && sample.maxRSS_KiB > 0);
  }
  for (const [i, expected] of refit.reports.entries()) {
    assert.equal(expected.events.length, 32);
    assert.equal(expected.devices.length, 8);
    assert.equal(expected.status, i % 5 === 4 ? 'insufficient' : 'passed');
    assert.deepEqual(reuse.reports[i], expected, 'Different report at batch ' + (i + 1));
  }
  return sha(JSON.stringify(refit.reports));
}

export function summarize(samples) {
  assert.ok(samples.length > 0 && samples.length % 2 === 1);
  const median = (path, key) =>
    samples.map(s => s[path][key]).sort((a, b) => a - b)[Math.floor(samples.length / 2)];
  const refit_ms = median('refit', 'ms');
  const reuse_ms = median('reuse', 'ms');
  return {
    refit_ms, reuse_ms, speedup: refit_ms / reuse_ms,
    refit_MiB: median('refit', 'maxRSS_KiB') / 1024,
    reuse_MiB: median('reuse', 'maxRSS_KiB') / 1024,
  };
}

function main() {
  const { values: { quick } } = parseArgs({ options: { quick: { type: 'boolean' } } });
  const mode = quick ? 'quick' : 'full';
  const file = build();
  const compiler = run('moonc', ['-v']);
  const report = {
    schema: 1, mode, clocks: 8, marks: quick ? 72 : 288, events_per_batch: 32,
    environment: {
      platform: process.platform, arch: process.arch, kernel: release(), cpu: cpus()[0].model,
      node: process.version, moonc: (compiler.stdout + compiler.stderr).trim(),
      suite: sha(suite.map(f => readFileSync(join(root, f), 'utf8').replaceAll('\r\n', '\n')).join('\0')),
    },
    cases: [],
  };
  for (const batches of [1, 10, 100]) {
    const samples = [];
    let reports_sha256;
    for (let i = 0; i < (quick ? 1 : 5); i++) {
      const pair = {};
      const order = i % 2 ? ['reuse', 'refit'] : ['refit', 'reuse'];
      for (const path of order) {
        const data = JSON.parse(run(process.execPath, [file, path, String(batches), mode]).stdout);
        report.generator ??= data.generator;
        assert.deepEqual(data.generator, report.generator);
        pair[path] = data;
      }
      const digest = comparePair(pair, batches, report.marks);
      reports_sha256 ??= digest;
      assert.equal(digest, reports_sha256, 'Non-reproducible snapshot result');
      const counters = ({ ms, maxRSS_KiB }) => ({ ms, maxRSS_KiB });
      samples.push({ first: order[0], refit: counters(pair.refit), reuse: counters(pair.reuse) });
    }
    report.cases.push({ batches, reports_sha256, samples, ...summarize(samples) });
  }
  const dir = join(root, 'artifacts', 'benchmarks');
  mkdirSync(dir, { recursive: true });
  const output = join(dir, 'snapshot-' + mode + '.json');
  writeFileSync(output, JSON.stringify(report, null, 2) + '\n');
  console.log('Snapshot benchmark', report.generator.version, mode, output);
  console.table(report.cases.map(r => ({
    batches: r.batches, checked_events: r.batches * report.events_per_batch,
    refit_ms: r.refit_ms.toFixed(2), reuse_ms: r.reuse_ms.toFixed(2), speedup: r.speedup.toFixed(2),
    refit_MiB: r.refit_MiB.toFixed(2), reuse_MiB: r.reuse_MiB.toFixed(2),
  })));
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) main();
