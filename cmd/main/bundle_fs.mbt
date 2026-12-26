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
  #|         if (dir.dev !== s.folderStat.dev || dir.ino !== s.folderStat.ino)
  #|           throw Error('staging directory replaced');
  #|         fs.fsyncSync(fd);
  #|       } finally { fs.closeSync(fd); }
  #|     }
  #|     for (const file of [s,s.report]) {
  #|       file.verify();
  #|       s.closePayload(file);
  #|     }
  #|     s.checkPair = folder => {
  #|       const d = fs.lstatSync(folder,{bigint:true});
  #|       if (!d.isDirectory() || d.dev !== s.folderStat.dev || d.ino !== s.folderStat.ino)
  #|         throw Error('bundle directory replaced');
  #|       for (const file of [s,s.report]) {
  #|         const entry = p.join(folder,p.basename(file.source));
  #|         s.checkFile(entry,file.identity);
  #|         const c = fs.constants;
  #|         const fd = fs.openSync(entry,c.O_RDONLY | (c.O_NONBLOCK ?? 0) | (c.O_NOFOLLOW ?? 0));
  #|         try {
  #|           const st = fs.fstatSync(fd,{bigint:true});
  #|           if (!st.isFile() || st.dev !== file.identity.dev || st.ino !== file.identity.ino ||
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
  #|         if (!last.isFile() || last.dev !== st.dev || last.ino !== st.ino || last.size !== st.size ||
  #|             last.nlink !== 1n || last.ctimeNs !== st.ctimeNs || last.mtimeNs !== st.mtimeNs)
  #|           throw Error('bundle file changed during verification');
  #|       }
  #|     };
  #|     s.checkPair(s.folder);
  #|     return '';
  #|   } catch(e) { return e.message || e.code || 'bundle verification failed'; }
  #| }

///|
// Neither POSIX rename (an empty directory) nor Node's Windows rename
// (a regular file) always refuses to replace a late competitor. Invoke
// only fixed OS operations, without interpolating either path into code.
extern "js" fn Stage::rename_bundle(self : Stage) -> String =
  #| s => {
  #|   const fs = s.fs;
  #|   const p = process.getBuiltinModule('node:path');
  #|   const cp = process.getBuiltinModule('node:child_process');
  #|   const exists = path => fs.lstatSync(path,{bigint:true,throwIfNoEntry:false});
  #|   const ours = entry => entry?.isDirectory() &&
  #|     entry.dev === s.folderStat.dev && entry.ino === s.folderStat.ino;
  #|   try {
  #|     let move, required;
  #|     if (process.platform === 'win32') {
  #|       const root = process.env.SystemRoot;
  #|       if (!root || !p.isAbsolute(root)) throw Error('Invalid SystemRoot');
  #|       const system = p.join(root,'System32');
  #|       const exe = p.join(system,'WindowsPowerShell','v1.0','powershell.exe');
  #|       required = 'Windows PowerShell and Directory.Move';
  #|       move = () => cp.spawnSync(exe,[
  #|         '-NoLogo','-NoProfile','-NonInteractive','-Command',
  #|         'try { [System.IO.Directory]::Move($env:MCS_FROM,$env:MCS_TO) } catch { exit 1 }'
  #|       ],{cwd:system,windowsHide:true,stdio:'ignore',env:{
  #|         SystemRoot:root,windir:root,Path:system,MCS_FROM:s.folder,MCS_TO:s.target
  #|       }});
  #|     } else if (process.platform === 'linux') {
  #|       const base = '/proc/self/fd/3/';
  #|       required = '/proc and GNU /usr/bin/mv --no-copy';
  #|       move = () => cp.spawnSync('/usr/bin/mv',[
  #|         '--no-copy','--no-clobber','--no-target-directory','--',
  #|         base+p.basename(s.folder),base+p.basename(s.target)
  #|       ],{stdio:['ignore','ignore','pipe',s.directory],encoding:'utf8',env:{LC_ALL:'C'}});
  #|     } else {
  #|       throw Error('Exclusive bundle directory rename unavailable on this platform');
  #|     }
  #|     s.checkFolder();
  #|     if (exists(s.target)) throw Error('EEXIST: output already exists');
  #|     const moved = move();
  #|     // A successful no-clobber command may have skipped a collision.
  #|     // Conversely, a different directory can reuse the old source name.
  #|     // Only clean up if the original stage is still there.
  #|     s.renamed = true;
  #|     const target = exists(s.target);
  #|     if (!ours(target) && ours(exists(s.folder))) {
  #|       s.renamed = false;
  #|       if (target) throw Error('EEXIST: output already exists');
  #|       throw Error('Bundle rename failed. Requires ' + required + ': ' +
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
