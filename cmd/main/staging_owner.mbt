///|
// A stale directory is never proof of an abandoned delivery. The marker
// contains no directory path, user name, command line, input path or timestamp.
// Even on POSIX restrict the hint to an unambiguous portable basename.
fn owner_record(
  pid : Int32,
  name : String,
  identity : String,
  folder : String,
  kind : String,
) -> String {
  guard pid > 0 &&
    !identity.has_suffix(":0") &&
    !folder.has_suffix(":0") &&
    windows_component(name) else {
    return ""
  }
  match kind {
    // Only for checking old records. v1 did not encode the target type.
    "" => "moonclocksync.stage.v1\n\{pid}\n\{identity}\n\{name}\n"
    "file" | "directory" =>
      "moonclocksync.stage.v2\n\{pid}\n\{identity}\n\{folder}\n\{kind}\n\{name}\n"
    _ => ""
  }
}

///|
// Only accept our exact format. In particular, the claimed staged-file
// identity must match today's regular file before inspecting any sibling.
// The record is unsigned, so this does not authenticate the writer.
fn parse_owner(
  text : String,
  identity : String,
  folder : String,
) -> (Int32, String, String)? {
  let (id, kind, name) = match text.split("\n").collect() {
    [_, id, _, name, ""] => (id, "", name)
    [_, id, _, _, kind, name, ""] => (id, kind.to_owned(), name)
    _ => return None
  }
  let pid = @string.parse_int(id, radix=10) catch { _ => return None }
  let target = name.to_owned()
  guard text == owner_record(pid, target, identity, folder, kind) else {
    return None
  }
  Some((pid, target, kind))
}

///|
// Signal 0 is only an existence check. Even a successful local check
// cannot tell us which process created the marker. PIDs may be reused.
extern "js" fn process_presence(pid : Int32) -> String =
  #| pid => {
  #|   if (!Number.isInteger(pid) || pid <= 0) return 'unknown';
  #|   try { process.kill(pid, 0); return 'present'; }
  #|   catch(e) { return e.code === 'ESRCH' ? 'absent' : 'unknown'; }
  #| }

///|
// All reads are from one checked, single-link metadata file. Only stat
// the payload and named sibling. Never open either one, even for a hash.
// Check identities again before returning an observation.
#borrow(select_target)
extern "js" fn inspect_owner(
  directory : CheckedDirectory,
  child : String,
  select_target : (String, String, String) -> String,
) -> String =
  #| (directory, child, selectTarget) => {
  #|   const fs = process.getBuiltinModule('node:fs');
  #|   const p = process.getBuiltinModule('node:path');
  #|   const stat = name => fs.lstatSync(name, {bigint:true, throwIfNoEntry:false});
  #|   const info = fd => fs.fstatSync(fd, {bigint:true});
  #|   const {same} = directory;
  #|   const stable = (a,b) => same(a,b) && a.size === b.size &&
  #|     a.ctimeNs === b.ctimeNs && a.mtimeNs === b.mtimeNs;
  #|   const c = fs.constants;
  #|   const flags = c.O_RDONLY | (c.O_NOFOLLOW ?? 0) | (c.O_NONBLOCK ?? 0);
  #|   const inspect = (base, payloadDir, folder, unchanged) => {
  #|     const marker = p.join(payloadDir,'owner');
  #|     const source = p.join(payloadDir,'timeline.csv');
  #|     const m = stat(marker);
  #|     if (!m) return 'missing';
  #|     if (process.getuid && (m.uid !== BigInt(process.getuid()) || m.uid !== folder.uid)) return 'unverified';
  #|     if (!m.isFile() || m.ino === 0n || m.nlink !== 1n ||
  #|         !m.size || m.size > 2048n) return 'unverified';
  #|     const staged = stat(source);
  #|     if (!staged?.isFile() || staged.ino === 0n) return 'unverified';
  #|     unchanged();
  #|     const fd = fs.openSync(marker,flags);
  #|     try {
  #|       if (!stable(m,info(fd))) return 'unverified';
  #|       const data = Buffer.alloc(Number(m.size));
  #|       for (let n=0; n<data.length;) {
  #|         const read = fs.readSync(fd,data,n,data.length-n,null);
  #|         if (!read) return 'unverified';
  #|         n += read;
  #|       }
  #|       let raw;
  #|       try { raw = new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(data); }
  #|       catch { return 'unverified'; }
  #|       const id = st => st.dev + ':' + st.ino;
  #|       const name = selectTarget(raw,id(staged),id(folder));
  #|       if (!name || name !== p.basename(name) || p.isAbsolute(name)) return 'unverified';
  #|       const sibling = p.join(base,name);
  #|       const target = stat(sibling);
  #|       const state = !target ? 'missing' :
  #|         target.isFile() ? (same(staged,target) ? 'same_file' : 'different_file') :
  #|         target.isDirectory() ? (same(folder,target) ? 'same_directory' : 'different_directory') :
  #|         'unknown';
  #|       unchanged();
  #|       if (!stable(m,info(fd)) || !stable(m,stat(marker)) ||
  #|           !same(staged,stat(source))) return 'unverified';
  #|       const now = stat(sibling);
  #|       return (!target ? !now : same(target,now)) ? 'observed:' + state : 'unverified';
  #|     } finally { fs.closeSync(fd); }
  #|   };
  #|   try {
  #|     if (!/^\.moonclocksync-[A-Za-z0-9]{6}$/.test(child)) return 'unverified';
  #|     const {base,fd} = directory.openParent();
  #|     try {
  #|       const path = p.join(base,child);
  #|       const folder = stat(path);
  #|       if (!folder?.isDirectory() || !folder.ino) return 'unverified';
  #|       const unchanged = () => {
  #|         directory.checkParent();
  #|         if (!same(folder,stat(path))) throw Error('staging directory changed');
  #|       };
  #|       const handle = process.platform === 'win32' ? null :
  #|         fs.openSync(path,flags | (c.O_DIRECTORY ?? 0));
  #|       try {
  #|         if (handle !== null && !same(folder,info(handle))) return 'unverified';
  #|         const proc = '/proc/self/fd/' + handle;
  #|         const dir = process.platform === 'linux' && fs.existsSync(proc) ? proc : path;
  #|         unchanged();
  #|         const result = inspect(base,dir,folder,unchanged);
  #|         unchanged();
  #|         return result;
  #|       } finally { if (handle !== null) fs.closeSync(handle); }
  #|     } finally { if (fd !== null) fs.closeSync(fd); }
  #|   } catch(e) { return 'unavailable'; }
  #| }

///|
fn staging_detail(directory : CheckedDirectory, child : String) -> Json {
  let mut owner = None
  let status = inspect_owner(directory, child, (text, identity, folder) => {
    owner = parse_owner(text, identity, folder)
    match owner {
      Some((_, name, _)) => name
      None => ""
    }
  })
  if status.strip_prefix("observed:") is Some(relation) &&
    owner is Some((pid, target, kind)) {
    // v1 compared files only. Never infer the intended type from whatever
    // happens to occupy the target name during inspection.
    let state = match relation.to_owned() {
      "same_directory" | "different_directory" if kind != "directory" =>
        "unknown"
      "same_file" | "different_file" if kind == "directory" => "unknown"
      value => value
    }
    let fields : Map[String, Json] = {
      "state": "observed",
      "pid": Json(pid),
      "process_state": Json(process_presence(pid)),
      "target": Json(target),
      "target_state": Json(state),
    }
    if !kind.is_empty() {
      fields.set("target_kind", Json(kind))
    }
    Json(fields)
  } else {
    { "state": Json(status) }
  }
}
