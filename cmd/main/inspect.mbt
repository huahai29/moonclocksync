///|
fn select_source(
  value : Json,
  session : String?,
) -> (@clock.AuditSource, Map[String, @clock.AuditSource]) raise @clock.ClockError {
  if session is Some(id) {
    if value is Object(fields) && !fields.contains("sessions") {
      let source = @clock.read_session_source(value, id)
      return (source, Map([(id, source)]))
    }
    let models = @clock.read_session_sources(value)
    guard models.get(id) is Some(selected) else {
      raise @clock.InvalidInput("session", "Model has no session \{id}")
    }
    (selected, models)
  } else {
    if value is Object(fields) && fields.contains("sessions") {
      raise @clock.InvalidInput(
        "session", "Choose --session ID for a multi-session model",
      )
    }
    (@clock.read_audit_source(value), Map([]))
  }
}

///|
fn session_rows(
  path : String,
  id : String,
  models : Map[String, @clock.AuditSource],
  evidence~ : Bool = false,
) -> Array[@clock.Event] raise @clock.ClockError {
  let rows = load_sessions(path)
  let mut found = false
  for key in rows.ids() {
    guard models.contains(key) else {
      raise @clock.InvalidInput(path, "No model for session \{key}")
    }
    if key == id {
      found = true
    }
  }
  if evidence && !found {
    []
  } else {
    rows.events(id)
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
  let (source, models) = select_source(data, session_id)
  let (r, d) = match session_id {
    None => (load(reference), load(device))
    Some(id) =>
      (
        session_rows(reference, id, models, evidence=true),
        session_rows(device, id, models, evidence=true),
      )
  }
  let training = match (options.training, session_id) {
    (Some((a, b)), None) => Some((load(a), load(b)))
    (Some((a, b)), Some(id)) =>
      Some((session_rows(a, id, models), session_rows(b, id, models)))
    (None, _) => None
  }
  let events = match (options.event_path, session_id) {
    (None, _) => d
    (Some(path), Some(id)) => session_rows(path, id, models)
    (Some(path), None) => load(path, require_pulse_id=false)
  }
  if options.event_path is Some(_) && !events.any(e => e.pulse_id.is_empty()) {
    raise @clock.InvalidInput(
      "--events", "Expected at least one ordinary event",
    )
  }
  if previous is Some(path) {
    let (old, _) = select_source(read_json(path, limit_mib=64), session_id)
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
    return {
      "event": Json(event),
      "audit": Json(checked.report),
      "guidance": Json(checked.guidance(number)),
    }
  }
  ignore(gate_passed(checked.report.status))
  Json(checked.report)
}
