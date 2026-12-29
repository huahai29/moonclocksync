import { realpathSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

// Node may canonicalize the module URL but retain a junction, symlink or
// alternative drive spelling in argv. Older supported releases lack meta.main.
export function isMain(meta, entry = process.argv[1]) {
  if (typeof meta.main === 'boolean') return meta.main;
  if (!entry) return false;
  try {
    return realpathSync.native(entry) === realpathSync.native(fileURLToPath(meta.url));
  } catch (error) {
    if (error.code === 'ENOENT' || error.code === 'ENOTDIR') return false;
    throw error;
  }
}
