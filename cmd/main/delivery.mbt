///|
fn publish_method(
  stage : Stage,
  path : String,
  portable : Bool,
) -> String raise @clock.ClockError {
  let err = stage.link()
  match err {
    "" => "hard_link"
    "EPERM" | "ENOSYS" | "ENOTSUP" | "EOPNOTSUPP" | "EXDEV" | "EINVAL" => {
      guard portable else {
        raise @clock.InvalidInput(
          path,
          "hard-link publication failed (\{err}); choose another directory or use --portable-output",
        )
      }
      let error = stage.exclusive_copy()
      guard error.is_empty() else { raise @clock.InvalidInput(path, error) }
      "exclusive_copy"
    }
    _ => raise @clock.InvalidInput(path, err)
  }
}

///|
fn Stage::prepare(
  self : Stage,
  path : String,
  chunks : Iter[String],
) -> Unit raise @clock.ClockError {
  let open_error = self.open_error()
  guard open_error.is_empty() else {
    raise @clock.InvalidInput(path, open_error)
  }
  for chunk in chunks {
    let write_error = self.write(chunk)
    guard write_error.is_empty() else {
      raise @clock.InvalidInput(path, write_error)
    }
  }
  let sync_error = self.sync_file()
  guard sync_error.is_empty() else {
    raise @clock.InvalidInput(path, "staging sync failed: \{sync_error}")
  }
}

///|
// A successful hard link or exclusive copy commits the destination.
// Never try to roll it back. In particular, a reader may already own it.
fn publish_csv(
  output : String,
  chunks : Iter[String],
  options : CommandOptions,
  report : Json,
) -> Json raise @clock.ClockError {
  let directory = check_directory(output, true, windows_component)
  let stage = begin_stage(directory, options.receipt)
  let strategy = {
    errdefer {
      let msg = stage.cleanup()
      let close = stage.close()
      if !msg.is_empty() || !close.is_empty() {
        print_error("Cannot clean up staging: \{msg} \{close}")
      }
    }
    stage.prepare(output, chunks)
    publish_method(stage, output, options.portable_output)
  }
  options.published = true
  let cleanup = stage.cleanup()
  if !cleanup.is_empty() {
    print_error("CSV published but staging cleanup failed: \{cleanup}")
  }
  let dir_sync = stage.sync_parent()
  let close = stage.close()
  guard dir_sync == "synced" || dir_sync == "unsupported" else {
    raise @clock.InvalidInput(output, "CSV published but \{dir_sync}")
  }
  guard close.is_empty() else {
    raise @clock.InvalidInput(
      output,
      "CSV published but directory close failed: \{close}",
    )
  }
  if options.receipt && report is Object(fields) {
    fields.set("receipt", {
      "method": Json(strategy),
      "bytes": Json(stage.byte_count()),
      "sha256": Json(stage.sha256()),
      "file_synced": true,
      "directory_sync": Json(dir_sync),
      "staging_cleaned": Json(cleanup.is_empty()),
    })
  }
  report
}

///|
fn write_timeline(
  reference : Array[@clock.Event],
  device : Array[@clock.Event],
  model : @clock.ClockModel,
  output : String,
  options : CommandOptions,
  report : Json,
) -> Json raise @clock.ClockError {
  publish_csv(
    output,
    @clock.timeline_chunks(reference, device, model),
    options,
    report,
  )
}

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
fn inspect_staging(path : String) -> Json raise @clock.ClockError {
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
    "name": Json(name),
    "kind": Json(kinds[name]),
  })
  { "entries": Json(entries), "truncated": Json(rows.length() > limit) }
}
