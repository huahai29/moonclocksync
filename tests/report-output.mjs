import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const built = spawnSync('moon', ['build', '--target', 'js', '--release', 'cmd/main'], {
  cwd: root, encoding: 'utf8', timeout: 120_000,
});
assert.equal(built.status, 0, built.stderr);
const main = join(root, '_build/js/release/build/cmd/main/main.js');
const dir = realpathSync.native(mkdtempSync(join(tmpdir(), 'mcs-report-')));
const file = name => join(dir, name);
const example = name => join(root, 'examples', name);
const load = name => readFileSync(file(name), 'utf8');
function cli(args, code = 0, hook = '') {
  const before = hook ? ['--require', file('preload.cjs')] : [];
  if (hook) writeFileSync(file('preload.cjs'), "const fs=require('node:fs');\n" + hook);
  const run = spawnSync(process.execPath, [...before, main, ...args], {
    cwd: dir, encoding: 'utf8', timeout: 45_000, maxBuffer: 16 * 1024 * 1024,
  });
  assert.equal(run.status, code, JSON.stringify(args) + ' ' + run.stderr);
  if (args.includes('--report-out') || code === 2) assert.equal(run.stdout, '');
  return run;
}
const out = path => ['--report-out', path];
const align = ['align', example('reference.csv'), example('device.csv')];
const sync = ['sync', 'PLC', example('sync-marks.csv'), example('sync-events.csv'),
  '--max-error-ms', '1', '--max-rate-ppm', '50', '--anchor-error-ms', '0.05'];
