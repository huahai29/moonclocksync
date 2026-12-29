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
fn Stage::discard(self : Stage) -> Unit {
  let msg = self.cleanup()
  let close = self.close()
  if !msg.is_empty() || !close.is_empty() {
    print_error("Cannot clean up staging: \{msg} \{close}")
  }
}

///|
// Linking or completing an exclusive copy commits a file. Never roll it
// back after publishing, even if a directory sync or the next file fails.
fn Stage::commit(
  self : Stage,
  path : String,
  chunks : Iter[String],
  portable : Bool,
  kind : String,
) -> (String, String, Bool) raise @clock.ClockError {
  let strategy = {
    errdefer self.discard()
    self.prepare(path, chunks)
    publish_method(self, path, portable)
  }
  let cleanup = self.cleanup()
  if !cleanup.is_empty() {
    print_error("\{kind} published but staging cleanup failed: \{cleanup}")
  }
  let dir_sync = self.sync_parent()
  let close = self.close()
  guard dir_sync == "synced" || dir_sync == "unsupported" else {
    raise @clock.InvalidInput(path, "\{kind} published but \{dir_sync}")
  }
  guard close.is_empty() else {
    raise @clock.InvalidInput(
      path,
      "\{kind} published but directory close failed: \{close}",
    )
  }
  (strategy, dir_sync, cleanup.is_empty())
}

///|
fn publish_csv(
  output : String,
  chunks : Iter[String],
  options : CommandOptions,
  report : Json,
) -> Json raise @clock.ClockError {
  if options.bundle_out is Some(_) {
    guard options.delivery is CheckedBundle(directory) else {
      raise @clock.InvalidInput(output, "Missing bundle preflight")
    }
    guard report is Object(fields) else {
      raise @clock.InvalidInput(
        output, "Expected a JSON object for bundle delivery",
      )
    }
    let stage = begin_stage(directory, true, bundle=true)
    errdefer stage.discard()
    stage.prepare(output, chunks)
    fields.set("receipt", bundle_receipt(stage))
    options.delivery = StagedBundle(stage)
    return report
  }
  let prepared = if options.receipt {
    Some(
      prepare_receipt_body(
        report,
        options.report_out.unwrap_or("stdout"),
        64 * 1024 * 1024,
      ),
    )
  } else {
    None
  }
  // Check both forms before committing anything. Without a receipt
  // the entire calibration can be serialized immediately.
  let standalone = if options.reusable_report && !options.receipt {
    Some(render_report(report, options))
  } else {
    None
  }
  let directory = check_directory(output, true, windows_component)
  let stage = begin_stage(directory, options.receipt)
  let (strategy, dir_sync, cleaned) = stage.commit(
    output,
    chunks,
    options.portable_output,
    "CSV",
  )
  let text = match prepared {
    Some(body) =>
      Some(
        body.finish(
          file_receipt(
            strategy,
            stage.byte_count(),
            stage.sha256(),
            dir_sync,
            cleaned,
          ),
        ),
      )
    None => standalone
  }
  options.delivery = FilePublished(text)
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
