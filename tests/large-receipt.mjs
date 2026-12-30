// This complete receipt report needs >64 MiB at the normal indentation.
// Exercise the actual writer and both independent consumers, without I/O hooks.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtempSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const built = spawnSync(process.env.MOON || 'moon', ['build', '--target', 'js', '--release', 'cmd/main'], {
  cwd: root, encoding: 'utf8', timeout: 120_000,
});
assert.equal(built.status, 0, built.stderr);
const main = join(root, '_build/js/release/build/cmd/main/main.js');
const dir = realpathSync.native(mkdtempSync(join(tmpdir(), 'mcs-large-receipt-')));
const file = name => join(dir, name);
const count = 26_000;
function cli(...args) {
  const run = spawnSync(process.execPath, [main, ...args], {
    cwd: dir, encoding: 'utf8', timeout: 300_000,
  });
  assert.equal(run.status, 0, args[0] + ' ' + (run.error || run.signal || '') + ' ' + run.stderr);
  return run.stdout;
}
function generate(path, evidence) {
  const rows = ['session_id,pulse_id,device_time_s\n'];
  for (let i = 0; i < count; i++) {
    for (let j = 0; j < 3; j++) {
      rows.push(`unit${i},p${j + (evidence ? 3 : 0)},${j}.${evidence ? 5 : 0}\n`);
    }
  }
  writeFileSync(file(path), rows.join(''));
}
function checkReport(folder = '') {
  const member = name => file(join(folder, name));
  const bytes = statSync(member('report.json')).size;
  assert.ok(bytes <= 64 * 1024 * 1024);
  const text = readFileSync(member('report.json'), 'utf8');
  assert.equal(text.indexOf('\n'), text.length - 1);
  const data = JSON.parse(text);
  assert.equal(data.status, 'passed');
  assert.equal(data.sessions.length, count);
  assert.equal(new Set(data.sessions.map(s => s.session_id)).size, count);
  assert.equal(data.sessions.at(-1).session_id, 'unit25999');
  const csv = readFileSync(member('timeline.csv'));
  assert.equal(data.receipt.bytes, csv.length);
  assert.equal(data.receipt.sha256, createHash('sha256').update(csv).digest('hex'));
  console.log(`${folder || 'file'} receipt report: ${count} sessions, ${bytes} bytes`);
}
try {
  generate('train.csv', false);
  generate('check.csv', true);
  const policy = ['--max-error-ms', '1', '--max-rate-ppm', '10'];
  const out = cli('align-sessions', 'train.csv', 'train.csv', 'timeline.csv', '--auto',
    '--receipt', '--portable-output', '--strict', ...policy, '--evidence', 'check.csv', 'check.csv',
    '--report-out', 'report.json');
  assert.equal(out, '');
  checkReport();
  assert.equal(JSON.parse(cli('verify-receipt', 'report.json', 'timeline.csv')).passed, true);
  const audit = JSON.parse(cli('audit', 'report.json', 'check.csv', 'check.csv',
    '--independent', '--session', 'unit25999', ...policy));
  assert.equal(audit.status, 'passed');
  assert.equal(audit.session_id, 'unit25999');
  // Plain reports have the same size cap as receipts. Exercise the
  // consumer on the actual last session, not just a byte-count stub.
  cli('align-sessions', 'train.csv', 'train.csv', 'plain.csv', '--auto',
    '--portable-output', '--strict', ...policy, '--evidence', 'check.csv', 'check.csv',
    '--report-out', 'plain.json');
  const plainBytes = statSync(file('plain.json')).size;
  assert.ok(plainBytes <= 64 * 1024 * 1024);
  assert.deepEqual(readFileSync(file('plain.csv')), readFileSync(file('timeline.csv')));
  const last = JSON.parse(cli('audit', 'plain.json', 'check.csv', 'check.csv',
    '--independent', '--session', 'unit25999', ...policy));
  assert.deepEqual(last, audit);
  console.log('Plain report:', count, 'sessions,', plainBytes, 'bytes');
  if (process.platform === 'win32' || process.platform === 'linux') {
    cli('align-sessions', 'train.csv', 'train.csv', '--auto', '--strict', ...policy,
      '--evidence', 'check.csv', 'check.csv', '--bundle-out', 'bundle');
    checkReport('bundle');
    const report = join('bundle', 'report.json');
    const timeline = join('bundle', 'timeline.csv');
    assert.deepEqual(readFileSync(file(timeline)), readFileSync(file('timeline.csv')));
    assert.equal(JSON.parse(cli('verify-receipt', report, timeline)).passed, true);
    const selected = JSON.parse(cli('check-model', report, 'check.csv', 'check.csv',
      '--strict', '--independent', '--session', 'unit25999', ...policy));
    assert.deepEqual(selected, audit);
  }
} finally {
  rmSync(dir, { recursive: true, force: true });
}
