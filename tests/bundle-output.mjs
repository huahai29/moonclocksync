import assert from 'node:assert/strict';
import { execFile, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import {
  existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync,
  realpathSync, rmSync, symlinkSync, writeFileSync,
} from 'node:fs';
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
const dir = realpathSync.native(mkdtempSync(join(tmpdir(), 'mcs-bundle-')));
const file = (...names) => join(dir, ...names);
const example = name => join(root, 'examples', name);
const opts = { cwd: dir, encoding: 'utf8', timeout: 45_000, windowsHide: true };
const bundle = name => ['--bundle-out', name];
const align = ['align', example('reference.csv'), example('device.csv')];
const strict = ['--strict', '--max-error-ms', '1', '--max-rate-ppm', '100', '--anchor-error-ms', '0.05'];
const sync = ['sync', 'PLC', example('sync-marks.csv'), example('sync-events.csv'),
  '--max-error-ms', '1', '--max-rate-ppm', '50', '--anchor-error-ms', '0.05'];

function cli(args, code = 0) {
  const run = spawnSync(process.execPath, [main, ...args], opts);
  assert.equal(run.status, code, JSON.stringify(args) + ' ' + run.stderr);
  if (code === 2 || (code === 0 && args.includes('--bundle-out'))) assert.equal(run.stdout, '');
  return run.stdout;
}

function verify(name, expected) {
  const csv = file(name, 'timeline.csv');
  const json = file(name, 'report.json');
  assert(lstatSync(file(name)).isDirectory());
  assert.deepEqual(readdirSync(file(name)).sort(), ['report.json', 'timeline.csv']);
  assert(lstatSync(csv).isFile() && lstatSync(json).isFile());
  const bytes = readFileSync(csv);
  const { receipt, ...report } = JSON.parse(readFileSync(json, 'utf8'));
  assert.deepEqual(bytes, expected.bytes);
  assert.deepEqual(report, expected.report);
  assert.equal(receipt.method, 'directory_rename');
  assert.equal(receipt.file_synced, true);
  assert.equal(receipt.directory_sync, 'not_recorded');
  assert.ok(!('staging_cleaned' in receipt));
  assert.equal(receipt.bytes, bytes.length);
  assert.equal(receipt.sha256, createHash('sha256').update(bytes).digest('hex'));
  assert.equal(JSON.parse(cli(['verify-receipt', json, csv])).passed, true);
}

function compare(name, args, extra = []) {
  const csv = file(name + '.csv');
  const report = JSON.parse(cli([...args, csv]));
  const expected = { report, bytes: readFileSync(csv) };
  cli([args[0], ...bundle(name), ...args.slice(1), ...extra]);
  verify(name, expected);
  return expected;
}

function compete(args) {
  return new Promise(resolve => {
    execFile(process.execPath, [main, ...args, ...bundle('shared')], opts,
      (error, stdout, stderr) => resolve({ code: error?.code ?? 0, stdout, stderr }));
  });
}

// Interrupt the real CLI at syscall boundaries. Files in another writer's
// namespace are never removed, including during a failed cleanup.
function fault(target, body, code = 2) {
  const hook = file('inject.cjs');
  writeFileSync(hook, `
    const fs = require('node:fs'), cp = require('node:child_process');
    const path = require('node:path');
    const target = ${JSON.stringify(file(target))};
    const csv = 'timeline.csv', report = 'report.json';
    const handles = new Map();
    const {openSync, closeSync, writeSync, fsyncSync, renameSync} = fs;
    const {spawnSync} = cp;
    const check = (test, why) => { if (!test) process.exit(90); };
    let stage;
    fs.openSync = (p, flags, ...args) => {
      const name = path.basename(p);
      const fd = openSync(p, flags, ...args);
      if (flags === 'wx+' && (name === csv || name === report)) {
        stage = path.dirname(p);
        handles.set(fd, name);
      }
      return fd;
    };
    fs.closeSync = fd => { handles.delete(fd); return closeSync(fd); };
    let beforeMove = () => {}, afterMove = () => {};
    fs.renameSync = (...args) => {
      beforeMove(); const r = renameSync(...args); afterMove(); return r;
    };
    cp.spawnSync = (...args) => {
      beforeMove(); const r = spawnSync(...args); afterMove(); return r;
    };
  ` + body);
  const run = spawnSync(process.execPath, ['--require', hook, main, ...align, ...bundle(target)], opts);
  assert.equal(run.status, code, target + ' ' + run.stderr);
  assert.equal(run.stdout, '', target);
  return run.stderr;
}

function failures(baseline) {
  const none = name => {
    assert(!existsSync(file(name)), name);
    assert.deepEqual(readdirSync(dir).filter(n => n.startsWith('.moonclocksync-')), []);
  };
  for (const [name, hook, message] of [
    ['no-space', `fs.writeSync = (fd,...a) => {
      if (handles.get(fd) === report) throw Error('ENOSPC');
      return writeSync(fd,...a);
    };`, /ENOSPC/],
    ['zero-written', `fs.writeSync = (fd,...a) =>
      handles.get(fd) === csv ? 0 : writeSync(fd,...a);`, /short write/],
    ['sync-failed', `fs.fsyncSync = fd => {
      if (handles.get(fd) === report) throw Error('report sync failed');
      return fsyncSync(fd);
    };`, /report sync failed/],
    ['corrupt-report', `fs.fsyncSync = fd => {
      if (handles.get(fd) === report) writeSync(fd,Buffer.from('!'),0,1,0);
      return fsyncSync(fd);
    };`, /checksum mismatch/],
    ['late-corruption', `fs.fsyncSync = fd => {
      if (handles.get(fd) === report) {
        const prior = [...handles].find(([,name]) => name === csv);
        writeSync(prior[0],Buffer.from('!'),0,1,0);
      }
      return fsyncSync(fd);
    };`, /checksum mismatch/],
    ['changed-on-close', `const close = fs.closeSync;
      fs.closeSync = fd => {
        const name = handles.get(fd);
        close(fd);
        if (name === csv) {
          const fd2 = openSync(path.join(stage,csv),'r+');
          writeSync(fd2,Buffer.from('!'),0,1,0);
          closeSync(fd2);
        }
      };`, /checksum mismatch|bundle file changed/],
    ['no-rename', "beforeMove = () => { throw Error('rename refused'); };", /rename refused/],
  ]) {
    assert.match(fault(name, hook), message);
    none(name);
  }
  fault('partial-writes', `fs.writeSync = (fd,b,o,n,...a) =>
    writeSync(fd,b,o,handles.has(fd) ? Math.min(n,7) : n,...a);`, 0);
  verify('partial-writes', baseline);

  // Force the exact race after the last existence check, even with an
  // empty destination that a normal POSIX rename would replace.
  fault('raced-dir', 'beforeMove = () => fs.mkdirSync(target);');
  assert.deepEqual(readdirSync(file('raced-dir')), []);
  fault('raced-file', "beforeMove = () => fs.writeFileSync(target,'existing');");
  assert.equal(readFileSync(file('raced-file'), 'utf8'), 'existing');
  if (process.platform === 'linux') {
    assert.match(fault('sync-parent', `
      let moved = false;
      afterMove = () => { moved = true; };
      fs.fsyncSync = fd => { if (moved) throw Error('parent sync failed'); return fsyncSync(fd); };
    `), /Bundle already published.*parent sync failed/);
    verify('sync-parent', baseline);
    assert.match(fault('sync-stage', `
      fs.fsyncSync = fd => {
        if (fs.fstatSync(fd).isDirectory()) throw Error('stage sync failed');
        return fsyncSync(fd);
      };`), /stage sync failed/);
    none('sync-stage');
  }
  // If another process reuses the private name immediately after commit,
  // it cannot take ownership of the publication or be removed on cleanup.
  mkdirSync(file('reuse'));
  fault('reuse/result', 'afterMove = () => fs.mkdirSync(stage);', 0);
  verify('reuse/result', baseline);
  assert.equal(readdirSync(file('reuse')).filter(f => f.startsWith('.moonclocksync-')).length, 1);
  // A worker dying immediately before or after the one commit point
  // leaves either a private staging directory or a complete delivery.
  for (const phase of ['during', 'before', 'after', 'foreign']) {
    const scope = file(phase);
    mkdirSync(scope);
    const out = join(phase,'result');
    const hook = {
      during: `fs.writeSync = (fd,...a) => {
        if (handles.get(fd) === report) process.exit(72);
        return writeSync(fd,...a);
      };`,
      before: `beforeMove = () => {
        check(!fs.existsSync(target));
        check(fs.readdirSync(stage).sort().join(',') === 'report.json,timeline.csv');
        process.exit(72);
      };`,
      after: 'afterMove = () => process.exit(72);',
      foreign: `fs.fsyncSync = fd => {
        if (handles.get(fd) === report) fs.writeFileSync(path.join(stage,'foreign'),'preserve');
        return fsyncSync(fd);
      };`,
    }[phase];
    fault(out, hook, phase === 'foreign' ? 2 : 72);
    if (phase === 'after') {
      assert.deepEqual(readdirSync(scope), ['result']);
      verify(out, baseline);
    } else {
      assert(!existsSync(file(out)));
      const entries = JSON.parse(cli(['inspect-staging', scope, '--details'])).entries;
      assert.equal(entries.length, 1);
      const rest = file(phase, entries[0].name);
      assert(lstatSync(rest).isDirectory());
      if (phase === 'foreign') assert.equal(readFileSync(join(rest,'foreign'), 'utf8'), 'preserve');
    }
  }
}

try {
  const baseline = compare('采集 01', align);
  compare("采集 ' $ (1) & 2", align);
  compare('edge', ['align-edges', example('edge-reference.csv'), example('edge-device.csv'),
    example('edge-anchors.csv'), '5']);
  compare('sessions', ['align-sessions', example('session-reference.csv'), example('session-device.csv')]);
  // A saved report from a committed bundle remains usable as the model for a new export.
  const apply = ['apply', file('采集 01', 'report.json'), example('measurements.csv')];
  const reused = compare('reused', apply, ['--receipt']);
  compare('joint', sync);
  const summary = compare('summary', [...sync, '--summary']);
  assert.equal(summary.report.aligned_count, 4);
  const audited = compare('strict', [...align, ...strict, '--evidence',
    example('audit-reference.csv'), example('audit-device.csv')]);
  assert.equal(audited.report.audit.status, 'passed');

  // A rejected batch retains the original diagnosis, without any output or receipt.
  for (const [args, code] of [
    [[...align, ...strict], 4],
    [[...align, ...strict, '--evidence', example('check-reference.csv'), example('check-device.csv')], 3],
    [[...sync.slice(0, 2), example('sync-demo-fault.csv'), ...sync.slice(3), '--summary'], 4],
  ]) {
    const original = JSON.parse(cli([...args, 'refused.csv'], code));
    const blocked = JSON.parse(cli([...args, ...bundle('refused')], code));
    assert.deepEqual(blocked, original);
    assert(!('receipt' in blocked));
    assert(!existsSync(file('refused')) && !existsSync(file('refused.csv')));
  }

  mkdirSync(file('empty'));
  const empty = lstatSync(file('empty'), { bigint: true });
  writeFileSync(file('existing'), 'preserve');
  writeFileSync(file('bad.csv'), 'invalid\n');
  symlinkSync(file('empty'), file('alias'), process.platform === 'win32' ? 'junction' : 'dir');
  const before = readdirSync(dir).sort();
  const output = bundle('new');
  for (const args of [
    [...align, '--bundle-out'], [...align, ...bundle('')], [...align, ...bundle('--receipt')],
    [...align, ...output, ...bundle('twice')], [...align, 'also.csv', ...output],
    [...sync, ...output, 'also.csv'], [...sync, '--html', ...output],
    [...align, ...output, '--report-out', 'also.json'], [...align, '--portable-output', ...output],
    ['verify', ...align.slice(1), ...output], ['demo', ...output],
    ['align', 'bad.csv', align[2], ...output], ['apply', 'bad.csv', apply[2], ...output],
    ...['.moonclocksync-ABC123', '.MoonClockSync-abc', 'empty', 'existing', '采集 01', 'missing/new', 'alias', 'alias/new', 'alias/../new']
      .map(name => [...align, ...bundle(name)]),
  ]) cli(args, 2);
  assert.deepEqual(readdirSync(dir).sort(), before);
  assert.deepEqual(readdirSync(file('empty')), []);
  assert.equal(lstatSync(file('empty'), { bigint: true }).ino, empty.ino);
  assert(lstatSync(file('alias')).isSymbolicLink());
  assert.equal(readFileSync(file('existing'), 'utf8'), 'preserve');
  verify('采集 01', baseline);

  // Two writers produce different payloads. Only the successful writer's
  // pair may survive, including when the processes overlap during staging.
  const results = await Promise.all([compete(align), compete(apply)]);
  assert.deepEqual(results.map(r => r.code).sort(), [0, 2], JSON.stringify(results));
  for (const r of results) assert.equal(r.stdout, '');
  verify('shared', results[0].code === 0 ? baseline : reused);
  assert.deepEqual(readdirSync(dir).filter(name => name.startsWith('.moonclocksync-')), []);
  failures(baseline);
  console.log('Bundle delivery passed. I/O faults, interruptions, five commands, strict gates, byte equality, refusal and concurrent publication verified.');
} finally {
  rmSync(dir, { recursive: true, force: true });
}
