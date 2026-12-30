///|
/// Preserve known training warnings when evaluating a serialized alignment.
pub struct AuditSource {
  model : ClockModel
  reported_breaks : Int32?
  needs_training : Bool
}

///|
pub fn AuditSource::new(model : ClockModel) -> AuditSource {
  { model, reported_breaks: None, needs_training: false, }
}

///|
fn break_count(value : Json?, field : String) -> Int32? raise ClockError {
  match value {
    None => None
    Some(Object(info)) if info.get("breaks") is Some(count) => {
      let n = json_count(count, field, limit=2_147_483_647)
      if n == 0 && info.get("first_break") is Some(detail) && !(detail is Null) {
        raise InvalidInput(field, "Zero breaks cannot include a first break")
      }
      Some(n)
    }
    _ => raise InvalidInput(field, "Expected a nonnegative break count")
  }
}

///|
fn training_warnings(
  value : Json?,
  known_break : Bool,
) -> (Bool, Bool) raise ClockError {
  match value {
    None => (false, false)
    Some(Array(reasons)) => {
      let mut required = false
      let mut interrupted = false
      for reason in reasons {
        guard reason is String(name) else {
          raise InvalidInput(
            "audit.reasons", "Expected a list of reason strings",
          )
        }
        match name {
          "reported_training_discontinuity" | "training_discontinuity" =>
            if !known_break {
              interrupted = true
              required = true
            }
          "evidence_reused"
          | "training_incomplete"
          | "inconsistent_training_and_evidence"
          | "training_recheck_required" => required = true
          "independence_unconfirmed"
          | "evidence_discontinuity"
          | "too_few_shared"
          | "low_reference_coverage"
          | "low_device_coverage"
          | "short_span"
          | "long_gap"
          | "pulse_limit_exceeded"
          | "event_limit_exceeded"
          | "unverified_events"
          | "inconsistent_markers"
          | "rate_bound_missing" => ()
          _ => raise InvalidInput("audit.reasons", "Unknown audit reason")
        }
      }
      (required, interrupted)
    }
    _ => raise InvalidInput("audit.reasons", "Expected an array")
  }
}

///|
// Diagnostics may describe the same break at different levels of a report.
fn combine_breaks(a : Int32?, b : Int32?) -> Int32? {
  match (a, b) {
    (Some(x), Some(y)) => Some(x.max(y))
    (Some(_), None) => a
    _ => b
  }
}

///|
// History can accompany the model directly or sit in its audit object.
// A zero counter in one layer must never cancel a warning in another.
fn training_history(
  fields : Map[String, Json],
  raw : Int32?,
) -> (Int32?, Bool) raise ClockError {
  let strict = break_count(
    fields.get("training_continuity"),
    "training_continuity.breaks",
  )
  let previous = match fields.get("reported_training_breaks") {
    None => None
    Some(n) =>
      Some(json_count(n, "reported_training_breaks", limit=2_147_483_647))
  }
  let count = combine_breaks(raw, combine_breaks(strict, previous))
  let (recheck, interrupted) = training_warnings(
    fields.get("reasons"),
    count.unwrap_or(0) > 0,
  )
  // Legacy reason-only reports prove at least one break. New training can
  // resolve a request for review but cannot disprove this historical fact.
  (if interrupted { Some(1) } else { count }, recheck)
}

///|
fn audit_history(fields : Map[String, Json]) -> (Int32?, Bool) raise ClockError {
  let raw = break_count(fields.get("continuity"), "continuity.breaks")
  let (count, recheck) = training_history(fields, raw)
  match fields.get("audit") {
    None => (count, recheck)
    Some(Object(check)) => {
      let (combined, required) = training_history(check, count)
      (combined, recheck || required)
    }
    _ => raise InvalidInput("audit", "Expected an audit object")
  }
}

///|
pub fn read_audit_source(value : Json) -> AuditSource raise ClockError {
  load_history(value, None)
}

///|
/// Read a named single-session report only when its owner is explicit.
pub fn read_session_source(
  value : Json,
  session_id : String,
) -> AuditSource raise ClockError {
  load_history(value, Some(session_key(session_id, "session_id")))
}

///|
fn load_history(
  value : Json,
  expected : String?,
) -> AuditSource raise ClockError {
  guard value is Object(outer) else {
    raise InvalidInput("model", "Expected a JSON object")
  }
  let mut owner = None
  fn check(fields : Map[String, Json]) -> Unit raise ClockError {
    if fields.get("session_id") is Some(value) && !(value is Null) {
      guard value is String(name) else {
        raise InvalidInput("session_id", "Expected a session name")
      }
      let id = session_key(name, "session_id")
      guard expected == Some(id) else {
        raise InvalidInput(
          "session_id", "Saved history does not belong to the selected session. Choose --session ID for a named report",
        )
      }
      owner = Some(id)
    }
  }
  fn layer(fields : Map[String, Json]) -> Unit raise ClockError {
    check(fields)
    if fields.get("audit") is Some(Object(audit)) {
      check(audit)
    }
  }
  layer(outer)
  if outer.get("calibration") is Some(Object(inner)) {
    layer(inner)
  }
  guard owner == expected else {
    raise InvalidInput("session_id", "Missing session name in saved report")
  }
  let model = read_clock_model(value)
  let (current, recheck) = audit_history(outer)
  let (nested, prior_recheck) = match outer.get("calibration") {
    Some(Object(report)) => audit_history(report)
    _ => (None, false)
  }
  {
    model,
    reported_breaks: combine_breaks(current, nested),
    needs_training: recheck || prior_recheck,
  }
}

