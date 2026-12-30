import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

import { canonicalCsv, fixtureDigest } from './fixture-digest.mjs';
const checker = fileURLToPath(new URL('./consistency.check.mjs', import.meta.url));
const HASH_A = 'a'.repeat(64);
const HASH_B = 'b'.repeat(64);

function makeManifest(platform, hash = HASH_A) {
  const result = {
    manifest: 'moonclocksync.consistency.v1',
    platform,
    arch: 'x64',
    node: 'v22.0.0',
    moonc: '1.0.0-rc1+3c0520448',
    fixtures: [
      {
        name: 'examples-align',
        canonical_sha256: { json: hash, csv: hash },
        raw_sha256: { json: hash, csv: hash },
        metrics: { drift_ppm: 50.0 },
      },
    ],
  };
  result.canonical_sha256 = fixtureDigest(result.fixtures);
  return result;
}

test('consistency checker passes identical manifests and rejects mismatch or missing platform', () => {
  const dir = mkdtempSync(join(tmpdir(), 'moonclocksync-cc-'));
  try {
    writeFileSync(join(dir, 'manifest-win32-x64.json'), JSON.stringify(makeManifest('win32')));
    writeFileSync(join(dir, 'manifest-linux-x64.json'), JSON.stringify(makeManifest('linux')));
    const ok = spawnSync(process.execPath, [checker, dir, '--require-platforms=win32,linux'], {
      encoding: 'utf8',
    });
    assert.equal(ok.status, 0, ok.stderr);

    const missing = spawnSync(process.execPath, [checker, dir, '--require-platforms=win32,darwin'], {
      encoding: 'utf8',
    });
    assert.notEqual(missing.status, 0);
    assert.match(missing.stderr, /missing required platform/);

    writeFileSync(join(dir, 'manifest-linux-x64.json'), JSON.stringify(makeManifest('linux', HASH_B)));
    const mismatch = spawnSync(process.execPath, [checker, dir, '--require-platforms=win32,linux'], {
      encoding: 'utf8',
    });
    assert.notEqual(mismatch.status, 0);
    assert.match(mismatch.stderr, /digest/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('header-driven numbers, quoted line breaks, spaces and leading zeros', () => {
  const input = 'id,clock,device_time_s,aligned_time_s,earliest_s,latest_s,worst_error_ms\n01,C,2,3,1,4,0\n';
  assert.equal(canonicalCsv(input), canonicalCsv(input.replace(',3,',',3.0,')));
  assert.notEqual(canonicalCsv(input), canonicalCsv(input.replace('01','1')));
  assert.notEqual(canonicalCsv(input), canonicalCsv(input.replace(',3,',',3.0000000000000004,')));
  const csv = 'session_id,aligned_time_s,source,device_time_s,pulse_id,event\r\n01,1,D,2,03,"a""b\nc "\r\n';
  assert.deepEqual(JSON.parse(canonicalCsv(csv))[1], ['01',1,'D',2,'03','a"b\nc ']);
  assert.throws(() => canonicalCsv('a,b\nx,"bad'));
});
test('raw mismatch and corrupt combined digest both fail', () => {
  const dir = mkdtempSync(join(tmpdir(), 'mcs-manifest-'));
  try {
    writeFileSync(join(dir,'manifest-win32.json'),JSON.stringify(makeManifest('win32')));
    const bad = makeManifest('linux');
    bad.fixtures[0].raw_sha256.json = HASH_B;
    for (const pattern of [/manifest digest mismatch/,/raw digest mismatch/]) {
      writeFileSync(join(dir,'manifest-linux.json'),JSON.stringify(bad));
      const r = spawnSync(process.execPath,[checker,dir],{encoding:'utf8'});
      assert.equal(r.status,1);
      assert.match(r.stderr,pattern);
      bad.canonical_sha256 = fixtureDigest(bad.fixtures);
    }
  } finally { rmSync(dir,{recursive:true,force:true}); }
});
