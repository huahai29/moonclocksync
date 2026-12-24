///|
fn select_source(
  value : Json,
  session : String?,
) -> @clock.AuditSource raise @clock.ClockError {
  if session is Some(id) {
    let models = @clock.read_session_sources(value)
    guard models.get(id) is Some(selected) else {
      raise @clock.InvalidInput("session", "Model has no session \{id}")
    }
    selected
  } else {
    if value is Object(fields) && fields.contains("sessions") {
      raise @clock.InvalidInput(
        "session", "Choose --session ID for a multi-session model",
      )
    }
    @clock.read_audit_source(value)
  }
}

///|
fn load_pair(
  reference : String,
  device : String,
  session_id : String?,
) -> (Array[@clock.Event], Array[@clock.Event]) raise @clock.ClockError {
  match session_id {
    None => (load(reference), load(device))
    Some(id) =>
      (load_sessions(reference).events(id), load_sessions(device).events(id))
  }
}

///|
fn inspect_report(
  command : String,
  current : String,
  reference : String,
  device : String,
  options : CommandOptions,
  policy : @clock.AuditPolicy,
  previous? : String,
) -> Json raise @clock.ClockError {
  let data = read_json(current, limit_mib=64)
  let session_id = options.session_id
  if command == "audit" &&
    session_id is None &&
    data is Object(fields) &&
    fields.contains("sessions") {
    let models = @clock.read_session_sources(data)
    let events = match options.event_path {
      Some(path) => Some(load_sessions(path))
      None => None
    }
    let training = match options.training {
      Some((r, d)) => Some((load_sessions(r), load_sessions(d)))
      None => None
    }
    let report = @clock.audit_sessions(
      models,
      load_sessions(reference),
      load_sessions(device),
      policy,
      events?,
      training?,
    )
    ignore(gate_passed(report.status))
    return Json(report)
  }
  let source = select_source(data, session_id)
  let (r, d) = load_pair(reference, device, session_id)
  let training = match options.training {
    Some((a, b)) => Some(load_pair(a, b, session_id))
    None => None
  }
  let events = match (options.event_path, session_id) {
    (None, _) => d
    (Some(path), Some(id)) => load_sessions(path).events(id)
    (Some(path), None) => @clock.read_device_log(read_text(path), source=path)
  }
  if options.event_path is Some(_) && !events.any(e => e.pulse_id.is_empty()) {
    raise @clock.InvalidInput(
      "--events", "Expected at least one ordinary event",
    )
  }
  if previous is Some(path) {
    let old = select_source(read_json(path, limit_mib=64), session_id)
    let comparison = @clock.diff_models(
      old,
      source,
      r,
      d,
      events,
      policy,
      session_id?,
      training?,
    )
    ignore(gate_passed(comparison.current.status))
    return Json(comparison)
  }
  let checked = source.audit(r, d, events, policy, session_id?, training?)
  if command == "explain" {
    guard options.event_number is Some(number) else {
      raise @clock.InvalidInput("--event", "Specify a one-based event number")
    }
    let event = checked.explain(number)
    ignore(gate_passed(checked.report.status))
    return { "event": Json(event), "audit": Json(checked.report) }
  }
  ignore(gate_passed(checked.report.status))
  Json(checked.report)
}
