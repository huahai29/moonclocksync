import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const checker = fileURLToPath(new URL('./consistency.check.mjs', import.meta.url));
const HASH_A = 'a'.repeat(64);
const HASH_B = 'b'.repeat(64);

function makeManifest(platform, hash = HASH_A) {
  return {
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
    canonical_sha256: hash,
  };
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
