///|
// The report and CSV share a private directory, but not a descriptor,
// digest or size counter. The owning stage tracks both even on open failure.
extern "js" fn Stage::open_report(self : Stage) -> Stage =
  #| s => {
  #|   const report = s.report = {size:0};
  #|   try { s.openPayload(report,'report.json'); }
  #|   catch(e) { report.error = e.message || e.code || 'I/O failure'; }
  #|   return report;
  #| }

///|
// Both files have already been synced individually. Verify the CSV again
// after closing the writers. Read through checked descriptors on both sides
// of the rename. An equal-length overwrite will not change a file's identity.
extern "js" fn Stage::seal_bundle(self : Stage) -> String =
  #| s => {
  #|   const fs = s.fs;
  #|   const p = process.getBuiltinModule('node:path');
  #|   try {
  #|     s.removeNote();
  #|     s.checkFolder();
  #|     if (s.directory !== null) {
  #|       const c = fs.constants;
  #|       const fd = fs.openSync(s.folder,c.O_RDONLY | (c.O_DIRECTORY ?? 0) | (c.O_NOFOLLOW ?? 0));
  #|       try {
  #|         const dir = fs.fstatSync(fd,{bigint:true});
  #|         if (!dir.isDirectory() || !s.same(dir,s.folderStat))
  #|           throw Error('staging directory replaced');
  #|         const sync = s.syncDirectory(fd);
  #|         if (sync !== 'synced' && sync !== 'unsupported') throw Error(sync);
  #|       } finally { fs.closeSync(fd); }
  #|     }
  #|     for (const file of [s,s.report]) {
  #|       file.verify();
  #|       s.closePayload(file);
  #|     }
  #|     s.checkPair = folder => {
  #|       const d = fs.lstatSync(folder,{bigint:true});
  #|       if (!d.isDirectory() || !s.same(d,s.folderStat))
  #|         throw Error('bundle directory replaced');
  #|       for (const file of [s,s.report]) {
  #|         const entry = p.join(folder,p.basename(file.source));
  #|         s.checkFile(entry,file.identity);
  #|         const c = fs.constants;
  #|         const fd = fs.openSync(entry,c.O_RDONLY | (c.O_NONBLOCK ?? 0) | (c.O_NOFOLLOW ?? 0));
  #|         try {
  #|           const st = fs.fstatSync(fd,{bigint:true});
  #|           if (!st.isFile() || !s.same(st,file.identity) ||
  #|               st.size !== BigInt(file.size) || st.nlink !== 1n)
  #|             throw Error('bundle file changed');
  #|           file.checkDigest(fd);
  #|           file.sealed = st;
  #|         } finally { fs.closeSync(fd); }
  #|       }
  #|       if (fs.readdirSync(folder).length !== 2) throw Error('unexpected file in bundle');
  #|       for (const file of [s,s.report]) {
  #|         const entry = p.join(folder,p.basename(file.source));
  #|         const last = fs.lstatSync(entry,{bigint:true});
  #|         const st = file.sealed;
  #|         if (!last.isFile() || !s.same(last,st) || last.size !== st.size ||
  #|             last.nlink !== 1n || last.ctimeNs !== st.ctimeNs || last.mtimeNs !== st.mtimeNs)
  #|           throw Error('bundle file changed during verification');
  #|       }
  #|     };
  #|     s.checkPair(s.folder);
  #|     return '';
  #|   } catch(e) { return e.message || e.code || 'bundle verification failed'; }
  #| }

///|
priv type BundleMover

///|
extern "js" fn BundleMover::error(self : BundleMover) -> String =
  #| mover => mover.error ?? ''

