///|
// A transaction owns one descriptor and one private staging directory.
// The host checks object identities before each name-based operation.
// Linux can also address the destination relative to a pinned descriptor.
priv type Stage

///|
// Reject device stems even with extensions or spaces before the first dot.
// Win32 also recognizes superscript 1, 2 and 3 as port numbers.
fn windows_component(name : String) -> Bool {
  if name.is_empty() ||
    name.length() > 255 ||
    name.iter().any(c => c is ('\u{7F}' | '\u{2028}' | '\u{2029}')) ||
    name.has_suffix(".") ||
    name.has_suffix(" ") ||
    name
    .iter()
    .any(c => {
      c < ' ' || c is ('<' | '>' | ':' | '"' | '/' | '\\' | '|' | '?' | '*')
    }) {
    return false
  }
  let head = match name.split_once(".") {
    Some((part, _)) => part
    None => name[:]
  }
  let stem = head.trim_end(chars=" ").to_owned().to_upper()
  match stem {
    "CON" | "NUL" | "PRN" | "AUX" | "CONIN$" | "CONOUT$" => false
    _ if stem.length() == 4 &&
      (stem.has_prefix("COM") || stem.has_prefix("LPT")) =>
      !"123456789¹²³".contains(stem[3:])
    _ => true
  }
}

///|
priv type CheckedDirectory

///|
// Reject ambiguous Win32 namespaces before asking the host to stat a path.
// A volume prefix must be absolute. A relative path uses the current drive.
fn windows_local(path : String) -> Bool {
  let normalized = path.replace_all(old="\\", new="/")
  guard !normalized.has_prefix("//") else { return false }
  let mut first = true
  for item in normalized.split("/") {
    if first &&
      item.length() == 2 &&
      item[1] == ':' &&
      normalized.length() > 2 &&
      normalized[2] == '/' &&
      ((item[0] >= 'A' && item[0] <= 'Z') || (item[0] >= 'a' && item[0] <= 'z')) {
      first = false
      continue
    }
    first = false
    if !item.is_empty() &&
      item != "." &&
      item != ".." &&
      !windows_component(item.to_owned()) {
      return false
    }
  }
  true
}

///|
fn check_directory(
  path : String,
  output : Bool,
  valid_name : (String) -> Bool,
) -> CheckedDirectory {
  inspect_directory(path, output, valid_name, windows_local)
}

