///|
extern "js" fn utf8_byte_count(text : String) -> Int32 =
  #| text => Buffer.byteLength(text,'utf8')

///|
// Reserve one byte for the trailing LF emitted by report_chunks.
fn bundle_report_fits(text : String, limit : Int32) -> Bool {
  utf8_byte_count(text) < limit
}

///|
// A receipt embedded in the directory must be complete before the rename.
// It cannot attest to the subsequent parent sync. Do not invent a result.
fn bundle_receipt(csv : Stage) -> Json {
  {
    "method": "directory_rename",
    "bytes": Json(csv.byte_count()),
    "sha256": Json(csv.sha256()),
    "file_synced": true,
    "directory_sync": "not_recorded",
  }
}

///|
fn deliver_bundle(
  dir : String,
  render : () -> String raise @clock.ClockError,
  options : CommandOptions,
) -> Unit raise @clock.ClockError {
  let directory = checked_output(dir)
  guard !directory.basename().to_lower().has_prefix(".moonclocksync-") else {
    raise @clock.InvalidInput(
      dir, "Directory prefix .moonclocksync- is reserved for staging",
    )
  }
  directory.require_unused(dir, bundle=true)
  let mover = bundle_mover()
  let error = mover.error()
  guard error.is_empty() else { raise @clock.InvalidInput(dir, error) }
  options.delivery = CheckedBundle(directory)
  let text = {
    errdefer (if options.delivery is StagedBundle(csv) { csv.discard() })
    render()
  }
  match options.delivery {
    // A failed gate still returns its original diagnostics and exit code.
    CheckedBundle(_) => print_report(text, false)
    StagedBundle(csv) => csv.commit_bundle(dir, text, mover)
    NoTimeline | FilePublished(_) =>
      raise @clock.InvalidInput(dir, "Unexpected bundle delivery state")
  }
}

///|
fn Stage::commit_bundle(
  self : Stage,
  dir : String,
  text : String,
  mover : BundleMover,
) -> Unit raise @clock.ClockError {
  {
    errdefer self.discard()
    // Reject reports that verify-receipt or apply could not read back.
    check_json_budget(dir, text)
    guard bundle_report_fits(text, 64 * 1024 * 1024) else {
      raise @clock.InvalidInput(
        dir, "Bundle report exceeds 64 MiB. Use smaller batches or sync --summary",
      )
    }
    let report = self.open_report()
    report.prepare(dir, report_chunks(text))
    let error = self.seal_bundle()
    guard error.is_empty() else { raise @clock.InvalidInput(dir, error) }
    let error = self.rename_bundle(mover)
    guard error.is_empty() else { raise @clock.InvalidInput(dir, error) }
  }
  // Past the rename there is no rollback. A failed durability check is
  // distinct from a failed attempt to make the directory visible.
  let verified = self.check_bundle()
  let sync = self.sync_parent()
  let close = self.close()
  guard verified.is_empty() &&
    (sync == "synced" || sync == "unsupported") &&
    close.is_empty() else {
    raise @clock.InvalidInput(
      dir,
      "Bundle already published. Check both files before retrying. verification=\{verified} directory_sync=\{sync} close=\{close}",
    )
  }
}