const noTemps = () => assert.deepEqual(readdirSync(dir).filter(f => f.startsWith('.moonclocksync-')), []);
try {
  const untouched = "fs.mkdtempSync = () => { throw Error('unexpected staging'); };";
  const invalid = [...sync, 'extra.csv', '--html', ...out('invalid.json')];
  assert.match(cli(invalid, 2, untouched).stderr, /Use --html without/);
  assert.match(cli(['unknown-task', ...out('invalid.json')], 2, untouched).stderr, /arguments/);
  assert(!existsSync(file('invalid.json')));
  if (process.platform === 'win32') {
    const guard = `const stat = fs.lstatSync;
      fs.lstatSync = (path,...args) => {
        if (String(path).charCodeAt(0) === 92) throw Error('unexpected share access');
        return stat(path,...args);
      };`;
    assert.match(cli(['demo', ...out('\\\\unused-host\\share')], 2, guard).stderr, /expected an output filename/);
  }
  const report = '复验 结果.json';
  cli([...align, 'ok.csv', '--receipt', ...out(report)]);
  assert.ok(JSON.parse(load(report)).receipt.file_synced);
  cli(['verify-receipt', ...out('checked.json'), report, 'ok.csv']);
  assert.equal(JSON.parse(load('checked.json')).passed, true);
  const first = load(report);
  for (const args of [
    ['plan', '-1', '--max-rate-ppm', '1', '--max-error-ms', '1'],
    [...align, 'unused.csv', '--config', 'missing-settings.json'],
  ]) {
    assert.match(cli([...args, ...out(report)], 2).stderr, /EEXIST/);
  }
  assert.equal(load(report), first);
  assert.ok(first.startsWith('{\n  "generator": '));
  // Force the real byte counter over the cap for the pretty version, then
  // for both versions. The receipt and unmodified CSV remain verifiable.
  const forceLimit = condition => `
    const bytes = Buffer.byteLength;
    Buffer.byteLength = (value, ...rest) =>
      typeof value === 'string' && value.includes('"generator"') && (${condition})
        ? 64 * 1024 * 1024 : bytes(value, ...rest);
  `;
  for (const [csv, dest] of [['compact.csv', out('compact.json')], ['stdout.csv', []]]) {
    const run = cli([...align, csv, '--receipt', ...dest], 0, forceLimit("value.includes('\\n')"));
    const text = dest.length ? load('compact.json') : run.stdout;
    assert.equal(text.indexOf('\n'), text.length - 1);
    assert.deepEqual(JSON.parse(text), JSON.parse(first));
    if (!dest.length) writeFileSync(file('stdout.json'), text);
    cli(['verify-receipt', dest.length ? 'compact.json' : 'stdout.json', csv]);
    const failed = cli([...align, 'too-big.csv', '--receipt', ...(dest.length ? out('too-big.json') : [])],
      2, forceLimit('true'));
    assert.match(failed.stderr, /Receipt report exceeds 64 MiB/);
    assert.doesNotMatch(failed.stderr, /already published/);
    for (const name of ['too-big.csv', 'too-big.json']) assert.ok(!existsSync(file(name)));
    noTemps();
  }
  // Reusable model reports need the same read-back guarantee even when
  // the caller has not requested a CSV receipt.
  const plain = JSON.parse(first);
  delete plain.receipt;
  for (const [csv, dest] of [['plain.csv', out('plain.json')], ['plain-stdout.csv', []]]) {
    const result = cli([...align, csv, ...dest], 0, forceLimit("value.includes('\\n')"));
    const text = dest.length ? load('plain.json') : result.stdout;
    assert.equal(text.indexOf('\n'), text.length - 1);
    assert.deepEqual(JSON.parse(text), plain);
    const failed = cli([...align, 'excess.csv', ...(dest.length ? out('excess.json') : [])],
      2, forceLimit('true'));
    assert.match(failed.stderr, /Calibration report exceeds 64 MiB/);
    assert.doesNotMatch(failed.stderr, /already published/);
    for (const name of ['excess.csv', 'excess.json']) assert.ok(!existsSync(file(name)));
    noTemps();
  }
  const gated = cli([...align, 'not-published.csv', '--strict', '--max-error-ms', '0'],
    4, forceLimit("value.includes('\\n')"));
  assert.equal(gated.stdout.indexOf('\n'), gated.stdout.length - 1);
  assert.equal(JSON.parse(gated.stdout).audit.status, 'insufficient');
  assert.ok(!existsSync(file('not-published.csv')));
  // Zero IDs provide no stable identity, including during post-read checks.
  for (const [op, nth] of [['lstatSync', 1], ['fstatSync', 1], ['fstatSync', 2], ['lstatSync', 3]]) {
    const hook = `
      const real = fs.${op};
      let seen = 0;
      fs.${op} = (...args) => {
        const stat = real(...args);
        if (args[1]?.bigint && stat.isFile() && ++seen === ${nth}) stat.ino = 0n;
        return stat;
      };
    `;
    const failed = cli([...align, 'unstable.csv', '--receipt'], 2, hook);
    assert.match(failed.stderr, /unreliable input file identity/);
    assert.ok(!existsSync(file('unstable.csv')));
    noTemps();
  }
  const zeroCsv = cli(['verify-receipt', report, 'ok.csv'], 2, `
    const real = fs.lstatSync;
    fs.lstatSync = (...args) => {
      const stat = real(...args);
      if (args[1]?.bigint && args[0] === 'ok.csv') stat.ino = 0n;
      return stat;
    };
  `);
  assert.match(zeroCsv.stderr, /unreliable input file identity/);
  // Read-only preflight precedes input loading, even without a CSV. Invalid
  // CSV parents are attributed to the CSV, not to the valid report path.
  const collision = cli(['verify', 'missing.csv', 'other.csv', ...out(report)], 2);
  assert.match(collision.stderr, /^复验 结果\.json: EEXIST/);
  const invalidCsv = cli([...align, 'missing/out.csv', ...out('good.json')], 2);
  assert.match(invalidCsv.stderr, /^missing\/out\.csv: /);
  assert.ok(!existsSync(file('good.json')));
  noTemps();
  for (const name of [report, 'ok.csv', 'missing/report', '']) {
    cli([...align, 'unwritten.csv', ...out(name)], 2);
    assert.equal(load(report), first);
    assert.ok(!existsSync(file('unwritten.csv')));
    noTemps();
  }
  for (const extra of [[], ['--strict', '--max-error-ms', '0']]) {
    cli([...align, 'same', ...out('./same'), ...extra], 2);
    if (process.platform === 'win32') cli([...align, 'same', ...out('SAME'), ...extra], 2);
    assert.ok(!existsSync(file('same')));
  }
  for (const bad of [
    ['demo', '--report-out'], ['demo', '--portable-output'],
    ['demo', ...out('first'), ...out('second')], ['demo', '--report-out', '--html'],
    ['plan', '12', '--report-out', '--max-rate-ppm', '3'],
    ['plan', '12', '--max-rate-ppm', '2', '--max-error-ms', '1', '--portable-output'],
    ['align', 'bad.csv', 'bad2.csv', 'unwritten.csv', ...out('failed.json')],
    ['align', ...out('failed.json'), ...align.slice(1), 'ok.csv'],
    ['verify', '--details', ...align.slice(1)], ['demo', '--details'],
  ]) {
    cli(bad, 2);
    noTemps();
  }
  for (const name of ['first', 'second', 'failed.json', 'unwritten.csv']) assert.ok(!existsSync(file(name)));
  cli(['inspect-staging', '.', '--details', ...out('inspect.json')]);
  assert.deepEqual(JSON.parse(load('inspect.json')).entries, []);
  for (const [args, code, name] of [
    [['demo', '--html'], 0, 'sample.html'],
    [['plan', '7200', '--max-error-ms', '1', '--max-rate-ppm', '50', '--markers', '3'], 3, 'plan.json'],
    [['trace-sync', 'PLC', example('sync-marks.csv'), 'Camera', '55',
      '--max-rate-ppm', '50', '--max-error-ms', '0'], 4, 'trace.json'],
    [[...sync, '--html'], 0, 'sync.html'],
    [[...sync.slice(0, 2), example('sync-demo-fault.csv'), ...sync.slice(3), '--html'], 4, 'bad.html'],
    [[...align, 'rejected.csv', '--receipt', '--strict', '--max-error-ms', '0'], 4, 'blocked.json'],
  ]) {
    const expected = cli(args, code).stdout;
    cli([args[0], ...out(name), ...args.slice(1)], code);
    assert.equal(load(name), expected);
    assert.ok(expected.endsWith('\n'));
  }
  assert.ok(!existsSync(file('rejected.csv')));
  assert.ok(!JSON.parse(load('blocked.json')).receipt);
  cli([...sync, 'batch.csv', ...out('batch.json'), '--summary', '--receipt']);
  assert.equal(JSON.parse(load('batch.json')).aligned_count, 4);
  assert.equal(JSON.parse(cli(['verify-receipt', 'batch.json', 'batch.csv']).stdout).passed, true);

  // Short writes, fallback and content corruption while syncing a report.
  const portable = "fs.linkSync=()=>{throw Object.assign(Error(),{code:'ENOTSUP'})}";
  cli(['demo', ...out('blocked.html')], 2, portable);
  assert.ok(!existsSync(file('blocked.html')));
  cli(['demo', '--portable-output', ...out('copy.html'), '--html'], 0, portable);
  assert.equal(load('sample.html'), load('copy.html'));
  cli([...align, 'portable.csv', '--receipt', '--portable-output', ...out('portable.json')], 0, portable);
  assert.equal(JSON.parse(load('portable.json')).receipt.method, 'exclusive_copy');
  cli(['demo', ...out('short.html'), '--html'], 0,
    "const write=fs.writeSync;fs.writeSync=(fd,b,o,n,...a)=>write(fd,b,o,fd>2 && Buffer.isBuffer(b)?Math.min(n,7):n,...a);");
  assert.equal(load('short.html'), load('sample.html'));
  const corrupt = cli(['demo', ...out('corrupt.json')], 2,
    "const sync=fs.fsyncSync;fs.fsyncSync=fd=>{if(fs.fstatSync(fd).isFile())fs.writeSync(fd,Buffer.from('!'),0,1,0);sync(fd)};");
  assert.match(corrupt.stderr, /checksum mismatch/);
  assert.ok(!existsSync(file('corrupt.json')));
  // Output races are possible even after preflight. Preserve the other
  // writer's report and the completed CSV, and tell the operator precisely.
  const race = cli([...align, 'published.csv', '--receipt', ...out('winner.json')], 2,
    "const link=fs.linkSync;fs.linkSync=(a,b)=>{if(b.endsWith('winner.json'))fs.writeFileSync(b,'winner',{flag:'wx'});link(a,b)};");
  assert.match(race.stderr, /CSV already published/);
  assert.equal(load('winner.json'), 'winner');
  assert.equal(load('published.csv'), load('ok.csv'));
  noTemps();
  console.log('Report delivery passed. JSON, HTML, refusal, receipts, races and portable output verified.');
} finally {
  rmSync(dir, { recursive: true, force: true });
}