///|
// Neither POSIX rename (an empty directory) nor Node's Windows rename
// (a regular file) always refuses to replace a late competitor. Invoke
// only fixed OS operations, without interpolating either path into code.
extern "js" fn bundle_mover() -> BundleMover =
  #| () => {
  #|   const fs = process.getBuiltinModule('node:fs');
  #|   const p = process.getBuiltinModule('node:path');
  #|   const cp = process.getBuiltinModule('node:child_process');
  #|   try {
  #|     if (process.platform === 'win32') {
  #|       // Locate the OS through two already loaded Windows core modules.
  #|       // Environment strings must agree but never select the executable.
  #|       const modules = process.report.getReport().sharedObjects;
  #|       const moduleDir = name => {
  #|         const files = modules.filter(x => p.basename(x).toLowerCase() === name);
  #|         if (files.length !== 1 || !p.isAbsolute(files[0])) throw Error('Unconfirmed SystemRoot');
  #|         return p.dirname(files[0]);
  #|       };
  #|       const system = moduleDir('kernel32.dll');
  #|       const root = p.dirname(system);
  #|       if (!/^[A-Za-z]:\\/.test(root) || p.basename(system).toLowerCase() !== 'system32' ||
  #|           moduleDir('ntdll.dll').toLowerCase() !== system.toLowerCase() ||
  #|           process.env.SystemRoot?.toLowerCase() !== root.toLowerCase()) throw Error('Invalid SystemRoot');
  #|       const exe = p.join(system,'WindowsPowerShell','v1.0','powershell.exe');
  #|       const required = 'Windows PowerShell and Directory.Move';
  #|       if (fs.realpathSync.native(exe).toLowerCase() !== exe.toLowerCase() ||
  #|           fs.lstatSync(exe).isSymbolicLink()) throw Error('Unexpected PowerShell location');
  #|       fs.accessSync(exe,fs.constants.X_OK);
  #|       if (!fs.statSync(exe).isFile()) throw Error('Bundle delivery requires ' + required);
  #|       const move = s => cp.spawnSync(exe,[
  #|         '-NoLogo','-NoProfile','-NonInteractive','-Command',
  #|         '[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); ' +
  #|         'try { [System.IO.Directory]::Move($env:MCS_FROM,$env:MCS_TO) } ' +
  #|         'catch { $e = $_.Exception.GetBaseException(); ' +
  #|         '[Console]::Error.WriteLine($e.GetType().Name + ": " + $e.Message); exit 1 }'
  #|       ],{timeout:30000,cwd:system,windowsHide:true,stdio:['ignore','ignore','pipe'],encoding:'utf8',env:{
  #|         SystemRoot:root,windir:root,Path:system,MCS_FROM:s.folder,MCS_TO:s.target
  #|       }});
  #|       return {move,required};
  #|     }
  #|     if (process.platform === 'linux') {
  #|       const base = '/proc/self/fd/3/';
  #|       const required = '/proc and GNU /usr/bin/mv --no-copy';
  #|       const flags = ['--no-copy','--no-clobber','--no-target-directory'];
  #|       const probe = cp.spawnSync('/usr/bin/mv',[...flags,'--version'],{
  #|         encoding:'utf8',env:{LC_ALL:'C'},timeout:5000
  #|       });
  #|       if (probe.status !== 0 || !probe.stdout?.includes('GNU coreutils'))
  #|         throw Error('Bundle delivery requires ' + required + ': ' +
  #|           (probe.error?.message || probe.stderr?.trim() || 'unsupported mv'));
  #|       const move = s => cp.spawnSync('/usr/bin/mv',[
  #|         ...flags,'--',
  #|         base+p.basename(s.folder),base+p.basename(s.target)
  #|       ],{timeout:30000,stdio:['ignore','ignore','pipe',s.directory],encoding:'utf8',env:{LC_ALL:'C'}});
  #|       return {move,required};
  #|     }
  #|     throw Error('Exclusive bundle directory rename unavailable on this platform');
  #|   } catch(e) { return {error:e.message || e.code || 'Bundle preflight failed'}; }
  #| }

///|
extern "js" fn Stage::rename_bundle(
  self : Stage,
  mover : BundleMover,
) -> String =
  #| (s,mover) => {
  #|   const exists = path => s.fs.lstatSync(path,{bigint:true,throwIfNoEntry:false});
  #|   const ours = entry => entry?.isDirectory() && s.same(entry,s.folderStat);
  #|   try {
  #|     s.checkFolder();
  #|     if (exists(s.target)) throw Error('EEXIST: output already exists');
  #|     const moved = mover.move(s);
  #|     // A successful no-clobber command may have skipped a collision.
  #|     // Conversely, a different directory can reuse the old source name.
  #|     // Only clean up if the original stage is still there.
  #|     s.renamed = true;
  #|     if (moved.error?.code === 'ETIMEDOUT') throw Error('Directory rename timed out, outcome unconfirmed');
  #|     const target = exists(s.target);
  #|     if (!ours(target) && ours(exists(s.folder))) {
  #|       s.renamed = false;
  #|       if (target) throw Error('EEXIST: output already exists');
  #|       throw Error('Bundle rename failed. Requires ' + mover.required + ': ' +
  #|         (moved.error?.message || moved.stderr?.trim() || 'rename refused'));
  #|     }
  #|     if (moved.status !== 0 || !ours(target)) throw Error('Directory rename outcome unconfirmed');
  #|     return '';
  #|   } catch(e) {
  #|     const prefix = s.renamed ? 'Bundle may already be published. Inspect destination before retrying. ' : '';
  #|     return prefix + (e.message || e.code || 'bundle rename failed');
  #|   }
  #| }

///|
extern "js" fn Stage::check_bundle(self : Stage) -> String =
  #| s => {
  #|   try { s.checkParent(); s.checkPair(s.target); return ''; }
  #|   catch(e) { return e.message || e.code || 'bundle verification failed'; }
  #| }
