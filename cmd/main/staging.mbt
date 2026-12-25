///|
// A transaction owns one descriptor and one private staging directory.
// The host checks object identities before each name-based operation.
// Linux can also address the destination relative to a pinned descriptor.
priv type Stage

///|
extern "js" fn begin_stage(path : String, digest : Bool) -> Stage =
  #| (path, digest) => {
  #|   const fs = process.getBuiltinModule('node:fs');
  #|   const p = process.getBuiltinModule('node:path');
  #|   const s = { fs, size:0, directory:null };
  #|   const stat = name => fs.lstatSync(name, {bigint:true});
  #|   const fdstat = fd => fs.fstatSync(fd, {bigint:true});
  #|   const same = (a,b) => a.dev === b.dev && a.ino === b.ino;
  #|   s.checkFile = (name,identity) => {
  #|     const current = stat(name);
  #|     if (!current.isFile() || !same(current,identity)) throw Error('output file replaced');
  #|   };
  #|   s.writeAll = (fd,data) => {
  #|     for (let offset = 0; offset < data.length;) {
  #|       const n = fs.writeSync(fd,data,offset,data.length-offset);
  #|       if (!(n > 0)) throw Error('short write');
  #|       offset += n;
  #|     }
  #|   };
  #|   try {
  #|     const parent = p.resolve(p.dirname(path));
  #|     const name = p.basename(path);
  #|     if (!path) throw Error('output path must not be empty');
  #|     if (!name || name === '.' || name === '..' || path.endsWith('/') ||
  #|         (process.platform === 'win32' && (path.endsWith('\\') || name.includes(':'))))
  #|       throw Error('expected an output filename');
  #|     // Check original components before path.resolve can fold away link/..
  #|     // On Windows realpath expands 8.3 aliases. An alias must name the same
  #|     // directory and no individual step may be a symlink or junction.
  #|     const raw = p.dirname(path);
  #|     const windows = process.platform === 'win32';
  #|     const split = windows ? /[\\/]+/ : /\/+/;
  #|     const root = p.parse(raw).root;
  #|     const start = p.resolve(root || '.');
  #|     const drive = p.parse(start).root;
  #|     const steps = start.slice(drive.length).split(split).concat(raw.slice(root.length).split(split));
  #|     let cursor = drive;
  #|     const parents = [];
  #|     for (const part of steps) {
  #|       if (!part || part === '.') continue;
  #|       cursor = p.join(cursor, part);
  #|       const step = stat(cursor);
  #|       if (!step.isDirectory() || step.isSymbolicLink())
  #|         throw Error('output directory must not traverse symbolic links');
  #|       parents.push([cursor, step]);
  #|     }
  #|     const original = stat(parent);
  #|     const actual = fs.realpathSync.native(raw);
  #|     if (!original.isDirectory() || !same(original, stat(actual)) ||
  #|         (p.relative(parent, actual) !== '' &&
  #|           !(windows && /~[0-9]+(?:[.\\/]|$)/.test(parent))))
  #|       throw Error('expected a real output directory');
  #|     s.checkParent = () => {
  #|       for (const [entry, identity] of parents) {
  #|         const dir = stat(entry);
  #|         if (!dir.isDirectory() || !same(dir,identity)) throw Error('output directory replaced');
  #|       }
  #|       if (!same(stat(parent),original)) throw Error('output directory replaced');
  #|     };
  #|     let base = parent;
  #|     if (process.platform !== 'win32') {
  #|       const flags = fs.constants;
  #|       s.directory = fs.openSync(parent, flags.O_RDONLY | (flags.O_DIRECTORY ?? 0) | (flags.O_NOFOLLOW ?? 0));
  #|       if (!same(fdstat(s.directory),original)) throw Error('output directory changed');
  #|       if (process.platform === 'linux') {
  #|         const proc = '/proc/self/fd/' + s.directory;
  #|         if (fs.existsSync(proc)) base = proc;
  #|       }
  #|     }
  #|     s.target = p.join(base,name);
  #|     if (fs.lstatSync(s.target,{throwIfNoEntry:false})) throw Error('EEXIST: output already exists');
  #|     if (digest) s.hash = process.getBuiltinModule('node:crypto').createHash('sha256');
  #|     s.checkDigest = fd => {
  #|       if (!digest) return;
  #|       const hash = process.getBuiltinModule('node:crypto').createHash('sha256');
  #|       const buffer = Buffer.allocUnsafe(Math.min(65536,s.size));
  #|       for (let pos = 0; pos < s.size;) {
  #|         const n = fs.readSync(fd,buffer,0,Math.min(buffer.length,s.size-pos),pos);
  #|         if (!(n > 0)) throw Error('short read during receipt verification');
  #|         hash.update(buffer.subarray(0,n));
  #|         pos += n;
  #|       }
  #|       if (hash.digest('hex') !== s.checksum) throw Error('receipt checksum mismatch');
  #|     };
  #|     s.checkParent();
  #|     s.folder = fs.mkdtempSync(p.join(base,'.moonclocksync-'));
  #|     const folderStat = stat(s.folder);
  #|     s.checkFolder = () => {
  #|       s.checkParent();
  #|       const dir = stat(s.folder);
  #|       if (!dir.isDirectory() || !same(dir,folderStat)) throw Error('staging directory replaced');
  #|     };
  #|     s.checkFolder();
  #|     s.source = p.join(s.folder,'timeline.csv');
  #|     s.fd = fs.openSync(s.source,'wx+',0o600);
  #|     s.identity = fdstat(s.fd);
  #|     s.verify = () => {
  #|       s.checkFolder();
  #|       s.checkFile(s.source,s.identity);
  #|       const current = fdstat(s.fd);
  #|       if (current.size !== BigInt(s.size) || current.nlink > 1n)
  #|         throw Error('staged file size or link count changed');
  #|     };
  #|   } catch(e) { s.error = (e.message || e.code || 'I/O failure'); }
  #|   return s;
  #| }

