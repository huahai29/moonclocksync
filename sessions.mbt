///|
/// Pulse IDs are unique within a named session. Shared reference timestamps
/// must be expressed on the same clock across all sessions.
pub struct SessionLog {
  priv groups : Map[String, Array[Event]]
}

///|
fn session_key(raw : String, source : String) -> String raise ClockError {
  let key = raw.trim().to_owned()
  guard !key.is_empty() else { raise InvalidInput(source, "Empty session_id") }
  key
}

///|
fn add_group_row(
  groups : Map[String, Array[Event]],
  known : Map[(String, String), Bool],
  key : String,
  row : Event,
  source : String,
) -> Unit raise ClockError {
  if row.pulse_id.is_empty() {
    guard !row.label.trim().is_empty() else {
      raise InvalidInput(
        source, "An event with no pulse ID needs an event label",
      )
    }
  } else {
    let id = (key, row.pulse_id)
    guard !known.contains(id) else {
      raise InvalidInput(source, "Duplicate pulse_id: \{row.pulse_id}")
    }
    known.set(id, true)
  }
  match groups.get(key) {
    Some(rows) => rows.push(row)
    None => groups.set(key, [row])
  }
}

///|
pub fn SessionLog::new(
  rows : Array[(String, Event)],
) -> SessionLog raise ClockError {
  let groups = Map([])
  let known = Map([])
  for (id, row) in rows {
    let key = session_key(id, "session_id")
    let checked = Event::new(row.time_s, pulse_id=row.pulse_id, label=row.label)
    add_group_row(groups, known, key, checked, "session \{key}")
  }
  { groups, }
}

///|
pub fn read_session_log(
  input : String,
  source~ : String = "sessions",
) -> SessionLog raise ClockError {
  { groups: read_groups(input, source, false, true), }
}

///|
pub fn SessionLog::ids(self : SessionLog) -> Array[String] {
  let ids = self.groups.keys().collect()
  ids.sort()
  ids
}

///|
pub fn SessionLog::events(
  self : SessionLog,
  id : String,
) -> Array[Event] raise ClockError {
  guard self.groups.get(id) is Some(rows) else {
    raise InvalidInput("session_id", "Unknown session: \{id}")
  }
  rows.copy()
}

///|
#derive(ToJson)
pub struct SessionCalibration {
  session_id : String
  calibration : Calibration
  audit : AuditReport?
}

///|
pub extend SessionCalibration with ToJson::{to_json}

///|
#derive(ToJson)
pub struct SessionReport {
  sessions : Array[SessionCalibration]
  status : AuditStatus?
}

///|
pub extend SessionReport with ToJson::{to_json}

///|
pub struct SessionAlignment {
  report : SessionReport
  timeline_csv : String?
}

///|
/// The caller supplies session membership. Never guess from row order or
/// choose a model using an ambiguous local timestamp. A strict export is
/// all-or-nothing, including when evidence for one of the sessions is absent.
pub fn align_sessions(
  reference : SessionLog,
  device : SessionLog,
  mode~ : CalibrationMode = Linear,
  options~ : CalibrationOptions = CalibrationOptions::default(),
  policy? : AuditPolicy,
  evidence? : (SessionLog, SessionLog),
) -> SessionAlignment raise ClockError {
  let ids = reference.ids()
  guard !ids.is_empty() && ids == device.ids() else {
    raise InvalidInput(
      "session_id", "Expected the same nonempty set of sessions on both sides",
    )
  }
  if evidence is Some((r, d)) {
    guard policy is Some(_) else {
      raise InvalidInput(
        "evidence", "Session evidence requires an audit policy",
      )
    }
    for id in r.ids() + d.ids() {
      guard reference.groups.contains(id) else {
        raise InvalidInput("evidence", "Unknown session: \{id}")
      }
    }
  }
  let sessions : Array[SessionCalibration] = []
  let mut status : AuditStatus? = policy.map(_ => Passed)
  for id in ids {
    let r = reference.groups[id]
    let d = device.groups[id]
    let fit = calibrate_configured(r, d, mode, options) catch {
      CalibrationError(message) =>
        raise CalibrationError("Session \{id}: \{message}")
      other => raise other
    }
    let audit = if policy is Some(gate) {
      let (checks_r, checks_d) = match evidence {
        Some((ref_checks, dev_checks)) =>
          (
            ref_checks.groups.get(id).unwrap_or([]),
            dev_checks.groups.get(id).unwrap_or([]),
          )
        None => ([], [])
      }
      let outcome = audit_events(
          fit.model,
          checks_r,
          checks_d,
          d,
          gate,
          training=(r, d),
          session_id=id,
        ).report
      if outcome.status == Exceeded || status == Some(Passed) {
        status = Some(outcome.status)
      }
      Some(outcome)
    } else {
      None
    }
    sessions.push({ session_id: id, calibration: fit, audit, })
  }
  let timeline_csv = if status is None || status == Some(Passed) {
    let events = []
    for result in sessions {
      let id = result.session_id
      add_timeline(
        events,
        reference.groups[id],
        device.groups[id],
        result.calibration.model,
        id,
      )
    }
    Some(encode_timeline(events, true))
  } else {
    None
  }
  { report: { sessions, status, }, timeline_csv, }
}
