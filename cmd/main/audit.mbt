///|
fn update_gate(
  policy : @clock.AuditPolicy,
  key : String,
  value : String,
) -> @clock.AuditPolicy raise @clock.ClockError {
  let n = parse_number(value, key)
  match key {
    "--min-shared" => {
      guard n >= 2.0 &&
        n <= 100000.0 &&
        value.iter().all(c => c >= '0' && c <= '9') else {
        raise @clock.InvalidInput(
          key, "Expected an integer between 2 and 100000",
        )
      }
      { ..policy, min_shared: n.to_int(), }
    }
    "--min-coverage" => { ..policy, min_coverage: n, }
    "--min-span-s" => { ..policy, min_span_s: n, }
    "--max-gap-s" => { ..policy, max_gap_s: Some(n), }
    _ => { ..policy, anchor_error_ms: n, }
  }
}

///|
fn gate_passed(status : @clock.AuditStatus) -> Bool {
  match status {
    Passed => return true
    Exceeded => set_exit_code(3)
    Insufficient => set_exit_code(4)
  }
  false
}

///|
fn load_sessions(path : String) -> @clock.SessionLog raise @clock.ClockError {
  @clock.read_session_log(read_text(path), source=path)
}

///|
fn run_sessions(
  reference : String,
  device : String,
  output : String,
  options : CommandOptions,
) -> Json raise @clock.ClockError {
  let evidence = match options.evidence {
    Some((r, d)) => Some((load_sessions(r), load_sessions(d)))
    None => None
  }
  let result = @clock.align_sessions(
    load_sessions(reference),
    load_sessions(device),
    mode=options.mode,
    options=options.calibration,
    policy?=options.strict,
    evidence?,
  )
  if result.report.status is Some(status) {
    ignore(gate_passed(status))
  }
  if result.timeline_csv is Some(csv) {
    publish_csv(output, csv, options.portable_output)
  }
  Json(result.report)
}

///|
fn load_evidence(
  options : CommandOptions,
) -> (Array[@clock.Event], Array[@clock.Event]) raise @clock.ClockError {
  match options.evidence {
    Some((r, d)) => (load(r), load(d))
    None => ([], [])
  }
}

///|
fn apply_file(
  model_path : String,
  device_path : String,
  output : String,
  options : CommandOptions,
) -> Json raise @clock.ClockError {
  let rows = @clock.read_device_log(read_text(device_path), source=device_path)
  if options.strict is Some(policy) {
    guard !rows.is_empty() else {
      raise @clock.InvalidInput(device_path, "No rows to apply")
    }
    let source = @clock.read_audit_source(read_json(model_path, limit_mib=64))
    let (r, d) = load_evidence(options)
    let training = match options.training {
      Some((a, b)) => Some((load(a), load(b)))
      None => None
    }
    // All applied rows are conversion targets, including pulse-labelled rows.
    // They never serve as evidence for themselves.
    let events = rows.map(row => {
      if row.pulse_id.is_empty() {
        row
      } else {
        @clock.Event::new(row.time_s, label=row.pulse_id)
      }
    })
    let audit = source.audit(r, d, events, policy, training?).report
    if !gate_passed(audit.status) {
      return { "applied_rows": 0, "audit": Json(audit) }
    }
    write_timeline([], rows, source.model, output, options.portable_output)
    return { "applied_rows": Json(rows.length()), "audit": Json(audit) }
  }
  write_timeline(
    [],
    rows,
    load_model(model_path),
    output,
    options.portable_output,
  )
  { "applied_rows": Json(rows.length()) }
}