///|
extern "js" fn Stage::open_error(self : Stage) -> String = "s => s.error ?? ''"

///|
extern "js" fn Stage::write(self : Stage, chunk : String) -> String =
  #| (s, chunk) => {
  #|   try {
  #|     const data = Buffer.from(chunk, 'utf8');
  #|     s.writeAll(s.fd,data);
  #|     s.size += data.length;
  #|     if (s.hash) s.hash.update(data);
  #|     return '';
  #|   } catch(e) { return e.message || e.code || 'I/O failure'; }
  #| }

///|
extern "js" fn Stage::sync_file(self : Stage) -> String =
  #| s => {
  #|   try {
  #|     s.fs.fsyncSync(s.fd);
  #|     s.verify();
  #|     if (s.hash) s.checksum = s.hash.digest('hex');
  #|     s.checkDigest(s.fd);
  #|     return '';
  #|   } catch(e) { return e.message || e.code || 'I/O failure'; }
  #| }

///|
extern "js" fn Stage::link(self : Stage) -> String =
  #| s => {
  #|   try { s.verify(); }
  #|   catch(e) { return e.message || e.code || 'I/O failure'; }
  #|   try { s.fs.linkSync(s.source,s.target); }
  #|   catch(e) { return e.code || e.message || 'I/O failure'; }
  #|   try {
  #|     s.checkParent();
  #|     s.checkFile(s.target,s.identity);
  #|     return '';
  #|   } catch(e) { return 'output created but verification failed: ' + (e.message || e.code || 'I/O failure'); }
  #| }

///|
// An exclusive destination opened by descriptor cannot overwrite another
// writer's entry. Copy from the original open descriptor, never a reopened path.
extern "js" fn Stage::exclusive_copy(self : Stage) -> String =
  #| s => {
  #|   const fs = s.fs;
  #|   let created = false;
  #|   try {
  #|     s.verify();
  #|     const fd = fs.openSync(s.target, 'wx+', 0o600);
  #|     created = true;
  #|     try {
  #|       const buffer = Buffer.allocUnsafe(65536);
  #|       const identity = fs.fstatSync(fd,{bigint:true});
  #|       for(let pos = 0; pos < s.size;) {
  #|         const n = fs.readSync(s.fd,buffer,0,Math.min(buffer.length,s.size-pos),pos);
  #|         if (!(n > 0)) throw Error('incomplete staged file');
  #|         s.writeAll(fd,buffer.subarray(0,n));
  #|         pos += n;
  #|       }
  #|       fs.fsyncSync(fd);
  #|       s.checkDigest(fd);
  #|       s.checkParent();
  #|       s.checkFile(s.target,identity);
  #|       if (fs.fstatSync(fd).size !== s.size) throw Error('destination size changed');
  #|     } finally { fs.closeSync(fd); }
  #|     return '';
  #|   } catch(e) { return (created ? 'output may be incomplete: ' : '') + (e.message || e.code || 'I/O failure'); }
  #| }

///|
extern "js" fn Stage::cleanup(self : Stage) -> String =
  #| s => {
  #|   try {
  #|     if (s.fd !== undefined) s.fs.closeSync(s.fd);
  #|     if (s.folder) {
  #|       s.checkFolder();
  #|       if (s.identity) {
  #|         s.checkFile(s.source,s.identity);
  #|         s.fs.unlinkSync(s.source);
  #|       }
  #|       s.fs.rmdirSync(s.folder);
  #|     }
  #|     return '';
  #|   } catch(e) { return e.message || e.code || 'I/O failure'; }
  #| }

///|
extern "js" fn Stage::sync_parent(self : Stage) -> String =
  #| s => {
  #|   if (s.directory === null) return 'unsupported';
  #|   try {
  #|     s.checkParent();
  #|     s.fs.fsyncSync(s.directory);
  #|     return 'synced';
  #|   } catch(e) {
  #|     if (['EINVAL','ENOTSUP','EOPNOTSUPP','ENOSYS'].includes(e.code)) return 'unsupported';
  #|     return 'directory sync failed: ' + (e.message || e.code || 'I/O failure');
  #|   }
  #| }

///|
extern "js" fn Stage::close(self : Stage) -> String =
  #| s => {
  #|   try {
  #|     if (s.directory !== null) s.fs.closeSync(s.directory);
  #|     return '';
  #|   } catch(e) { return e.message || e.code || 'I/O failure'; }
  #| }

///|
extern "js" fn Stage::byte_count(self : Stage) -> Int32 = "s => s.size"

///|
extern "js" fn Stage::sha256(self : Stage) -> String = "s => s.checksum"