///|
// Both inspection and publication walk the raw path before normalizing "..".
#borrow(valid_name, valid_path)
extern "js" fn inspect_directory(
  path : String,
  output : Bool,
  valid_name : (String) -> Bool,
  valid_path : (String) -> Bool,
) -> CheckedDirectory =
  #| (path, output, validName, validPath) => {
  #|   const fs = process.getBuiltinModule('node:fs');
  #|   const p = process.getBuiltinModule('node:path');
  #|   const stat = name => fs.lstatSync(name, {bigint:true});
  #|   // A zero inode is an unavailable identity, never evidence of ownership.
  #|   const same = (a,b) => !!a?.ino && !!b?.ino && a.dev === b.dev && a.ino === b.ino;
  #|   const windows = process.platform === 'win32';
  #|   const split = windows ? /[\\/]+/ : /\/+/;
  #|   try {
  #|     if (!path) throw Error(output ? 'output path must not be empty' : 'expected a real directory');
  #|     if (windows && (!validPath(path) || !validPath(p.resolve(path))))
  #|       throw Error(output ? 'expected an output filename on a local drive' : 'expected a real directory on a local drive');
  #|     const name = p.parse(path).base;
  #|     if (output && (!name || name === '.' || name === '..' || path.endsWith('/') ||
  #|         (windows && (path.endsWith('\\') || !validName(name)))))
  #|       throw Error('expected an output filename');
  #|     const raw = output ? p.dirname(path) : path;
  #|     const parent = p.resolve(raw);
  #|     const root = p.parse(raw).root;
  #|     const start = p.resolve(root || '.');
  #|     const drive = p.parse(start).root;
  #|     const steps = start.slice(drive.length).split(split).concat(raw.slice(root.length).split(split));
  #|     let cursor = drive;
  #|     const parents = [];
  #|     for (const part of steps) {
  #|       if (!part || part === '.') continue;
  #|       if (windows && part !== '..' && !validName(part)) throw Error('invalid directory name');
  #|       cursor = p.join(cursor, part);
  #|       const step = stat(cursor);
  #|       if (!step.ino) throw Error('unreliable directory identity');
  #|       if (!step.isDirectory() || step.isSymbolicLink())
  #|         throw Error('directory must not traverse symbolic links');
  #|       parents.push([cursor, step]);
  #|     }
  #|     const original = stat(parent);
  #|     if (!original.ino) throw Error('unreliable directory identity');
  #|     const actual = fs.realpathSync.native(raw);
  #|     // An 8.3 alias expands one component, never a drive or a whole prefix.
  #|     // Check identity at each expansion. A tilde alone proves nothing.
  #|     const aliases = () => {
  #|       if (!windows || p.parse(actual).root.toLowerCase() !== drive.toLowerCase()) return false;
  #|       const source = parent.slice(drive.length).split(split);
  #|       const expanded = actual.slice(drive.length).split(split);
  #|       if (source.length !== expanded.length) return false;
  #|       let short = drive, long = drive;
  #|       for (let i = 0; i < source.length; i++) {
  #|         short = p.join(short,source[i]);
  #|         long = p.join(long,expanded[i]);
  #|         if (source[i].toLowerCase() === expanded[i].toLowerCase()) continue;
  #|         if (!/^[^. ]{1,8}(?:\.[^. ]{1,3})?$/.test(source[i]) ||
  #|             !validName(expanded[i]) || !same(stat(short),stat(long)) ||
  #|             p.relative(fs.realpathSync.native(short),long) !== '') return false;
  #|       }
  #|       return true;
  #|     };
  #|     if (!original.isDirectory() || (p.relative(parent, actual) !== '' && !aliases()) ||
  #|         !same(original, stat(actual))) throw Error('expected a real directory');
  #|     const checkParent = () => {
  #|       for (const [entry, identity] of parents) {
  #|         const dir = stat(entry);
  #|         if (!dir.isDirectory() || !same(dir,identity)) throw Error('directory replaced');
  #|       }
  #|       if (!same(stat(parent),original)) throw Error('directory replaced');
  #|     };
  #|     // Open exactly the directory we inspected. Linux can keep using this
  #|     // handle even if a path component is replaced between two checks.
  #|     const openParent = () => {
  #|       checkParent();
  #|       if (windows) return {base:parent, fd:null};
  #|       const flags = fs.constants;
  #|       const fd = fs.openSync(parent, flags.O_RDONLY | (flags.O_DIRECTORY ?? 0) | (flags.O_NOFOLLOW ?? 0));
  #|       try {
  #|         if (!same(fs.fstatSync(fd,{bigint:true}),original)) throw Error('directory replaced');
  #|         const proc = '/proc/self/fd/' + fd;
  #|         const base = process.platform === 'linux' && fs.existsSync(proc) ? proc : parent;
  #|         return {base,fd};
  #|       } catch (e) { fs.closeSync(fd); throw e; }
  #|     };
  #|     return {name, original, openParent, checkParent, same};
  #|   } catch(e) { return {error:e.message || e.code || 'I/O failure'}; }
  #| }

///|
fn begin_stage(
  directory : CheckedDirectory,
  digest : Bool,
  bundle~ : Bool = false,
) -> Stage {
  let kind = if bundle { "directory" } else { "file" }
  open_stage(directory, digest, (pid, name, identity, folder) => {
    owner_record(pid, name, identity, folder, kind)
  })
}

