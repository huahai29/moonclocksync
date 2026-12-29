import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import {
  existsSync, linkSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync,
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
// Simulate a filesystem returning the same unusable inode for both the
// open descriptor and its path. Never rely on one side still being nonzero.
function zeroInode(name) {
  return `
    const fs = require('node:fs'), path = require('node:path');
    const { lstatSync, fstatSync, openSync } = fs;
    const files = new Map();
    fs.openSync = (file, ...args) => {
      const fd = openSync(file, ...args);
      files.set(fd, file);
      return fd;
    };
    function alter(file, stat) {
      const base = path.basename(String(file));
      if (typeof stat?.ino === 'bigint' &&
          (base === ${JSON.stringify(name)} || (${name === 'stage'} && base.startsWith('.moonclocksync-'))))
        stat.ino = 0n;
      return stat;
    }
    fs.lstatSync = (file,...args) => alter(file, lstatSync(file,...args));
    fs.fstatSync = (fd,...args) => alter(files.get(fd), fstatSync(fd,...args));
  `;
}
try {
  assert.deepEqual(inspect(), []);
  run([...detailed, '--details'], 2);
  run([...align, output, '--details'], 2);
  for (const name of ['parent', 'stage', 'owner', 'timeline.csv', 'report.json']) {
    const container = join(dir, 'check-' + name, 'parent');
    mkdirSync(container, { recursive: true });
    const dest = join(container, 'out');
    const args = name === 'report.json' ? [...align, '--bundle-out', dest] : [...align, dest];
    const result = run(args, 2, zeroInode(name));
    assert.match(result.stderr, /unreliable .*identity/);
    assert(!existsSync(dest));
    const remaining = readdirSync(container);
    if (name === 'parent') {
      assert.deepEqual(remaining, []);
      assert.match(run(['inspect-staging', container], 2, zeroInode(name)).stderr,
        /unreliable directory identity/);
    } else {
      // Cleanup must not unlink an entry it cannot identify.
      assert.equal(remaining.length, 1);
      assert.match(remaining[0], /^\.moonclocksync-/);
      if (name !== 'stage') assert(existsSync(join(container, remaining[0], name)));
      if (name === 'owner' || name === 'report.json')
        assert(!existsSync(join(container, remaining[0], 'timeline.csv')));
    }
  }

  // Before the first successful stat we cannot prove ownership of even
  // an empty folder. Preserve it, report the root error and do not trap.
  const initial = join(dir, 'initial');
  mkdirSync(initial);
  const firstStat = run([...align, join(initial,'out')], 2, String.raw`
    const fs = require('node:fs'), stat = fs.lstatSync;
    fs.lstatSync = (p,...args) => {
      if (/^\.moonclocksync-\w{6}$/.test(require('node:path').basename(p))) throw Error('stage stat failed');
      return stat(p,...args);
    };
  `);
  assert.match(firstStat.stderr, /stage stat failed/);
  assert.doesNotMatch(firstStat.stderr, /not a function/);
  assert.deepEqual(readdirSync(join(initial, readdirSync(initial)[0])), []);
  const absentNote = run([...align, output], 2, `
    const fs = require('node:fs'), join = require('node:path').join;
    fs.linkSync = source => {
      fs.unlinkSync(join(require('node:path').dirname(source),'owner'));
      throw Error('simulated link failure');
    };
  `);
  assert.match(absentNote.stderr, /simulated link failure/);
  assert.deepEqual(inspect(), []);
  assert.match(run(listing, 2, "require('node:fs').opendirSync = () => { throw { code:'EIO' }; };").stderr,
    /EIO/);

  // Stop a real bundle before its marker is removed. A competing directory
  // must be compared to the private directory, not to timeline.csv.
  const parent = join(dir, 'bundles');
  mkdirSync(parent);
  const dest = join(parent, 'result');
  const interrupted = run([...align, '--bundle-out', dest], 87, `
    const fs = require('node:fs'), unlink = fs.unlinkSync;
    fs.unlinkSync = file => {
      if (require('node:path').basename(file) === 'owner') process.exit(87);
      unlink(file);
    };
  `);
  const bundleInfo = hook => JSON.parse(
    run(['inspect-staging', parent, '--details'], 0, hook).stdout,
  ).entries[0].inspection;
  const expected = {
    state: 'observed', pid: interrupted.pid, process_state: 'absent',
    target: 'result', target_kind: 'directory', target_state: 'missing',
  };
  const absent = `process.kill = () => { throw Object.assign(Error(), {code:'ESRCH'}); };`;
  assert.deepEqual(bundleInfo(absent), expected);
  const stage = join(parent, readdirSync(parent)[0]);
  const note = join(stage, 'owner');
  const record = readFileSync(note, 'utf8');
  mkdirSync(dest);
  const noContents = `
    const fs = require('node:fs'), path = require('node:path');
    for (const op of ['openSync', 'opendirSync', 'readdirSync', 'lstatSync']) {
      const call = fs[op];
      fs[op] = (file, ...args) => {
        if ((op !== 'lstatSync' && path.basename(file) === 'result') ||
            path.basename(path.dirname(file)) === 'result') process.exit(79);
        return call(file,...args);
      };
    }
  `;
  assert.deepEqual(bundleInfo(absent + noContents), { ...expected, target_state: 'different_directory' });
  assert.deepEqual(bundleInfo(zeroInode('result')), { state: 'unverified' });
  // Simulate a filesystem alias, without creating a traversable link.
  assert.equal(bundleInfo(`
    const fs = require('node:fs'), stat = fs.lstatSync;
    fs.lstatSync = (file,...args) => stat(require('node:path').basename(file) === 'result'
      ? ${JSON.stringify(stage)} : file, ...args);
  `).target_state, 'same_directory');
  const [, pid, fileId, folderId] = record.split('\n');
  for (const bad of [record.replace(folderId, '1:0'), record.replace('result', '../secret.csv')]) {
    writeFileSync(note, bad);
    assert.deepEqual(bundleInfo('process.kill = () => process.exit(75);'), { state: 'unverified' });
  }
  // v1 could denote either delivery mode. Preserve its exact JSON shape
  // and do not infer its target kind from a competing directory.
  writeFileSync(note, `moonclocksync.stage.v1\n${pid}\n${fileId}\nresult\n`);
  assert.deepEqual(bundleInfo(absent), {
    state: 'observed', pid: interrupted.pid, process_state: 'absent',
    target: 'result', target_state: 'unknown',
  });
  writeFileSync(note, record);
  renameSync(dest, dest + '.saved');
  writeFileSync(dest, 'unrelated');
  assert.equal(bundleInfo().target_state, 'unknown');
  assert.equal(readFileSync(dest, 'utf8'), 'unrelated');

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
    target: basenameOut, target_kind: 'file', target_state: 'missing',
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

  const unknownType = `
    const fs = require('node:fs'), open = fs.opendirSync;
    fs.opendirSync = (...args) => {
      const handle = open(...args), read = handle.readSync.bind(handle);
      handle.readSync = () => {
        const row = read();
        return row && { name:row.name, isDirectory:()=>false, isSymbolicLink:()=>false, isFile:()=>false };
      };
      return handle;
    };
  `;
  const kinds = hook => inspect(hook).map(({name, kind}) => [name,kind]);
  assert.deepEqual(kinds(unknownType), kinds());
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
  assert.deepEqual(detail(name, noProbe), { state: 'unverified' });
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
  console.log('Staging: interrupted file and bundle, zero inodes, v1 records and read-only inspection passed.');
} finally {
  rmSync(dir, { recursive: true, force: true });
}
