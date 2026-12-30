import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

test('only a single numeric module version may be embedded in MoonBit', t => {
  const root = mkdtempSync(join(tmpdir(), 'mcs-version-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  mkdirSync(join(root, 'scripts'));
  mkdirSync(join(root, 'cmd/main'), { recursive: true });
  for (const path of ['moon.pkg', 'cmd/main/moon.pkg']) writeFileSync(join(root, path), '');
  copyFileSync(new URL('../scripts/version.mjs', import.meta.url), join(root, 'scripts/version.mjs'));
  function generate(declaration) {
    writeFileSync(join(root, 'moon.mod'), declaration);
    return spawnSync(process.execPath, ['scripts/version.mjs', '--write'], { cwd: root, encoding: 'utf8' });
  }
  const source = () => readFileSync(join(root, 'version.mbt'), 'utf8');
  const valid = generate('version = "12.34.56"\r\n');
  assert.equal(valid.status, 0, valid.stderr);
  writeFileSync(join(root, 'clock#1.mbt'), 'first');
  assert.equal(generate('version = "12.34.56"').status, 0);
  const first = source();
  writeFileSync(join(root, 'clock#1.mbt'), 'second');
  assert.equal(generate('version = "12.34.56"').status, 0);
  assert.notEqual(first, source());
  const saved = source();
  assert.match(saved, /"12\.34\.56"/);
  for (const invalid of [
    'version = "1.2"', 'version = "1.2.3-rc"', 'version = "1.2.3" + "x"',
    'version = "1.2.3"\nversion = "2.0.0"', 'version = "1.2.3\\n"',
  ]) {
    const result = generate(invalid);
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /Expected one numeric version/);
    assert.equal(source(), saved);
  }
});
