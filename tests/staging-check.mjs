import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import {
  linkSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync,
  renameSync, rmSync, symlinkSync, unlinkSync, writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const moon = process.env.MOON || (process.platform === 'win32' ? 'moon.exe' : 'moon');
const build = spawnSync(moon, ['build', '--target', 'js', '--release', 'cmd/main'], {
  cwd: root, encoding: 'utf8', timeout: 120_000,
});
assert.equal(build.status, 0, build.stderr);
const main = join(root, '_build/js/release/build/cmd/main/main.js');
const dir = realpathSync(mkdtempSync(join(tmpdir(), 'mcs-stage-')));
const hook = join(dir, 'hook.cjs');
const basenameOut = '采集 🔬.csv';
const output = join(dir, basenameOut);
const align = ['align', join(root, 'examples/reference.csv'), join(root, 'examples/device.csv')];
const listing = ['inspect-staging', dir];
const detailed = [...listing, '--details'];
function run(args, status = 0, hookText) {
  if (hookText) writeFileSync(hook, hookText);
  const res = spawnSync(process.execPath, [
    ...(hookText ? ['--require', hook] : []), main, ...args,
  ], { cwd: dir, encoding: 'utf8', timeout: 30_000 });
  assert.equal(res.status, status, res.stderr);
  if (status === 2) assert.equal(res.stdout, '');
  return res;
}
function inspect(hookText) {
  return JSON.parse(run(detailed, 0, hookText).stdout).entries;
}
function detail(name, hookText) {
  return inspect(hookText).find(e => e.name === name).inspection;
}
try {
  assert.deepEqual(inspect(), []);
  run([...detailed, '--details'], 2);
  run([...align, output, '--details'], 2);

  // Capture the publisher on both sides of the exclusive link and then
  // terminate without cleanup. All artifacts are confined to our own temp dir.
  const stopped = run([...align, output], 86, `
    const fs = require('node:fs'), link = fs.linkSync;
    function sample(file) {
      const result = require('node:child_process').spawnSync(process.execPath, [
        process.argv[1], 'inspect-staging', '.', '--details',
      ], {encoding:'utf8',timeout:10000});
      if (result.status !== 0) throw Error(result.stderr);
      fs.writeFileSync(file, result.stdout);
    }
    fs.linkSync = (from, to) => {
      sample('before.json');
      link(from, to);
      sample('after.json');
      process.exit(86);
    };
  `);
  const sample = file => JSON.parse(readFileSync(join(dir,file))).entries[0];
  const { name, inspection: before } = sample('before.json');
  assert.deepEqual(before, {
    state: 'observed', pid: stopped.pid, process_state: 'present',
    target: basenameOut, target_state: 'missing',
  });
  assert.deepEqual(sample('after.json').inspection, { ...before, target_state: 'same_file' });
  assert.deepEqual(JSON.parse(run(listing).stdout).entries, [{ name, kind: 'directory' }]);
  const folder = join(dir, name);
  const marker = join(folder, 'owner');
  const payload = join(folder, 'timeline.csv');
  const bytes = readFileSync(payload);
  const original = readFileSync(marker, 'utf8');
  assert(!original.includes(dir));
  assert(original.endsWith('\n' + basenameOut + '\n'));
  assert.deepEqual(readFileSync(output), bytes);

  // Process liveness is only a hint. Reusing the publisher PID never
  // authenticates it. Simulate each OS response to avoid PID recycling.
  for (const [code, state] of [['ESRCH', 'absent'], ['EPERM', 'unknown']]) {
    const result = detail(name, `process.kill = (pid, signal) => {
      if (pid !== ${stopped.pid} || signal !== 0) process.exit(74);
      throw Object.assign(Error(), {code:'${code}'});
    }`);
    assert.equal(result.process_state, state);
    assert.equal(result.target_state, 'same_file');
  }
  unlinkSync(output);
  writeFileSync(output, bytes);
  assert.equal(detail(name).target_state, 'different_file');
  unlinkSync(output);
  mkdirSync(output);
  assert.equal(detail(name).target_state, 'unknown');

  const sibling = join(dir, '.moonclocksync-abc123');
  mkdirSync(sibling);
  assert.deepEqual(detail(basename(sibling)), { state: 'missing' });
  const link = join(dir, '.moonclocksync-xyz123');
  symlinkSync(folder, link, process.platform === 'win32' ? 'junction' : 'dir');
  assert.deepEqual(inspect().find(e => e.name === basename(link)), {
    name: basename(link), kind: 'symlink',
  });

  // Untrusted records may not select any arbitrary path or PID.
  const noProbe = `process.kill = () => process.exit(75);
    const fs = require('node:fs'), stat = fs.lstatSync;
    fs.lstatSync = (path,...args) => {
      if (String(path).includes('secret.csv')) process.exit(76);
      return stat(path,...args);
    };`;
  for (const forged of [
    original.replace(basenameOut, '../secret.csv'), original.replace(basenameOut, 'C:\\secret.csv'),
    original.replace(String(stopped.pid), '0'), Buffer.alloc(2049), '',
  ]) {
    writeFileSync(marker, forged);
    assert.deepEqual(detail(name, noProbe), { state: 'unverified' });
  }
  writeFileSync(marker, Buffer.of(255, 254));
  assert.deepEqual(detail(name, noProbe), { state: 'unavailable' });
  writeFileSync(marker, original);
  const alias = join(dir,'marker-link');
  linkSync(marker, alias);
  assert.deepEqual(detail(name, noProbe), { state: 'unverified' });
  unlinkSync(alias);
  const swap = `
    const fs = require('node:fs'), read = fs.readSync, open = fs.openSync;
    let watched;
    fs.openSync = (file,...args) => {
      const fd = open(file,...args);
      if (require('node:path').basename(String(file)) === 'owner') watched = fd;
      return fd;
    };
    fs.readSync = (fd,...args) => {
      const n = read(fd,...args);
      if (fd === watched) fs.appendFileSync(${JSON.stringify(marker)}, '!');
      return n;
    };
  `;
  assert.deepEqual(detail(name, swap), { state: 'unverified' });
  writeFileSync(marker, original);
  renameSync(payload, payload + '.saved');
  writeFileSync(payload, 'foreign');
  assert.deepEqual(detail(name, noProbe), { state: 'unverified' });
  assert.deepEqual(readFileSync(payload + '.saved'), bytes);
  assert.equal(readFileSync(payload, 'utf8'), 'foreign');
  assert.equal(readFileSync(marker, 'utf8'), original);

  // An unrelated file replacing an owned sidecar is not ours to delete.
  const receipt = run([...align, 'checked.csv', '--receipt'], 0, `
    const fs = require('node:fs'), link = fs.linkSync;
    fs.linkSync = (src, dst) => {
      link(src,dst);
      const note = require('node:path').join(require('node:path').dirname(src),'owner');
      fs.renameSync(note,note+'.saved');
      fs.writeFileSync(note, 'foreign');
    };
  `);
  assert.equal(JSON.parse(receipt.stdout).receipt.staging_cleaned, false);
  assert.match(receipt.stderr, /cleanup failed/);
  const files = readdirSync(dir).filter(n => n.startsWith('.moonclocksync-') &&
    ![name,basename(sibling),basename(link)].includes(n));
  assert.equal(files.length, 1);
  assert.equal(readFileSync(join(dir,files[0],'owner'),'utf8'), 'foreign');
  console.log('Staging: live publisher, interrupted link, identity, hostile markers and read-only inspection passed.');
} finally {
  rmSync(dir, { recursive: true, force: true });
}