///|
pub fn read_session_sources(
  value : Json,
) -> Map[String, AuditSource] raise ClockError {
  guard value is Object(fields) &&
    fields.get("sessions") is Some(Array(sessions)) &&
    !sessions.is_empty() &&
    !fields.contains("model") &&
    !fields.contains("calibration") &&
    !has_affine_fields(fields) else {
    raise InvalidInput(
      "sessions", "Expected a nonempty session report without a competing model",
    )
  }
  // A warning outside the session list cannot be attributed safely.
  let (breaks, recheck) = audit_history(fields)
  guard breaks.unwrap_or(0) == 0 && !recheck else {
    raise InvalidInput(
      "sessions", "Training warnings must identify their session",
    )
  }
  let out : Map[String, AuditSource] = Map([])
  for item in sessions {
    guard item is Object(row) &&
      row.get("session_id") is Some(String(name)) &&
      row.get("calibration") is Some(Object(_)) else {
      raise InvalidInput("sessions", "Expected session_id and calibration")
    }
    let id = session_key(name, "session_id")
    guard !out.contains(id) else {
      raise InvalidInput("session_id", "Duplicate session: \{id}")
    }
    out.set(id, load_history(item, Some(id)))
  }
  out
}

///|
pub fn AuditSource::audit(
  self : AuditSource,
  reference : Array[Event],
  device : Array[Event],
  events : Array[Event],
  policy : AuditPolicy,
  session_id? : String,
  training? : (Array[Event], Array[Event]),
) -> AuditedEvents raise ClockError {
  audit_events(
    self.model,
    reference,
    device,
    events,
    policy,
    session_id?,
    training?,
    reported_training_breaks?=self.reported_breaks,
    require_training=self.needs_training,
  )
}

///|
pub fn AuditedEvents::explain(
  self : AuditedEvents,
  number : Int32,
) -> EventAssessment raise ClockError {
  guard !self.events.is_empty() else {
    raise InvalidInput("event", "No ordinary events are available to explain")
  }
  guard number >= 1 && number <= self.events.length() else {
    raise InvalidInput(
      "event",
      "Event number must be between 1 and \{self.events.length()}",
    )
  }
  self.events[number - 1]
}

///|
#derive(ToJson)
pub struct SessionAudit {
  sessions : Array[AuditReport]
  status : AuditStatus
}

///|
pub extend SessionAudit with ToJson::{to_json}

///|
fn combine_status(a : AuditStatus, b : AuditStatus) -> AuditStatus {
  if a == Exceeded || b == Exceeded {
    Exceeded
  } else if a == Insufficient || b == Insufficient {
    Insufficient
  } else {
    Passed
  }
}

///|
/// Audit every saved session. Missing validation markers fail closed. An
/// explicit event file must identify every session in the supplied model.
pub fn audit_sessions(
  sources : Map[String, AuditSource],
  reference : SessionLog,
  device : SessionLog,
  policy : AuditPolicy,
  events? : SessionLog,
  training? : (SessionLog, SessionLog),
) -> SessionAudit raise ClockError {
  guard !sources.is_empty() else {
    raise InvalidInput("sessions", "No session models")
  }
  let ids = sources.keys().collect()
  ids.sort()
  for id in reference.ids() + device.ids() {
    guard sources.contains(id) else {
      raise InvalidInput("session_id", "No model for evidence session \{id}")
    }
  }
  if events is Some(scope) && scope.ids() != ids {
    raise InvalidInput(
      "session_id", "Event file must cover the same sessions as the model",
    )
  }
  let summaries = []
  if training is Some((a, b)) && (a.ids() != ids || b.ids() != ids) {
    raise InvalidInput(
      "session_id", "Training logs must cover the same sessions as the model",
    )
  }
  let mut status : AuditStatus = Passed
  for id in ids {
    let r = reference.groups.get(id).unwrap_or([])
    let d = device.groups.get(id).unwrap_or([])
    let rows = match events {
      None => d
      Some(scope) => scope.groups[id]
    }
    let scope = training.map(pair => (pair.0.groups[id], pair.1.groups[id]))
    let outcome = sources[id].audit(
        r,
        d,
        rows,
        policy,
        session_id=id,
        training?=scope,
      ).report
    if events is Some(_) && outcome.events.total == 0 {
      raise InvalidInput("events", "Session \{id} has no ordinary event")
    }
    status = combine_status(status, outcome.status)
    summaries.push(outcome)
  }
  { sessions: summaries, status, }
}
