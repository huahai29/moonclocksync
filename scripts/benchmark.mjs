// Measure fresh Node processes. Compilation is outside the timed section.
// The MoonBit executable builds the inputs, runs the library and checks answers.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { availableParallelism, cpus, release, tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { isMain } from './is-main.mjs';
import { parseArgs } from 'node:util';

const root = fileURLToPath(new URL('../', import.meta.url));
const suite = ['tests/benchmark/main.mbt', 'tests/benchmark/joint.mbt', 'tests/benchmark/moon.pkg'];
const tasks = ['calibrate', 'audit', 'edges', 'csv', 'timeline', 'network', 'joint', 'conflict'];
const sizes = { quick: [1000, 512, 2048, 2048, 4096, 16, 2048, 64], full: [16000, 16000, 100000, 100000, 200000, 128, 100000, 512] };
const samples = { quick: 1, full: 5 };
const sha = text => createHash('sha256').update(text).digest('hex');
const digest = /^[0-9a-f]{64}$/;

function command(binary, args, cwd, timeout = 120_000) {
  const result = spawnSync(binary, args, { cwd, timeout, encoding: 'utf8' });
  if (result.error) throw result.error;
  if (result.status !== 0) throw Error(binary + ' failed: ' + (result.stderr || result.signal));
  return result;
}

export function benchmarkArtifact(stdout) {
  const artifacts = stdout.trim().split(/\r?\n/).map(line => JSON.parse(line))
    .filter(a => a.$message_type === 'artifact' && a.package === 'huahai29/moonclocksync/tests/benchmark');
  assert.equal(artifacts.length, 1, 'Expected one benchmark artifact');
  const file = artifacts[0].path;
  assert.ok(typeof file === 'string' && file.length > 0, 'Missing benchmark path');
  return file;
}

export function separateBaseline(baseline, target) {
  const info = path => statSync(path, { bigint: true, throwIfNoEntry: false });
  const a = info(baseline);
  const b = info(target);
  if (resolve(baseline) === resolve(target) ||
      (a && b && (a.ino === 0n || b.ino === 0n || (a.dev === b.dev && a.ino === b.ino)))) {
    throw Error('Save the baseline under a separate filename');
  }
}

// Both trees are paired with exactly the current harness. No installation,
// repository edits, recursive source-tree copy, or stale build artifacts.
function build(source, work, label, environment) {
  const dir = join(work, label);
  const files = ['moon.mod', 'moon.pkg', 'cmd/main/moon.pkg'];
  for (const folder of ['', 'cmd/main']) {
    for (const name of readdirSync(join(source, folder))) {
      if (name.endsWith('.mbt') && !/_(?:wb|bb)?test\.mbt$/.test(name)) files.push(join(folder, name));
    }
  }
  for (const [base, paths] of [[source, files], [root, [...suite, 'scripts/version.mjs']]]) {
    for (const file of paths) {
      mkdirSync(dirname(join(dir, file)), { recursive: true });
      copyFileSync(join(base, file), join(dir, file));
    }
  }
  command(process.execPath, ['scripts/version.mjs'], dir);
  const moon = process.platform === 'win32' ? 'moon.exe' : 'moon';
  const result = command(moon, ['build', '--frozen', '--target', 'js', '--release', '--output-json', 'tests/benchmark'], dir);
  return { dir, file: benchmarkArtifact(result.stdout), report: { schema: 1, environment, cases: {} } };
}

function measure({ dir, file, report }, task) {
  const mode = report.environment.mode;
  const start = performance.now();
  // Keep diagnostics on stderr. Read only the two structured stdout records.
  const child = 'require(process.argv[1]);console.log(JSON.stringify({maxRSS_KiB:process.resourceUsage().maxRSS}))';
  const { stdout } = command(process.execPath, ['-e', child, file, task, mode], dir, 60_000);
  const ms = performance.now() - start;
  const records = stdout.trim().split(/\r?\n/);
  assert.equal(records.length, 2, 'Expected workload and resource records');
  const [data, usage] = records.map(line => JSON.parse(line));
  assert.ok(Number.isSafeInteger(usage.maxRSS_KiB) && usage.maxRSS_KiB > 0, 'Invalid peak RSS');
  assert.equal(data.task, task);
  report.generator ??= data.generator;
  assert.deepEqual(data.generator, report.generator);
  const row = report.cases[task] ??= { size: data.size, checked: data.checked, ms: [], maxRSS_KiB: [] };
  assert.equal(data.size, row.size);
  assert.equal(data.checked, row.checked);
  row.ms.push(ms);
  row.maxRSS_KiB.push(usage.maxRSS_KiB);
}

