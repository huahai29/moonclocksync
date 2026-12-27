import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const minimum = '1.0.0-rc3';
const pinned = readFileSync(new URL('../.moonbit-version', import.meta.url), 'utf8').trim();

// moonc prints vX.Y.Z[-rcN][+build] followed by the build date.
// Compare the numeric RC separately: rc10 follows rc3, and stable follows all RCs.
export function checkCompiler(output, exact = false) {
  const token = output.trim().split(/\s+/, 1)[0].replace(/^v/, '');
  const match = token.match(/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-rc(0|[1-9]\d*))?(?:\+[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*)?$/);
  if (!match) throw Error('Cannot identify MoonBit compiler version: ' + token);
  const [, major, minor, patch, rc] = match;
  if (major === '0' || (major === '1' && minor === '0' && patch === '0' && rc && Number(rc) < 3)) {
    throw Error('MoonBit >= ' + minimum + ' required. Found ' + token + '. Recommended ' + pinned);
  }
  if (exact && token !== pinned) throw Error('CI requires ' + pinned + '. Found ' + token);
  return token;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    const result = spawnSync('moonc', ['-v'], { encoding: 'utf8', shell: false });
    if (result.error || result.status !== 0) {
      throw Error('Install MoonBit >= ' + minimum + ' and put moonc on PATH.');
    }
    const actual = checkCompiler(result.stdout.trim() || result.stderr, process.argv.includes('--exact'));
    console.log('MoonBit compiler ' + actual + ', minimum ' + minimum + ', pinned ' + pinned);
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
