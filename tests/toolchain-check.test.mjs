import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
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
