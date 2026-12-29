import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmdirSync, symlinkSync, unlinkSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { isMain } from '../scripts/is-main.mjs';
import test from 'node:test';
import { checkCompiler } from '../scripts/check-toolchain.mjs';

test('rejects old compilers and unrecognized version formats', () => {
  for (const version of ['0.10.16', '0.99.0', '1.0.0-rc1+3c0520448', '1.0.0-rc2']) {
    assert.throws(() => checkCompiler('v' + version), /1\.0\.0-rc3 required/);
  }
  for (const value of ['', 'v1.0.0-rc', 'v1.0.0-rc3x', '1.0.0-beta', 'date 2026.12.31']) {
    assert.throws(() => checkCompiler(value), /Cannot identify/);
  }
});

test('accepts rc3, later release candidates and stable releases, but pins CI exactly', () => {
  for (const version of ['1.0.0-rc3', '1.0.0-rc10+abc', '1.0.0', '1.0.1-rc1', '2.0.0']) {
    assert.equal(checkCompiler('v' + version + ' (2026-12-23)\n'), version);
  }
  const pin = readFileSync(new URL('../.moonbit-version', import.meta.url), 'utf8').trim();
  assert.equal(checkCompiler('v' + pin, true), pin);
  assert.throws(() => checkCompiler(pin + '.other', true), /CI requires/);
});

test('gates run through directory aliases but remain inert as imports', () => {
  const dir = mkdtempSync(join(tmpdir(), 'mcs-gates-'));
  const scripts = fileURLToPath(new URL('../scripts/', import.meta.url));
  const alias = join(dir, 'linked');
  let linked = false;
  try {
    symlinkSync(scripts, alias, process.platform === 'win32' ? 'junction' : 'dir');
    linked = true;
    for (const gate of ['benchmark', 'benchmark-snapshot', 'check-api', 'check-toolchain', 'coverage-check']) {
      const file = gate + '.mjs';
      const entry = join(alias, file);
      const meta = { url: pathToFileURL(join(scripts, file)).href };
      assert.ok(isMain(meta, entry));
      assert.ok(!isMain(meta, join(dir, 'nonexistent')));
      assert.ok(!isMain({ ...meta, main: false }, entry));
      const run = spawnSync(process.execPath, [entry, '--invalid-switch'], {
        encoding: 'utf8', timeout: 30000, env: { ...process.env, GITHUB_STEP_SUMMARY: '' },
      });
      assert.ifError(run.error);
      assert.equal(run.signal, null);
      if (gate.startsWith('benchmark')) {
        assert.equal(run.status, 1);
        assert.match(run.stderr, /invalid-switch/);
      } else {
        // A standalone run may have no coverage report or no compiler.
        assert.ok(run.status !== 0 || run.stdout.trim().length > 0, gate + ' did not run');
      }
    }
  } finally {
    if (linked) unlinkSync(alias);
    rmdirSync(dir);
  }
});