// Always derive medians from raw samples, including saved reports.
export function summarize({ schema, environment: env, generator, cases }) {
  assert.equal(schema, 1);
  assert.equal(generator.name, 'MoonClockSync');
  assert.match(generator.version, /^\d+\.\d+\.\d+$/);
  assert.match(generator.source_digest, /^sha256:[0-9a-f]{64}$/);
  assert.ok(Object.hasOwn(samples, env.mode));
  for (const key of ['node', 'moonc', 'platform', 'arch', 'kernel', 'cpu']) assert.ok(typeof env[key] === 'string' && env[key]);
  assert.ok(Number.isInteger(env.cores) && env.cores > 0);
  assert.match(env.suite, digest);
  assert.match(env.options, digest);
  assert.deepEqual(Object.keys(cases).sort(), [...tasks].sort());
  return tasks.map((task, i) => {
    const row = cases[task];
    assert.equal(row.size, sizes[env.mode][i]);
    assert.equal(row.checked, row.size - Number(task === 'calibrate' || task === 'edges'));
    function median(values, cap) {
      assert.ok(Array.isArray(values) && values.length === samples[env.mode]);
      for (const v of values) assert.ok(Number.isFinite(v) && v > 0 && v <= cap, task + ' invalid or over budget');
      return [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)];
    }
    return { task, size: row.size, ms: median(row.ms, 60_000), MiB: median(row.maxRSS_KiB, 512 * 1024) / 1024 };
  });
}

export function regressions(current, base) {
  assert.equal(current.environment.mode, 'full', 'comparison requires full samples');
  assert.deepEqual(current.environment, base.environment, 'different benchmark environment or workload');
  const old = summarize(base);
  const failures = [];
  for (const [i, now] of summarize(current).entries()) {
    if (now.ms > Math.max(old[i].ms * 1.35, old[i].ms + 30)) failures.push(now.task + ' time');
    if (now.MiB > Math.max(old[i].MiB * 1.25, old[i].MiB + 16)) failures.push(now.task + ' RSS');
  }
  return failures;
}

export function readBaseline(text, environment) {
  const saved = JSON.parse(text);
  assert.ok(saved && typeof saved === 'object', 'invalid benchmark baseline');
  assert.deepEqual(saved.environment, environment, 'different benchmark environment or workload');
  summarize(saved);
  return saved;
}

function main() {
  const { values: { quick, against, baseline } } = parseArgs({ options: {
    quick: { type: 'boolean' }, against: { type: 'string' }, baseline: { type: 'string' },
  } });
  if ([quick, against, baseline].filter(v => v !== undefined).length > 1 || against === '' || baseline === '') {
    throw Error('Choose at most one of --quick, --against DIR, --baseline REPORT');
  }
  const mode = quick ? 'quick' : 'full';
  const compiler = command('moonc', ['-v'], root);
  const environment = {
    mode, node: process.version, moonc: (compiler.stdout + compiler.stderr).trim(),
    platform: process.platform, arch: process.arch, kernel: release(),
    cpu: cpus()[0].model, cores: availableParallelism(), options: sha(process.env.NODE_OPTIONS ?? ''),
    suite: sha([...suite, 'scripts/benchmark.mjs'].map(f => readFileSync(join(root, f), 'utf8').replaceAll('\r\n', '\n')).join('\0')),
  };
  const output = join(root, 'artifacts', 'benchmarks');
  if (baseline) separateBaseline(baseline, join(output, 'current.json'));
  const saved = baseline && readBaseline(readFileSync(baseline, 'utf8'), environment);
  const work = mkdtempSync(join(tmpdir(), 'mcs-bench-'));
  try {
    const current = build(root, work, 'current', environment);
    const previous = against && build(resolve(against), work, 'previous', environment);
    const base = previous?.report ?? saved;
    for (const task of tasks) {
      for (let i = 0; i < samples[mode]; i++) {
        const pair = previous ? [current, previous] : [current];
        for (const entry of i % 2 ? pair.reverse() : pair) measure(entry, task);
      }
    }
    mkdirSync(output, { recursive: true });
    for (const [name, report] of [['current', current.report], ['previous', base]]) {
      if (!report) continue;
      console.log(name, report.generator.version, mode);
      console.table(summarize(report).map(r => ({ ...r, ms: r.ms.toFixed(1), MiB: r.MiB.toFixed(2) })));
      if (name === 'current' || previous) {
        const target = join(output, quick ? 'quick.json' : name + '.json');
        writeFileSync(target, JSON.stringify(report, null, 2) + '\n');
      }
    }
    if (base) {
      const failures = regressions(current.report, base);
      if (failures.length) throw Error('Benchmark regression: ' + failures.join(', '));
      console.log('No benchmark regressions above configured thresholds.');
    }
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

if (isMain(import.meta)) main();