///|
#borrow(format_note)
extern "js" fn open_stage(
  directory : CheckedDirectory,
  digest : Bool,
  format_note : (Int32, String, String, String) -> String,
) -> Stage =
  #| (directory, digest, formatNote) => {
  #|   const fs = process.getBuiltinModule('node:fs');
  #|   const p = process.getBuiltinModule('node:path');
  #|   const {same} = directory;
  #|   const s = { fs, size:0, directory:null, same };
  #|   const stat = name => fs.lstatSync(name, {bigint:true});
  #|   const fdstat = fd => fs.fstatSync(fd, {bigint:true});
  #|   s.checkFile = (name,identity) => {
  #|     const current = stat(name);
  #|     if (!current.ino || !identity.ino) throw Error('unreliable output file identity');
  #|     if (!current.isFile() || !same(current,identity)) throw Error('output file replaced');
  #|   };
  #|   s.syncDirectory = fd => {
  #|     try { fs.fsyncSync(fd); return 'synced'; }
  #|     catch(e) {
  #|       if (['EINVAL','ENOTSUP','EOPNOTSUPP','ENOSYS'].includes(e.code)) return 'unsupported';
  #|       return 'directory sync failed: ' + (e.message || e.code || 'I/O failure');
  #|     }
  #|   };
  #|   s.writeAll = (fd,data) => {
  #|     for (let offset = 0; offset < data.length;) {
  #|       const n = fs.writeSync(fd,data,offset,data.length-offset);
  #|       if (!(n > 0)) throw Error('short write');
  #|       offset += n;
  #|     }
  #|   };
  #|   try {
  #|     if (directory.error) throw Error(directory.error);
  #|     const {name} = directory;
  #|     s.checkParent = directory.checkParent;
  #|     const {base,fd} = directory.openParent();
  #|     s.directory = fd;
  #|     s.target = p.join(base,name);
  #|     if (fs.lstatSync(s.target,{throwIfNoEntry:false})) throw Error('EEXIST: output already exists');
  #|     // Both members of a bundle use exactly the same descriptor,
  #|     // hashing and short-write checks as the single-file path.
  #|     s.openPayload = (file,name) => {
  #|       file.fs = fs;
  #|       file.writeAll = s.writeAll;
  #|       s.checkFolder();
  #|       if (digest) file.hash = process.getBuiltinModule('node:crypto').createHash('sha256');
  #|       file.checkDigest = fd => {
  #|         if (!digest) return;
  #|         const hash = process.getBuiltinModule('node:crypto').createHash('sha256');
  #|         const buffer = Buffer.allocUnsafe(Math.min(65536,file.size));
  #|         for (let pos = 0; pos < file.size;) {
  #|           const n = fs.readSync(fd,buffer,0,Math.min(buffer.length,file.size-pos),pos);
  #|           if (!(n > 0)) throw Error('short read during receipt verification');
  #|           hash.update(buffer.subarray(0,n));
  #|           pos += n;
  #|         }
  #|         if (hash.digest('hex') !== file.checksum) throw Error('receipt checksum mismatch');
  #|       };
  #|       file.source = p.join(s.payloadDir,name);
  #|       file.fd = fs.openSync(file.source,'wx+',0o600);
  #|       file.identity = fdstat(file.fd);
  #|       if (!file.identity.ino) throw Error('unreliable output file identity');
  #|       file.verify = () => {
  #|         s.checkFolder();
  #|         s.checkFile(file.source,file.identity);
  #|         const current = fdstat(file.fd);
  #|         if (!same(current,file.identity)) throw Error('output file replaced');
  #|         if (current.size !== BigInt(file.size) || current.nlink !== 1n)
  #|           throw Error('staged file size or link count changed');
  #|       };
  #|     };
  #|     s.closePayload = file => {
  #|       if (file.fd === undefined) return;
  #|       const fd = file.fd;
  #|       file.fd = undefined;
  #|       fs.closeSync(fd);
  #|     };
  #|     s.removeNote = () => {
  #|       if (s.noteFd !== undefined) {
  #|         const fd = s.noteFd;
  #|         s.noteFd = undefined;
  #|         fs.closeSync(fd);
  #|       }
  #|       if (s.noteIdentity) {
  #|         s.checkFolder();
  #|         s.checkFile(s.note,s.noteIdentity);
  #|         fs.unlinkSync(s.note);
  #|         s.noteIdentity = undefined;
  #|       }
  #|     };
  #|     s.checkParent();
  #|     s.folder = fs.mkdtempSync(p.join(base,'.moonclocksync-'));
  #|     const folderStat = s.folderStat = stat(s.folder);
  #|     s.checkFolder = () => {
  #|       s.checkParent();
  #|       const dir = stat(s.folder);
  #|       if (!dir.ino || !folderStat.ino) throw Error('unreliable staging directory identity');
  #|       if (!dir.isDirectory() || !same(dir,folderStat)) throw Error('staging directory replaced');
  #|     };
  #|     s.payloadDir = s.folder;
  #|     s.checkFolder();
  #|     if (process.platform === 'linux' && base.startsWith('/proc/self/fd/')) {
  #|       const c = fs.constants;
  #|       s.stageFd = fs.openSync(s.folder,c.O_RDONLY | c.O_DIRECTORY | c.O_NOFOLLOW);
  #|       if (!same(fdstat(s.stageFd),folderStat)) throw Error('staging directory replaced');
  #|       s.payloadDir = '/proc/self/fd/' + s.stageFd;
  #|     }
  #|     s.openPayload(s, 'timeline.csv');
  #|     // A bounded diagnostic hint only. This is not part of the output
  #|     // data, checksum or durability guarantee. Keep its handle until
  #|     // cleanup so a replaced path cannot reuse the held file identity.
  #|     const id = st => st.dev + ':' + st.ino;
  #|     const note = formatNote(process.pid, name, id(s.identity), id(s.folderStat));
  #|     if (note) {
  #|       s.checkFolder();
  #|       s.note = p.join(s.payloadDir,'owner');
  #|       s.noteFd = fs.openSync(s.note,'wx',0o600);
  #|       s.noteIdentity = fdstat(s.noteFd);
  #|       if (!s.noteIdentity.ino) throw Error('unreliable owner identity');
  #|       s.writeAll(s.noteFd,Buffer.from(note,'utf8'));
  #|     }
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
  #|     if (!Number.isSafeInteger(s.size + data.length)) throw Error('output byte count overflow');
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
  #|     const before = s.fs.fstatSync(s.fd,{bigint:true});
  #|     if (before.size !== BigInt(s.size) || before.nlink !== 2n) throw Error('unexpected linked file');
  #|     s.checkDigest(s.fd);
  #|     const after = s.fs.fstatSync(s.fd,{bigint:true});
  #|     if (after.size !== before.size || after.mtimeNs !== before.mtimeNs ||
  #|         after.ctimeNs !== before.ctimeNs) throw Error('linked file changed');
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
  #|       if (!identity.ino) throw Error('unreliable destination identity');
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
  #|   if (!s.folder || s.renamed) return '';
  #|   if (!s.folderStat) return 'staging directory identity unavailable';
  #|   // A missing/damaged marker must not strand a verified payload.
  #|   // Never remove a path whose identity cannot be checked.
  #|   const errors = [];
  #|   const attempt = action => {
  #|     try { action(); }
  #|     catch(e) { errors.push(e.message || e.code || 'I/O failure'); }
  #|   };
  #|   for (const file of [s.report,s]) {
  #|     if (file) attempt(() => s.closePayload(file));
  #|   }
  #|   attempt(() => {
  #|     try { s.removeNote(); }
  #|     catch(e) { if (e.code !== 'ENOENT') throw e; }
  #|   });
  #|   for (const file of [s.report,s]) {
  #|     if (!file?.identity) continue;
  #|     attempt(() => {
  #|       s.checkFolder();
  #|       s.checkFile(file.source,file.identity);
  #|       s.fs.unlinkSync(file.source);
  #|     });
  #|   }
  #|   attempt(() => {
  #|     s.checkFolder();
  #|     s.fs.rmdirSync(s.folder);
  #|   });
  #|   return errors.join(' / ');
  #| }

///|
extern "js" fn Stage::sync_parent(self : Stage) -> String =
  #| s => {
  #|   if (s.directory === null) return 'unsupported';
  #|   try {
  #|     s.checkParent();
  #|     return s.syncDirectory(s.directory);
  #|   } catch(e) {
  #|     return 'directory sync failed: ' + (e.message || e.code || 'I/O failure');
  #|   }
  #| }

///|
extern "js" fn Stage::close(self : Stage) -> String =
  #| s => {
  #|   try {
  #|     const fd = s.directory;
  #|     s.directory = null;
  #|     try { if (s.stageFd !== undefined) s.fs.closeSync(s.stageFd); }
  #|     finally { s.stageFd = undefined; if (fd !== null) s.fs.closeSync(fd); }
  #|     return '';
  #|   } catch(e) { return e.message || e.code || 'I/O failure'; }
  #| }

///|
extern "js" fn Stage::byte_count(self : Stage) -> Double = "s => s.size"

///|
extern "js" fn Stage::sha256(self : Stage) -> String = "s => s.checksum"
