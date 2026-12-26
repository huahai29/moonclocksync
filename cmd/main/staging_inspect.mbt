///|
// List a bounded sample of names without opening any child or following links.
// The host reports type tags, while MoonBit owns the report schema and order.
extern "js" fn staging_names(
  directory : CheckedDirectory,
  prefix : String,
  limit : Int32,
) -> FixedArray[String] =
  #| (directory, prefix, limit) => {
  #|   const fs = process.getBuiltinModule('node:fs');
  #|   try {
  #|     if (directory.error) throw Error(directory.error);
  #|     const {base,fd} = directory.openParent();
  #|     try {
  #|       const dir = fs.opendirSync(base);
  #|       const result = [];
  #|       try {
  #|         directory.checkParent();
  #|         for (let entry; (entry = dir.readSync()) !== null;) {
  #|           if (!entry.name.startsWith(prefix)) continue;
  #|           const kind = entry.isDirectory() ? 'd' : entry.isSymbolicLink() ? 'l' : 'f';
  #|           result.push(kind + entry.name);
  #|           if (result.length > limit) break;
  #|         }
  #|       } finally { dir.closeSync(); }
  #|       directory.checkParent();
  #|       return result;
  #|     } finally { if (fd !== null) fs.closeSync(fd); }
  #|   } catch(e) { return ['!' + e.message]; }
  #| }

///|
extern "js" fn inspection_error(directory : CheckedDirectory) -> String =
  #| directory => {
  #|   try { directory.checkParent(); return ''; }
  #|   catch(e) { return e.message || 'directory replaced'; }
  #| }

///|
fn inspect_staging(
  path : String,
  details~ : Bool = false,
) -> Json raise @clock.ClockError {
  let limit = 1000
  let directory = check_directory(path, false, windows_component)
  let rows = staging_names(directory, ".moonclocksync-", limit)
  let names : Array[String] = []
  let kinds : Map[String, String] = Map([])
  for row in rows {
    if names.length() >= limit {
      break
    }
    let name = row[1:].to_owned()
    let kind = match row[0] {
      'd' => "directory"
      'l' => "symlink"
      'f' => "other"
      _ => raise @clock.InvalidInput(path, name)
    }
    names.push(name)
    kinds.set(name, kind)
  }
  names.sort()
  let entries : Array[Json] = names.map(name => {
    let kind = kinds[name]
    if details && kind == "directory" {
      {
        "name": Json(name),
        "kind": Json(kind),
        "inspection": staging_detail(directory, name),
      }
    } else {
      { "name": Json(name), "kind": Json(kind) }
    }
  })
  if details {
    let msg = inspection_error(directory)
    guard msg.is_empty() else { raise @clock.InvalidInput(path, msg) }
  }
  { "entries": Json(entries), "truncated": Json(rows.length() > limit) }
}
