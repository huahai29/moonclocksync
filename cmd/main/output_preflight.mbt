///|
extern "js" fn CheckedDirectory::path_error(self : CheckedDirectory) -> String =
  #| d => d.error ?? ''

///|
extern "js" fn CheckedDirectory::basename(self : CheckedDirectory) -> String =
  #| d => d.name

///|
fn checked_output(path : String) -> CheckedDirectory raise @clock.ClockError {
  let directory = check_directory(path, true, windows_component)
  let error = directory.path_error()
  guard error.is_empty() else { raise @clock.InvalidInput(path, error) }
  directory
}

///|
// No staging directory or descriptor may survive preflight. Publication
// reopens the same checked parent and still requires exclusive creation.
extern "js" fn CheckedDirectory::probe(
  self : CheckedDirectory,
  bundle : Bool,
) -> String =
  #| (d,bundle) => {
  #|   const fs = process.getBuiltinModule('node:fs');
  #|   const p = process.getBuiltinModule('node:path');
  #|   try {
  #|     const {base,fd} = d.openParent();
  #|     try {
  #|       if (bundle && process.platform === 'linux' && base !== '/proc/self/fd/' + fd)
  #|         throw Error('Bundle delivery requires /proc/self/fd');
  #|       if (fs.lstatSync(p.join(base,d.name),{throwIfNoEntry:false}))
  #|         throw Error('EEXIST: output already exists');
  #|     } finally { if (fd !== null) fs.closeSync(fd); }
  #|     return '';
  #|   } catch(e) { return e.message || e.code || 'Cannot check output'; }
  #| }

///|
fn CheckedDirectory::require_unused(
  self : CheckedDirectory,
  path : String,
  bundle~ : Bool = false,
) -> Unit raise @clock.ClockError {
  let error = self.probe(bundle)
  guard error.is_empty() else { raise @clock.InvalidInput(path, error) }
}
