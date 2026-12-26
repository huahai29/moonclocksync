import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const moon = process.env.MOON || (process.platform === 'win32' ? 'moon.exe' : 'moon');
const build = spawnSync(moon, ['build', '--target', 'js', '--release', 'cmd/main'], {
  cwd: root, encoding: 'utf8', timeout: 120_000,
});
assert.equal(build.status, 0, build.stderr);
const main = join(root, '_build/js/release/build/cmd/main/main.js');
const dir = realpathSync(mkdtempSync(join(tmpdir(), 'mcs-demo-')));
function cli(args, status = 0) {
  const run = spawnSync(process.execPath, [main, ...args], {
    cwd: dir, encoding: 'utf8', timeout: 30_000,
  });
  assert.equal(run.status, status, run.stderr);
  if (status === 2) assert.equal(run.stdout, '');
  return run.stdout;
}
try {
  // No source tree, input files or HTML assets in the working directory.
  const demo = JSON.parse(cli(['demo']));
  const html = cli(['demo', '--html']);
  for (const bad of [['marks.csv'], ['--summary'], ['--html', '--html'], ['--receipt'],
    ['--html', 'out.csv'], ['--max-error-ms', '20']]) {
    cli(['demo', ...bad], 2);
  }
  assert.deepEqual(readdirSync(dir), []);
  assert.equal(demo.fixture, 'synthetic_relay');
  assert.deepEqual(demo.change, {
    line: 9, clock: 'DAQ', pulse_id: 'p3', original_s: 20.02, control_s: 20,
  });
  assert.equal(demo.before.reason, 'inconsistent_clocks');
  assert.deepEqual(demo.before.events, []);
  assert.deepEqual(demo.before.repair_candidates, ['DAQ']);
  assert.equal(demo.after.status, 'passed');
  assert.equal(demo.after.events.length, 4);
  const exposure = demo.after.events.find(e => e.id === 'frame');
  assert.equal(exposure.aligned_time_s, 107);
  assert.equal(exposure.worst_error_ms, 0.55);
  assert.ok(html.includes('标记表第 9 行') && html.includes('标记表第 7、9 行'));
  assert.ok(html.includes('第 3、4 行') && html.includes('合成样例'));
  for (const line of ['default-src', 'base-uri', 'form-action']) assert.ok(html.includes(line + " 'none'"));
  assert.doesNotMatch(html, /<script|<iframe|<link |<form /i);
  for (const id of ['raw', 'checked']) {
    assert.ok(html.includes('aria-controls="' + id + '-view"'));
    assert.ok(html.includes('id="' + id + '-view"'));
    assert.ok(html.includes('for="' + id + '"'));
  }

  // Cross-check the printed commands against the actual files. Pass
  // positional arguments only; never execute a string produced by the CLI.
  const fixture = name => join(root, 'examples', 'sync-' + name + '.csv');
  const flags = ['--max-rate-ppm', '50', '--anchor-error-ms', '0.05', '--max-error-ms', '1'];
  const sync = ['sync', 'PLC'];
  const check = (name, status) => {
    const { generator, ...report } = JSON.parse(cli([...sync, fixture(name), fixture('events'), ...flags], status));
    assert.deepEqual(generator, demo.generator);
    return report;
  };
  assert.deepEqual(check('demo-fault', 4), demo.before);
  assert.deepEqual(check('marks', 0), demo.after);
  const run = 'moon run --target js cmd/main -- ';
  const args = ' examples/sync-events.csv';
  const destination = 'demo-timeline.csv';
  const report = 'demo-receipt.json';
  assert.equal(demo.commands.reproduce,
    run + 'sync PLC examples/sync-demo-fault.csv' + args + ' ' + flags.join(' '));
  assert.equal(demo.commands.export, run + 'sync PLC examples/sync-marks.csv' +
    args + ' ' + destination + ' ' + flags.join(' ') + ' --receipt --report-out ' + report);
  assert.equal(demo.commands.verify, run + 'verify-receipt ' + report + ' ' + destination);
  const before = [...sync, fixture('demo-fault'), fixture('events'), destination, ...flags, '--receipt'];
  const after = [...sync, fixture('marks'), fixture('events'), destination, ...flags, '--receipt'];
  assert.equal(JSON.parse(cli(before, 4)).receipt, undefined);
  assert.deepEqual(readdirSync(dir), []);
  assert.equal(cli([...after, '--report-out', report]), '');
  const saved = readFileSync(join(dir, report), 'utf8');
  const { receipt, generator, ...delivered } = JSON.parse(saved);
  assert.deepEqual(delivered, demo.after);
  assert.deepEqual(generator, demo.generator);
  const timeline = readFileSync(join(dir, destination));
  assert.equal(receipt.bytes, timeline.length);
  assert.equal(receipt.sha256, createHash('sha256').update(timeline).digest('hex'));
  const verify = ['verify-receipt', report, destination];
  assert.equal(JSON.parse(cli(verify)).passed, true);
  timeline[0] ^= 1;
  writeFileSync(join(dir, destination), timeline);
  const mismatch = JSON.parse(cli(verify, 3));
  assert.equal(mismatch.passed, false);
  assert.equal(mismatch.bytes_match, true);
  assert.equal(mismatch.sha256_match, false);
  console.log('Demo verified: conflict, lines, same-budget replay, certified export, receipt and tamper rejection.');
} finally {
  rmSync(dir, { recursive: true, force: true });
}
